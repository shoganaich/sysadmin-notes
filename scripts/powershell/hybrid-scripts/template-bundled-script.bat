@echo off
setlocal EnableExtensions
chcp 65001 >nul

:: ============================================================================
:: TODO: ScriptName.bat
::
:: WHAT THIS SCRIPT DOES:
::   TODO: Write a 1-2 line summary in simple English.
::
:: HOW TO RUN:
::   - Double-click (as Admin) for normal interactive use.
::   - Optional flags:
::       ScriptName.bat -CheckOnly   (read-only check, makes no changes)
::       ScriptName.bat -Silent      (no pause, no screen output - for tasks)
::
:: HOW TO MAINTAIN THIS FILE:
::   1. Top part (Batch):  Checks Admin rights and launches PowerShell.
::   2. Bottom part (PS1): Everything below ":: === POWERSHELL ===".
::   3. Put all editable settings in the $Config block.
::   4. Do NOT remove or rename the ":: === POWERSHELL ===" marker line.
::   5. Always save this file as UTF-8.
:: ============================================================================

:: Choose 64-bit PowerShell (default) or swap to SysWOW64 if you need 32-bit COM
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
:: set "PS=%SystemRoot%\SysWOW64\WindowsPowerShell\v1.0\powershell.exe"

:: TODO: Set log path shown in the final message (keep in sync with $Config.LogPath)
set "LOG=C:\TempLogs\MyScript.log"
set "SCRIPT_PATH=%~f0"

:: Detect -Silent so automated runs (Scheduled Tasks / watchdogs) never hang on "pause"
set "IS_SILENT=0"
for %%A in (%*) do if /i "%%~A"=="-Silent" set "IS_SILENT=1"

:: Check for Administrator rights (remove this block if your script does NOT need Admin)
fltmc >nul 2>&1
if errorlevel 1 (
  if "%IS_SILENT%"=="0" (
    echo [ERROR] Please right-click this file and choose "Run as administrator".
    pause
  )
  exit /b 1
)

if not exist "%PS%" (
  if "%IS_SILENT%"=="0" (
    echo [ERROR] Windows PowerShell was not found.
    pause
  )
  exit /b 2
)

:: Run the PowerShell section below the marker without Base64 or temp files.
:: NOTE: Remove "-NonInteractive" if your script prompts the user with Read-Host.
"%PS%" -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "$c = ([IO.File]::ReadAllText($env:SCRIPT_PATH, [Text.Encoding]::UTF8) -split '(?m)^:: === POWERSHELL ===\r?$', 2)[1]; & ([scriptblock]::Create($c))" %*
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
  0  = Success
  1  = Failed / check did not pass
  4  = Another copy of this script is already running
  99 = Unexpected script error
#>

param(
    [switch]$CheckOnly,   # Read-only check mode (make no changes)
    [switch]$Silent       # Hide screen output (still writes everything to the log)
    # TODO: Add any custom parameters here, e.g.:
    # [string]$ServiceName = "MyService"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'

# =============================================================================
# 1. SETTINGS - Put all values that might change in one place
# =============================================================================
$Config = @{
    ScriptName   = 'MyScript'                   # TODO: Unique name (also used for the single-run lock)
    LogPath      = 'C:\TempLogs\MyScript.log'   # TODO: Log file path
    MaxLogSizeMB = 5                            # Rotate to .old when log reaches this size
}

$script:Utf8NoBom = [System.Text.UTF8Encoding]::new($false)
$script:ExitCode  = 99

# =============================================================================
# 2. REUSABLE HELPERS
# =============================================================================

# Moves the log to .old once it grows past MaxLogSizeMB so it never fills the disk
function Rotate-LogIfNeeded {
    param([string]$Path, [int]$MaxMB)
    if (Test-Path -LiteralPath $Path) {
        if ((Get-Item -LiteralPath $Path).Length -ge ($MaxMB * 1MB)) {
            Move-Item -LiteralPath $Path -Destination "$Path.old" -Force -ErrorAction SilentlyContinue
        }
    }
}

# Writes a timestamped line directly to the log file (and to screen unless -Silent)
function Write-Log {
    param(
        [string]$Message,
        [ConsoleColor]$Color = [ConsoleColor]::White
    )
    $line = '{0} {1}' -f (Get-Date -Format 'dd-MM-yyyy HH:mm:ss'), $Message
    [System.IO.File]::AppendAllText($Config.LogPath, $line + "`r`n", $script:Utf8NoBom)
    if (-not $Silent) {
        Write-Host $line -ForegroundColor $Color
    }
}

# Keeps checking a condition until it becomes true or time runs out (better than fixed sleeps)
function Wait-Until {
    param(
        [scriptblock]$Condition,
        [int]$TimeoutSeconds = 30,
        [int]$IntervalSeconds = 2
    )
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        if (& $Condition) { return $true }
        Start-Sleep -Seconds $IntervalSeconds
    }
    return (& $Condition)
}

# =============================================================================
# 3. STARTUP: LOG FOLDER, ROTATION & SINGLE-RUN LOCK
# =============================================================================
$logDir = Split-Path -Path $Config.LogPath -Parent
if ($logDir -and -not (Test-Path -LiteralPath $logDir)) {
    New-Item -ItemType Directory -Path $logDir -Force | Out-Null
}
Rotate-LogIfNeeded -Path $Config.LogPath -MaxMB $Config.MaxLogSizeMB

# Prevent two copies of this script from running at the same time
$mutex   = New-Object System.Threading.Mutex($false, "Global\$($Config.ScriptName)")
$hasLock = $false
try {
    $hasLock = $mutex.WaitOne(0, $false)
}
catch [System.Threading.AbandonedMutexException] {
    $hasLock = $true
}

if (-not $hasLock) {
    Write-Log "[WARNING] SKIPPED | Reason=AnotherInstanceAlreadyRunning" Yellow
    $mutex.Dispose()
    exit 4
}

# =============================================================================
# 4. MAIN WORKFLOW - Put your script logic here
# =============================================================================
try {
    $mode = if ($CheckOnly) { 'CHECK ONLY' } else { 'RUN' }
    Write-Log "[INFO] === $($Config.ScriptName) STARTED ($mode) | Computer=$env:COMPUTERNAME ===" Cyan

    # TODO: Step 1 - Inspect / validate prerequisites
    Write-Log '[INFO] Step 1: Checking prerequisites...' Cyan

    if ($CheckOnly) {
        # TODO: Run read-only checks and set $script:ExitCode = 0 (OK) or 1 (FAIL)
        Write-Log '[SUCCESS] CHECK COMPLETED | Result=OK' Green
        $script:ExitCode = 0
        return
    }

    # TODO: Step 2 - Make changes
    Write-Log '[INFO] Step 2: Applying changes...' Yellow

    # TODO: Step 3 - Verify changes worked
    Write-Log '[SUCCESS] COMPLETED | Result=OK' Green
    $script:ExitCode = 0
}
catch {
    Write-Log "[ERROR] FAILED | Message=$($_.Exception.Message)" Red
    $script:ExitCode = 1
}
finally {
    # Always release the single-run lock, even if an error happened
    Write-Log "[INFO] === $($Config.ScriptName) ENDED | ExitCode=$($script:ExitCode) ===" Cyan
    if ($hasLock) { try { $mutex.ReleaseMutex() } catch {} }
    if ($null -ne $mutex) { $mutex.Dispose() }
}

exit $script:ExitCode