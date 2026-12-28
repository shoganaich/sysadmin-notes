#Requires -Version 5.1

<#
.SYNOPSIS
    Read-only viewer and SHA-256 chain verifier for the Service Desk Toolkit audit log.

.DESCRIPTION
    Displays recent entries from the monthly append-only JSONL audit log,
    verifies the SHA-256 hash chain for tampering, and supports keyword
    filtering. Deliberately provides no edit or delete actions.
#>

param([string]$Target = "")

$ErrorActionPreference = "Stop"

Import-Module (Join-Path $PSScriptRoot "..\lib\ServiceDeskToolkit.psm1") -DisableNameChecking
Reset-SdtHeaderState

$Filter = if ($Target) { $Target.Trim() } else { "" }
$AuditPath = Get-SdtAuditFilePath

while ($true) {
    Clear-Host
    Write-SdtHeader -Title "Audit Log (Append-Only / SHA-256 Hash-Chained)" -Banner
    $Check = Test-SdtAuditChain -AuditFilePath $AuditPath

    $StatusColor = switch ($Check.Status) {
        "OK"    { "Green" }
        "EMPTY" { "Yellow" }
        default { "Red" }
    }

    Write-SdtField -Label "File" -Value $AuditPath -Width 10 -Color "Gray"
    Write-SdtField -Label "Chain" -Value ("[{0}] {1}" -f $Check.Status, $Check.Details) -Width 10 -Color $StatusColor
    if ($Filter) {
        Write-SdtField -Label "Filter" -Value $Filter -Width 10 -Color "Yellow"
    }
    Write-Host ""

    $Entries = @()
    if (Test-Path -LiteralPath $AuditPath) {
        foreach ($Line in @(Get-Content -LiteralPath $AuditPath -Encoding UTF8 | Where-Object { $_ -and $_.Trim() })) {
            try { $Entries += ($Line | ConvertFrom-Json) } catch { $null = $_ }
        }
    }

    if ($Filter) {
        $Entries = @($Entries | Where-Object {
            ("$($_.user) $($_.action) $($_.target) $($_.outcome) $($_.details)").IndexOf($Filter, [System.StringComparison]::OrdinalIgnoreCase) -ge 0
        })
    }

    $Shown = @($Entries | Select-Object -Last 25)
    $W = Get-SdtDisplayWidth
    $DetW = [Math]::Max(20, $W - 76)

    if ($Shown.Count -eq 0) {
        Write-Host "  No audit entries matched." -ForegroundColor DarkGray
    }
    else {
        Write-Host ("  {0,4}  {1,-20}  {2,-18}  {3,-16}  {4,-8}  {5}" -f "Seq", "UTC Time", "Action", "Target", "Outcome", "Details") -ForegroundColor Cyan
        Write-SdtRule -Color "DarkGray" -Width $W

        foreach ($E in $Shown) {
            $Act = Format-SdtCell -Value $E.action -MaxWidth 18 -Default "-"
            $Tgt = Format-SdtCell -Value $E.target -MaxWidth 16 -Default "-"
            $Out = [string]$E.outcome
            $OutCol = if ($Out -match '(?i)fail|error|block|denied|tamper') { "Red" } elseif ($Out -match '(?i)warn|cancel') { "Yellow" } else { "Green" }
            $Det = Format-SdtCell -Value $E.details -MaxWidth $DetW -Default ""

            Write-Host ("  {0,4}  " -f $E.seq) -ForegroundColor DarkGray -NoNewline
            Write-Host ("{0,-20}  " -f $E.utc) -ForegroundColor Gray -NoNewline
            Write-Host ("{0,-18}  " -f $Act) -ForegroundColor Yellow -NoNewline
            Write-Host ("{0,-16}  " -f $Tgt) -ForegroundColor White -NoNewline
            Write-Host ("{0,-8}  " -f $Out) -ForegroundColor $OutCol -NoNewline
            Write-Host $Det -ForegroundColor DarkGray
        }
    }

    Write-Host ""
    Write-Host "  [/text] Filter   [/] Clear   [V] Re-verify chain   [Enter] Back" -ForegroundColor DarkGray
    Write-Host " Choice > " -ForegroundColor Cyan -NoNewline
    $Pick = $null
    try {
        if (-not [System.Console]::IsInputRedirected) { $Pick = [System.Console]::ReadLine() }
        else { $Pick = Read-Host }
    }
    catch { $Pick = Read-Host }
    if (-not $Pick -or -not $Pick.Trim()) { break }
    $Pick = $Pick.Trim()

    if ($Pick -eq "/") { $Filter = ""; continue }
    if ($Pick.StartsWith("/")) { $Filter = $Pick.Substring(1).Trim(); continue }
    if ($Pick -ieq "V") { continue }
    $Filter = $Pick
}

exit 0
