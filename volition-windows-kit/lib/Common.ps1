# Volition Dashboards kit - shared helpers.
# Works on Windows PowerShell 5.1 (built into Windows) and PowerShell 7.

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

function Say([string]$msg) { Write-Host ""; Write-Host "==> $msg" -ForegroundColor Cyan }
function Info([string]$msg) { Write-Host "    $msg" }
function Warn([string]$msg) { Write-Host "    WARNING: $msg" -ForegroundColor Yellow }
function Fail([string]$msg) { Write-Host ""; Write-Host "ERROR: $msg" -ForegroundColor Red; throw $msg }

function Write-Utf8File([string]$Path, [string]$Text) {
    $enc = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $Text, $enc)
}

function Read-JsonFile([string]$Path) {
    return (Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json)
}

function Save-JsonFile($Object, [string]$Path) {
    Write-Utf8File $Path ($Object | ConvertTo-Json -Depth 50)
}

# ── Reading an .xlsx file without Excel installed ────────────────────────────
# An .xlsx file is a zip of XML files. We read the shared text list, the cell
# styles (to know which numbers are dates) and the rows of one sheet.

function Get-ZipEntryText($Zip, [string]$Name) {
    $e = $Zip.GetEntry($Name)
    if ($null -eq $e) { return $null }
    $sr = New-Object System.IO.StreamReader($e.Open())
    try { return $sr.ReadToEnd() } finally { $sr.Dispose() }
}

function Get-XlsxSheets([string]$Path) {
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [System.IO.Compression.ZipFile]::OpenRead($Path)
    try {
        [xml]$wb = Get-ZipEntryText $zip 'xl/workbook.xml'
        [xml]$rels = Get-ZipEntryText $zip 'xl/_rels/workbook.xml.rels'
        $map = @{}
        foreach ($r in $rels.Relationships.Relationship) { $map[$r.Id] = $r.Target }
        $list = @()
        foreach ($s in $wb.workbook.sheets.sheet) {
            $rid = $s.GetAttribute('id', 'http://schemas.openxmlformats.org/officeDocument/2006/relationships')
            $target = $map[$rid]
            if ($target.StartsWith('/')) { $target = $target.TrimStart('/') } else { $target = 'xl/' + $target }
            $entry = $zip.GetEntry($target)
            $size = 0; if ($entry) { $size = $entry.Length }
            $list += [pscustomobject]@{ Name = $s.name; Entry = $target; Size = $size }
        }
        return $list
    } finally { $zip.Dispose() }
}

function Test-DateFormatCode([string]$code) {
    if (-not $code) { return $false }
    $c = $code -replace '"[^"]*"', '' -replace '\[[^\]]*\]', '' -replace '\\.', ''
    return ($c -match '[dmyhs]') -and ($c -notmatch '^[#0.,%\s]*$')
}

