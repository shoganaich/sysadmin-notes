@echo off
setlocal EnableExtensions
chcp 65001 >nul

:: ============================================================================
:: Fix-WindowsAudio.bat
::
:: WHAT THIS SCRIPT DOES:
::   Diagnoses and repairs common Windows 10/11 audio failures (stopped audio
::   services, hung audiodg.exe, frozen Intel Smart Sound / AMD / HD Audio DSP
::   buses, and errored audio drivers) with full timestamped logging.
::
:: HOW TO RUN:
::   - Right-click -> "Run as administrator" for normal interactive repair.
::   - Optional flags:
::       Fix-WindowsAudio.bat -CheckOnly          (read-only check, no changes)
::       Fix-WindowsAudio.bat -IncludeMediaReset  (also bounce all active MEDIA
::                                                 devices: USB docks/headsets)
::       Fix-WindowsAudio.bat -Silent             (no pause, no screen output)
::
:: HOW TO MAINTAIN THIS FILE:
::   1. Top part (Batch):  Checks Admin rights and launches PowerShell 5.1.
::   2. Bottom part (PS1): Everything below ":: === POWERSHELL ===".
::   3. Put all editable settings in the $Config block.
::   4. Do NOT remove or rename the ":: === POWERSHELL ===" marker line.
::   5. Always save this file as UTF-8.
:: ============================================================================

:: Use 64-bit Windows PowerShell 5.1 (required for native PnP / audio cmdlets)
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"

:: Log path shown in the final message (keep in sync with $Config.LogPath)
set "LOG=C:\TempLogs\Fix-WindowsAudio.log"
set "SCRIPT_PATH=%~f0"

:: Detect -Silent so automated runs (Scheduled Tasks / watchdogs) never hang on "pause"
set "IS_SILENT=0"
for %%A in (%*) do if /i "%%~A"=="-Silent" set "IS_SILENT=1"

:: Check for Administrator rights (required to restart services & bounce PnP devices)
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
    echo [ERROR] Windows PowerShell 5.1 was not found.
    pause
  )
  exit /b 2
)

:: Run the PowerShell section below the marker without Base64 or temp files.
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
  0  = Success (audio healthy / repair verified)
  1  = Failed or check found unresolved audio issues
  4  = Another copy of this script is already running
  99 = Unexpected script error
#>

