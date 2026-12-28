#Requires -Version 5.1

<#
.SYNOPSIS
    Shows who is currently signed in to a remote computer and can log off a session.

.DESCRIPTION
    Queries remote sessions with quser.exe (which lists both console and RDP
    sessions along with their session IDs) and lets the technician log off a
    chosen session with logoff.exe. If quser.exe is unavailable or RPC is
    blocked, falls back to CIM Win32_ComputerSystem to check the console user.
#>

param([string]$Target = "")

$ErrorActionPreference = "Stop"

Import-Module (Join-Path $PSScriptRoot "..\lib\ServiceDeskToolkit.psm1") -DisableNameChecking
Reset-SdtHeaderState

function Resolve-SystemToolPath {
    param([Parameter(Mandatory = $true)][string]$ToolName)

    $SysnativePath = Join-Path $env:SystemRoot "Sysnative\$ToolName"
    if (Test-Path -LiteralPath $SysnativePath) {
        return $SysnativePath
    }
    return (Join-Path $env:SystemRoot "System32\$ToolName")
}

function Invoke-NativeTool {
    param(
        [Parameter(Mandatory = $true)][string]$ExecutablePath,
        [Parameter(Mandatory = $true)][string[]]$Arguments
    )

    $PrevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $Output = @(& $ExecutablePath @Arguments 2>&1)
        $ExitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $PrevEap
    }

    return [PSCustomObject]@{
        Output   = $Output
        ExitCode = $ExitCode
    }
}

Write-SdtHeader -Title "Signed-In Users"

$ComputerRaw = if ($Target -and $Target.Trim()) { $Target } else { Read-Host "Enter the computer name" }
$ComputerName = Resolve-SdtComputerInput -Name $ComputerRaw

if (-not $ComputerName -or $ComputerName -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,252}$') {
    Write-Host "Please enter a valid computer name." -ForegroundColor Yellow
    exit 1
}

Set-SdtLastTarget -Target $ComputerName -Kind "pc"

$QuserPath = Resolve-SystemToolPath -ToolName "quser.exe"

Write-Host "Computer: $ComputerName" -ForegroundColor DarkGray
Write-Host ""

if (Test-Path -LiteralPath $QuserPath) {
    $QueryResult = Invoke-NativeTool -ExecutablePath $QuserPath -Arguments @("/server:$ComputerName")

    foreach ($Line in $QueryResult.Output) {
        Write-Host ([string]$Line)
    }

    if ($QueryResult.ExitCode -eq 0) {
        $SessionCount = [Math]::Max(0, $QueryResult.Output.Count - 1)
        $LogoffPath = Resolve-SystemToolPath -ToolName "logoff.exe"

        if ($SessionCount -gt 0 -and (Test-Path -LiteralPath $LogoffPath)) {
            Write-Host ""
            $SessionPick = Read-Host "Enter a session ID to log off (or press Enter to skip)"
            $SessionId = 0
            if ($SessionPick -and [int]::TryParse($SessionPick.Trim(), [ref]$SessionId) -and $SessionId -gt 0) {
                Write-Host ""
                Write-Host "  [WARNING] Logging off session $SessionId on $ComputerName will close unsaved work." -ForegroundColor Yellow
                if (Read-SdtYesNo -Prompt "Log off session $SessionId on $ComputerName?") {
                    $LogoffResult = Invoke-NativeTool -ExecutablePath $LogoffPath -Arguments @([string]$SessionId, "/server:$ComputerName")

                    if ($LogoffResult.ExitCode -eq 0) {
                        Write-Host ""
                        Write-Host "  Session $SessionId logged off on $ComputerName." -ForegroundColor Green
                        $null = Write-SdtAuditEvent -Action "remote.logoff" -Target $ComputerName -Outcome "OK" -Details "Logged off session ID $SessionId"
                    }
                    else {
                        Write-Host ""
                        Write-Host "  Could not log off session $SessionId (exit code $($LogoffResult.ExitCode))." -ForegroundColor Red
                        foreach ($Line in $LogoffResult.Output) { Write-Host "  $Line" -ForegroundColor DarkRed }
                        $null = Write-SdtAuditEvent -Action "remote.logoff" -Target $ComputerName -Outcome "ERROR" -Details "logoff.exe exited with code $($LogoffResult.ExitCode)"
                    }
                }
                else {
                    Write-Host "  Logoff cancelled." -ForegroundColor Yellow
                }
            }
        }
        exit 0
    }

    Write-Host ""
    Write-Host "No active sessions returned (or RPC/firewall blocked)." -ForegroundColor Yellow
}
else {
    Write-Host "quser.exe is not available on this PC. Trying CIM..." -ForegroundColor DarkGray
}

try {
    $Cs = Get-CimInstance -ClassName Win32_ComputerSystem -ComputerName $ComputerName -ErrorAction Stop
    if ($Cs.UserName) {
        Write-Host "Console user (CIM): $($Cs.UserName)" -ForegroundColor Green
    }
    else {
        Write-Host "No console user currently signed in (CIM)." -ForegroundColor Yellow
    }
}
catch {
    Write-Host "CIM fallback unavailable: $($_.Exception.Message)" -ForegroundColor DarkGray
}

exit 0
