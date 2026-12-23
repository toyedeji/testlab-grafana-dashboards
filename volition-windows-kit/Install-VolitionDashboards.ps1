<#
.SYNOPSIS
  Volition Data Insights & Dashboards: one-command install on a client's Windows machine.

  Installs Grafana (free, open source) as a Windows service, loads the client's
  spreadsheet into a private local database, builds an interactive dashboard and
  refreshes it on a schedule. Nothing is sent outside this machine: Grafana is only
  reachable from the local network and the client's own Tailscale network.

.EXAMPLE
  .\Install-VolitionDashboards.ps1 -Spreadsheet "C:\Users\Owner\Documents\Sales.xlsx"

.EXAMPLE
  # On a machine with internet, fetch everything for a client machine without internet:
  .\Install-VolitionDashboards.ps1 -DownloadOnly -OfflineFolder D:\volition-offline
  # Then on the client machine:
  .\Install-VolitionDashboards.ps1 -Spreadsheet C:\Data\Sales.xlsx -OfflineFolder D:\volition-offline
#>
[CmdletBinding()]
param(
    [string]$Spreadsheet,
    [string]$Sheet,
    [string]$Title,
    [string]$Root = 'C:\VolitionDashboards',
    [int]$Port = 3000,
    [int]$RefreshMinutes = 60,
    [string[]]$AllowFrom = @('LocalSubnet', '100.64.0.0/10'),   # local network + Tailscale addresses
    [switch]$TailscaleHttps,                                    # also publish https://<machine>.<tailnet>.ts.net (tailnet only)
    [string]$OfflineFolder,
    [switch]$DownloadOnly,
    [string]$GrafanaVersion = '13.4.1',
    [string]$SqlitePluginVersion = '4.1.3'
)
. (Join-Path $PSScriptRoot 'lib\Common.ps1')
$ProgressPreference = 'SilentlyContinue'   # makes downloads much faster in Windows PowerShell
try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }
$Marker = '; managed-by: volition-dashboards-kit'
$IsWin = ($env:OS -eq 'Windows_NT')

function Get-GrafanaHome($Service) {
    $exe = ($Service.PathName -replace '^"([^"]+)".*$', '$1') -replace '^(\S+\.exe).*$', '$1'
    $d = Split-Path $exe -Parent
    while ($d) {
        if (Test-Path (Join-Path $d 'conf\defaults.ini')) { return $d }
        $parent = Split-Path $d -Parent; if ($parent -eq $d) { break }; $d = $parent
    }
    Fail "Could not find Grafana's program folder from its service ($($Service.PathName))."
}

function Get-FileSha256([string]$Path) { return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLower() }

# Finds a file in the offline folder or downloads it there (or to the tools cache).
function Get-Package([string]$Name, [scriptblock]$Resolve) {
    $dir = $OfflineFolder; if (-not $dir) { $dir = Join-Path $Root 'downloads' }
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $existing = Get-ChildItem -LiteralPath $dir -Filter $Name -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($existing) { Info "Using $($existing.Name) from $dir"; return $existing.FullName }
    $pkg = & $Resolve
    $file = Join-Path $dir $pkg.FileName
    Info "Downloading $($pkg.FileName)"
    Invoke-WebRequest -UseBasicParsing -Uri $pkg.Url -OutFile $file
    if ($pkg.Sha256) {
        if ((Get-FileSha256 $file) -ne $pkg.Sha256.ToLower()) { Remove-Item -LiteralPath $file -Force; Fail "Checksum mismatch for $($pkg.FileName). The download was corrupted or tampered with." }
        Info 'Checksum verified.'
    }
    return $file
}

