#Requires -Version 5.1

<#
.SYNOPSIS
    Pulls recent Error and Critical events from a remote computer's Application and System logs.

.DESCRIPTION
    Quick read-only alternative to opening Event Viewer over RPC. Queries the
    remote computer's Application and System logs for Level 1 (Critical) and
    Level 2 (Error) events within the chosen lookback window (default 24 hours,
    up to 720 hours / 30 days) and prints the 15 newest entries.

.NOTES
    Read-only; requires event-log read permissions (typically local admin) on the target.
    Example: .\view-remote-events.ps1 -Target "PC042 48"
#>

param([string]$Target = "")

$ErrorActionPreference = "Stop"

Import-Module (Join-Path $PSScriptRoot "..\lib\ServiceDeskToolkit.psm1") -DisableNameChecking
Reset-SdtHeaderState

Write-SdtHeader -Title "Remote Event Log Errors"

$Hours = 24
$ComputerRaw = ""

if ($Target -and $Target.Trim()) {
    $Parts = @($Target.Trim() -split '\s+')
    $ComputerRaw = $Parts[0]
    if ($Parts.Count -ge 2) {
        $ParsedH = 0
        if ([int]::TryParse($Parts[1], [ref]$ParsedH) -and $ParsedH -ge 1 -and $ParsedH -le 720) {
            $Hours = $ParsedH
        }
    }
}
else {
    $ComputerRaw = Read-Host "Enter the computer name"
    if (-not $ComputerRaw -or -not $ComputerRaw.Trim()) {
        Write-Host ""
        Write-Host "Please enter a valid computer name." -ForegroundColor Yellow
        exit 1
    }
    $HoursInput = Read-Host "Hours back to check? [24]"
    $ParsedH = 0
    if ($HoursInput -and [int]::TryParse($HoursInput.Trim(), [ref]$ParsedH) -and $ParsedH -ge 1 -and $ParsedH -le 720) {
        $Hours = $ParsedH
    }
}

$ComputerName = Resolve-SdtComputerInput -Name $ComputerRaw
if (-not $ComputerName) {
    Write-Host ""
    Write-Host "Please enter a valid computer name." -ForegroundColor Yellow
    exit 1
}

Set-SdtLastTarget -Target $ComputerName -Kind "pc"
$StartTime = (Get-Date).AddHours(-$Hours)

Write-Host ""
Write-Host "Querying Application and System errors on $ComputerName (last $Hours hours)..." -ForegroundColor DarkGray

$Collected = New-Object System.Collections.Generic.List[object]
$ErrorsFound = New-Object System.Collections.Generic.List[string]

foreach ($LogName in @("Application", "System")) {
    try {
        $Events = @(Get-WinEvent -ComputerName $ComputerName -FilterHashtable @{
            LogName   = $LogName
            Level     = 1, 2
            StartTime = $StartTime
        } -MaxEvents 20 -ErrorAction Stop)

        foreach ($Ev in $Events) { $Collected.Add($Ev) }
    }
    catch {
        if ($_.FullyQualifiedErrorId -eq "NoMatchingEventsFound,Microsoft.PowerShell.Commands.GetWinEventCommand" -or
            $_.Exception.Message -match "No events were found") {
            continue
        }
        $ErrorsFound.Add("$($LogName): $($_.Exception.Message)")
    }
}

Write-Host ""

if ($ErrorsFound.Count -eq 2 -and $Collected.Count -eq 0) {
    Write-Host "Unable to read event logs from $ComputerName." -ForegroundColor Red
    foreach ($Err in $ErrorsFound) { Write-Host "  $Err" -ForegroundColor DarkRed }
    exit 1
}

if ($Collected.Count -eq 0) {
    Write-Host "No Error or Critical events found on $ComputerName in the last $Hours hours." -ForegroundColor Green
    exit 0
}

$Recent = @($Collected | Sort-Object TimeCreated -Descending | Select-Object -First 15)

Write-Host ("Showing {0} most recent Error/Critical event(s) on {1}:" -f $Recent.Count, $ComputerName) -ForegroundColor Yellow
Write-Host ""

foreach ($Ev in $Recent) {
    $LevelLabel = if ($Ev.Level -eq 1) { "CRITICAL" } else { "ERROR" }
    $LevelColor = if ($Ev.Level -eq 1) { "Magenta" } else { "Red" }
    $TimeText = Format-SdtDate -Value $Ev.TimeCreated -Format "dd-MM HH:mm:ss"

    $FirstLine = ""
    if ($Ev.Message) {
        $FirstLine = ($Ev.Message -split "[\r\n]+")[0].Trim()
        if ($FirstLine.Length -gt 110) { $FirstLine = $FirstLine.Substring(0, 107) + "..." }
    }

    Write-Host (" [{0}] " -f $TimeText) -ForegroundColor DarkGray -NoNewline
    Write-Host ("{0,-8} " -f $LevelLabel) -ForegroundColor $LevelColor -NoNewline
    Write-Host ("{0,-11} ID:{1,-6} {2}" -f $Ev.LogName, $Ev.Id, $Ev.ProviderName) -ForegroundColor Cyan
    if ($FirstLine) {
        Write-Host ("   {0}" -f $FirstLine)
    }
}

if ($ErrorsFound.Count -gt 0) {
    Write-Host ""
    foreach ($Err in $ErrorsFound) { Write-Host " [WARN] $Err" -ForegroundColor Yellow }
}

exit 0
