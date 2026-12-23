<#
.SYNOPSIS
  Reads the client's spreadsheet and loads it into the local dashboard database.
  Runs on a schedule after install, so the dashboard always shows the latest file.
  The data never leaves this machine.
#>
param(
    [string]$Root = 'C:\VolitionDashboards',
    [string]$Spreadsheet,          # path to the .xlsx or .csv file (only needed the first time or to change it)
    [string]$Sheet,                # sheet (tab) name; default = the biggest sheet
    [string]$Title                 # dashboard title
)
. (Join-Path $PSScriptRoot 'lib\Common.ps1')

$configPath = Join-Path $Root 'config.json'
if (Test-Path -LiteralPath $configPath) { $config = Read-JsonFile $configPath } else { $config = [pscustomobject]@{} }
function Set-Cfg([string]$k, $v) { if ($config.PSObject.Properties[$k]) { $config.$k = $v } else { $config | Add-Member -NotePropertyName $k -NotePropertyValue $v } }
function Get-Cfg([string]$k) { if ($config.PSObject.Properties[$k]) { return $config.$k } return $null }

if ($Spreadsheet) { Set-Cfg 'spreadsheet' ((Resolve-Path -LiteralPath $Spreadsheet).Path) }
if ($PSBoundParameters.ContainsKey('Sheet')) { Set-Cfg 'sheet' $Sheet }
if ($Title) { Set-Cfg 'title' $Title }
$src = Get-Cfg 'spreadsheet'
if (-not $src) { Fail 'No spreadsheet set. Run with -Spreadsheet "C:\path\to\file.xlsx".' }
if (-not (Test-Path -LiteralPath $src)) { Fail "Spreadsheet not found: $src" }
if (-not (Get-Cfg 'title')) { Set-Cfg 'title' ([System.IO.Path]::GetFileNameWithoutExtension($src) -replace '[-_]+', ' ') }

$work = Join-Path $Root 'work'
New-Item -ItemType Directory -Force -Path $work, (Join-Path $Root 'data') | Out-Null

Say "Reading $src"
# Work on a copy, so a file that is open in Excel can still be read.
$ext = [System.IO.Path]::GetExtension($src).ToLower()
$copy = Join-Path $work ("source" + $ext)
Copy-Item -LiteralPath $src -Destination $copy -Force
if ($ext -eq '.xlsx' -or $ext -eq '.xlsm') { $read = Read-XlsxRows $copy (Get-Cfg 'sheet') }
elseif ($ext -eq '.csv' -or $ext -eq '.txt') { $read = Read-CsvRows $copy }
else { Fail "Unsupported file type '$ext'. Use .xlsx or .csv (in Excel: File > Save As > CSV or Excel Workbook)." }
if ($read.Sheet) { Info "Sheet: $($read.Sheet)" }

$layout = Get-SpreadsheetLayout $read.Rows
$cols = $layout.Columns
# Manual corrections kept in config.json: "overrides": { "Column name": "dimension|measure|detail|ignore" }
$ov = Get-Cfg 'overrides'
if ($ov) { foreach ($c in $cols) { if ($ov.PSObject.Properties[$c.name] -and $c.column -ne $layout.DateColumn) { $c.kind = $ov.($c.name) } } }
$dateCol = $cols | Where-Object { $_.column -eq $layout.DateColumn }
$keep = @($cols | Where-Object { $_.kind -ne 'ignore' -and $_.column -ne $layout.DateColumn })
Info ("Date column: " + $dateCol.name)
Info ("Categories:  " + (($keep | Where-Object kind -eq 'dimension' | ForEach-Object name) -join ', '))
Info ("Amounts:     " + (($keep | Where-Object kind -eq 'measure' | ForEach-Object name) -join ', '))
$det = @($keep | Where-Object kind -eq 'detail' | ForEach-Object name)
if ($det.Count) { Info ("Other:       " + ($det -join ', ')) }