function Resolve-GrafanaMsi {
    $api = Invoke-RestMethod -UseBasicParsing -Uri "https://grafana.com/api/grafana/versions/$GrafanaVersion/packages"
    $p = $api.items | Where-Object { $_.os -eq 'win-installer' -and $_.arch -eq 'amd64' } | Select-Object -First 1
    if (-not $p) { Fail "Grafana $GrafanaVersion has no Windows installer listed." }
    return [pscustomobject]@{ Url = $p.url; FileName = [System.IO.Path]::GetFileName($p.url); Sha256 = $p.sha256 }
}
function Resolve-SqlitePlugin {
    return [pscustomobject]@{ Url = "https://grafana.com/api/plugins/frser-sqlite-datasource/versions/$SqlitePluginVersion/download?os=windows&arch=amd64"
        FileName = "frser-sqlite-datasource-$SqlitePluginVersion.zip"; Sha256 = $null }
}
function Resolve-SqliteTools {
    $html = (Invoke-WebRequest -UseBasicParsing -Uri 'https://www.sqlite.org/download.html').Content
    $m = [regex]::Match($html, 'PRODUCT,[\d.]+,(\d{4}/sqlite-tools-win-x64-\d+\.zip),')
    if (-not $m.Success) { Fail 'Could not find the SQLite tools download on sqlite.org.' }
    return [pscustomobject]@{ Url = "https://www.sqlite.org/$($m.Groups[1].Value)"; FileName = [System.IO.Path]::GetFileName($m.Groups[1].Value); Sha256 = $null }
}

function Get-AllPackages {
    $script:MsiFile = Get-Package "grafana_$($GrafanaVersion)_*_windows_amd64.msi" ${function:Resolve-GrafanaMsi}
    $script:PluginZip = Get-Package "frser-sqlite-datasource-$SqlitePluginVersion.zip" ${function:Resolve-SqlitePlugin}
    $script:SqliteZip = Get-Package 'sqlite-tools-win-x64-*.zip' ${function:Resolve-SqliteTools}
}

# ── Download-only mode (for clients without internet) ───────────────────────
if ($DownloadOnly) {
    if (-not $OfflineFolder) { Fail 'Use -OfflineFolder with -DownloadOnly.' }
    Say "Downloading everything into $OfflineFolder"
    Get-AllPackages
    Copy-Item -Recurse -Force -Path (Join-Path $PSScriptRoot '*') -Destination (New-Item -ItemType Directory -Force -Path (Join-Path $OfflineFolder 'kit')).FullName
    Info 'Done. Copy this folder to the client machine and run the installer with -OfflineFolder.'
    return
}

# ── Checks ───────────────────────────────────────────────────────────────────
Say 'Checking this machine'
if (-not $IsWin) { Fail 'This installer is for Windows.' }
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) { Fail 'Please run PowerShell as Administrator (right-click > Run as administrator).' }
if (-not [Environment]::Is64BitOperatingSystem) { Fail 'A 64-bit version of Windows is required.' }
$configPath = Join-Path $Root 'config.json'
if (-not $Spreadsheet -and -not (Test-Path -LiteralPath $configPath)) { Fail 'Tell me which spreadsheet to use: -Spreadsheet "C:\path\to\file.xlsx"' }
if ($Spreadsheet) {
    if (-not (Test-Path -LiteralPath $Spreadsheet)) { Fail "Spreadsheet not found: $Spreadsheet" }
    $full = (Resolve-Path -LiteralPath $Spreadsheet).Path
    if ($full.StartsWith('\\') -or ((Get-PSDrive -Name $full.Substring(0, 1) -ErrorAction SilentlyContinue).DisplayRoot)) {
        Warn 'This file is on a network drive. The scheduled refresh runs as the system account, which may not see mapped drives. A local copy, or the full \\server\share path with access for this computer, is safer.'
    }
}
$os = Get-CimInstance Win32_OperatingSystem
Info "$($os.Caption), $([math]::Round($os.TotalVisibleMemorySize / 1MB, 1)) GB memory"
$free = (Get-PSDrive -Name $Root.Substring(0, 1)).Free
if ($free -lt 2GB) { Fail 'At least 2 GB of free disk space is needed.' }

# Never take over a Grafana the client already uses.
$svc = Get-CimInstance Win32_Service | Where-Object { $_.Name -like '*grafana*' } | Select-Object -First 1
$grafanaHome = $null
if ($svc) {
    $grafanaHome = Get-GrafanaHome $svc
    $ci = Join-Path $grafanaHome 'conf\custom.ini'
    if (-not ((Test-Path $ci) -and ((Get-Content $ci -Raw) -match [regex]::Escape($Marker)))) {
        Fail "Grafana is already installed here ($grafanaHome) and is not managed by this kit. Stopping so we don't change the client's existing Grafana. Contact Volition to add the dashboard to it instead."
    }
    Info "Grafana from a previous run found at $grafanaHome; updating it."
}

