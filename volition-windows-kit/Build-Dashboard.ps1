<#
.SYNOPSIS
  Builds the Grafana dashboard from what the import learned about the spreadsheet
  (config.json). Grafana picks up the file automatically within 30 seconds.
#>
param([string]$Root = 'C:\VolitionDashboards')
. (Join-Path $PSScriptRoot 'lib\Common.ps1')

$cfg = Read-JsonFile (Join-Path $Root 'config.json')
$DS = [ordered]@{ type = 'frser-sqlite-datasource'; uid = 'volition-local-sqlite' }
$cols = @($cfg.columns)
$dims = @($cols | Where-Object kind -eq 'dimension')
$meas = @($cols | Where-Object kind -eq 'measure')
$details = @($cols | Where-Object kind -eq 'detail')
function Q([string]$c) { return '"' + $c + '"' }
function Lit([string]$s) { return "'" + ($s -replace "'", "''") + "'" }

# ── SQL building blocks ──────────────────────────────────────────────────────
$filters = ($dims | ForEach-Object { " AND $(Q $_.column) IN (`${f_$($_.column):sqlstring})" }) -join ''
$WHERE = "ts >= `$__from / 1000 AND ts < `$__to / 1000$filters"
$PREV = "ts >= (`$__from - (`$__to - `$__from)) / 1000 AND ts < `$__from / 1000$filters"
function DimExpr([string]$var) {
    if ($dims.Count -eq 0) { return "'All'" }
    $w = ($dims | ForEach-Object { "WHEN $(Lit $_.column) THEN $(Q $_.column)" }) -join ' '
    return "CASE `${$($var):sqlstring} $w END"
}
$DIM = DimExpr 'group_by'
$DIM2 = DimExpr 'group_by2'
$mw = ($meas | ForEach-Object { "WHEN $(Lit $_.column) THEN SUM($(Q $_.column))" }) -join ' '
$MEASURE = "CASE `${measure:sqlstring} $mw WHEN '__rows' THEN COUNT(*) END"
$LOCALDAY = "date(ts, 'unixepoch', 'localtime')"
$PERIOD = "CAST(strftime('%s', CASE `${period:sqlstring} WHEN 'day' THEN $LOCALDAY WHEN 'week' THEN date(ts, 'unixepoch', 'localtime', 'weekday 0', '-6 days') ELSE strftime('%Y-%m-01', ts, 'unixepoch', 'localtime') END, 'utc') AS INTEGER)"

$panels = New-Object System.Collections.Generic.List[object]
$script:panelId = 1
function T([string]$sql) { return [ordered]@{ refId = 'A'; datasource = $DS; queryType = 'table'; queryText = $sql; rawQueryText = $sql; timeColumns = @('time') } }
function Add-Panel($p) { $p['id'] = $script:panelId; $script:panelId++; if (-not $p.Contains('datasource') -and $p.type -ne 'text' -and $p.type -ne 'row') { $p['datasource'] = $DS }; $panels.Add($p) }
function Grid($x, $y, $w, $h) { return [ordered]@{ x = $x; y = $y; w = $w; h = $h } }

# ── Header ───────────────────────────────────────────────────────────────────
$fmt = 'MMM d, yyyy'
$first = [DateTimeOffset]::FromUnixTimeSeconds([long]$cfg.firstTs).LocalDateTime
$last = [DateTimeOffset]::FromUnixTimeSeconds([long]$cfg.lastTs).LocalDateTime
$intro = "**Source:** ``$([System.IO.Path]::GetFileName($cfg.spreadsheet))`` &nbsp;·&nbsp; **$('{0:N0}' -f [int]$cfg.rows) rows** from $($first.ToString($fmt)) to $($last.ToString($fmt)) &nbsp;·&nbsp; last refreshed $($cfg.lastRefresh)`n`n" +
    "Use the filters at the top to focus on any group. Change **Break down by**, **Measure** and **Group dates by** to slice the charts a different way, and click a name in the ranking table to drill in. " +
    "This dashboard runs on this machine only: the data never leaves it."
Add-Panel ([ordered]@{ type = 'text'; title = ''; gridPos = (Grid 0 0 24 3); options = [ordered]@{ mode = 'markdown'; content = $intro } })