function Read-XlsxRows([string]$Path, [string]$SheetName) {
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $sheets = Get-XlsxSheets $Path
    if ($SheetName) {
        $sheet = $sheets | Where-Object { $_.Name -eq $SheetName } | Select-Object -First 1
        if (-not $sheet) { Fail "No sheet named '$SheetName'. Sheets in this file: $(($sheets | ForEach-Object Name) -join ', ')" }
    } else {
        # No sheet named: use the biggest one, which is almost always the data.
        $sheet = $sheets | Sort-Object Size -Descending | Select-Object -First 1
    }
    $zip = [System.IO.Compression.ZipFile]::OpenRead($Path)
    try {
        # Shared text (each <si> is one string; <rPh> holds phonetic hints we ignore)
        $shared = New-Object System.Collections.Generic.List[string]
        $ssText = Get-ZipEntryText $zip 'xl/sharedStrings.xml'
        if ($ssText) {
            [xml]$ssx = $ssText
            $ns0 = New-Object System.Xml.XmlNamespaceManager($ssx.NameTable)
            $ns0.AddNamespace('x', 'http://schemas.openxmlformats.org/spreadsheetml/2006/main')
            foreach ($si in $ssx.SelectNodes('/x:sst/x:si', $ns0)) {
                $sb = New-Object System.Text.StringBuilder
                foreach ($t in $si.SelectNodes('x:t | x:r/x:t', $ns0)) { [void]$sb.Append($t.InnerText) }
                $shared.Add($sb.ToString())
            }
        }
        # Which cell styles are dates
        $dateStyle = @{}
        $stylesText = Get-ZipEntryText $zip 'xl/styles.xml'
        if ($stylesText) {
            [xml]$st = $stylesText
            $custom = @{}
            $ns = New-Object System.Xml.XmlNamespaceManager($st.NameTable)
            $ns.AddNamespace('x', 'http://schemas.openxmlformats.org/spreadsheetml/2006/main')
            foreach ($nf in $st.SelectNodes('//x:numFmts/x:numFmt', $ns)) { $custom[[int]$nf.numFmtId] = $nf.formatCode }
            $i = 0
            foreach ($xf in $st.SelectNodes('//x:cellXfs/x:xf', $ns)) {
                $id = 0; if ($xf.HasAttribute('numFmtId')) { $id = [int]$xf.numFmtId }
                $isDate = (($id -ge 14 -and $id -le 22) -or ($id -ge 45 -and $id -le 47) -or ($custom.ContainsKey($id) -and (Test-DateFormatCode $custom[$id])))
                $dateStyle[$i] = $isDate; $i++
            }
        }
        # Rows
        $rows = New-Object System.Collections.Generic.List[object]
        $entry = $zip.GetEntry($sheet.Entry)
        $xr = [System.Xml.XmlReader]::Create($entry.Open())
        try {
            $row = $null
            while ($xr.Read()) {
                if ($xr.NodeType -ne 'Element') {
                    if ($xr.NodeType -eq 'EndElement' -and $xr.LocalName -eq 'row' -and $null -ne $row) { $rows.Add($row); $row = $null }
                    continue
                }
                if ($xr.LocalName -eq 'row') {
                    $row = @{}
                    if ($xr.IsEmptyElement) { $rows.Add($row); $row = $null }
                    continue
                }
                if ($xr.LocalName -eq 'c' -and $null -ne $row) {
                    $ref = $xr.GetAttribute('r'); $t = $xr.GetAttribute('t'); $s = $xr.GetAttribute('s')
                    $col = 0
                    foreach ($ch in ($ref -replace '\d', '').ToCharArray()) { $col = $col * 26 + ([int][char]$ch - 64) }
                    $col = $col - 1
                    $val = $null
                    if (-not $xr.IsEmptyElement) {
                        $depth = $xr.Depth
                        while ($xr.Read() -and -not ($xr.NodeType -eq 'EndElement' -and $xr.Depth -eq $depth)) {
                            if ($xr.NodeType -eq 'Element' -and ($xr.LocalName -eq 'v' -or $xr.LocalName -eq 't')) {
                                $val = $xr.ReadElementContentAsString()
                                if ($xr.NodeType -eq 'EndElement' -and $xr.Depth -eq $depth) { break }
                            }
                        }
                    }
                    if ($null -ne $val) {
                        if ($t -eq 's') { $val = $shared[[int]$val] }
                        elseif ($t -eq 'b') { if ($val -eq '1') { $val = 'TRUE' } else { $val = 'FALSE' } }
                        elseif (($t -eq 'n' -or -not $t) -and $s -and $dateStyle.ContainsKey([int]$s) -and $dateStyle[[int]$s]) {
                            $d = 0.0
                            if ([double]::TryParse($val, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$d)) {
                                $val = [datetime]::FromOADate($d)
                            }
                        }
                        $row[$col] = $val
                    }
                }
            }
        } finally { $xr.Dispose() }
        return [pscustomobject]@{ Sheet = $sheet.Name; Rows = $rows }
    } finally { $zip.Dispose() }
}

function Read-CsvRows([string]$Path) {
    $rows = New-Object System.Collections.Generic.List[object]
    Add-Type -AssemblyName Microsoft.VisualBasic
    $p = New-Object Microsoft.VisualBasic.FileIO.TextFieldParser($Path, [System.Text.Encoding]::UTF8)
    try {
        $p.TextFieldType = 'Delimited'; $p.SetDelimiters(','); $p.HasFieldsEnclosedInQuotes = $true
        while (-not $p.EndOfData) {
            $f = $p.ReadFields(); $row = @{}
            for ($i = 0; $i -lt $f.Count; $i++) { if ($f[$i] -ne '') { $row[$i] = $f[$i] } }
            $rows.Add($row)
        }
    } finally { $p.Close() }
    return [pscustomobject]@{ Sheet = ''; Rows = $rows }
}

# ── Understanding the values ─────────────────────────────────────────────────
$script:Inv = [System.Globalization.CultureInfo]::InvariantCulture
$script:US = [System.Globalization.CultureInfo]::GetCultureInfo('en-US')
$script:DateFormats = [string[]]@('M/d/yyyy', 'M/d/yy', 'MM/dd/yyyy', 'yyyy-MM-dd', 'yyyy-MM-dd HH:mm', 'yyyy-MM-dd HH:mm:ss',
    'yyyy-MM-ddTHH:mm:ss', 'M/d/yyyy H:mm', 'M/d/yyyy h:mm tt', 'M/d/yyyy H:mm:ss', 'MMM d, yyyy', 'MMMM d, yyyy',
    'd-MMM-yyyy', 'd-MMM-yy', 'MMM yyyy', 'MMMM yyyy', 'yyyy-MM', 'yyyy/MM/dd')

function ConvertTo-DateValue($v) {
    if ($null -eq $v) { return $null }
    if ($v -is [datetime]) { return $v }
    $s = ([string]$v).Trim()
    if ($s -eq '' -or $s -match '^-?\d+(\.\d+)?$') { return $null }
    $d = [datetime]::MinValue
    if ([datetime]::TryParseExact($s, $script:DateFormats, $script:US, [System.Globalization.DateTimeStyles]::AllowWhiteSpaces, [ref]$d)) { return $d }
    return $null
}