# ── Clean rows into a CSV file the database can load ────────────────────────
$sb = New-Object System.Text.StringBuilder
[void]$sb.AppendLine((@('ts') + @($keep | ForEach-Object { $_.column })) -join ',')
$skipped = 0; $loaded = 0; $minTs = [long]::MaxValue; $maxTs = [long]::MinValue
$distinct = @{}; foreach ($c in $keep) { if ($c.kind -eq 'dimension') { $distinct[$c.column] = @{} } }
function Csv([string]$s) { if ($s -match '[",\r\n]') { return '"' + ($s -replace '"', '""') + '"' } return $s }
foreach ($r in $layout.Data) {
    $d = $null
    if ($r.ContainsKey($dateCol.index)) { $d = ConvertTo-DateValue $r[$dateCol.index] }
    if ($null -eq $d) { $skipped++; continue }   # totals rows, notes, blank dates
    $ts = [long][DateTimeOffset]::new([datetime]::SpecifyKind($d, 'Local')).ToUnixTimeSeconds()
    if ($ts -lt $minTs) { $minTs = $ts }; if ($ts -gt $maxTs) { $maxTs = $ts }
    $fields = New-Object System.Collections.Generic.List[string]
    $fields.Add([string]$ts)
    foreach ($c in $keep) {
        $v = $null; if ($r.ContainsKey($c.index)) { $v = $r[$c.index] }
        if ($c.kind -eq 'measure') {
            $n = ConvertTo-NumberValue $v
            if ($null -eq $n) { $fields.Add('') } else { $fields.Add($n.ToString('R', $script:Inv)) }
        } else {
            if ($v -is [datetime]) { $s = $v.ToString('yyyy-MM-dd HH:mm') } elseif ($null -eq $v) { $s = '' } else { $s = ([string]$v).Trim() }
            if ($c.kind -eq 'dimension') {
                if ($s -eq '') { $s = '(blank)' }
                $distinct[$c.column][$s] = 1 + [int]$distinct[$c.column][$s]
            }
            $fields.Add((Csv $s))
        }
    }
    [void]$sb.AppendLine(($fields -join ','))
    $loaded++
}
if ($loaded -eq 0) { Fail 'No rows with a valid date were found.' }
$csvPath = Join-Path $work 'data.csv'
Write-Utf8File $csvPath $sb.ToString()
Info "Rows loaded: $loaded   (skipped $skipped without a valid date, such as totals or blank rows)"

# ── Load into SQLite (built so the dashboard never sees a half-loaded table) ─
$sqlite = Find-Tool $Root 'sqlite3.exe'
$db = Join-Path (Join-Path $Root 'data') 'dashboard.db'
$colDefs = @('ts INTEGER NOT NULL') + @($keep | ForEach-Object { if ($_.kind -eq 'measure') { """$($_.column)"" REAL" } else { """$($_.column)"" TEXT" } })
$nulls = @($keep | Where-Object kind -eq 'measure' | ForEach-Object { "UPDATE data_new SET ""$($_.column)"" = NULL WHERE ""$($_.column)"" = '';" })
$idx = @($keep | Where-Object kind -eq 'dimension' | ForEach-Object { "CREATE INDEX ""ix_$($_.column)"" ON data (""$($_.column)"");" })
$fwd = $csvPath -replace '\\', '/'
$script = @"
PRAGMA busy_timeout = 10000;
DROP TABLE IF EXISTS data_new;
CREATE TABLE data_new ($($colDefs -join ', '));
.import --csv --skip 1 '$fwd' data_new
$($nulls -join "`n")
BEGIN IMMEDIATE;
DROP TABLE IF EXISTS data;
ALTER TABLE data_new RENAME TO data;
CREATE INDEX ix_ts ON data (ts);
$($idx -join "`n")
COMMIT;
SELECT count(*) FROM data;
"@
$sqlFile = Join-Path $work 'load.sql'
Write-Utf8File $sqlFile $script
$out = & $sqlite -bail $db ".read '$($sqlFile -replace '\\', '/')'" 2>&1
if ($LASTEXITCODE -ne 0) { Fail "Loading the database failed: $out" }
$count = [int](@($out)[-1])
if ($count -ne $loaded) { Fail "Database has $count rows but $loaded were prepared." }

# ── Save what we learned, then rebuild the dashboard ────────────────────────
$colInfo = @()
foreach ($c in $keep) {
    $vals = @()
    if ($c.kind -eq 'dimension') { $vals = @($distinct[$c.column].Keys | Sort-Object) }
    $unit = 'short'
    if ($c.kind -eq 'measure' -and $c.name -match '(?i)revenue|sales|amount|cost|price|profit|spend|fee|total|income|expense|\$|usd|dollar') { $unit = 'currencyUSD' }
    $colInfo += [ordered]@{ name = $c.name; column = $c.column; kind = $c.kind; unit = $unit; values = $vals }
}
Set-Cfg 'dateColumn' $dateCol.name
Set-Cfg 'columns' $colInfo
Set-Cfg 'lastRefresh' (Get-Date).ToString('yyyy-MM-dd HH:mm')
Set-Cfg 'rows' $loaded
Set-Cfg 'firstTs' $minTs
Set-Cfg 'lastTs' $maxTs
Save-JsonFile $config $configPath

& (Join-Path $PSScriptRoot 'Build-Dashboard.ps1') -Root $Root
$logDir = Join-Path $Root 'logs'; New-Item -ItemType Directory -Force -Path $logDir | Out-Null
Add-Content -LiteralPath (Join-Path $logDir 'refresh.log') -Value ("{0}  loaded {1} rows from {2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $loaded, $src)
Info 'Dashboard data is up to date.'