# ── Headline numbers, each with change vs the previous period ───────────────
$kpis = @()
foreach ($m in ($meas | Select-Object -First 4)) { $kpis += [pscustomobject]@{ title = $m.name; expr = "SUM($(Q $m.column))"; unit = $m.unit; dec = 1 } }
$kpis += [pscustomobject]@{ title = 'Records'; expr = 'COUNT(*)'; unit = 'short'; dec = 1 }
$w = [Math]::Floor(24 / $kpis.Count); $x = 0
foreach ($k in $kpis) {
    $sql = "WITH cur AS (SELECT $($k.expr) AS v FROM data WHERE $WHERE), prev AS (SELECT $($k.expr) AS v FROM data WHERE $PREV) " +
           "SELECT cur.v AS $(Q $k.title), (cur.v * 1.0 / NULLIF(prev.v, 0) - 1) * 100 AS ""vs previous period"" FROM cur, prev"
    $ww = $w; if ($k -eq $kpis[-1]) { $ww = 24 - $x }
    Add-Panel ([ordered]@{ type = 'stat'; title = $k.title; gridPos = (Grid $x 3 $ww 5); targets = @(T $sql)
        fieldConfig = [ordered]@{ defaults = [ordered]@{ unit = $k.unit; decimals = $k.dec; color = [ordered]@{ mode = 'fixed'; fixedColor = '#e6f1ff' } }
            overrides = @([ordered]@{ matcher = [ordered]@{ id = 'byName'; options = 'vs previous period' }; properties = @(
                [ordered]@{ id = 'unit'; value = 'percent' }, [ordered]@{ id = 'decimals'; value = 1 }, [ordered]@{ id = 'noValue'; value = 'no earlier data' },
                [ordered]@{ id = 'color'; value = [ordered]@{ mode = 'thresholds' } },
                [ordered]@{ id = 'thresholds'; value = [ordered]@{ mode = 'absolute'; steps = @([ordered]@{ color = '#ff7a90'; value = $null }, [ordered]@{ color = '#3ee0b4'; value = 0 }) } }) }) }
        options = [ordered]@{ reduceOptions = [ordered]@{ calcs = @('lastNotNull'); fields = ''; values = $false }; orientation = 'horizontal'; textMode = 'value_and_name'
            colorMode = 'value'; graphMode = 'none'; justifyMode = 'center'; text = [ordered]@{ titleSize = 13; valueSize = 30 } } })
    $x += $ww
}

$palette = [ordered]@{ mode = 'palette-classic-by-name' }
$prepMulti = @([ordered]@{ id = 'prepareTimeSeries'; options = [ordered]@{ format = 'multi' } })

# ── Trend over time, re-sliced by the pickers ────────────────────────────────
Add-Panel ([ordered]@{ type = 'timeseries'; title = '${measure} by ${period}, broken down by ${group_by}'; gridPos = (Grid 0 8 16 10)
    targets = @(T "SELECT $PERIOD AS time, $DIM AS metric, $MEASURE AS value FROM data WHERE $WHERE GROUP BY 1, 2 ORDER BY 1")
    transformations = $prepMulti
    fieldConfig = [ordered]@{ defaults = [ordered]@{ color = $palette; unit = 'short'
        custom = [ordered]@{ drawStyle = 'line'; lineWidth = 2; fillOpacity = 12; gradientMode = 'opacity'; lineInterpolation = 'smooth'; showPoints = 'never'; spanNulls = $true; axisSoftMin = 0 } }; overrides = @() }
    options = [ordered]@{ legend = [ordered]@{ displayMode = 'table'; placement = 'right'; calcs = @('sum'); sortBy = 'Total'; sortDesc = $true }; tooltip = [ordered]@{ mode = 'multi'; sort = 'desc' } } })

Add-Panel ([ordered]@{ type = 'piechart'; title = 'Share of ${measure} by ${group_by}'; gridPos = (Grid 16 8 8 10)
    targets = @(T "SELECT $DIM AS name, $MEASURE AS value FROM data WHERE $WHERE GROUP BY 1 ORDER BY 2 DESC")
    fieldConfig = [ordered]@{ defaults = [ordered]@{ color = $palette; unit = 'short' }; overrides = @() }
    options = [ordered]@{ pieType = 'donut'; reduceOptions = [ordered]@{ calcs = @('lastNotNull'); fields = ''; values = $true }
        legend = [ordered]@{ displayMode = 'table'; placement = 'bottom'; values = @('value', 'percent') }; displayLabels = @(); tooltip = [ordered]@{ mode = 'single' } } })

