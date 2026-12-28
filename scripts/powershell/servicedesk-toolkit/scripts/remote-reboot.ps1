#Requires -Version 5.1

<#
.SYNOPSIS
    Remotely restarts or shuts down a single computer, with optional ping watch.

.DESCRIPTION
    Uses built-in PowerShell commands (Restart-Computer / Stop-Computer) to
    reboot or power off a remote computer without third-party utilities,
    requires explicit confirmation, records an audit event, and can watch
    pings until the machine comes back online.
#>

param([string]$Target = "")

$ErrorActionPreference = "Stop"

Import-Module (Join-Path $PSScriptRoot "..\lib\ServiceDeskToolkit.psm1") -DisableNameChecking
Reset-SdtHeaderState

Write-SdtHeader -Title "Remote Reboot / Shutdown"

$RawInput = if ($Target -and $Target.Trim()) { $Target.Trim() } else { Read-Host "Enter computer name or IP" }
if ([string]::IsNullOrWhiteSpace($RawInput)) {
    Write-Host ""
    Write-Host "Operation cancelled." -ForegroundColor Yellow
    exit 0
}

$Parts = @($RawInput -split '\s+' | Where-Object { $_ })
$TargetHost = Resolve-SdtComputerInput -Name $Parts[0]
$InlineMode = if ($Parts.Count -ge 2) { $Parts[1].ToLowerInvariant() } else { "" }

if (-not $TargetHost) {
    Write-Host ""
    Write-Host "Please enter a valid computer name or IP." -ForegroundColor Yellow
    exit 1
}

Set-SdtLastTarget -Target $TargetHost -Kind "pc"

$Action = ""
switch ($InlineMode) {
    "watch"    { $Action = "RestartWatch" }
    "restart"  { $Action = "Restart" }
    "reboot"   { $Action = "Restart" }
    "shutdown" { $Action = "Shutdown" }
    "off"      { $Action = "Shutdown" }
}

if (-not $Action) {
    Write-SdtField -Label "Target" -Value $TargetHost -Width 14
    Write-Host ""
    Write-Host "  1. Restart and watch until back online"
    Write-Host "  2. Restart only"
    Write-Host "  3. Shutdown"
    Write-Host ""
    $Pick = Read-Host "Select action [1] (Enter = 1, Q = cancel)"
    if ($null -eq $Pick) { $Pick = "" }
    switch ($Pick.Trim().ToLowerInvariant()) {
        ""  { $Action = "RestartWatch" }
        "1" { $Action = "RestartWatch" }
        "2" { $Action = "Restart" }
        "3" { $Action = "Shutdown" }
        "q" { Write-Host "Operation cancelled." -ForegroundColor Yellow; exit 0 }
        default {
            Write-Host "Invalid selection." -ForegroundColor Yellow
            exit 1
        }
    }
}

$ActionLabel = switch ($Action) {
    "RestartWatch" { "Restart (and watch until back online)" }
    "Restart"      { "Restart" }
    "Shutdown"     { "SHUTDOWN (power off)" }
}

Write-Host ""
Write-Host ("  [WARNING] About to {0} on {1}." -f $ActionLabel, $TargetHost) -ForegroundColor Yellow
if (-not (Read-SdtYesNo -Prompt "Proceed?")) {
    Write-Host ""
    Write-Host "Operation cancelled." -ForegroundColor Yellow
    exit 0
}

Write-Host ""
Write-Host "  Sending command to $TargetHost..." -ForegroundColor DarkGray

try {
    if ($Action -eq "Shutdown") {
        Stop-Computer -ComputerName $TargetHost -Force -ErrorAction Stop
        Write-Host "  Shutdown command sent to $TargetHost." -ForegroundColor Green
        $null = Write-SdtAuditEvent -Action "remote.shutdown" -Target $TargetHost -Outcome "OK" -Details "Sent remote shutdown"
        exit 0
    }

    Restart-Computer -ComputerName $TargetHost -Force -ErrorAction Stop
    Write-Host "  Restart command sent to $TargetHost." -ForegroundColor Green
    $null = Write-SdtAuditEvent -Action "remote.reboot" -Target $TargetHost -Outcome "OK" -Details "Sent remote restart ($Action)"
}
catch {
    Write-Host "  Failed to send power command to $($TargetHost): $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "  Check admin permissions, RPC/WMI firewall rules, and that the host is reachable." -ForegroundColor Yellow
    $null = Write-SdtAuditEvent -Action "remote.reboot" -Target $TargetHost -Outcome "ERROR" -Details $_.Exception.Message
    exit 1
}

if ($Action -ne "RestartWatch") {
    exit 0
}

Write-SdtHeader -Title "Watching $TargetHost Return Online (Q or Esc to stop)" -SubSection
Write-Host ""

$CanReadConsole = $false
try {
    $CanReadConsole = -not [System.Console]::IsInputRedirected
    if ($CanReadConsole) {
        while ([System.Console]::KeyAvailable) { $null = [System.Console]::ReadKey($true) }
    }
}
catch { $CanReadConsole = $false }

$CtrlAltMask = [System.ConsoleModifiers]::Control -bor [System.ConsoleModifiers]::Alt
$StartAt = Get-Date
$WentDown = $false
$Ping = New-Object System.Net.NetworkInformation.Ping

try {
    while ($true) {
        $Elapsed = [int]((Get-Date) - $StartAt).TotalSeconds
        $IsUp = $false
        $Ms = $null
        try {
            $Reply = $Ping.Send($TargetHost, 1200)
            if ($Reply.Status -eq [System.Net.NetworkInformation.IPStatus]::Success) {
                $IsUp = $true
                $Ms = $Reply.RoundtripTime
            }
        }
        catch { $IsUp = $false }

        if (-not $WentDown) {
            if (-not $IsUp) {
                $WentDown = $true
                Write-Host ("  [{0,3}s] {1} went offline (rebooting)..." -f $Elapsed, $TargetHost) -ForegroundColor Yellow
            }
            else {
                Write-Host ("`r  [{0,3}s] Waiting for {1} to go down... ({2} ms)   " -f $Elapsed, $TargetHost, $Ms) -ForegroundColor DarkGray -NoNewline
            }
        }
        else {
            if ($IsUp) {
                Write-Host ""
                Write-Host ("  [{0,3}s] {1} is BACK ONLINE ({2} ms)!" -f $Elapsed, $TargetHost, $Ms) -ForegroundColor Green
                break
            }
            else {
                Write-Host ("`r  [{0,3}s] {1} still offline (waiting to come back)...   " -f $Elapsed, $TargetHost) -ForegroundColor DarkGray -NoNewline
            }
        }

        if ($Elapsed -ge 300) {
            Write-Host ""
            Write-Host "  Timed out after 5 minutes waiting for $TargetHost." -ForegroundColor Yellow
            break
        }

        if ($CanReadConsole) {
            for ($Tick = 0; $Tick -lt 20; $Tick++) {
                if ([System.Console]::KeyAvailable) {
                    $KeyInfo = [System.Console]::ReadKey($true)
                    if (($KeyInfo.Modifiers -band $CtrlAltMask) -ne 0) { continue }
                    if ($KeyInfo.Key -eq [System.ConsoleKey]::Q -or $KeyInfo.Key -eq [System.ConsoleKey]::Escape) {
                        Write-Host ""
                        Write-Host "  Stopped watching." -ForegroundColor DarkGray
                        return
                    }
                }
                Start-Sleep -Milliseconds 100
            }
        }
        else {
            Start-Sleep -Seconds 2
        }
    }
}
finally {
    $Ping.Dispose()
}

exit 0
