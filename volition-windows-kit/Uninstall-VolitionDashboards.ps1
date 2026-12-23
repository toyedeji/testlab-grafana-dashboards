<#
.SYNOPSIS
  Removes everything the Volition dashboards installer added: the refresh task, the
  firewall rule, the Tailscale HTTPS address, Grafana (only if this kit installed it)
  and the data folder. The client's original spreadsheet is never touched.
#>
[CmdletBinding()]
param(
    [string]$Root = 'C:\VolitionDashboards',
    [switch]$KeepData,   # keep C:\VolitionDashboards (database, dashboard, logs)
    [switch]$Force       # don't ask for confirmation
)
. (Join-Path $PSScriptRoot 'lib\Common.ps1')
$Marker = '; managed-by: volition-dashboards-kit'

$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) { Fail 'Please run PowerShell as Administrator.' }
if (-not $Force) {
    $a = Read-Host "This removes Grafana and the dashboard data in $Root from this computer. Type YES to continue"
    if ($a -ne 'YES') { Info 'Nothing was changed.'; return }
}

Say 'Removing the scheduled refresh'
Unregister-ScheduledTask -TaskName 'Volition Dashboards - Refresh data' -Confirm:$false -ErrorAction SilentlyContinue
Info 'Done.'

Say 'Removing the firewall rule'
Get-NetFirewallRule -DisplayName 'Volition Dashboards (Grafana)' -ErrorAction SilentlyContinue | Remove-NetFirewallRule
Info 'Done.'

$cfgPath = Join-Path $Root 'config.json'
if ((Test-Path $cfgPath) -and ((Read-JsonFile $cfgPath).PSObject.Properties['tailscaleServe'])) {
    Say 'Turning off the Tailscale HTTPS address'
    $ts = 'C:\Program Files\Tailscale\tailscale.exe'; if (-not (Test-Path $ts)) { $ts = 'tailscale.exe' }
    & $ts serve --https=443 off 2>&1 | Out-Null
    Info 'Done.'
}

Say 'Removing Grafana'
$svc = Get-CimInstance Win32_Service | Where-Object { $_.Name -like '*grafana*' } | Select-Object -First 1
if ($svc) {
    $exe = ($svc.PathName -replace '^"([^"]+)".*$', '$1') -replace '^(\S+\.exe).*$', '$1'
    $d = Split-Path $exe -Parent; $home2 = $null
    while ($d) { if (Test-Path (Join-Path $d 'conf\defaults.ini')) { $home2 = $d; break }; $p = Split-Path $d -Parent; if ($p -eq $d) { break }; $d = $p }
    $ci = if ($home2) { Join-Path $home2 'conf\custom.ini' } else { $null }
    if ($ci -and (Test-Path $ci) -and ((Get-Content $ci -Raw) -match [regex]::Escape($Marker))) {
        Stop-Service -Name $svc.Name -Force -ErrorAction SilentlyContinue
        $keys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
        $prod = Get-ItemProperty $keys -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -like 'Grafana*' -and $_.PSChildName -match '^\{' } | Select-Object -First 1
        if ($prod) {
            $p = Start-Process msiexec.exe -ArgumentList @('/x', $prod.PSChildName, '/qn', '/norestart') -Wait -PassThru
            if ($p.ExitCode -ne 0 -and $p.ExitCode -ne 3010) { Warn "Grafana uninstaller returned code $($p.ExitCode)." } else { Info 'Grafana uninstalled.' }
        } else { Warn 'Grafana service found but no uninstall entry; remove it from Settings > Apps.' }
        if (Test-Path $ci) { Remove-Item -Force $ci }
    } else { Warn "The Grafana on this machine was not installed by this kit, so it was left alone." }
} else { Info 'Grafana is not installed.' }

if ($KeepData) { Info "Kept $Root as asked." }
elseif (Test-Path $Root) {
    Say "Deleting $Root"
    Set-Location $env:SystemDrive\
    Remove-Item -Recurse -Force -LiteralPath $Root
    Info 'Done.'
}
Say 'Removal complete. The original spreadsheet was not touched.'
Info "Remember to remove Volition's Tailscale access if it is still shared."