# ── Folders, locked down to administrators and the system account ───────────
Say "Preparing $Root"
foreach ($d in 'data', 'dashboards', 'grafana-data', 'logs', 'plugins', 'provisioning\datasources', 'provisioning\dashboards', 'provisioning\plugins', 'provisioning\alerting', 'tools', 'kit') {
    New-Item -ItemType Directory -Force -Path (Join-Path $Root $d) | Out-Null
}
& icacls.exe $Root /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' /T /Q | Out-Null
Copy-Item -Recurse -Force -Path (Join-Path $PSScriptRoot '*') -Destination (Join-Path $Root 'kit') -Exclude 'sample'

# ── Downloads ────────────────────────────────────────────────────────────────
Say 'Getting Grafana, the SQLite add-on and SQLite tools'
Get-AllPackages
Add-Type -AssemblyName System.IO.Compression.FileSystem
$tmp = Join-Path $Root 'work\sqlite-tools'; Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
[System.IO.Compression.ZipFile]::ExtractToDirectory($SqliteZip, $tmp)
Copy-Item -Force (Get-ChildItem -Recurse -LiteralPath $tmp -Filter 'sqlite3.exe' | Select-Object -First 1).FullName (Join-Path $Root 'tools\sqlite3.exe')
$pluginDir = Join-Path $Root 'plugins\frser-sqlite-datasource'
Remove-Item -Recurse -Force $pluginDir -ErrorAction SilentlyContinue
[System.IO.Compression.ZipFile]::ExtractToDirectory($PluginZip, (Join-Path $Root 'plugins'))
if (-not (Test-Path $pluginDir)) { Fail 'The SQLite add-on did not unpack as expected.' }

# ── Load the spreadsheet and build the dashboard ────────────────────────────
$upd = @{ Root = $Root }
if ($Spreadsheet) { $upd.Spreadsheet = $Spreadsheet }
if ($PSBoundParameters.ContainsKey('Sheet')) { $upd.Sheet = $Sheet }
if ($Title) { $upd.Title = $Title }
& (Join-Path $Root 'kit\Update-DashboardData.ps1') @upd

