#Requires -Version 5.1
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$batPath = Join-Path $root 'LogLens.bat'
$samplesDir = Join-Path $root 'samples'

$passed = 0
$failed = 0

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if ($Condition) {
        Write-Host "  [PASS] $Message" -ForegroundColor Green
        $script:passed++
    } else {
        Write-Host "  [FAIL] $Message" -ForegroundColor Red
        $script:failed++
    }
}

$rawBat = [System.IO.File]::ReadAllText($batPath, [System.Text.Encoding]::UTF8)
$parts = $rawBat -split '(?m)^:: === POWERSHELL ===\r?$', 2
if ($parts.Count -lt 2) {
    Write-Host "  [FAIL] Missing ':: === POWERSHELL ===' marker in LogLens.bat" -ForegroundColor Red
    exit 1
}
$psCode = $parts[1]

# Write the embedded PowerShell section to a temp .ps1 for isolated test invocations
$tempScript = Join-Path ([System.IO.Path]::GetTempPath()) ("loglens_test_" + [Guid]::NewGuid().ToString('N') + '.ps1')
[System.IO.File]::WriteAllText($tempScript, $psCode, [System.Text.UTF8Encoding]::new($false))

try {
    Write-Host '=== 1. PowerShell 5.1 Compatibility & AST Check ===' -ForegroundColor Cyan
    $tokens = $null
    $parseErrors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($psCode, [ref]$tokens, [ref]$parseErrors)
    Assert-True ($parseErrors.Count -eq 0) "LogLens.bat PowerShell section parses with zero syntax errors"

    Assert-True ($psCode -notmatch '-AsHashtable') "Does not use PS 6+ ConvertFrom-Json -AsHashtable"
    Assert-True ($psCode -notmatch '`e\[') "Does not use PS 6+ backtick-e ANSI escape sequences"
    Assert-True ($psCode -notmatch '\bJoin-String\b') "Does not use PS 6+ Join-String"
    Assert-True ($psCode -notmatch '\bTest-Json\b') "Does not use PS 6+ Test-Json"
    Assert-True ($psCode -notmatch '-Parallel\b') "Does not use PS 7+ ForEach-Object -Parallel"

    $ps7AstNodes = @($ast.FindAll({
        param($node)
        $tName = $node.GetType().Name
        return ($tName -eq 'TernaryExpressionAst' -or $tName -eq 'PipelineChainAst')
    }, $true))
    Assert-True ($ps7AstNodes.Count -eq 0) "No PS 7+ Ternary or PipelineChain AST nodes found"

    $nullCoalesceTokens = @($tokens | Where-Object { $_.Text -eq '??' -or $_.Text -eq '??=' })
    Assert-True ($nullCoalesceTokens.Count -eq 0) "No PS 7+ null-coalescing (?? / ??=) operators found"

    Write-Host "`n=== 2. Application Log (app.log) ===" -ForegroundColor Cyan
    $appRep = & $tempScript (Join-Path $samplesDir 'app.log') -PassThru
    Assert-True ($appRep.Format -eq 'AppLog') "Auto-detected AppLog format"
    Assert-True ($appRep.Health -eq 'CRITICAL') "Health is CRITICAL due to FATAL and high error rate"
    Assert-True ($appRep.LevelCounts['FATAL'] -eq 1) "Found 1 FATAL entry"
    Assert-True ($appRep.LevelCounts['ERROR'] -eq 7) "Found 7 ERROR entries"
    Assert-True ($appRep.LevelCounts['WARN'] -eq 3) "Found 3 WARN entries"
    Assert-True ($appRep.TopErrorPatterns[0].Count -eq 5) "Deduplicated 5 DB connection timeouts into 1 top signature"
    Assert-True ($appRep.TopErrorPatterns[0].HasTrace -eq $true) "Attached multiline stack trace to timeout error"
    Assert-True (@($appRep.Spikes).Count -ge 1) "Detected error burst spike on timeline"

    Write-Host "`n=== 3. Structured JSONL Log (events.jsonl) ===" -ForegroundColor Cyan
    $jsonRep = & $tempScript (Join-Path $samplesDir 'events.jsonl') -PassThru
    Assert-True ($jsonRep.Format -eq 'Json') "Auto-detected Json format"
    Assert-True (@($jsonRep.JsonParseErrors).Count -eq 1) "Caught 1 malformed JSON line"
    Assert-True ($jsonRep.ErrorTotal -eq 5) "Found 5 total errors (4 error events + 1 malformed JSON line)"
    Assert-True ($jsonRep.TopErrorPatterns[0].Count -eq 3) "Deduplicated 3 upstream HTTP 503 errors across IPs/durations"

    Write-Host "`n=== 4. CSV Data File (orders.csv) ===" -ForegroundColor Cyan
    $csvRep = & $tempScript (Join-Path $samplesDir 'orders.csv') -PassThru
    Assert-True ($csvRep.Format -eq 'Csv') "Auto-detected Csv format"
    Assert-True ($csvRep.Health -eq 'CRITICAL') "CSV health is CRITICAL due to malformed/error rows"
    Assert-True (@($csvRep.Tabular.MalformedRows).Count -eq 1) "Caught 1 malformed row with wrong column count"
    Assert-True ($csvRep.Tabular.DuplicateRows -eq 1) "Caught 1 exact duplicate row"
    Assert-True (@($csvRep.Tabular.ErrorRows).Count -ge 2) "Caught error keyword rows (failed_payment, timeout_error)"
    $anomCats = @($csvRep.Tabular.Anomalies | ForEach-Object { $_.Category })
    Assert-True ($anomCats -contains 'Negative Values') "Flagged negative value in amount column"
    Assert-True ($anomCats -contains 'Numeric Outliers') "Flagged statistical outlier (99999.99) in amount column"
    Assert-True ($anomCats -contains 'Duplicate IDs') "Flagged duplicate order_id"

    Write-Host "`n=== 5. HTTP Access Log (access.log) ===" -ForegroundColor Cyan
    $accRep = & $tempScript (Join-Path $samplesDir 'access.log') -PassThru
    Assert-True ($accRep.Format -eq 'AccessLog') "Auto-detected AccessLog format"
    Assert-True ($accRep.AccessLog.StatusClasses['2xx'] -eq 3) "Counted 3 2xx responses"
    Assert-True ($accRep.AccessLog.StatusClasses['3xx'] -eq 1) "Counted 1 3xx response"
    Assert-True ($accRep.AccessLog.StatusClasses['4xx'] -eq 3) "Counted 3 4xx responses"
    Assert-True ($accRep.AccessLog.StatusClasses['5xx'] -eq 4) "Counted 4 5xx responses"
    Assert-True ($accRep.AccessLog.FailingEndpoints[0].Endpoint -eq '500 POST /api/v1/checkout') "Top failing endpoint is 500 POST /api/v1/checkout"

    Write-Host "`n=== 6. Filters and Exports ===" -ForegroundColor Cyan
    $filteredRep = & $tempScript (Join-Path $samplesDir 'app.log') -Search 'Stripe' -MinLevel Error -PassThru
    Assert-True ($filteredRep.MatchedRecords -eq 2) "Search + MinLevel filter narrowed to 2 Stripe errors"

    $tmpJson = Join-Path ([System.IO.Path]::GetTempPath()) 'loglens_test_out.json'
    $tmpHtml = Join-Path ([System.IO.Path]::GetTempPath()) 'loglens_test_out.html'
    try {
        $null = & $tempScript (Join-Path $samplesDir 'app.log') -OutJson $tmpJson -OutHtml $tmpHtml -PassThru
        Assert-True (Test-Path $tmpJson) "OutJson created report file"
        Assert-True (Test-Path $tmpHtml) "OutHtml created report file"
        $parsedJson = ([System.IO.File]::ReadAllText($tmpJson)) | ConvertFrom-Json
        Assert-True ($parsedJson.Format -eq 'AppLog') "Exported JSON is valid and contains report data"
        $htmlContent = [System.IO.File]::ReadAllText($tmpHtml)
        Assert-True ($htmlContent -match 'LogLens Report') "Exported HTML contains report markup"
    } finally {
        if (Test-Path $tmpJson) { Remove-Item $tmpJson -Force }
        if (Test-Path $tmpHtml) { Remove-Item $tmpHtml -Force }
    }

    Write-Host "`n=========================================" -ForegroundColor Cyan
    Write-Host "Results: $passed passed, $failed failed" -ForegroundColor $(if ($failed -eq 0) { 'Green' } else { 'Red' })
    if ($failed -gt 0) { exit 1 }
}
finally {
    if (Test-Path $tempScript) { Remove-Item $tempScript -Force -ErrorAction SilentlyContinue }
}