function ConvertTo-NumberValue($v) {
    if ($null -eq $v) { return $null }
    if ($v -is [datetime]) { return $null }
    $s = ([string]$v).Trim()
    if ($s -eq '') { return $null }
    $neg = $false
    if ($s -match '^\((.*)\)$') { $neg = $true; $s = $Matches[1] }
    $s = $s -replace '[\$,\s]', '' -replace '%$', ''
    if ($s -notmatch '^[-+]?(\d+\.?\d*|\.\d+)([eE][-+]?\d+)?$') { return $null }
    $n = [double]::Parse($s, $script:Inv)
    if ($neg) { $n = -$n }
    return $n
}

function Get-SafeName([string]$name, $taken) {
    $base = ($name.ToLower() -replace '[^a-z0-9]+', '_').Trim('_')
    if (-not $base) { $base = 'col' }
    if ($base -match '^\d') { $base = 'c_' + $base }
    $n = $base; $i = 2
    while ($taken.ContainsKey($n) -or $n -eq 'ts') { $n = "${base}_$i"; $i++ }
    $taken[$n] = $true
    return $n
}

# Works out the header row and what each column holds.
function Get-SpreadsheetLayout($Rows) {
    $headerIdx = -1
    $limit = [Math]::Min($Rows.Count, 30)
    for ($i = 0; $i -lt $limit; $i++) {
        $r = $Rows[$i]
        $texts = @($r.Values | Where-Object { $_ -isnot [datetime] -and $null -eq (ConvertTo-NumberValue $_) -and ([string]$_).Trim() -ne '' })
        if ($r.Count -ge 2 -and $texts.Count -eq $r.Count) { $headerIdx = $i; break }
    }
    if ($headerIdx -lt 0) { Fail 'Could not find a header row (a row of column names) in the first 30 rows.' }
    $hdr = $Rows[$headerIdx]
    $data = New-Object System.Collections.Generic.List[object]
    for ($i = $headerIdx + 1; $i -lt $Rows.Count; $i++) { if ($Rows[$i].Count -gt 0) { $data.Add($Rows[$i]) } }
    $taken = @{}
    $cols = @()
    foreach ($idx in ($hdr.Keys | Sort-Object)) {
        $name = ([string]$hdr[$idx]).Trim()
        $vals = New-Object System.Collections.Generic.List[object]
        $nonEmpty = 0
        foreach ($r in $data) { if ($r.ContainsKey($idx)) { $nonEmpty++; if ($vals.Count -lt 5000) { $vals.Add($r[$idx]) } } }
        $dates = 0; $nums = 0; $distinct = @{}
        foreach ($v in $vals) {
            if ($null -ne (ConvertTo-DateValue $v)) { $dates++ }
            elseif ($null -ne (ConvertTo-NumberValue $v)) { $nums++ }
            if ($distinct.Count -le 200) { $distinct[([string]$v).Trim()] = 1 }
        }
        $kind = 'detail'
        $sampled = $vals.Count
        if ($sampled -gt 0 -and $dates -ge 0.8 * $sampled) { $kind = 'date' }
        elseif ($sampled -gt 0 -and $nums -ge 0.9 * $sampled) {
            if ($name -match '(?i)(^|[\s_#])(id|no\.?|number|#|zip|zipcode|phone|code|year)$' -or $name -match '(?i)^(id|#)') { $kind = 'detail' } else { $kind = 'measure' }
        }
        elseif ($distinct.Count -ge 1 -and $distinct.Count -le 100 -and $distinct.Count -le [Math]::Max(2, 0.5 * $data.Count) -and $nonEmpty -ge 0.5 * $data.Count) { $kind = 'dimension' }
        $cols += [pscustomobject]@{ index = [int]$idx; name = $name; column = (Get-SafeName $name $taken); kind = $kind; filled = $nonEmpty }
    }
    $dateCol = $cols | Where-Object { $_.kind -eq 'date' } | Sort-Object { - $_.filled } | Select-Object -First 1
    if (-not $dateCol) { Fail 'Could not find a date column. The dashboard needs one column of dates to show trends over time.' }
    foreach ($c in $cols) { if ($c.kind -eq 'date' -and $c -ne $dateCol) { $c.kind = 'detail' } }
    return [pscustomobject]@{ HeaderRow = $headerIdx; Columns = $cols; DateColumn = $dateCol.column; Data = $data }
}

function Find-Tool([string]$Root, [string]$Exe) {
    $p = Join-Path (Join-Path $Root 'tools') $Exe
    if (Test-Path -LiteralPath $p) { return $p }
    foreach ($n in @($Exe, ($Exe -replace '\.exe$', ''))) {
        $c = Get-Command $n -ErrorAction SilentlyContinue
        if ($c) { return $c.Source }
    }
    Fail "Could not find $Exe. Run the installer again to download it."
}