# ── Install Grafana ──────────────────────────────────────────────────────────
if (-not $grafanaHome) {
    Say "Installing Grafana $GrafanaVersion (Windows service)"
    $log = Join-Path $Root 'logs\grafana-msi.log'
    $p = Start-Process msiexec.exe -ArgumentList @('/i', "`"$MsiFile`"", '/qn', '/norestart', '/l*v', "`"$log`"") -Wait -PassThru
    if ($p.ExitCode -ne 0 -and $p.ExitCode -ne 3010) { Fail "Grafana installer failed (code $($p.ExitCode)). Log: $log" }
    $svc = $null
    for ($i = 0; $i -lt 30 -and -not $svc; $i++) { Start-Sleep 1; $svc = Get-CimInstance Win32_Service | Where-Object { $_.Name -like '*grafana*' } | Select-Object -First 1 }
    if (-not $svc) { Fail 'Grafana installed but its Windows service was not found.' }
    $grafanaHome = Get-GrafanaHome $svc
}
Stop-Service -Name $svc.Name -Force -ErrorAction SilentlyContinue
if ($svc.StartName -and $svc.StartName -notmatch '^(LocalSystem|NT AUTHORITY\\SYSTEM)$') {
    & icacls.exe $Root /grant "$($svc.StartName):(OI)(CI)M" /T /Q | Out-Null
}

# ── Configure Grafana ───────────────────────────────────────────────────────
$pwFile = Join-Path $Root 'ADMIN-PASSWORD.txt'
$firstRun = -not (Test-Path (Join-Path $Root 'grafana-data\grafana.db'))
$adminPw = $null
if ($firstRun) {
    $chars = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789'.ToCharArray()
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create(); $bytes = New-Object byte[] 20; $rng.GetBytes($bytes)
    $adminPw = -join ($bytes | ForEach-Object { $chars[$_ % $chars.Length] })
    Write-Utf8File $pwFile "Grafana login for this machine`r`nUser: admin`r`nPassword: $adminPw`r`n`r`nChange this password after first login (profile picture > Change password), then delete this file."
} elseif (Test-Path $pwFile) {
    $m = [regex]::Match((Get-Content $pwFile -Raw), 'Password: (\S+)'); if ($m.Success) { $adminPw = $m.Groups[1].Value }
}
$r = $Root -replace '\\', '/'
$ini = @"
$Marker
; Written by the Volition dashboards installer. Re-running the installer rewrites this file.
[server]
http_port = $Port

[paths]
data = $r/grafana-data
logs = $r/logs
plugins = $r/plugins
provisioning = $r/provisioning

[security]
admin_user = admin
$(if ($firstRun) { "admin_password = $adminPw" })
disable_gravatar = true
cookie_samesite = strict

[users]
allow_sign_up = false

[auth.anonymous]
enabled = false

[analytics]
reporting_enabled = false
feedback_links_enabled = false

[news]
news_feed_enabled = false

[plugin.frser-sqlite-datasource]
block_list = "grafana.db"
"@
Write-Utf8File (Join-Path $grafanaHome 'conf\custom.ini') $ini

Write-Utf8File (Join-Path $Root 'provisioning\datasources\volition.yaml') @"
apiVersion: 1
datasources:
  - name: Local spreadsheet data
    uid: volition-local-sqlite
    type: frser-sqlite-datasource
    access: proxy
    isDefault: true
    editable: false
    jsonData:
      path: $r/data/dashboard.db
      pathOptions: "_pragma=query_only(1)&_pragma=busy_timeout(5000)"
"@
Write-Utf8File (Join-Path $Root 'provisioning\dashboards\volition.yaml') @"
apiVersion: 1
providers:
  - name: volition
    folder: Volition
    type: file
    allowUiUpdates: true
    updateIntervalSeconds: 30
    options:
      path: $r/dashboards
"@

Say 'Starting Grafana'
Set-Service -Name $svc.Name -StartupType Automatic
Start-Service -Name $svc.Name
$base = "http://localhost:$Port"
$ok = $false
for ($i = 0; $i -lt 90; $i++) {
    try { $h = Invoke-RestMethod -UseBasicParsing -Uri "$base/api/health" -TimeoutSec 3; if ($h.database -eq 'ok') { $ok = $true; break } } catch { }
    Start-Sleep 2
}
if (-not $ok) { Fail "Grafana did not start. See $Root\logs\grafana.log" }
Info "Grafana $($h.version) is running."
if (-not (Test-Path (Join-Path $Root 'grafana-data\grafana.db'))) { Fail "Grafana started but is not using $Root for its data, so the settings file was not picked up. Check $grafanaHome\conf and the service settings." }

if ($firstRun) {
    # The password is now stored (hashed) in Grafana's database; remove it from the config file.
    Write-Utf8File (Join-Path $grafanaHome 'conf\custom.ini') (($ini -split "`r?`n" | Where-Object { $_ -notmatch '^admin_password' }) -join "`r`n")
}

# ── Check the data source and dashboard from Grafana's side ─────────────────
$checks = @()
if ($adminPw) {
    $hdr = @{ Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("admin:$adminPw")) }
    try {
        $dh = Invoke-RestMethod -UseBasicParsing -Uri "$base/api/datasources/uid/volition-local-sqlite/health" -Headers $hdr
        $checks += "Data source: $($dh.status) $($dh.message)"
    } catch { $checks += "Data source check failed: $($_.Exception.Message)" }
    $dash = $null
    for ($i = 0; $i -lt 30 -and -not $dash; $i++) {
        try { $dash = Invoke-RestMethod -UseBasicParsing -Uri "$base/api/dashboards/uid/volition-local-data" -Headers $hdr } catch { Start-Sleep 2 }
    }
    if ($dash) { $checks += "Dashboard: loaded ($(@($dash.dashboard.panels).Count) panels)"; $dashPath = $dash.meta.url } else { $checks += 'Dashboard: not loaded yet (Grafana checks for it every 30 seconds)'; $dashPath = '/d/volition-local-data' }
    foreach ($c in $checks) { Info $c }
} else { $dashPath = '/d/volition-local-data'; Warn 'Admin password unknown (ADMIN-PASSWORD.txt was removed), so the automatic checks were skipped.' }

# ── Firewall: local network and Tailscale only ──────────────────────────────
Say 'Opening the firewall for the local network and Tailscale only'
Get-NetFirewallRule -DisplayName 'Volition Dashboards (Grafana)' -ErrorAction SilentlyContinue | Remove-NetFirewallRule
New-NetFirewallRule -DisplayName 'Volition Dashboards (Grafana)' -Direction Inbound -Protocol TCP -LocalPort $Port -RemoteAddress $AllowFrom -Action Allow -Profile Any | Out-Null
Info "Port $Port allowed from: $($AllowFrom -join ', ')"