# ── Ranking (with drill-down) and a cross-breakdown of two categories ───────
$keepVars = 'var-group_by=${group_by}&var-group_by2=${group_by2}&var-measure=${measure}&var-period=${period}'
Add-Panel ([ordered]@{ type = 'table'; title = 'Ranking by ${group_by} (click a name to filter)'; gridPos = (Grid 0 18 10 10)
    targets = @(T "WITH t AS (SELECT $DIM AS name, $MEASURE AS value FROM data WHERE $WHERE GROUP BY 1) SELECT name AS ""`${group_by}"", value AS ""`${measure}"", value * 100.0 / NULLIF((SELECT SUM(value) FROM t), 0) AS ""Share"" FROM t ORDER BY value DESC LIMIT 50")
    fieldConfig = [ordered]@{ defaults = [ordered]@{ custom = [ordered]@{ align = 'auto' } }
        overrides = @(
            [ordered]@{ matcher = [ordered]@{ id = 'byName'; options = 'Share' }; properties = @([ordered]@{ id = 'unit'; value = 'percent' }, [ordered]@{ id = 'decimals'; value = 1 }, [ordered]@{ id = 'max'; value = 100 },
                [ordered]@{ id = 'custom.cellOptions'; value = [ordered]@{ type = 'gauge'; mode = 'gradient' } }, [ordered]@{ id = 'color'; value = [ordered]@{ mode = 'continuous-BlPu' } }) },
            [ordered]@{ matcher = [ordered]@{ id = 'byType'; options = 'string' }; properties = @([ordered]@{ id = 'links'; value = @([ordered]@{ title = 'Filter to ${__value.raw}'
                url = "/d/volition-local-data/local-data?`${__url_time_range}&$keepVars&var-f_`${group_by}=`${__value.raw:percentencode}" }) }) }) }
    options = [ordered]@{ showHeader = $true; cellHeight = 'sm' } })

Add-Panel ([ordered]@{ type = 'table'; title = '${measure}: ${group_by} × ${group_by2}'; gridPos = (Grid 10 18 14 10)
    targets = @(T "SELECT $DIM AS r, $DIM2 AS c, $MEASURE AS v FROM data WHERE $WHERE GROUP BY 1, 2 ORDER BY 1, 2")
    transformations = @([ordered]@{ id = 'groupingToMatrix'; options = [ordered]@{ rowField = 'r'; columnField = 'c'; valueField = 'v'; emptyValue = 'zero' } })
    fieldConfig = [ordered]@{ defaults = [ordered]@{ unit = 'short'; decimals = 0; custom = [ordered]@{ cellOptions = [ordered]@{ type = 'color-background'; mode = 'gradient' } }; color = [ordered]@{ mode = 'continuous-BlYlRd' } }
        overrides = @([ordered]@{ matcher = [ordered]@{ id = 'byName'; options = 'r\c' }; properties = @([ordered]@{ id = 'displayName'; value = '${group_by} \ ${group_by2}' }, [ordered]@{ id = 'custom.cellOptions'; value = [ordered]@{ type = 'auto' } }) }) }
    options = [ordered]@{ showHeader = $true; cellHeight = 'sm' } })

# ── Patterns ─────────────────────────────────────────────────────────────────
Add-Panel ([ordered]@{ type = 'barchart'; title = '${measure} by day of week'; gridPos = (Grid 0 28 10 8)
    targets = @(T "SELECT CASE strftime('%w', ts, 'unixepoch', 'localtime') WHEN '1' THEN 'Mon' WHEN '2' THEN 'Tue' WHEN '3' THEN 'Wed' WHEN '4' THEN 'Thu' WHEN '5' THEN 'Fri' WHEN '6' THEN 'Sat' ELSE 'Sun' END AS day, $MEASURE AS value FROM data WHERE $WHERE GROUP BY strftime('%w', ts, 'unixepoch', 'localtime') ORDER BY (CAST(strftime('%w', ts, 'unixepoch', 'localtime') AS INTEGER) + 6) % 7")
    fieldConfig = [ordered]@{ defaults = [ordered]@{ unit = 'short'; color = [ordered]@{ mode = 'continuous-BlPu' }; custom = [ordered]@{ fillOpacity = 85; gradientMode = 'scheme'; lineWidth = 0 } }; overrides = @() }
    options = [ordered]@{ orientation = 'vertical'; showValue = 'never'; legend = [ordered]@{ showLegend = $false }; xField = 'day'; colorByField = 'value' } })

Add-Panel ([ordered]@{ type = 'timeseries'; title = 'Mix over time: % of ${measure} by ${group_by}'; gridPos = (Grid 10 28 14 8)
    targets = @(T "SELECT $PERIOD AS time, $DIM AS metric, $MEASURE AS value FROM data WHERE $WHERE GROUP BY 1, 2 ORDER BY 1")
    transformations = $prepMulti
    fieldConfig = [ordered]@{ defaults = [ordered]@{ color = $palette; unit = 'percentunit'
        custom = [ordered]@{ drawStyle = 'line'; lineWidth = 1; fillOpacity = 70; lineInterpolation = 'smooth'; showPoints = 'never'; stacking = [ordered]@{ mode = 'percent'; group = 'A' } } }; overrides = @() }
    options = [ordered]@{ legend = [ordered]@{ displayMode = 'list'; placement = 'bottom' }; tooltip = [ordered]@{ mode = 'multi'; sort = 'desc' } } })

