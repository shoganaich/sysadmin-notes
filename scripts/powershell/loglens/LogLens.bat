@echo off
setlocal EnableExtensions
chcp 65001 >nul

:: ============================================================================
:: LogLens.bat
::
:: WHAT THIS SCRIPT DOES:
::   Digests plain-text app logs, JSON/JSONL logs, CSV/TSV files, and HTTP
::   access logs into a plain-English summary highlighting errors, spikes,
::   top affected users/targets, and unusual outliers.
::
:: HOW TO RUN:
::   - Drag & drop any .log / .jsonl / .csv / .tsv file onto LogLens.bat.
::   - Or double-click LogLens.bat and paste/drop a file path when prompted.
::   - Or run from CMD / PowerShell:
::       LogLens.bat samples\app.log
::       LogLens.bat samples\orders.csv -OutHtml report.html
::       LogLens.bat samples\orders.csv -Detailed  (also show full column table)
::       LogLens.bat samples\app.log -CheckOnly    (exit 0 if OK, 1 if issues)
::       LogLens.bat samples\app.log -Silent       (no pause, log-only output)
::
:: HOW TO MAINTAIN THIS FILE:
::   1. Top part (Batch):  Launches 64-bit Windows PowerShell 5.1.
::   2. Bottom part (PS1): Everything below ":: === POWERSHELL ===".
::   3. Put all editable settings in the $Config block.
::   4. Do NOT remove or rename the ":: === POWERSHELL ===" marker line.
::   5. Always save this file as UTF-8.
:: ============================================================================

:: Choose 64-bit PowerShell (default) or swap to SysWOW64 if you need 32-bit COM
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
:: set "PS=%SystemRoot%\SysWOW64\WindowsPowerShell\v1.0\powershell.exe"

:: Log path shown in the final message (keep in sync with $Config.LogPath)
set "LOG=C:\TempLogs\LogLens.log"
set "SCRIPT_PATH=%~f0"

:: Detect -Silent so automated runs (Scheduled Tasks / watchdogs) never hang on "pause"
set "IS_SILENT=0"
for %%A in (%*) do if /i "%%~A"=="-Silent" set "IS_SILENT=1"

if not exist "%PS%" (
  if "%IS_SILENT%"=="0" (
    echo [ERROR] Windows PowerShell was not found.
    pause
  )
  exit /b 2
)

:: Run the PowerShell section below the marker without Base64 or temp files.
:: ("-NonInteractive" omitted so double-clicking can prompt for a file path.)
"%PS%" -NoLogo -NoProfile -ExecutionPolicy Bypass -Command "$c = ([IO.File]::ReadAllText($env:SCRIPT_PATH, [Text.Encoding]::UTF8) -split '(?m)^:: === POWERSHELL ===\r?$', 2)[1]; & ([scriptblock]::Create($c))" %*
set "RC=%ERRORLEVEL%"

if "%IS_SILENT%"=="0" (
  echo.
  if "%RC%"=="0" (
    echo [OK] Finished successfully. Log: %LOG%
  ) else (
    echo [ERROR] Finished with exit code %RC%. Log: %LOG%
  )
  pause
)
exit /b %RC%

:: === POWERSHELL ===
<#
EXIT CODES:
  0  = Success (and Health=OK when -CheckOnly is used)
  1  = Failed / error found in -CheckOnly mode
  4  = Another copy of this script is already running
  99 = Unexpected script error
#>