# ── Scheduled refresh ───────────────────────────────────────────────────────
Say "Refreshing the data every $RefreshMinutes minutes"
$taskName = 'Volition Dashboards - Refresh data'
$action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$Root\kit\Update-DashboardData.ps1`" -Root `"$Root`""
$trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(5) -RepetitionInterval (New-TimeSpan -Minutes $RefreshMinutes)
$principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 30) -MultipleInstances IgnoreNew
Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
Info "Scheduled task: $taskName"

# ── Optional: HTTPS address on the client's Tailscale network ──────────────
$urls = @("http://localhost:$Port$dashPath")
$ts = Get-Command tailscale.exe -ErrorAction SilentlyContinue
if (-not $ts -and (Test-Path 'C:\Program Files\Tailscale\tailscale.exe')) { $ts = Get-Item 'C:\Program Files\Tailscale\tailscale.exe' }
if ($ts) {
    $tsPath = $ts.Source; if (-not $tsPath) { $tsPath = $ts.FullName }
    $ip = (& $tsPath ip -4 2>$null | Select-Object -First 1)
    if ($ip) { $urls += "http://$($ip):$Port$dashPath   (Tailscale)" }
    if ($TailscaleHttps) {
        & $tsPath serve --bg --https=443 "http://127.0.0.1:$Port" 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) {
            $dns = ((& $tsPath status --json | ConvertFrom-Json).Self.DNSName).TrimEnd('.')
            $urls += "https://$dns$dashPath   (Tailscale HTTPS)"
            $cfgObj = Read-JsonFile $configPath; $cfgObj | Add-Member -Force -NotePropertyName tailscaleServe -NotePropertyValue $true; Save-JsonFile $cfgObj $configPath
        } else { Warn 'Tailscale HTTPS could not be turned on. In the Tailscale admin page, enable MagicDNS and HTTPS certificates, then re-run with -TailscaleHttps.' }
    }
}
$lan = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -notmatch '^(127\.|169\.254\.|100\.)' -and $_.PrefixOrigin -ne 'WellKnown' } | Select-Object -First 1
if ($lan) { $urls += "http://$($lan.IPAddress):$Port$dashPath   (local network)" }

# ── Handover report ─────────────────────────────────────────────────────────
$cfg = Read-JsonFile $configPath
$report = @"
VOLITION DATA INSIGHTS & DASHBOARDS - INSTALLATION RECORD
Installed:      $(Get-Date -Format 'yyyy-MM-dd HH:mm') on $env:COMPUTERNAME by $env:USERNAME
Grafana:        version $($h.version), Windows service "$($svc.Name)", program folder $grafanaHome
Data folder:    $Root (administrators and the system account only)
Spreadsheet:    $($cfg.spreadsheet)  ($($cfg.rows) rows loaded, refreshed every $RefreshMinutes minutes)
Database:       $Root\data\dashboard.db (local SQLite file; Grafana opens it read-only)
Dashboard:      $($cfg.title) · Dashboard  (folder "Volition")
Open it at:     $($urls -join "`r`n                ")
Login:          admin  (password in $pwFile - change it after first login, then delete that file)
Firewall:       rule "Volition Dashboards (Grafana)", TCP $Port from $($AllowFrom -join ', ') only
Refresh task:   "$taskName" (runs as SYSTEM)
Logs:           $Root\logs
Checks:         $($checks -join '; ')

YOUR DATA STAYS HERE
The spreadsheet is read on this computer and stored in a local database on this computer.
Grafana's usage reporting and news feed are turned off. No data is sent to Volition or anyone else.

AFTER THE INSTALL
- Remove Volition's remote access when you are done (Tailscale admin page > Machines > Share > remove).
- To use a different spreadsheet:  $Root\kit\Update-DashboardData.ps1 -Root $Root -Spreadsheet "C:\path\file.xlsx"
- To remove everything:            $Root\kit\Uninstall-VolitionDashboards.ps1
"@
Write-Utf8File (Join-Path $Root 'INSTALLATION-RECORD.txt') $report
Say 'Done'
Write-Host $report