# ── Raw rows ─────────────────────────────────────────────────────────────────
$sel = @("datetime(ts, 'unixepoch', 'localtime') AS $(Q $cfg.dateColumn)") + @($cols | ForEach-Object { "$(Q $_.column) AS $(Q ($_.name -replace '"', ''))" })
$rawOverrides = @($meas | Where-Object unit -eq 'currencyUSD' | ForEach-Object { [ordered]@{ matcher = [ordered]@{ id = 'byName'; options = ($_.name -replace '"', '') }; properties = @([ordered]@{ id = 'unit'; value = 'currencyUSD' }) } })
Add-Panel ([ordered]@{ type = 'row'; title = 'Raw data explorer (latest 500 matching rows)'; collapsed = $true; gridPos = (Grid 0 36 24 1)
    panels = @([ordered]@{ id = 99; type = 'table'; title = 'Latest rows matching the filters'; datasource = $DS; gridPos = (Grid 0 37 24 12)
        targets = @(T "SELECT $($sel -join ', ') FROM data WHERE $WHERE ORDER BY ts DESC LIMIT 500")
        fieldConfig = [ordered]@{ defaults = [ordered]@{}; overrides = $rawOverrides }; options = [ordered]@{ showHeader = $true; cellHeight = 'sm' } }) })

# ── Pickers and filters ──────────────────────────────────────────────────────
function Esc([string]$v) { return ($v -replace ',', '\,') }
function Custom([string]$name, [string]$label, $pairs, [int]$default = 0, [switch]$Multi) {
    $q = ($pairs | ForEach-Object { if ($_[0] -eq $_[1]) { Esc $_[1] } else { "$(Esc $_[0]) : $(Esc $_[1])" } }) -join ','
    $opts = @(); $i = 0
    foreach ($p in $pairs) { $opts += [ordered]@{ text = $p[0]; value = $p[1]; selected = ((-not $Multi) -and $i -eq $default) }; $i++ }
    $v = [ordered]@{ type = 'custom'; name = $name; label = $label; query = $q; options = $opts; hide = 0 }
    if ($Multi) { $v['multi'] = $true; $v['includeAll'] = $true; $v['current'] = [ordered]@{ text = @('All'); value = @('$__all') } }
    else { $v['multi'] = $false; $v['includeAll'] = $false; $v['current'] = [ordered]@{ text = $pairs[$default][0]; value = $pairs[$default][1] } }
    return $v
}
$vars = @()
$dimPairs = @($dims | ForEach-Object { , @($_.name, $_.column) })
if ($dimPairs.Count -eq 0) { $dimPairs = @(, @('All', 'all')) }
$vars += Custom 'group_by' 'Break down by' $dimPairs 0
$vars += Custom 'group_by2' 'Compare with' $dimPairs ([Math]::Min(1, $dimPairs.Count - 1))
$mPairs = @($meas | ForEach-Object { , @($_.name, $_.column) }) + @(, @('Record count', '__rows'))
$vars += Custom 'measure' 'Measure' $mPairs 0
$vars += Custom 'period' 'Group dates by' @(@('Day', 'day'), @('Week', 'week'), @('Month', 'month')) 1
foreach ($d in $dims) { $vars += Custom "f_$($d.column)" $d.name @($d.values | ForEach-Object { , @([string]$_, [string]$_) }) 0 -Multi }

# ── Dashboard ────────────────────────────────────────────────────────────────
$fromIso = [DateTimeOffset]::FromUnixTimeSeconds([long]$cfg.firstTs).UtcDateTime.Date.ToString('yyyy-MM-ddT00:00:00.000Z')
$toIso = [DateTimeOffset]::FromUnixTimeSeconds([long]$cfg.lastTs + 86400).UtcDateTime.Date.ToString('yyyy-MM-ddT00:00:00.000Z')
$dash = [ordered]@{
    uid = 'volition-local-data'; title = "$($cfg.title) · Dashboard"; tags = @('volition', 'local-data'); timezone = 'browser'
    editable = $true; graphTooltip = 1; schemaVersion = 39; version = 1; refresh = ''; style = 'dark'
    time = [ordered]@{ from = $fromIso; to = $toIso }
    templating = [ordered]@{ list = $vars }
    links = @([ordered]@{ title = 'Built by Volition Technology Consulting'; type = 'link'; url = 'https://volitiontech.com/#dashboards'; targetBlank = $true; icon = 'external link' })
    panels = $panels
}
$outDir = Join-Path $Root 'dashboards'
New-Item -ItemType Directory -Force -Path $outDir | Out-Null
$json = $dash | ConvertTo-Json -Depth 50
Write-Utf8File (Join-Path $outDir 'volition-local-data.json') $json
Info "Dashboard built: $($panels.Count) panels, $($dims.Count) filters, $($meas.Count) amount columns."