param(
    [switch]$CheckOnly,         # Read-only diagnostic mode (makes no changes)
    [switch]$IncludeMediaReset, # Also bounce all active MEDIA audio devices (USB docks, DACs, headsets)
    [switch]$Silent             # Hide screen output and skip chime (still writes everything to the log)
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'

# =============================================================================
# 1. SETTINGS - Put all values that might change in one place
# =============================================================================
$Config = @{
    ScriptName          = 'Fix-WindowsAudio'            # Unique name (also used for the single-run lock)
    LogPath             = 'C:\TempLogs\Fix-WindowsAudio.log' # Log file path (keep in sync with Batch LOG var)
    MaxLogSizeMB        = 5                             # Rotate to .old when log reaches this size
    CoreServices        = @('AudioEndpointBuilder', 'Audiosrv')
    BluetoothService    = 'BTAGService'                 # Restarted only if already running
    BusNamePattern      = 'Smart Sound Technology BUS|High Definition Audio Controller|AMD Audio CoProcessor|Audio Controller|Audio CoProcessor'
    ExcludeMediaPattern = 'Camera|Webcam|Proxy'         # Skip non-audio MEDIA devices during resets
    BusResetWaitSec     = 3                             # Pause between Disable and Enable on DSP/bus
    MediaResetWaitSec   = 2                             # Pause between Disable and Enable on MEDIA device
    ServiceTimeoutSec   = 20                            # Max wait for services/endpoints to come back up
}

$script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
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

# Safely disables and re-enables a single PnP device to clear a wedged driver or DSP state
function Reset-AudioPnpDevice {
    param(
        [Parameter(Mandatory = $true)] $Device,
        [int]$WaitSeconds = 3
    )

    Write-Log ("[INFO] Resetting PnP device | Class={0} | Name={1}" -f $Device.Class, $Device.FriendlyName) Yellow
    try {
        Disable-PnpDevice -InstanceId $Device.InstanceId -Confirm:$false -ErrorAction Stop
        Start-Sleep -Seconds $WaitSeconds
        Enable-PnpDevice -InstanceId $Device.InstanceId -Confirm:$false -ErrorAction Stop
        Start-Sleep -Seconds 2
        Write-Log ("[OK] Device reset succeeded | Name={0}" -f $Device.FriendlyName) Green
        return $true
    }
    catch {
        Write-Log ("[WARNING] Device reset failed | Name={0} | Error={1}" -f $Device.FriendlyName, $_.Exception.Message) Red
        return $false
    }
}

# Collects a snapshot of audio services, active endpoints, DSP buses, and errored devices
function Get-AudioSnapshot {
    # Core + Bluetooth services (SilentlyContinue so missing optional services do not throw)
    $coreSvcs = @(Get-Service -Name $Config.CoreServices -ErrorAction SilentlyContinue)
    $btSvc    = Get-Service -Name $Config.BluetoothService -ErrorAction SilentlyContinue

    # Ignore 'Unknown' PnP devices (disconnected/previously plugged-in ghost entries)
    $endpoints = @(Get-PnpDevice -Class AudioEndpoint -ErrorAction SilentlyContinue |
        Where-Object { $_.Status -ne 'Unknown' })

    $buses = @(Get-PnpDevice -Class System -ErrorAction SilentlyContinue |
        Where-Object { $_.Status -ne 'Unknown' -and $_.FriendlyName -match $Config.BusNamePattern })

    $media = @(Get-PnpDevice -Class MEDIA -ErrorAction SilentlyContinue |
        Where-Object { $_.Status -ne 'Unknown' })

    # Any active audio component in Error or Degraded state
    $problems = @($endpoints + $buses + $media |
        Where-Object { $_.Status -in @('Error', 'Degraded') })

    return [PSCustomObject]@{
        CoreServices     = $coreSvcs
        BluetoothService = $btSvc
        Endpoints        = $endpoints
        OkEndpoints      = @($endpoints | Where-Object { $_.Status -eq 'OK' })
        SystemBuses      = $buses
        MediaDevices     = $media
        ProblemDevices   = $problems
    }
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
    Write-Log '[WARNING] SKIPPED | Reason=AnotherInstanceAlreadyRunning' Yellow
    $mutex.Dispose()
    exit 4
}

# =============================================================================
# 4. MAIN WORKFLOW
# =============================================================================
try {
    $mode = if ($CheckOnly) { 'CHECK ONLY' } else { 'REPAIR' }
    Write-Log "[INFO] === $($Config.ScriptName) STARTED ($mode) | Computer=$env:COMPUTERNAME ===" Cyan

    # -------------------------------------------------------------------------
    # STEP 1: DIAGNOSTICS (Inspect services, endpoints, buses, and drivers)
    # -------------------------------------------------------------------------
    Write-Log '[INFO] Step 1: Running audio diagnostics...' Cyan
    $before = Get-AudioSnapshot

    # Log core audio service states
    foreach ($svc in $before.CoreServices) {
        $color = if ($svc.Status -eq 'Running') { [ConsoleColor]::Green } else { [ConsoleColor]::Red }
        Write-Log ("[DIAG] Service | Name={0} | Status={1} | StartType={2}" -f $svc.Name, $svc.Status, $svc.StartType) $color
    }

    # Log Bluetooth Audio Gateway state if present
    if ($null -ne $before.BluetoothService) {
        Write-Log ("[DIAG] Service | Name={0} | Status={1}" -f $before.BluetoothService.Name, $before.BluetoothService.Status) Gray
    }

    # Check Windows Audio Device Graph Isolation (audiodg.exe)
    $audioDg = @(Get-Process -Name 'audiodg' -ErrorAction SilentlyContinue)
    if ($audioDg.Count -gt 0) {
        $pids = ($audioDg | ForEach-Object { $_.Id }) -join ','
        Write-Log "[DIAG] Process | audiodg.exe running (PID=$pids)" Gray
    }
    else {
        Write-Log '[DIAG] Process | audiodg.exe is not running' Yellow
    }

    # Log active AudioEndpoints (speakers, headphones, microphones)
    Write-Log ("[DIAG] Active AudioEndpoints: {0} total ({1} OK)" -f $before.Endpoints.Count, $before.OkEndpoints.Count) Cyan
    foreach ($ep in $before.Endpoints) {
        Write-Log ("  - [{0}] {1}" -f $ep.Status, $ep.FriendlyName) White
    }

    # Log System-level audio DSP/bus controllers (Intel SST, AMD CoProcessor, HD Audio, Qualcomm)
    Write-Log ("[DIAG] System Audio Buses found: {0}" -f $before.SystemBuses.Count) Cyan
    foreach ($bus in $before.SystemBuses) {
        Write-Log ("  - [{0}] {1}" -f $bus.Status, $bus.FriendlyName) White
    }

    # Log active MEDIA devices (codecs, USB docks, headsets)
    Write-Log ("[DIAG] Active MEDIA Devices: {0}" -f $before.MediaDevices.Count) Cyan
    foreach ($m in $before.MediaDevices) {
        Write-Log ("  - [{0}] {1}" -f $m.Status, $m.FriendlyName) Gray
    }

    # Report any explicit PnP errors
    if ($before.ProblemDevices.Count -gt 0) {
        foreach ($p in $before.ProblemDevices) {
            $prob = if ($p.PSObject.Properties['Problem']) { $p.Problem } else { 'N/A' }
            Write-Log ("[WARNING] Problem Device | Class={0} | Status={1} | Problem={2} | Name={3}" -f $p.Class, $p.Status, $prob, $p.FriendlyName) Red
        }
    }
    else {
        Write-Log '[DIAG] No PnP Error/Degraded flags found (note: a frozen DSP bus still reports OK).' Green
    }

    # If -CheckOnly was passed, evaluate health and exit without making changes
    if ($CheckOnly) {
        $servicesDown = @($before.CoreServices | Where-Object { $_.Status -ne 'Running' })
        if ($servicesDown.Count -eq 0 -and $before.OkEndpoints.Count -gt 0 -and $before.ProblemDevices.Count -eq 0) {
            Write-Log '[SUCCESS] CHECK COMPLETED | Result=OK' Green
            $script:ExitCode = 0
        }
        else {
            Write-Log ("[WARNING] CHECK COMPLETED | Result=ISSUES_FOUND | ServicesDown={0} | OkEndpoints={1} | ProblemDevices={2}" -f $servicesDown.Count, $before.OkEndpoints.Count, $before.ProblemDevices.Count) Red
            $script:ExitCode = 1
        }
    }
    else {
        # ---------------------------------------------------------------------
        # STEP 2: REPAIR (Services -> audiodg -> Audio Bus -> MEDIA -> Rescan)
        # ---------------------------------------------------------------------
        Write-Log '[INFO] Step 2: Applying universal audio repair...' Yellow

        # Remember if Bluetooth Audio Gateway was active so we only restart it if needed
        $btWasRunning = ($null -ne $before.BluetoothService -and $before.BluetoothService.Status -eq 'Running')

        # 2a. Ensure core audio services are not Disabled
        foreach ($svc in $before.CoreServices) {
            if ($svc.StartType -eq 'Disabled') {
                Write-Log "[INFO] Enabling disabled service: $($svc.Name)" Yellow
                Set-Service -Name $svc.Name -StartupType Automatic
            }
        }

        # 2b. Stop audio services cleanly before bouncing hardware
        Write-Log '[INFO] Stopping Audiosrv and AudioEndpointBuilder...' Yellow
        Stop-Service -Name 'Audiosrv' -Force -ErrorAction SilentlyContinue
        Stop-Service -Name 'AudioEndpointBuilder' -Force -ErrorAction SilentlyContinue

        # 2c. Terminate any wedged audiodg.exe left behind (Windows respawns it on service start)
        $hungDg = @(Get-Process -Name 'audiodg' -ErrorAction SilentlyContinue)
        if ($hungDg.Count -gt 0) {
            Write-Log '[INFO] Terminating hung audiodg.exe process...' Yellow
            $hungDg | Stop-Process -Force -ErrorAction SilentlyContinue
        }

        # 2d. Bounce System-level Audio Bus / DSP Controllers
        #     (Clears the common Intel SST BUS, AMD Audio CoProcessor, and HD Audio freeze)
        if ($before.SystemBuses.Count -gt 0) {
            foreach ($bus in $before.SystemBuses) {
                $null = Reset-AudioPnpDevice -Device $bus -WaitSeconds $Config.BusResetWaitSec
            }
        }
        else {
            Write-Log '[INFO] No System audio bus found; falling back to active MEDIA device reset.' Yellow
        }

        # 2e. Bounce MEDIA devices if:
        #     - a device is in Error/Degraded state, OR
        #     - no System audio bus was found, OR
        #     - -IncludeMediaReset was explicitly requested
        $mediaToReset = @($before.MediaDevices | Where-Object {
            $_.FriendlyName -notmatch $Config.ExcludeMediaPattern -and (
                $_.Status -in @('Error', 'Degraded') -or
                $before.SystemBuses.Count -eq 0 -or
                $IncludeMediaReset
            )
        })

        foreach ($m in $mediaToReset) {
            $null = Reset-AudioPnpDevice -Device $m -WaitSeconds $Config.MediaResetWaitSec
        }

        # 2f. Force Plug & Play rescan so Windows re-enumerates all audio endpoints
        Write-Log '[INFO] Running pnputil /scan-devices...' Yellow
        $null = & pnputil.exe /scan-devices
        Start-Sleep -Seconds 2

        # 2g. Start core audio services in dependency order
        Write-Log '[INFO] Starting AudioEndpointBuilder and Audiosrv...' Yellow
        Start-Service -Name 'AudioEndpointBuilder' -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 1
        Start-Service -Name 'Audiosrv' -ErrorAction SilentlyContinue

        if ($btWasRunning) {
            Write-Log '[INFO] Restarting Bluetooth Audio Gateway Service (BTAGService)...' Yellow
            Restart-Service -Name $Config.BluetoothService -Force -ErrorAction SilentlyContinue
        }

        # Wait until both core services are Running and at least one AudioEndpoint is OK
        $ready = Wait-Until -TimeoutSeconds $Config.ServiceTimeoutSec -IntervalSeconds 2 -Condition {
            $svcsRunning = @(Get-Service -Name $Config.CoreServices -ErrorAction SilentlyContinue |
                Where-Object { $_.Status -eq 'Running' }).Count -eq $Config.CoreServices.Count
            $epsOk = @(Get-PnpDevice -Class AudioEndpoint -Status OK -ErrorAction SilentlyContinue).Count -gt 0
            return ($svcsRunning -and $epsOk)
        }

        # ---------------------------------------------------------------------
        # STEP 3: POST-FIX VERIFICATION & SOUND TEST
        # ---------------------------------------------------------------------
        Write-Log '[INFO] Step 3: Verifying audio state after repair...' Cyan
        $after = Get-AudioSnapshot

        $servicesStillDown = @($after.CoreServices | Where-Object { $_.Status -ne 'Running' })
        Write-Log ("[VERIFY] CoreServicesRunning={0}/{1} | OkEndpoints={2} | ProblemDevices={3}" -f ($Config.CoreServices.Count - $servicesStillDown.Count), $Config.CoreServices.Count, $after.OkEndpoints.Count, $after.ProblemDevices.Count) Cyan

        foreach ($ep in $after.OkEndpoints) {
            Write-Log ("  - [OK] {0}" -f $ep.FriendlyName) Green
        }

        # Play a short Windows chime in interactive mode for immediate audible confirmation
        if (-not $Silent) {
            try {
                Write-Log '[INFO] Playing Windows test sound...' Green
                [System.Media.SystemSounds]::Exclamation.Play()
                Start-Sleep -Seconds 1
            }
            catch {
                # Non-fatal on headless/remote sessions
            }
        }

        if ($ready -and $servicesStillDown.Count -eq 0 -and $after.OkEndpoints.Count -gt 0 -and $after.ProblemDevices.Count -eq 0) {
            Write-Log '[SUCCESS] COMPLETED | Result=OK' Green
            $script:ExitCode = 0
        }
        else {
            Write-Log '[WARNING] COMPLETED WITH ISSUES | Try: -IncludeMediaReset, mmsys.cpl, or "shutdown /r /t 0".' Red
            $script:ExitCode = 1
        }
    }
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