param(
    [Parameter(Position = 0)]
    [string[]]$Path,

    [ValidateSet('Auto', 'AppLog', 'Json', 'Csv', 'Tsv', 'AccessLog')]
    [string]$Format = 'Auto',

    [ValidateRange(1, 100)]
    [int]$Top = 8,

    [ValidateSet('All', 'Warn', 'Error')]
    [string]$MinLevel = 'All',

    [string]$Search = '',

    [string]$OutJson = '',

    [string]$OutHtml = '',

    [switch]$Detailed,    # Show full column profile table and extra raw samples

    [switch]$NoColor,

    [switch]$CheckOnly,   # Read-only health check: exit 0 if OK, exit 1 if WARN/CRITICAL

    [switch]$Silent,      # Hide screen output (still writes everything to the log)

    [switch]$PassThru     # Emit structured report object(s) to pipeline
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'

# =============================================================================
# 1. SETTINGS - Put all values that might change in one place
# =============================================================================
$Config = @{
    ScriptName   = 'LogLens'                    # Unique name (also used for the single-run lock)
    LogPath      = 'C:\TempLogs\LogLens.log'    # Log file path (falls back to $env:TEMP if unwritable)
    MaxLogSizeMB = 5                            # Rotate to .old when log reaches this size
}

$script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$script:ExitCode  = 99

# =============================================================================
# 2. REUSABLE HELPERS
# =============================================================================

function Rotate-LogIfNeeded {
    param([string]$LogFile, [int]$MaxMB)
    if (Test-Path -LiteralPath $LogFile) {
        if ((Get-Item -LiteralPath $LogFile).Length -ge ($MaxMB * 1MB)) {
            Move-Item -LiteralPath $LogFile -Destination "$LogFile.old" -Force -ErrorAction SilentlyContinue
        }
    }
}

function Write-Log {
    param([string]$Message, [ConsoleColor]$Color = [ConsoleColor]::White)
    $line = '{0} {1}' -f (Get-Date -Format 'dd-MM-yyyy HH:mm:ss'), $Message
    try { [System.IO.File]::AppendAllText($Config.LogPath, $line + "`r`n", $script:Utf8NoBom) } catch {}
    if (-not $Silent -and -not $PassThru) {
        if ($NoColor) { Write-Output $line } else { Write-Host $line -ForegroundColor $Color }
    }
}

function Write-ReportLine {
    param([string]$Text = '', [ConsoleColor]$Color = [ConsoleColor]::Gray)
    try { [System.IO.File]::AppendAllText($Config.LogPath, $Text + "`r`n", $script:Utf8NoBom) } catch {}
    if (-not $Silent -and -not $PassThru) {
        if ($NoColor) { Write-Output $Text } else { Write-Host $Text -ForegroundColor $Color }
    }
}

function Write-SectionHeader {
    param([string]$Title)
    Write-ReportLine ''
    Write-ReportLine ("--- $Title " + ('-' * [math]::Max(4, (72 - $Title.Length)))) Cyan
}

function Get-SafeProp {
    param([object]$Obj, [string[]]$Names, [object]$Default = $null)
    if ($null -eq $Obj) { return $Default }
    $props = $Obj.PSObject.Properties
    foreach ($name in $Names) {
        foreach ($p in $props) {
            if ($p.Name -ieq $name) {
                if ($null -ne $p.Value -and -not ($p.Value -is [string] -and [string]::IsNullOrWhiteSpace($p.Value))) {
                    return $p.Value
                }
            }
        }
    }
    return $Default
}

function ConvertTo-NormalizedLevel {
    param([string]$RawLevel)
    if ([string]::IsNullOrWhiteSpace($RawLevel)) { return 'INFO' }
    $u = $RawLevel.Trim().ToUpperInvariant()
    switch -Regex ($u) {
        '^(FATAL|CRIT|CRITICAL|EMERG|EMERGENCY|ALERT|PANIC|50|60)$' { return 'FATAL' }
        '^(ERR|ERROR|SEVERE|FAIL|FAILED|FAILURE|40)$'              { return 'ERROR' }
        '^(WARN|WARNING|WRN|30)$'                                  { return 'WARN' }
        '^(INFO|INFORMATION|INF|NOTICE|20)$'                       { return 'INFO' }
        '^(DEBUG|DBG|TRACE|TRC|VERBOSE|FINE|10)$'                  { return 'DEBUG' }
        default                                                    { return 'OTHER' }
    }
}

function Test-LevelPassesFilter {
    param([string]$Level, [string]$Filter)
    if ($Filter -eq 'All') { return $true }
    if ($Filter -eq 'Warn') { return ($Level -eq 'FATAL' -or $Level -eq 'ERROR' -or $Level -eq 'WARN') }
    if ($Filter -eq 'Error') { return ($Level -eq 'FATAL' -or $Level -eq 'ERROR') }
    return $true
}

function Try-ParseTimestamp {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $trimmed = $Text.Trim()
    if ($trimmed -match '^\d{10}$') {
        try { return (New-Object System.DateTime(1970, 1, 1, 0, 0, 0, [System.DateTimeKind]::Utc)).AddSeconds([double]$trimmed) } catch { return $null }
    }
    if ($trimmed -match '^\d{13}$') {
        try { return (New-Object System.DateTime(1970, 1, 1, 0, 0, 0, [System.DateTimeKind]::Utc)).AddMilliseconds([double]$trimmed) } catch { return $null }
    }
    if ($trimmed -match '^(\d{2}/[A-Za-z]{3}/\d{4}):(\d{2}:\d{2}:\d{2})(?:\s+([+-]\d{4}))?$') {
        $rebuilt = $Matches[1] + ' ' + $Matches[2]
        if ($Matches[3]) { $rebuilt = $rebuilt + ' ' + $Matches[3] }
        $dt = [datetime]::MinValue
        if ([datetime]::TryParseExact($rebuilt, 'dd/MMM/yyyy HH:mm:ss zzz', [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::AdjustToUniversal, [ref]$dt)) { return $dt }
        if ([datetime]::TryParseExact($rebuilt, 'dd/MMM/yyyy HH:mm:ss', [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$dt)) { return $dt }
    }
    $clean = $trimmed -replace ',(\d{3,6})', '.$1'
    $parsed = [datetime]::MinValue
    if ([datetime]::TryParse($clean, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::AllowWhiteSpaces, [ref]$parsed)) {
        return $parsed
    }
    return $null
}

function Get-ErrorSignature {
    param([string]$Message)
    if ([string]::IsNullOrWhiteSpace($Message)) { return '<empty>' }
    $s = $Message.Trim()
    $s = $s -replace '^\d{4}-\d{2}-\d{2}[T\s]\d{2}:\d{2}:\d{2}(?:[.,]\d+)?(?:Z|[+-]\d{2}:?\d{2})?\s*', ''
    $s = $s -replace '\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b', '<UUID>'
    $s = $s -replace '\b\d{1,3}(?:\.\d{1,3}){3}(?::\d+)?\b', '<IP>'
    $s = $s -replace '\b0x[0-9a-fA-F]+\b', '<HEX>'
    $s = $s -replace '\b[0-9a-fA-F]{12,}\b', '<HEX>'
    $s = $s -replace '(?i)\b(id|user_id|order_id|req_id|request_id|trace_id|session|token)=[^\s,;)\]]+', '$1=<ID>'
    $s = $s -replace '\b\d+(?:\.\d+)?(?:ms|us|ns|s|m)\b', '<DUR>'
    $s = $s -replace '\b\d+(?:\.\d+)?\b', '<NUM>'
    $s = ($s -replace '\s+', ' ').Trim()
    if ($s.Length -gt 110) { $s = $s.Substring(0, 107) + '...' }
    return $s
}

function Format-FileSize {
    param([long]$Bytes)
    if ($Bytes -ge 1GB) { return ('{0:N2} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N2} MB' -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ('{0:N1} KB' -f ($Bytes / 1KB)) }
    return "$Bytes B"
}

function Format-Duration {
    param([timespan]$Span)
    if ($Span.TotalDays -ge 1) { return ('{0}d {1}h {2}m' -f [int]$Span.Days, $Span.Hours, $Span.Minutes) }
    if ($Span.TotalHours -ge 1) { return ('{0}h {1}m' -f [int]$Span.Hours, $Span.Minutes) }
    if ($Span.TotalMinutes -ge 1) { return ('{0}m {1}s' -f [int]$Span.Minutes, $Span.Seconds) }
    return ('{0:N1}s' -f $Span.TotalSeconds)
}

function New-AsciiBar {
    param([double]$Value, [double]$MaxValue, [int]$Width = 22)
    if ($MaxValue -le 0 -or $Value -le 0) { return (' ' * $Width) }
    $filled = [int][math]::Round(($Value / $MaxValue) * $Width)
    if ($filled -lt 1 -and $Value -gt 0) { $filled = 1 }
    if ($filled -gt $Width) { $filled = $Width }
    return ('#' * $filled) + ('.' * ($Width - $filled))
}

function ConvertTo-HtmlEncoded {
    param([string]$Text)
    if ($null -eq $Text) { return '' }
    return [System.Net.WebUtility]::HtmlEncode($Text)
}

function Split-CsvLine {
    param([string]$Line, [char]$Delimiter = ',')
    $fields = New-Object 'System.Collections.Generic.List[string]'
    $sb = New-Object System.Text.StringBuilder
    $inQuotes = $false
    $len = $Line.Length
    for ($i = 0; $i -lt $len; $i++) {
        $ch = $Line[$i]
        if ($inQuotes) {
            if ($ch -eq '"') {
                if (($i + 1) -lt $len -and $Line[$i + 1] -eq '"') { [void]$sb.Append('"'); $i++ }
                else { $inQuotes = $false }
            } else { [void]$sb.Append($ch) }
        } else {
            if ($ch -eq '"') { $inQuotes = $true }
            elseif ($ch -eq $Delimiter) { $fields.Add($sb.ToString()); [void]$sb.Clear() }
            else { [void]$sb.Append($ch) }
        }
    }
    $fields.Add($sb.ToString())
    return $fields.ToArray()
}

function Add-Count {
    param([hashtable]$Map, [string]$Key)
    if ([string]::IsNullOrWhiteSpace($Key)) { return }
    if ($Map.ContainsKey($Key)) { $Map[$Key] = $Map[$Key] + 1 }
    else { $Map[$Key] = 1 }
}

function Get-TopCounts {
    param([hashtable]$Map, [int]$Limit = 8)
    return @($Map.GetEnumerator() | Sort-Object -Property Value -Descending | Select-Object -First $Limit | ForEach-Object {
        [PSCustomObject]@{ Name = $_.Key; Count = $_.Value }
    })
}

# =============================================================================
# 3. FORMAT AUTO-DETECTION & PARSERS
# =============================================================================

$script:AccessLogRegex = '^(?<ip>\S+)\s+\S+\s+(?<user>\S+)\s+\[(?<time>[^\]]+)\]\s+"(?<method>[A-Z]+)\s+(?<path>[^"\s]+)(?:\s+HTTP/(?<http>[^"]+))?"\s+(?<status>\d{3})\s+(?<bytes>\d+|-)(?:\s+"(?<referer>[^"]*)"\s+"(?<agent>[^"]*)")?'

function Resolve-InputFormat {
    param([string[]]$SampleLines, [string]$FileExtension = '')
    $nonEmpty = @($SampleLines | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -First 30)
    if ($nonEmpty.Count -eq 0) { return 'AppLog' }

    $ext = if ($FileExtension) { $FileExtension.ToLowerInvariant() } else { '' }
    $firstTrim = $nonEmpty[0].Trim()
    if ($firstTrim.StartsWith('[') -and ($ext -eq '.json' -or $nonEmpty.Count -eq 1 -or ($nonEmpty -join "`n").Trim().EndsWith(']'))) { return 'Json' }

    $jsonHits = 0
    foreach ($line in $nonEmpty) { $t = $line.Trim(); if ($t.StartsWith('{') -and $t.EndsWith('}')) { $jsonHits++ } }
    if ($jsonHits -ge [math]::Ceiling($nonEmpty.Count * 0.6)) { return 'Json' }

    $accessHits = 0
    foreach ($line in $nonEmpty) { if ($line -match $script:AccessLogRegex) { $accessHits++ } }
    if ($accessHits -ge [math]::Ceiling($nonEmpty.Count * 0.6)) { return 'AccessLog' }

    if ($ext -eq '.tsv') { return 'Tsv' }
    if ($ext -eq '.csv') { return 'Csv' }

    if ($nonEmpty.Count -ge 2) {
        foreach ($delimInfo in @(@{ Char = "`t"; Name = 'Tsv' }, @{ Char = ','; Name = 'Csv' })) {
            $d = [char]$delimInfo.Char
            $headerCols = @(Split-CsvLine -Line $nonEmpty[0] -Delimiter $d).Count
            if ($headerCols -ge 3) {
                $matching = 0
                for ($i = 1; $i -lt $nonEmpty.Count; $i++) {
                    if (@(Split-CsvLine -Line $nonEmpty[$i] -Delimiter $d).Count -eq $headerCols) { $matching++ }
                }
                if ($matching -ge [math]::Ceiling(($nonEmpty.Count - 1) * 0.7)) {
                    if ($nonEmpty[0] -notmatch '\b(INFO|WARN|WARNING|ERROR|FATAL|DEBUG)\b') { return $delimInfo.Name }
                }
            }
        }
    }
    return 'AppLog'
}

function Parse-AppLog {
    param([string[]]$Lines, [string]$SourceName)
    $records = New-Object 'System.Collections.Generic.List[object]'
    $current = $null
    $rxIso = '^(?<ts>\d{4}-\d{2}-\d{2}[T\s]\d{2}:\d{2}:\d{2}(?:[.,]\d+)?(?:Z|[+-]\d{2}:?\d{2})?)\s*[\[\(\|\-]?\s*(?<lvl>FATAL|CRITICAL|CRIT|ERROR|ERR|WARN|WARNING|WRN|INFO|INF|DEBUG|DBG|TRACE|TRC)\b[\]\)\|\-:]?\s*(?:\[(?<src>[^\]]+)\]\s*)?(?<msg>.*)$'
    $rxBracketFirst = '^\[(?<ts>\d{4}-\d{2}-\d{2}[T\s]\d{2}:\d{2}:\d{2}[^\]]*)\]\s*\[?(?<lvl>FATAL|CRITICAL|CRIT|ERROR|ERR|WARN|WARNING|WRN|INFO|INF|DEBUG|DBG|TRACE|TRC)\]?:?\s*(?<msg>.*)$'
    $rxSyslog = '^(?<ts>[A-Z][a-z]{2}\s+\d{1,2}\s+\d{2}:\d{2}:\d{2})\s+(?<host>\S+)\s+(?<src>[^:\[\s]+)(?:\[\d+\])?:\s*(?<msg>.*)$'
    $rxLevelOnly = '^[\[\(]?(?<lvl>FATAL|CRITICAL|CRIT|ERROR|ERR|WARN|WARNING|WRN|INFO|INF|DEBUG|DBG|TRACE|TRC)[\]\)]?:?\s+(?<msg>.*)$'
    $rxContinuation = '^(\s+|at\s+|Caused by:|Traceback\s+\(|File\s+"|\.\.\.\s+\d+\s+more|--- End of|System\.\w+Exception|Exception in thread)'

    for ($i = 0; $i -lt $Lines.Length; $i++) {
        $line = $Lines[$i]; $lineNo = $i + 1
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        $matched = $false; $ts = $null; $lvl = ''; $src = ''; $msg = $line

        if ($line -match $rxIso) {
            $ts = Try-ParseTimestamp $Matches['ts']; $lvl = ConvertTo-NormalizedLevel $Matches['lvl']
            if ($Matches.ContainsKey('src') -and $Matches['src']) { $src = $Matches['src'].Trim() }
            $msg = $Matches['msg'].Trim(); $matched = $true
        } elseif ($line -match $rxBracketFirst) {
            $ts = Try-ParseTimestamp $Matches['ts']; $lvl = ConvertTo-NormalizedLevel $Matches['lvl']
            $msg = $Matches['msg'].Trim(); $matched = $true
        } elseif ($line -match $rxSyslog) {
            $ts = Try-ParseTimestamp $Matches['ts']; $src = $Matches['src'].Trim(); $msg = $Matches['msg'].Trim()
            if ($msg -match '(?i)\b(fatal|critical|panic|emerg)\b') { $lvl = 'FATAL' }
            elseif ($msg -match '(?i)\b(error|err|fail|failed|exception|denied|refused|timeout)\b') { $lvl = 'ERROR' }
            elseif ($msg -match '(?i)\b(warn|warning|retry|deprecated|slow)\b') { $lvl = 'WARN' }
            else { $lvl = 'INFO' }
            $matched = $true
        } elseif ($line -match $rxLevelOnly) {
            $lvl = ConvertTo-NormalizedLevel $Matches['lvl']; $msg = $Matches['msg'].Trim(); $matched = $true
        } elseif ($null -ne $current -and $line -match $rxContinuation) {
            $current.Details.Add($line.TrimEnd()); continue
        }

        if (-not $matched) {
            if ($line -match '(?i)\b(fatal|critical|panic)\b') { $lvl = 'FATAL' }
            elseif ($line -match '(?i)\b(error|exception|traceback|failed|failure|unhandled|timeout|refused)\b') { $lvl = 'ERROR' }
            elseif ($line -match '(?i)\b(warn|warning|deprecated|retry)\b') { $lvl = 'WARN' }
            else { $lvl = 'INFO' }
        }

        $rec = [PSCustomObject]@{
            LineNumber = $lineNo; Source = $SourceName; Timestamp = $ts; Level = $lvl
            Component = $src; Message = $msg
            Details = (New-Object 'System.Collections.Generic.List[string]'); Raw = $line
        }
        $records.Add($rec); $current = $rec
    }
    return $records.ToArray()
}

function Convert-JsonObjToRecord {
    param([object]$Obj, [int]$LineNo, [string]$SourceName, [string]$RawLine = '')
    $tsRaw  = Get-SafeProp -Obj $Obj -Names @('timestamp', 'time', 'ts', '@timestamp', 'date', 'datetime', 'created_at')
    $lvlRaw = Get-SafeProp -Obj $Obj -Names @('level', 'severity', 'lvl', 'log_level', 'status', 'type')
    $msgRaw = Get-SafeProp -Obj $Obj -Names @('message', 'msg', 'error', 'err', 'event', 'description', 'detail', 'summary')
    $srcRaw = Get-SafeProp -Obj $Obj -Names @('service', 'logger', 'component', 'module', 'source', 'app', 'name')
    $errObj = Get-SafeProp -Obj $Obj -Names @('error', 'exception', 'stack', 'stack_trace', 'error_message')

    $ts = if ($null -ne $tsRaw) { Try-ParseTimestamp ([string]$tsRaw) } else { $null }
    $lvl = ConvertTo-NormalizedLevel ([string]$lvlRaw)
    if ($null -eq $lvlRaw -and $null -ne $errObj) { $lvl = 'ERROR' }
    $msg = if ($null -ne $msgRaw) {
        if ($msgRaw -is [string]) { $msgRaw } else { $msgRaw | ConvertTo-Json -Compress -Depth 3 }
    } else { $Obj | ConvertTo-Json -Compress -Depth 2 }

    $details = New-Object 'System.Collections.Generic.List[string]'
    if ($null -ne $errObj -and ([string]$errObj) -ne $msg) {
        if ($errObj -is [string]) { $details.Add($errObj) } else { $details.Add(($errObj | ConvertTo-Json -Compress -Depth 3)) }
    }
    return [PSCustomObject]@{
        LineNumber = $LineNo; Source = $SourceName; Timestamp = $ts; Level = $lvl
        Component = if ($null -ne $srcRaw) { [string]$srcRaw } else { '' }
        Message = $msg; Details = $details; Raw = if ($RawLine) { $RawLine } else { $msg }
    }
}

function Parse-JsonLog {
    param([string[]]$Lines, [string]$SourceName)
    $records = New-Object 'System.Collections.Generic.List[object]'
    $parseErrors = New-Object 'System.Collections.Generic.List[object]'
    $joined = ($Lines -join "`n").Trim()
    if ($joined.StartsWith('[') -and $joined.EndsWith(']')) {
        try {
            $arr = $joined | ConvertFrom-Json; $idx = 0
            foreach ($item in @($arr)) { $idx++; $records.Add((Convert-JsonObjToRecord -Obj $item -LineNo $idx -SourceName $SourceName)) }
            return [PSCustomObject]@{ Records = $records.ToArray(); ParseErrors = $parseErrors.ToArray() }
        } catch {
            $parseErrors.Add([PSCustomObject]@{ LineNumber = 1; Raw = 'JSON array parse failure: ' + $_.Exception.Message })
        }
    }
    for ($i = 0; $i -lt $Lines.Length; $i++) {
        $line = $Lines[$i]; $lineNo = $i + 1
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        try {
            $obj = $line | ConvertFrom-Json
            $records.Add((Convert-JsonObjToRecord -Obj $obj -LineNo $lineNo -SourceName $SourceName -RawLine $line))
        } catch {
            $parseErrors.Add([PSCustomObject]@{ LineNumber = $lineNo; Raw = $line })
            $records.Add([PSCustomObject]@{
                LineNumber = $lineNo; Source = $SourceName; Timestamp = $null; Level = 'ERROR'
                Component = 'json-parser'; Message = 'Malformed JSON line: ' + $_.Exception.Message
                Details = (New-Object 'System.Collections.Generic.List[string]'); Raw = $line
            })
        }
    }
    return [PSCustomObject]@{ Records = $records.ToArray(); ParseErrors = $parseErrors.ToArray() }
}

function Parse-AccessLog {
    param([string[]]$Lines, [string]$SourceName)
    $records = New-Object 'System.Collections.Generic.List[object]'
    $unparsed = 0
    for ($i = 0; $i -lt $Lines.Length; $i++) {
        $line = $Lines[$i]; $lineNo = $i + 1
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        if ($line -match $script:AccessLogRegex) {
            $status = [int]$Matches['status']
            $bytes = if ($Matches['bytes'] -ne '-') { [long]$Matches['bytes'] } else { 0 }
            $ts = Try-ParseTimestamp $Matches['time']
            $method = $Matches['method']; $reqPath = $Matches['path']; $ip = $Matches['ip']
            $lvl = if ($status -ge 500) { 'ERROR' } elseif ($status -ge 400) { 'WARN' } else { 'INFO' }
            $cleanPath = ($reqPath -split '\?')[0]
            $records.Add([PSCustomObject]@{
                LineNumber = $lineNo; Source = $SourceName; Timestamp = $ts; Level = $lvl
                Component = $ip; Ip = $ip; Method = $method; Endpoint = "$method $cleanPath"
                RawPath = $reqPath; Status = $status; StatusClass = ([math]::Floor($status / 100)).ToString() + 'xx'
                Bytes = $bytes; Message = "$status $method $reqPath (from $ip)"
                Details = (New-Object 'System.Collections.Generic.List[string]'); Raw = $line
            })
        } else { $unparsed++ }
    }
    return [PSCustomObject]@{ Records = $records.ToArray(); UnparsedCount = $unparsed }
}

function Parse-DelimitedFile {
    param([string[]]$Lines, [char]$Delimiter, [string]$SourceName, [int]$TopN = 8)
    $nonEmpty = New-Object 'System.Collections.Generic.List[object]'
    for ($i = 0; $i -lt $Lines.Length; $i++) {
        if (-not [string]::IsNullOrWhiteSpace($Lines[$i])) {
            $nonEmpty.Add([PSCustomObject]@{ LineNo = ($i + 1); Text = $Lines[$i] })
        }
    }
    if ($nonEmpty.Count -eq 0) {
        return [PSCustomObject]@{
            Headers = @(); RowCount = 0; Columns = @(); EmptyColumns = @(); MalformedRows = @()
            ErrorRows = @(); DuplicateRows = 0; Anomalies = @(); ErrorReasonCounts = @()
            EntityBreakdowns = @(); OutlierRows = @(); Records = @()
        }
    }

    $headers = @(Split-CsvLine -Line $nonEmpty[0].Text -Delimiter $Delimiter)
    for ($h = 0; $h -lt $headers.Length; $h++) {
        $headers[$h] = $headers[$h].Trim()
        if ([string]::IsNullOrWhiteSpace($headers[$h])) { $headers[$h] = "Column_$($h + 1)" }
    }
    $colCount = $headers.Length
    $colStats = @()
    for ($c = 0; $c -lt $colCount; $c++) {
        $colStats += [PSCustomObject]@{
            Index = $c; Name = $headers[$c]; NonEmpty = 0; Missing = 0
            UniqueSet = (New-Object 'System.Collections.Generic.HashSet[string]')
            NumEntries = (New-Object 'System.Collections.Generic.List[object]')
            NumCount = 0; DateCount = 0; ErrorHits = 0
        }
    }

    # Identify "who / where / what" context columns for human-readable grouping & outlier cards
    $entityColIndices = @()
    $contextColIndices = @()
    for ($c = 0; $c -lt $colCount; $c++) {
        $hn = $headers[$c]
        if ($hn -match '(?i)^(user|username|account|customer|target|target service|host|source endpoint|service|component|ip|ip address|domain controller)$') {
            $entityColIndices += $c
        }
        if ($hn -match '(?i)(date|time|user|account|customer|type|status|error|target|host|ip|amount|count|reason)') {
            $contextColIndices += $c
        }
    }

    $malformedRows = New-Object 'System.Collections.Generic.List[object]'
    $errorRows = New-Object 'System.Collections.Generic.List[object]'
    $records = New-Object 'System.Collections.Generic.List[object]'
    $seenRows = New-Object 'System.Collections.Generic.HashSet[string]'
    $duplicateRowCount = 0
    $errorReasonMap = @{}
    $entityErrorMaps = @{}
    foreach ($ec in $entityColIndices) { $entityErrorMaps[$headers[$ec]] = @{} }

    $rxErrorVal = '(?i)(?:^|[\s_\-\./:])(error|err|fail|failed|failure|exception|timeout|timed out|critical|fatal|invalid|corrupt|nan|refused|denied|revoked|locked|blocked)(?:$|[\s_\-\./:])'
    $rxMissingVal = '(?i)^(null|nil|none|n/a|na|-|\?)$'

    $dataRowCount = $nonEmpty.Count - 1
    for ($r = 1; $r -lt $nonEmpty.Count; $r++) {
        $entry = $nonEmpty[$r]
        $fields = @(Split-CsvLine -Line $entry.Text -Delimiter $Delimiter)
        if (-not $seenRows.Add($entry.Text)) { $duplicateRowCount++ }
        if ($fields.Length -ne $colCount) {
            $malformedRows.Add([PSCustomObject]@{ LineNumber = $entry.LineNo; Expected = $colCount; Actual = $fields.Length; Raw = $entry.Text })
        }

        $rowHasError = $false
        $rowErrorReasons = New-Object 'System.Collections.Generic.List[string]'
        $rowTs = $null
        $rowSummaryPairs = New-Object 'System.Collections.Generic.List[string]'

        for ($c = 0; $c -lt $colCount; $c++) {
            $val = if ($c -lt $fields.Length) { $fields[$c].Trim() } else { '' }
            $cs = $colStats[$c]

            if ([string]::IsNullOrWhiteSpace($val) -or $val -match $rxMissingVal) {
                $cs.Missing++
            } else {
                $cs.NonEmpty++
                if ($cs.UniqueSet.Count -lt 50000) { [void]$cs.UniqueSet.Add($val) }

                if ($contextColIndices -contains $c -and $rowSummaryPairs.Count -lt 5) {
                    $shortVal = if ($val.Length -gt 40) { $val.Substring(0, 37) + '...' } else { $val }
                    $rowSummaryPairs.Add("$($cs.Name): $shortVal")
                }

                $num = 0.0
                if ([double]::TryParse($val, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$num)) {
                    if (-not [double]::IsNaN($num) -and -not [double]::IsInfinity($num)) {
                        $cs.NumCount++
                        if ($cs.NumEntries.Count -lt 100000) {
                            $cs.NumEntries.Add([PSCustomObject]@{ Val = $num; LineNumber = $entry.LineNo; Fields = $fields })
                        }
                    }
                } elseif ($cs.Name -match '(?i)(date|time|created|updated|timestamp)') {
                    $parsedDt = Try-ParseTimestamp $val
                    if ($null -ne $parsedDt) {
                        $cs.DateCount++
                        if ($null -eq $rowTs) { $rowTs = $parsedDt }
                    }
                }

                if ($val -match $rxErrorVal) {
                    $cs.ErrorHits++
                    $rowHasError = $true
                    $tag = "$($cs.Name) = $val"
                    $rowErrorReasons.Add($tag)
                    Add-Count -Map $errorReasonMap -Key $tag
                }
            }
        }

        if ($rowHasError) {
            foreach ($ec in $entityColIndices) {
                if ($ec -lt $fields.Length) {
                    $ev = $fields[$ec].Trim()
                    if (-not [string]::IsNullOrWhiteSpace($ev) -and $ev -notmatch $rxMissingVal) {
                        Add-Count -Map $entityErrorMaps[$headers[$ec]] -Key $ev
                    }
                }
            }
            $reasonStr = ($rowErrorReasons.ToArray() -join ' | ')
            $cardStr = ($rowSummaryPairs.ToArray() -join '  |  ')
            $errorRows.Add([PSCustomObject]@{ LineNumber = $entry.LineNo; Reason = $reasonStr; Summary = $cardStr; Raw = $entry.Text })
            $records.Add([PSCustomObject]@{ LineNumber = $entry.LineNo; Source = $SourceName; Timestamp = $rowTs; Level = 'ERROR'; Component = 'csv-row'; Message = $reasonStr; Details = (New-Object 'System.Collections.Generic.List[string]'); Raw = $entry.Text })
        } else {
            $records.Add([PSCustomObject]@{ LineNumber = $entry.LineNo; Source = $SourceName; Timestamp = $rowTs; Level = 'INFO'; Component = 'csv-row'; Message = $entry.Text; Details = (New-Object 'System.Collections.Generic.List[string]'); Raw = $entry.Text })
        }
    }

    # Build column summaries, real anomalies (NO sparse-column spam!), and outlier row details
    $colSummaries = New-Object 'System.Collections.Generic.List[object]'
    $emptyColumns = New-Object 'System.Collections.Generic.List[string]'
    $anomalies = New-Object 'System.Collections.Generic.List[object]'
    $outlierRows = New-Object 'System.Collections.Generic.List[object]'

    if ($malformedRows.Count -gt 0) {
        $anomalies.Add([PSCustomObject]@{ Severity = 'ERROR'; Category = 'Malformed Rows'; Detail = "$($malformedRows.Count) row(s) had the wrong number of columns (expected $colCount)" })
    }
    if ($duplicateRowCount -gt 0) {
        $anomalies.Add([PSCustomObject]@{ Severity = 'WARN'; Category = 'Duplicate Rows'; Detail = "$duplicateRowCount exact duplicate row(s) found" })
    }

    foreach ($cs in $colStats) {
        if ($cs.NonEmpty -eq 0) {
            $emptyColumns.Add($cs.Name)
            continue
        }

        $inferredType = 'String'; $minVal = $null; $maxVal = $null; $avgVal = $null; $outlierCount = 0
        if (($cs.NumCount / $cs.NonEmpty) -ge 0.85) {
            $inferredType = 'Number'
            $entries = $cs.NumEntries.ToArray()
            if ($entries.Length -gt 0) {
                $sum = 0.0; $minVal = $entries[0].Val; $maxVal = $entries[0].Val
                foreach ($e in $entries) {
                    $sum += $e.Val
                    if ($e.Val -lt $minVal) { $minVal = $e.Val }
                    if ($e.Val -gt $maxVal) { $maxVal = $e.Val }
                }
                $avgVal = $sum / $entries.Length

                if ($entries.Length -ge 8) {
                    $varSum = 0.0
                    foreach ($e in $entries) { $diff = $e.Val - $avgVal; $varSum += ($diff * $diff) }
                    $stdDev = [math]::Sqrt($varSum / $entries.Length)
                    if ($stdDev -gt 0) {
                        foreach ($e in $entries) {
                            if ([math]::Abs($e.Val - $avgVal) -gt (3.0 * $stdDev)) {
                                $outlierCount++
                                if ($outlierRows.Count -lt 5) {
                                    $ctxParts = New-Object 'System.Collections.Generic.List[string]'
                                    foreach ($ci in $contextColIndices) {
                                        if ($ci -ne $cs.Index -and $ci -lt $e.Fields.Length) {
                                            $cv = $e.Fields[$ci].Trim()
                                            if (-not [string]::IsNullOrWhiteSpace($cv) -and $ctxParts.Count -lt 4) {
                                                $ctxParts.Add("$($headers[$ci]): $cv")
                                            }
                                        }
                                    }
                                    $outlierRows.Add([PSCustomObject]@{
                                        Column     = $cs.Name
                                        Value      = $e.Val
                                        Average    = [math]::Round($avgVal, 1)
                                        LineNumber = $e.LineNumber
                                        Context    = ($ctxParts.ToArray() -join '  |  ')
                                    })
                                }
                            }
                        }
                    }
                }

                if ($minVal -lt 0 -and $cs.Name -match '(?i)(amount|price|cost|total|qty|quantity|count|latency|duration|size|bytes|age)') {
                    $negCount = @($entries | Where-Object { $_.Val -lt 0 }).Count
                    $anomalies.Add([PSCustomObject]@{ Severity = 'WARN'; Category = 'Negative Values'; Detail = "'$($cs.Name)' has $negCount negative value(s) (lowest: $minVal)" })
                }
                if ($outlierCount -gt 0) {
                    $anomalies.Add([PSCustomObject]@{ Severity = 'WARN'; Category = 'Unusual Spike'; Detail = "'$($cs.Name)' has $outlierCount extreme value(s) (max: $maxVal vs average: $([math]::Round($avgVal, 1)))" })
                }
            }
        } elseif (($cs.DateCount / $cs.NonEmpty) -ge 0.8) {
            $inferredType = 'DateTime'
        }

        $missingPct = if ($dataRowCount -gt 0) { [math]::Round(($cs.Missing / $dataRowCount) * 100.0, 1) } else { 0.0 }
        if ($cs.Name -match '(?i)(^id$|_id$|\bid$)' -and $cs.UniqueSet.Count -lt $cs.NonEmpty) {
            $dupIds = $cs.NonEmpty - $cs.UniqueSet.Count
            $anomalies.Add([PSCustomObject]@{ Severity = 'WARN'; Category = 'Duplicate IDs'; Detail = "'$($cs.Name)' has $dupIds duplicate ID(s)" })
        }

        $colSummaries.Add([PSCustomObject]@{
            Name = $cs.Name; Type = $inferredType; Missing = $cs.Missing; MissingPct = $missingPct
            Unique = $cs.UniqueSet.Count; Min = $minVal; Max = $maxVal
            Avg = if ($null -ne $avgVal) { [math]::Round($avgVal, 2) } else { $null }
            ErrorHits = $cs.ErrorHits; OutlierCount = $outlierCount
        })
    }

    # Build top grouped entity breakdowns (only for entities that actually appeared in error rows)
    $entityBreakdowns = New-Object 'System.Collections.Generic.List[object]'
    foreach ($ec in $entityColIndices) {
        $colName = $headers[$ec]
        $m = $entityErrorMaps[$colName]
        if ($m.Count -gt 0 -and $entityBreakdowns.Count -lt 3) {
            $entityBreakdowns.Add([PSCustomObject]@{
                Column = $colName
                Items  = (Get-TopCounts -Map $m -Limit 5)
            })
        }
    }

    return [PSCustomObject]@{
        Headers           = $headers
        RowCount          = $dataRowCount
        Columns           = $colSummaries.ToArray()
        EmptyColumns      = $emptyColumns.ToArray()
        MalformedRows     = $malformedRows.ToArray()
        ErrorRows         = $errorRows.ToArray()
        DuplicateRows     = $duplicateRowCount
        Anomalies         = $anomalies.ToArray()
        ErrorReasonCounts = (Get-TopCounts -Map $errorReasonMap -Limit $TopN)
        EntityBreakdowns  = $entityBreakdowns.ToArray()
        OutlierRows       = $outlierRows.ToArray()
        Records           = $records.ToArray()
    }
}

# =============================================================================
# 4. ANALYZER & PLAIN-ENGLISH SUMMARY GENERATOR
# =============================================================================

function Invoke-LogAnalysis {
    param([string[]]$Lines, [string]$DetectedFormat, [string]$SourceLabel, [long]$TotalBytes, [int]$TopN, [string]$LevelFilter, [string]$SearchPattern)
    $records = @(); $csvData = $null; $jsonParseErrors = @(); $accessUnparsed = 0

    switch ($DetectedFormat) {
        'AppLog'    { $records = @(Parse-AppLog -Lines $Lines -SourceName $SourceLabel) }
        'Json'      { $res = Parse-JsonLog -Lines $Lines -SourceName $SourceLabel; $records = @($res.Records); $jsonParseErrors = @($res.ParseErrors) }
        'AccessLog' { $res = Parse-AccessLog -Lines $Lines -SourceName $SourceLabel; $records = @($res.Records); $accessUnparsed = $res.UnparsedCount }
        'Csv'       { $csvData = Parse-DelimitedFile -Lines $Lines -Delimiter ',' -SourceName $SourceLabel -TopN $TopN; $records = @($csvData.Records) }
        'Tsv'       { $csvData = Parse-DelimitedFile -Lines $Lines -Delimiter "`t" -SourceName $SourceLabel -TopN $TopN; $records = @($csvData.Records) }
    }

    $totalParsed = $records.Count
    if (-not [string]::IsNullOrWhiteSpace($SearchPattern)) {
        $records = @($records | Where-Object { ($_.Raw -match $SearchPattern) -or ($_.Message -match $SearchPattern) })
    }
    if ($LevelFilter -ne 'All') {
        $records = @($records | Where-Object { Test-LevelPassesFilter -Level $_.Level -Filter $LevelFilter })
    }

    $levelCounts = [ordered]@{ FATAL = 0; ERROR = 0; WARN = 0; INFO = 0; DEBUG = 0; OTHER = 0 }
    $sigMap = @{}
    $sampleErrors = New-Object 'System.Collections.Generic.List[object]'
    $timestamps = New-Object 'System.Collections.Generic.List[datetime]'
    $errorTimestamps = New-Object 'System.Collections.Generic.List[datetime]'
    $statusClassCounts = [ordered]@{ '2xx' = 0; '3xx' = 0; '4xx' = 0; '5xx' = 0 }
    $statusCodeCounts = @{}; $failingEndpoints = @{}; $ipCounts = @{}; $ipErrorCounts = @{}; $componentErrorCounts = @{}

    foreach ($rec in $records) {
        if ($levelCounts.Contains($rec.Level)) { $levelCounts[$rec.Level]++ } else { $levelCounts['OTHER']++ }
        if ($null -ne $rec.Timestamp) {
            $timestamps.Add($rec.Timestamp)
            if ($rec.Level -eq 'ERROR' -or $rec.Level -eq 'FATAL') { $errorTimestamps.Add($rec.Timestamp) }
        }
        if ($DetectedFormat -eq 'AccessLog') {
            $sc = $rec.StatusClass
            if ($statusClassCounts.Contains($sc)) { $statusClassCounts[$sc]++ }
            Add-Count -Map $statusCodeCounts -Key ([string]$rec.Status)
            Add-Count -Map $ipCounts -Key $rec.Ip
            if ($rec.Status -ge 400) {
                Add-Count -Map $ipErrorCounts -Key $rec.Ip
                Add-Count -Map $failingEndpoints -Key "$($rec.Status) $($rec.Endpoint)"
            }
        }
        if ($rec.Level -eq 'FATAL' -or $rec.Level -eq 'ERROR') {
            if (-not [string]::IsNullOrWhiteSpace($rec.Component)) { Add-Count -Map $componentErrorCounts -Key $rec.Component }
            $sig = Get-ErrorSignature $rec.Message
            if ($sigMap.ContainsKey($sig)) {
                $entry = $sigMap[$sig]; $entry.Count++
                if ($null -ne $rec.Timestamp) {
                    if ($null -eq $entry.FirstSeen -or $rec.Timestamp -lt $entry.FirstSeen) { $entry.FirstSeen = $rec.Timestamp }
                    if ($null -eq $entry.LastSeen -or $rec.Timestamp -gt $entry.LastSeen) { $entry.LastSeen = $rec.Timestamp }
                }
            } else {
                $sigMap[$sig] = [PSCustomObject]@{
                    Signature = $sig; Level = $rec.Level; Count = 1; FirstLine = $rec.LineNumber
                    FirstSeen = $rec.Timestamp; LastSeen = $rec.Timestamp; SampleMsg = $rec.Message
                    HasTrace = ($rec.Details.Count -gt 0)
                }
            }
            if ($sampleErrors.Count -lt $TopN) { $sampleErrors.Add($rec) }
        }
    }

    $topPatterns = @($sigMap.Values | Sort-Object -Property Count -Descending | Select-Object -First $TopN)
    $minTime = $null; $maxTime = $null; $durationText = 'N/A'; $timeline = @(); $spikes = @()

    if ($timestamps.Count -ge 2) {
        $sortedTs = $timestamps.ToArray(); [Array]::Sort($sortedTs)
        $minTime = $sortedTs[0]; $maxTime = $sortedTs[$sortedTs.Length - 1]
        $span = $maxTime - $minTime; $durationText = Format-Duration $span
        if ($span.TotalSeconds -gt 0) {
            $bucketCount = 8; $bucketSecs = $span.TotalSeconds / $bucketCount; $buckets = @()
            for ($b = 0; $b -lt $bucketCount; $b++) {
                $bStart = $minTime.AddSeconds($b * $bucketSecs)
                $buckets += [PSCustomObject]@{ Label = $bStart.ToString('HH:mm'); Start = $bStart; Total = 0; Errors = 0; IsSpike = $false }
            }
            foreach ($t in $sortedTs) {
                $idx = [int][math]::Floor(($t - $minTime).TotalSeconds / $bucketSecs)
                if ($idx -ge $bucketCount) { $idx = $bucketCount - 1 }; if ($idx -lt 0) { $idx = 0 }
                $buckets[$idx].Total++
            }
            foreach ($et in $errorTimestamps) {
                $idx = [int][math]::Floor(($et - $minTime).TotalSeconds / $bucketSecs)
                if ($idx -ge $bucketCount) { $idx = $bucketCount - 1 }; if ($idx -lt 0) { $idx = 0 }
                $buckets[$idx].Errors++
            }
            $avgErr = if ($errorTimestamps.Count -gt 0) { $errorTimestamps.Count / [double]$bucketCount } else { 0.0 }
            foreach ($b in $buckets) {
                if ($b.Errors -ge 3 -and $b.Errors -ge ($avgErr * 2.0)) { $b.IsSpike = $true; $spikes += $b }
            }
            $timeline = $buckets
        }
    } elseif ($timestamps.Count -eq 1) {
        $minTime = $timestamps[0]; $maxTime = $timestamps[0]; $durationText = 'single timestamp'
    }

    $errorTotal = $levelCounts['FATAL'] + $levelCounts['ERROR']
    $warnTotal = $levelCounts['WARN']
    $errRate = if ($records.Count -gt 0) { [math]::Round(($errorTotal / $records.Count) * 100.0, 1) } else { 0.0 }
    $health = 'OK'; $healthReason = 'Looks clean - no errors or major issues found.'

    if ($DetectedFormat -eq 'Csv' -or $DetectedFormat -eq 'Tsv') {
        $errRowsCnt = @($csvData.ErrorRows).Count
        $malCnt = @($csvData.MalformedRows).Count
        $anomCnt = @($csvData.Anomalies).Count
        if ($errRowsCnt -gt 0 -or $malCnt -gt 0) {
            $health = 'CRITICAL'
            $healthReason = "$errRowsCnt of $($csvData.RowCount) rows ($errRate%) contain errors or failures."
        } elseif ($anomCnt -gt 0) {
            $health = 'WARN'
            $healthReason = "No error rows, but $anomCnt data warning(s) were spotted."
        }
    } else {
        if ($levelCounts['FATAL'] -gt 0 -or $errorTotal -gt 0) {
            $health = if ($levelCounts['FATAL'] -gt 0 -or $errRate -ge 5.0 -or $errorTotal -ge 10) { 'CRITICAL' } else { 'WARN' }
            $healthReason = "$errorTotal error(s) ($errRate% of entries) and $warnTotal warning(s) found."
        } elseif ($warnTotal -gt 0) {
            $health = 'WARN'; $healthReason = "No errors, but $warnTotal warning(s) found."
        }
    }

    $topFailingEndpoints = @($failingEndpoints.GetEnumerator() | Sort-Object -Property Value -Descending | Select-Object -First $TopN | ForEach-Object { [PSCustomObject]@{ Endpoint = $_.Key; Count = $_.Value } })
    $topIps = @($ipCounts.GetEnumerator() | Sort-Object -Property Value -Descending | Select-Object -First $TopN | ForEach-Object {
        $ec = if ($ipErrorCounts.ContainsKey($_.Key)) { $ipErrorCounts[$_.Key] } else { 0 }
        $rate = if ($_.Value -gt 0) { [math]::Round(($ec / $_.Value) * 100.0, 1) } else { 0.0 }
        [PSCustomObject]@{ Ip = $_.Key; Requests = $_.Value; Errors = $ec; ErrorPct = $rate }
    })
    $topComponents = @($componentErrorCounts.GetEnumerator() | Sort-Object -Property Value -Descending | Select-Object -First $TopN | ForEach-Object { [PSCustomObject]@{ Component = $_.Key; Errors = $_.Value } })

    # Build plain-English "TL;DR" takeaways
    $takeaways = New-Object 'System.Collections.Generic.List[string]'
    if ($DetectedFormat -eq 'Csv' -or $DetectedFormat -eq 'Tsv') {
        $errCnt = @($csvData.ErrorRows).Count
        if ($errCnt -gt 0) {
            $takeaways.Add("$errCnt out of $($csvData.RowCount) rows ($errRate%) are errors or failures.")
            if (@($csvData.ErrorReasonCounts).Count -gt 0) {
                $topR = $csvData.ErrorReasonCounts[0]
                $takeaways.Add("Most common issue: $($topR.Name) ($($topR.Count) times).")
            }
            if (@($csvData.ErrorReasonCounts).Count -gt 1) {
                $secondR = $csvData.ErrorReasonCounts[1]
                $takeaways.Add("Next most common: $($secondR.Name) ($($secondR.Count) times).")
            }
            foreach ($eb in $csvData.EntityBreakdowns) {
                if (@($eb.Items).Count -gt 0) {
                    $topEnt = $eb.Items[0]
                    $takeaways.Add("Most affected $($eb.Column): '$($topEnt.Name)' ($($topEnt.Count) error rows).")
                    break
                }
            }
        } else {
            $takeaways.Add("No error or failure rows were found across $($csvData.RowCount) rows.")
        }
        if (@($csvData.OutlierRows).Count -gt 0) {
            $o = $csvData.OutlierRows[0]
            $takeaways.Add("Biggest unusual value: $($o.Column) jumped to $($o.Value) on Line $($o.LineNumber) (normal average is $($o.Average)).")
        }
        if (@($csvData.MalformedRows).Count -gt 0) {
            $takeaways.Add("$($csvData.MalformedRows.Count) row(s) are broken/malformed (wrong number of columns).")
        }
    } elseif ($DetectedFormat -eq 'AccessLog') {
        $c5 = $statusClassCounts['5xx']; $c4 = $statusClassCounts['4xx']
        $takeaways.Add("Scanned $($records.Count) web requests: $c5 server errors (5xx) and $c4 client errors (4xx).")
        if ($topFailingEndpoints.Count -gt 0) {
            $takeaways.Add("Most failing URL: $($topFailingEndpoints[0].Endpoint) ($($topFailingEndpoints[0].Count) times).")
        }
        $badIps = @($topIps | Where-Object { $_.Errors -gt 0 } | Sort-Object -Property Errors -Descending)
        if ($badIps.Count -gt 0) {
            $takeaways.Add("IP with the most errors: $($badIps[0].Ip) ($($badIps[0].Errors) errors out of $($badIps[0].Requests) requests).")
        }
    } else {
        if ($errorTotal -gt 0) {
            $takeaways.Add("Found $errorTotal error(s) ($errRate%) and $warnTotal warning(s) out of $($records.Count) log entries.")
            if ($topPatterns.Count -gt 0) {
                $takeaways.Add("Most frequent error ($($topPatterns[0].Count)x): $($topPatterns[0].Signature)")
            }
            if ($topComponents.Count -gt 0) {
                $takeaways.Add("Noisiest component/service: '$($topComponents[0].Component)' ($($topComponents[0].Errors) errors).")
            }
        } else {
            $takeaways.Add("No errors found across $($records.Count) log entries ($warnTotal warnings).")
        }
    }

    if ($spikes.Count -gt 0) {
        $spikeLabels = (@($spikes | ForEach-Object { $_.Label }) -join ', ')
        $spikeErrSum = 0; foreach ($sp in $spikes) { $spikeErrSum += $sp.Errors }
        $takeaways.Add("Errors spiked around $spikeLabels ($spikeErrSum errors concentrated in those windows).")
    }
    if ($null -ne $csvData -and @($csvData.EmptyColumns).Count -gt 0) {
        $takeaways.Add("Note: $(@($csvData.EmptyColumns).Count) completely empty column(s) were hidden to keep this summary readable.")
    }

    return [PSCustomObject]@{
        Source = $SourceLabel; Format = $DetectedFormat; FileSizeBytes = $TotalBytes; FileSizeFormatted = Format-FileSize $TotalBytes
        TotalLines = $Lines.Length; TotalParsed = $totalParsed; MatchedRecords = $records.Count
        Health = $health; HealthReason = $healthReason; Takeaways = $takeaways.ToArray()
        TimeStart = if ($null -ne $minTime) { $minTime.ToString('yyyy-MM-dd HH:mm') } else { $null }
        TimeEnd   = if ($null -ne $maxTime) { $maxTime.ToString('yyyy-MM-dd HH:mm') } else { $null }
        Duration = $durationText; LevelCounts = $levelCounts; ErrorTotal = $errorTotal; WarnTotal = $warnTotal
        TopErrorPatterns = $topPatterns; TopErrorComponents = $topComponents; SampleErrors = $sampleErrors.ToArray()
        Timeline = $timeline; Spikes = $spikes; JsonParseErrors = $jsonParseErrors
        AccessLog = if ($DetectedFormat -eq 'AccessLog') {
            [PSCustomObject]@{ StatusClasses = $statusClassCounts; StatusCodes = $statusCodeCounts; FailingEndpoints = $topFailingEndpoints; TopIps = $topIps; UnparsedCount = $accessUnparsed }
        } else { $null }
        Tabular = $csvData
    }
}

function Write-TerminalReport {
    param([object]$Report)
    $line = '=' * 76
    Write-ReportLine $line DarkCyan
    Write-ReportLine ("  LOGLENS SUMMARY  |  " + $Report.Source) White
    Write-ReportLine $line DarkCyan

    $statusTag = 'ALL GOOD'
    $healthColor = [ConsoleColor]::Green
    if ($Report.Health -eq 'WARN') { $statusTag = 'HEADS UP'; $healthColor = [ConsoleColor]::Yellow }
    elseif ($Report.Health -eq 'CRITICAL') { $statusTag = 'NEEDS ATTENTION'; $healthColor = [ConsoleColor]::Red }

    Write-ReportLine ("  Status : [$statusTag] " + $Report.HealthReason) $healthColor
    $timePart = if ($null -ne $Report.TimeStart) { "  |  " + $Report.TimeStart + " -> " + $Report.TimeEnd + " (" + $Report.Duration + ")" } else { '' }
    Write-ReportLine ("  File   : " + $Report.Format + " (" + $Report.FileSizeFormatted + ")  |  " + $Report.MatchedRecords + " records" + $timePart) Gray

    # 1. Plain-English TL;DR
    Write-SectionHeader 'IN PLAIN ENGLISH'
    foreach ($bullet in $Report.Takeaways) {
        $c = [ConsoleColor]::White
        if ($bullet -match '^Note:') { $c = [ConsoleColor]::DarkGray }
        elseif ($bullet -match 'spiked|Biggest unusual|broken/malformed') { $c = [ConsoleColor]::Yellow }
        Write-ReportLine ("  * $bullet") $c
    }

    # 2. Format-specific digestible breakdown
    if ($Report.Format -eq 'Csv' -or $Report.Format -eq 'Tsv') {
        $tab = $Report.Tabular

        if (@($tab.ErrorReasonCounts).Count -gt 0) {
            Write-SectionHeader 'WHAT WENT WRONG (Grouped)'
            foreach ($er in $tab.ErrorReasonCounts) {
                Write-ReportLine ('  {0,5}x  {1}' -f $er.Count, $er.Name) Red
            }
        }

        if (@($tab.EntityBreakdowns).Count -gt 0) {
            Write-SectionHeader 'WHO / WHAT WAS AFFECTED (In Error Rows)'
            foreach ($eb in $tab.EntityBreakdowns) {
                Write-ReportLine ("  By $($eb.Column):") Yellow
                foreach ($item in $eb.Items) {
                    Write-ReportLine ('    {0,5}x  {1}' -f $item.Count, $item.Name) White
                }
            }
        }

        if (@($tab.OutlierRows).Count -gt 0) {
            Write-SectionHeader 'BIGGEST UNUSUAL VALUES (Outliers)'
            foreach ($o in $tab.OutlierRows) {
                Write-ReportLine ("  * $($o.Column) = $($o.Value)  (average is $($o.Average))  [Line $($o.LineNumber)]") Yellow
                if ($o.Context) { Write-ReportLine ("      $($o.Context)") DarkGray }
            }
        }

        $otherAnoms = @($tab.Anomalies | Where-Object { $_.Category -ne 'Unusual Spike' })
        if ($otherAnoms.Count -gt 0) {
            Write-SectionHeader 'OTHER DATA ISSUES'
            foreach ($a in $otherAnoms) {
                $c = if ($a.Severity -eq 'ERROR') { [ConsoleColor]::Red } else { [ConsoleColor]::Yellow }
                Write-ReportLine ("  * [$($a.Category)] $($a.Detail)") $c
            }
        }

        if ($Detailed) {
            Write-SectionHeader ("COLUMN DETAILS (" + $tab.RowCount + " rows, " + @($tab.Columns).Count + " populated columns)")
            Write-ReportLine ('  {0,-20} {1,-9} {2,8} {3,8} {4,10} {5,10} {6,10}' -f 'Column', 'Type', 'Missing', 'Unique', 'Min', 'Avg', 'Max') White
            Write-ReportLine ('  ' + ('-' * 74)) DarkGray
            foreach ($col in $tab.Columns) {
                $nameShort = if ($col.Name.Length -gt 20) { $col.Name.Substring(0, 17) + '...' } else { $col.Name }
                $minStr = if ($null -ne $col.Min) { [string][math]::Round($col.Min, 2) } else { '-' }
                $avgStr = if ($null -ne $col.Avg) { [string]$col.Avg } else { '-' }
                $maxStr = if ($null -ne $col.Max) { [string][math]::Round($col.Max, 2) } else { '-' }
                Write-ReportLine ('  {0,-20} {1,-9} {2,8} {3,8} {4,10} {5,10} {6,10}' -f $nameShort, $col.Type, "$($col.MissingPct)%", $col.Unique, $minStr, $avgStr, $maxStr) Gray
            }
        }

        if (@($tab.ErrorRows).Count -gt 0) {
            $sampleLim = if ($Detailed) { $Top } else { 5 }
            Write-SectionHeader ("SAMPLE ERROR ROWS (Showing up to $sampleLim of " + @($tab.ErrorRows).Count + ")")
            foreach ($er in @($tab.ErrorRows | Select-Object -First $sampleLim)) {
                Write-ReportLine ("  Line {0,-5} {1}" -f $er.LineNumber, $er.Reason) Red
                if ($er.Summary) { Write-ReportLine ("             $($er.Summary)") DarkGray }
            }
        }
    } elseif ($Report.Format -eq 'AccessLog') {
        $acc = $Report.AccessLog
        Write-SectionHeader 'HTTP STATUS BREAKDOWN'
        $maxClass = 1
        foreach ($v in $acc.StatusClasses.Values) { if ($v -gt $maxClass) { $maxClass = $v } }
        foreach ($k in $acc.StatusClasses.Keys) {
            $cnt = $acc.StatusClasses[$k]
            $pct = if ($Report.MatchedRecords -gt 0) { [math]::Round(($cnt / $Report.MatchedRecords) * 100.0, 1) } else { 0.0 }
            $bar = New-AsciiBar -Value $cnt -MaxValue $maxClass -Width 24
            $c = [ConsoleColor]::Green
            if ($k -eq '3xx') { $c = [ConsoleColor]::Cyan } elseif ($k -eq '4xx') { $c = [ConsoleColor]::Yellow } elseif ($k -eq '5xx') { $c = [ConsoleColor]::Red }
            Write-ReportLine ('  {0,-5} {1,6} ({2,5}%)  [{3}]' -f $k, $cnt, $pct, $bar) $c
        }
        if (@($acc.FailingEndpoints).Count -gt 0) {
            Write-SectionHeader 'TOP FAILING URLs'
            foreach ($ep in $acc.FailingEndpoints) {
                $c = if ($ep.Endpoint.StartsWith('5')) { [ConsoleColor]::Red } else { [ConsoleColor]::Yellow }
                Write-ReportLine ('  {0,5}x  {1}' -f $ep.Count, $ep.Endpoint) $c
            }
        }
    } else {
        Write-SectionHeader 'SEVERITY BREAKDOWN'
        $maxLvl = 1
        foreach ($v in $Report.LevelCounts.Values) { if ($v -gt $maxLvl) { $maxLvl = $v } }
        foreach ($k in $Report.LevelCounts.Keys) {
            $cnt = $Report.LevelCounts[$k]
            if ($cnt -eq 0 -and ($k -eq 'OTHER' -or $k -eq 'DEBUG')) { continue }
            $pct = if ($Report.MatchedRecords -gt 0) { [math]::Round(($cnt / $Report.MatchedRecords) * 100.0, 1) } else { 0.0 }
            $bar = New-AsciiBar -Value $cnt -MaxValue $maxLvl -Width 24
            $c = [ConsoleColor]::Gray
            switch ($k) { 'FATAL' { $c = [ConsoleColor]::Magenta } 'ERROR' { $c = [ConsoleColor]::Red } 'WARN' { $c = [ConsoleColor]::Yellow } 'INFO' { $c = [ConsoleColor]::Green } 'DEBUG' { $c = [ConsoleColor]::DarkGray } }
            Write-ReportLine ('  {0,-6} {1,6} ({2,5}%)  [{3}]' -f $k, $cnt, $pct, $bar) $c
        }
        if (@($Report.TopErrorPatterns).Count -gt 0) {
            Write-SectionHeader 'TOP ERRORS (Grouped)'
            $rank = 0
            foreach ($p in $Report.TopErrorPatterns) {
                $rank++
                $traceTag = if ($p.HasTrace) { ' [+stack trace]' } else { '' }
                $c = if ($p.Level -eq 'FATAL') { [ConsoleColor]::Magenta } else { [ConsoleColor]::Red }
                Write-ReportLine ('  {0,2}. [{1,4}x] {2}{3}' -f $rank, $p.Count, $p.Signature, $traceTag) $c
                $sampleShort = if ($p.SampleMsg.Length -gt 75) { $p.SampleMsg.Substring(0, 72) + '...' } else { $p.SampleMsg }
                Write-ReportLine ('      Line {0}  |  {1}' -f $p.FirstLine, $sampleShort) DarkGray
            }
        }
    }

    # 3. Timeline (hide completely empty time buckets only if there are any active ones; show full timeline cleanly)
    if (@($Report.Timeline).Count -gt 0) {
        Write-SectionHeader 'WHEN ACTIVITY & ERRORS HAPPENED'
        $maxBucket = 1
        foreach ($b in $Report.Timeline) { if ($b.Total -gt $maxBucket) { $maxBucket = $b.Total } }
        foreach ($b in $Report.Timeline) {
            $bar = New-AsciiBar -Value $b.Total -MaxValue $maxBucket -Width 22
            $flag = if ($b.IsSpike) { '  <-- ERROR SPIKE!' } else { '' }
            $c = if ($b.IsSpike) { [ConsoleColor]::Red } elseif ($b.Errors -gt 0) { [ConsoleColor]::Yellow } else { [ConsoleColor]::DarkGray }
            Write-ReportLine ('  {0}  [{1}]  {2,4} events  |  {3,3} errors{4}' -f $b.Label, $bar, $b.Total, $b.Errors, $flag) $c
        }
    }

    Write-ReportLine ''
    if (-not $Detailed -and ($Report.Format -eq 'Csv' -or $Report.Format -eq 'Tsv')) {
        Write-ReportLine '  Tip: Run with -Detailed for the full column table, or -OutHtml report.html for a browser view.' DarkGray
    }
    Write-ReportLine $line DarkCyan
}

function Export-HtmlReport {
    param([object]$Report, [string]$OutPath)
    $badgeClass = if ($Report.Health -eq 'CRITICAL') { 'crit' } elseif ($Report.Health -eq 'WARN') { 'warn' } else { 'ok' }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><title>LogLens - ' + (ConvertTo-HtmlEncoded $Report.Source) + '</title>')
    [void]$sb.AppendLine('<style>body{font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif;background:#0f172a;color:#e2e8f0;margin:0;padding:24px;line-height:1.5}.wrap{max-width:980px;margin:0 auto}.card{background:#1e293b;border:1px solid #334155;border-radius:10px;padding:18px 22px;margin-bottom:16px}h1{margin:0 0 8px 0;font-size:21px;color:#f8fafc}h2{margin:0 0 10px 0;font-size:14px;text-transform:uppercase;letter-spacing:.06em;color:#38bdf8}.badge{display:inline-block;padding:3px 10px;border-radius:999px;font-weight:700;font-size:12px;margin-right:8px}.ok{background:#065f46;color:#a7f3d0}.warn{background:#78350f;color:#fde68a}.crit{background:#7f1d1d;color:#fecaca}ul{margin:6px 0 0 0;padding-left:20px}li{margin-bottom:6px}table{width:100%;border-collapse:collapse;font-size:13px}th,td{text-align:left;padding:7px 10px;border-bottom:1px solid #334155}th{color:#94a3b8}code{font-family:Consolas,monospace;background:#0f172a;padding:2px 5px;border-radius:4px;font-size:12px}.err{color:#f87171}.wrn{color:#fbbf24}</style></head><body><div class="wrap">')
    [void]$sb.AppendLine('<div class="card"><h1>LogLens Summary: ' + (ConvertTo-HtmlEncoded $Report.Source) + '</h1><div><span class="badge ' + $badgeClass + '">' + $Report.Health + '</span>' + (ConvertTo-HtmlEncoded $Report.HealthReason) + '</div></div>')
    [void]$sb.AppendLine('<div class="card"><h2>In Plain English</h2><ul>')
    foreach ($t in $Report.Takeaways) { [void]$sb.AppendLine('<li>' + (ConvertTo-HtmlEncoded $t) + '</li>') }
    [void]$sb.AppendLine('</ul></div>')
    if ($Report.Format -eq 'Csv' -or $Report.Format -eq 'Tsv') {
        $tab = $Report.Tabular
        if (@($tab.ErrorReasonCounts).Count -gt 0) {
            [void]$sb.AppendLine('<div class="card"><h2>What Went Wrong (Grouped)</h2><table><tr><th>Count</th><th>Error / Reason</th></tr>')
            foreach ($er in $tab.ErrorReasonCounts) { [void]$sb.AppendLine('<tr><td class="err"><b>' + $er.Count + 'x</b></td><td>' + (ConvertTo-HtmlEncoded $er.Name) + '</td></tr>') }
            [void]$sb.AppendLine('</table></div>')
        }
        if (@($tab.OutlierRows).Count -gt 0) {
            [void]$sb.AppendLine('<div class="card"><h2>Biggest Unusual Values</h2><table><tr><th>Column</th><th>Value</th><th>Average</th><th>Line</th><th>Context</th></tr>')
            foreach ($o in $tab.OutlierRows) { [void]$sb.AppendLine('<tr><td>' + (ConvertTo-HtmlEncoded $o.Column) + '</td><td class="wrn"><b>' + $o.Value + '</b></td><td>' + $o.Average + '</td><td>L' + $o.LineNumber + '</td><td>' + (ConvertTo-HtmlEncoded $o.Context) + '</td></tr>') }
            [void]$sb.AppendLine('</table></div>')
        }
    } elseif (@($Report.TopErrorPatterns).Count -gt 0) {
        [void]$sb.AppendLine('<div class="card"><h2>Top Errors (Grouped)</h2><table><tr><th>Count</th><th>Level</th><th>Pattern</th><th>First Line</th></tr>')
        foreach ($p in $Report.TopErrorPatterns) { [void]$sb.AppendLine('<tr><td class="err"><b>' + $p.Count + 'x</b></td><td>' + $p.Level + '</td><td><code>' + (ConvertTo-HtmlEncoded $p.Signature) + '</code></td><td>L' + $p.FirstLine + '</td></tr>') }
        [void]$sb.AppendLine('</table></div>')
    }
    [void]$sb.AppendLine('</div></body></html>')
    [System.IO.File]::WriteAllText($OutPath, $sb.ToString(), $script:Utf8NoBom)
}

# =============================================================================
# 5. STARTUP: LOG FOLDER, ROTATION & SINGLE-RUN LOCK
# =============================================================================
try {
    $logDir = Split-Path -Path $Config.LogPath -Parent
    if ($logDir -and -not (Test-Path -LiteralPath $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
} catch {
    $Config.LogPath = Join-Path ([System.IO.Path]::GetTempPath()) ($Config.ScriptName + '.log')
}
Rotate-LogIfNeeded -LogFile $Config.LogPath -MaxMB $Config.MaxLogSizeMB

$mutex = $null; $hasLock = $false
try {
    try { $mutex = New-Object System.Threading.Mutex($false, "Global\$($Config.ScriptName)") }
    catch { $mutex = New-Object System.Threading.Mutex($false, "Local\$($Config.ScriptName)") }
    try { $hasLock = $mutex.WaitOne(0, $false) } catch [System.Threading.AbandonedMutexException] { $hasLock = $true }
} catch { $hasLock = $true }

if (-not $hasLock) {
    Write-Log "[WARNING] SKIPPED | Reason=AnotherInstanceAlreadyRunning" Yellow
    if ($null -ne $mutex) { $mutex.Dispose() }
    exit 4
}

# =============================================================================
# 6. MAIN WORKFLOW
# =============================================================================
try {
    $mode = if ($CheckOnly) { 'CHECK ONLY' } else { 'RUN' }
    Write-Log "[INFO] === $($Config.ScriptName) STARTED ($mode) | Computer=$env:COMPUTERNAME ===" Cyan

    if (($null -eq $Path -or $Path.Length -eq 0) -and -not $Silent) {
        $prompted = Read-Host 'Enter or drag-and-drop a log/CSV file path to analyze'
        if (-not [string]::IsNullOrWhiteSpace($prompted)) { $Path = @($prompted.Trim().Trim('"')) }
    }

    if ($null -eq $Path -or $Path.Length -eq 0) {
        Write-Log '[ERROR] No input file path provided.' Red
        $script:ExitCode = 1
    } else {
        $resolvedPaths = New-Object 'System.Collections.Generic.List[string]'
        foreach ($p in $Path) {
            if ([string]::IsNullOrWhiteSpace($p)) { continue }
            $cleanP = $p.Trim().Trim('"')
            $foundPaths = @(Resolve-Path -Path $cleanP -ErrorAction SilentlyContinue)
            if ($foundPaths.Count -eq 0) { throw "File not found: $cleanP" }
            foreach ($m in $foundPaths) { if (-not $resolvedPaths.Contains($m.ProviderPath)) { $resolvedPaths.Add($m.ProviderPath) } }
        }

        $allReports = New-Object 'System.Collections.Generic.List[object]'
        $anyUnhealthy = $false

        foreach ($filePath in $resolvedPaths) {
            $fi = New-Object System.IO.FileInfo($filePath)
            $lines = @([System.IO.File]::ReadAllLines($filePath))
            $useFormat = if ($Format -eq 'Auto') { Resolve-InputFormat -SampleLines $lines -FileExtension $fi.Extension } else { $Format }
            $rep = Invoke-LogAnalysis -Lines $lines -DetectedFormat $useFormat -SourceLabel $fi.Name -TotalBytes $fi.Length -TopN $Top -LevelFilter $MinLevel -SearchPattern $Search
            $allReports.Add($rep)
            if ($rep.Health -ne 'OK') { $anyUnhealthy = $true }
            Write-TerminalReport -Report $rep
        }

        if (-not [string]::IsNullOrWhiteSpace($OutJson) -and $allReports.Count -gt 0) {
            $exportObj = if ($allReports.Count -eq 1) { $allReports[0] } else { $allReports.ToArray() }
            $jsonFull = if ([System.IO.Path]::IsPathRooted($OutJson)) { $OutJson } else { Join-Path $PWD.ProviderPath $OutJson }
            [System.IO.File]::WriteAllText($jsonFull, ($exportObj | ConvertTo-Json -Depth 6), $script:Utf8NoBom)
            Write-Log "[SUCCESS] Saved JSON report to: $jsonFull" Green
        }

        if (-not [string]::IsNullOrWhiteSpace($OutHtml) -and $allReports.Count -gt 0) {
            $htmlFull = if ([System.IO.Path]::IsPathRooted($OutHtml)) { $OutHtml } else { Join-Path $PWD.ProviderPath $OutHtml }
            Export-HtmlReport -Report $allReports[0] -OutPath $htmlFull
            Write-Log "[SUCCESS] Saved HTML report to: $htmlFull" Green
        }

        if ($PassThru) {
            if ($allReports.Count -eq 1) { Write-Output $allReports[0] } else { Write-Output $allReports.ToArray() }
        }

        if ($CheckOnly -and $anyUnhealthy) {
            Write-Log '[WARNING] CHECK COMPLETED | Result=ISSUES_FOUND' Yellow
            $script:ExitCode = 1
        } else {
            Write-Log '[SUCCESS] COMPLETED | Result=OK' Green
            $script:ExitCode = 0
        }
    }
}
catch {
    Write-Log "[ERROR] FAILED | Message=$($_.Exception.Message)" Red
    $script:ExitCode = 1
}
finally {
    Write-Log "[INFO] === $($Config.ScriptName) ENDED | ExitCode=$($script:ExitCode) ===" Cyan
    if ($hasLock -and $null -ne $mutex) { try { $mutex.ReleaseMutex() } catch {} }
    if ($null -ne $mutex) { $mutex.Dispose() }
}

exit $script:ExitCode
