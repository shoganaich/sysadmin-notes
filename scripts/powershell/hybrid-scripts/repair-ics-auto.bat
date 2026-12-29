@echo off
setlocal EnableExtensions
chcp 65001 >nul

:: ============================================================================
:: repair-ics-auto.bat
::
:: WHAT THIS SCRIPT DOES:
::   Repairs Windows Internet Connection Sharing (ICS) from a public adapter
::   (default: Wi-Fi) to an active private adapter (192.168.137.1/24), clears
::   stale WMI HomeNet entries with backups, enables reboot persistence, and
::   optionally stops/restarts a dependent watchdog service.
::
:: HOW TO RUN:
::   - Double-click (as Admin) for a normal repair with screen output.
::   - Optional flags:
::       repair-ics-auto.bat -CheckOnly   (inspects status without changing anything)
::       repair-ics-auto.bat -Silent      (no pause, no screen output - for tasks)
::
:: HOW TO MAINTAIN THIS FILE:
::   - Top part (Batch):  Checks Admin rights and launches 32-bit PowerShell.
::   - Bottom part (PS1): Everything below ":: === POWERSHELL ===".
::   - To change adapter names, IPs, watchdog service, or timeouts, edit ONLY
::     the $Config block.
::   - Do NOT remove or rename the ":: === POWERSHELL ===" marker line.
::   - Save this file as UTF-8.
:: ============================================================================

:: WHY 32-BIT: The Windows ICS COM object (HNetCfg.HNetShare) works reliably
:: in 32-bit PowerShell on 64-bit Windows.
set "PS32=%SystemRoot%\SysWOW64\WindowsPowerShell\v1.0\powershell.exe"
set "LOG=C:\TempLogs\repair-ics-auto.log"
set "SCRIPT_PATH=%~f0"

:: Check if -Silent was passed (skips "pause" at the end for automated runs)
set "IS_SILENT=0"
for %%A in (%*) do if /i "%%~A"=="-Silent" set "IS_SILENT=1"

:: Verify Administrator rights ("fltmc" fails when not elevated)
fltmc >nul 2>&1
if errorlevel 1 (
  if "%IS_SILENT%"=="0" (
    echo [ERROR] Please right-click this file and choose "Run as administrator".
    pause
  )
  exit /b 1
)

if not exist "%PS32%" (
  if "%IS_SILENT%"=="0" (
    echo [ERROR] 32-bit Windows PowerShell was not found.
    pause
  )
  exit /b 2
)

:: Run the PowerShell section below the marker without Base64 or temp files
if "%IS_SILENT%"=="0" echo [1/2] Running ICS repair in 32-bit PowerShell...
"%PS32%" -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "$c = ([IO.File]::ReadAllText($env:SCRIPT_PATH, [Text.Encoding]::UTF8) -split '(?m)^:: === POWERSHELL ===\r?$', 2)[1]; & ([scriptblock]::Create($c))" %*
set "RC=%ERRORLEVEL%"

if "%IS_SILENT%"=="0" (
  echo.
  if "%RC%"=="0" (
    echo [2/2] Completed successfully. Log: %LOG%
  ) else (
    echo [ERROR] Failed with exit code %RC%. Log: %LOG%
  )
  pause
)
exit /b %RC%

:: === POWERSHELL ===
<#
EXIT CODES:
  0 = Repair succeeded (or all checks passed in -CheckOnly mode)
  1 = Repair or check failed (optional watchdog service is left stopped after a failed repair)
  4 = Another copy of this script is already running
#>

param(
    [switch]$CheckOnly,   # Read-only check: does NOT stop services or change ICS
    [switch]$Silent       # Hides screen output (everything still goes to the log)
)

$ErrorActionPreference = 'Stop'

# =============================================================================
# 1. SETTINGS - Edit values here to match your adapters, IPs, or watchdog
# =============================================================================
$Config = @{
    PublicAdapterName     = 'Wi-Fi'
    PrivateDescPattern    = 'USB Ethernet'      # Regex matching the private adapter's InterfaceDescription
    ExpectedPrivateIPv4   = '192.168.137.1'     # Default Windows ICS private IP
    ExpectedPrefixLength  = 24
    WatchdogServiceName   = ''                  # Optional: service to stop before repair and restart after
    WorkDir               = 'C:\TempLogs'
    LogPath               = 'C:\TempLogs\repair-ics-auto.log'
    MaxLogSizeMB          = 5
    KeepBackupCount       = 5
    IpWaitTimeoutSec      = 30
    ServiceWaitTimeoutSec = 20
}

# Tracks all Windows ICS COM objects so we always release them cleanly
$script:ComObjects = New-Object System.Collections.Generic.List[object]

# =============================================================================
# 2. LOGGING & BACKUP HELPERS
# =============================================================================

function Rotate-LogIfNeeded {
    param([string]$Path, [int]$MaxMB)
    if (Test-Path -LiteralPath $Path) {
        if ((Get-Item -LiteralPath $Path).Length -ge ($MaxMB * 1MB)) {
            Move-Item -LiteralPath $Path -Destination "$Path.old" -Force -ErrorAction SilentlyContinue
        }
    }
}

# Keeps only the newest N WMI backup files so the working directory does not fill up
function Remove-OldBackups {
    param([string]$Directory, [int]$KeepCount)
    $oldFiles = @(Get-ChildItem -LiteralPath $Directory -Filter 'HNet_Backup_*.xml' -File -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending |
        Select-Object -Skip $KeepCount)
    foreach ($file in $oldFiles) {
        Remove-Item -LiteralPath $file.FullName -Force -ErrorAction SilentlyContinue
    }
}

function Write-RepairLog {
    param(
        [string]$Message,
        [ConsoleColor]$Color = [ConsoleColor]::White
    )
    $line = '{0} {1}' -f (Get-Date -Format 'dd-MM-yyyy HH:mm:ss'), $Message
    Add-Content -LiteralPath $Config.LogPath -Value $line -Encoding UTF8
    if (-not $Silent) {
        Write-Host $line -ForegroundColor $Color
    }
}

# =============================================================================
# 3. COM & WAIT HELPERS
# =============================================================================

function Track-ComObject {
    param($Obj)
    if ($null -ne $Obj) { [void]$script:ComObjects.Add($Obj) }
    return $Obj
}

# Releases all COM objects in reverse order so SharedAccess is never left locked
function Release-AllComObjects {
    for ($i = $script:ComObjects.Count - 1; $i -ge 0; $i--) {
        $obj = $script:ComObjects[$i]
        if ($null -ne $obj) {
            try { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($obj) } catch {}
        }
    }
    $script:ComObjects.Clear()
    [GC]::Collect()
    [GC]::WaitForPendingFinalizers()
}

function Get-IcsConnectionByName {
    param($Manager, [string]$Name)
    foreach ($connection in @($Manager.EnumEveryConnection())) {
        $props = Track-ComObject $Manager.NetConnectionProps($connection)
        if ($props.Name -eq $Name) {
            return (Track-ComObject $connection)
        }
        [void](Track-ComObject $connection)
    }
    return $null
}

# Polls a condition until it becomes true or the timeout expires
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
# 4. NETWORK INSPECTION HELPERS
# =============================================================================

# Returns a valid IPv4 address (ignores empty, loopback, and 169.254.x.x APIPA IPs)
function Get-ValidIPv4 {
    param([int]$InterfaceIndex)
    return (Get-NetIPAddress -InterfaceIndex $InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object {
            $_.IPAddress -notlike '169.254.*' -and
            $_.IPAddress -ne '127.0.0.1'
        } | Select-Object -First 1)
}

# Finds the public adapter and the single active private adapter matching PrivateDescPattern
function Get-TargetAdapters {
    $publicAdapter = Get-NetAdapter -Name $Config.PublicAdapterName -ErrorAction Stop
    if ($publicAdapter.Status -ne 'Up') {
        throw "Public adapter '$($Config.PublicAdapterName)' is not Up (Status=$($publicAdapter.Status))."
    }

    $publicIp = Get-ValidIPv4 -InterfaceIndex $publicAdapter.ifIndex
    if ($null -eq $publicIp) {
        throw "Public adapter '$($Config.PublicAdapterName)' has no valid IPv4 address (missing or 169.254.x.x)."
    }

    $privateCandidates = @(
        Get-NetAdapter -Physical -ErrorAction Stop |
        Where-Object {
            $_.Status -eq 'Up' -and
            $_.Name -ne $Config.PublicAdapterName -and
            $_.InterfaceDescription -match $Config.PrivateDescPattern
        }
    )

    if ($privateCandidates.Count -eq 0) {
        throw "No active (Up) private adapter matching '$($Config.PrivateDescPattern)' was found."
    }
    if ($privateCandidates.Count -gt 1) {
        $names = ($privateCandidates | ForEach-Object { "$($_.Name) [$($_.InterfaceDescription)]" }) -join ', '
        throw "Multiple active matching private adapters found: $names. Narrow PrivateDescPattern or disable unused adapters."
    }

    return [pscustomobject]@{
        PublicAdapter  = $publicAdapter
        PublicIPv4     = "$($publicIp.IPAddress)/$($publicIp.PrefixLength)"
        PrivateAdapter = $privateCandidates[0]
        PrivateName    = [string]$privateCandidates[0].Name
    }
}

# Checks if another adapter is already using the expected private ICS IP
function Assert-NoPrivateIpConflict {
    param([int]$PrivateIfIndex)
    $conflicts = @(
        Get-NetIPAddress -IPAddress $Config.ExpectedPrivateIPv4 -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.InterfaceIndex -ne $PrivateIfIndex }
    )
    if ($conflicts.Count -gt 0) {
        $names = ($conflicts | ForEach-Object { $_.InterfaceAlias }) -join ', '
        throw "IP conflict: $($Config.ExpectedPrivateIPv4) is already assigned to $names."
    }
}

# =============================================================================
# 5. STARTUP: LOG SETUP & SINGLE-RUN LOCK
# =============================================================================
New-Item -Path $Config.WorkDir -ItemType Directory -Force | Out-Null
Rotate-LogIfNeeded -Path $Config.LogPath -MaxMB $Config.MaxLogSizeMB

$mutex   = New-Object System.Threading.Mutex($false, 'Global\Repair-ICS-Auto')
$hasLock = $false
try {
    $hasLock = $mutex.WaitOne(0, $false)
}
catch [System.Threading.AbandonedMutexException] {
    $hasLock = $true
}

if (-not $hasLock) {
    Write-RepairLog '[WARNING] REPAIR SKIPPED | Reason=AnotherInstanceAlreadyRunning' Yellow
    $mutex.Dispose()
    exit 4
}

# =============================================================================
# 6. MAIN WORKFLOW
# =============================================================================
$hasWatchdog = -not [string]::IsNullOrWhiteSpace($Config.WatchdogServiceName)

try {
    $modeLabel = if ($CheckOnly) { 'CHECK ONLY' } else { 'AUTO REPAIR' }
    Write-RepairLog '[INFO] ==================================' Cyan
    Write-RepairLog "[INFO]      ICS $modeLabel STARTED" Cyan
    Write-RepairLog '[INFO] ==================================' Cyan

    if ([IntPtr]::Size -ne 4) {
        throw 'This script must run in 32-bit PowerShell.'
    }

    # Step 1: Validate public and private adapters
    $adapters     = Get-TargetAdapters
    $publicName   = $Config.PublicAdapterName
    $privateName  = $adapters.PrivateName
    $privateIfIdx = $adapters.PrivateAdapter.ifIndex

    Write-RepairLog ("[INFO] ADAPTERS DETECTED | Public={0} | PublicIPv4={1} | Private={2} | Description={3}" -f `
        $publicName, $adapters.PublicIPv4, $privateName, $adapters.PrivateAdapter.InterfaceDescription) Cyan

    # --- Read-Only Check Mode (-CheckOnly) -----------------------------------
    if ($CheckOnly) {
        $sharedAccess = Get-Service -Name 'SharedAccess' -ErrorAction SilentlyContinue
        $watchdog     = if ($hasWatchdog) { Get-Service -Name $Config.WatchdogServiceName -ErrorAction SilentlyContinue } else { $null }
        $privIp       = Get-ValidIPv4 -InterfaceIndex $privateIfIdx
        $privIpText   = if ($privIp) { "$($privIp.IPAddress)/$($privIp.PrefixLength)" } else { 'None' }

        $manager = Track-ComObject (New-Object -ComObject HNetCfg.HNetShare -ErrorAction Stop)
        $pubConn = Get-IcsConnectionByName -Manager $manager -Name $publicName
        $priConn = Get-IcsConnectionByName -Manager $manager -Name $privateName
        $pubCfg  = if ($pubConn) { Track-ComObject $manager.INetSharingConfigurationForINetConnection($pubConn) } else { $null }
        $priCfg  = if ($priConn) { Track-ComObject $manager.INetSharingConfigurationForINetConnection($priConn) } else { $null }

        $pubOk = ($null -ne $pubCfg -and $pubCfg.SharingEnabled -and $pubCfg.SharingConnectionType -eq 0)
        $priOk = ($null -ne $priCfg -and $priCfg.SharingEnabled -and $priCfg.SharingConnectionType -eq 1)
        $ipOk  = ($null -ne $privIp -and $privIp.IPAddress -eq $Config.ExpectedPrivateIPv4 -and $privIp.PrefixLength -eq $Config.ExpectedPrefixLength)
        $saOk  = ($null -ne $sharedAccess -and $sharedAccess.Status -eq 'Running')
        $wdOk  = (-not $hasWatchdog -or $null -eq $watchdog -or $watchdog.Status -eq 'Running')

        $allOk = $pubOk -and $priOk -and $ipOk -and $saOk -and $wdOk
        $level = if ($allOk) { 'SUCCESS' } else { 'WARNING' }
        $color = if ($allOk) { [ConsoleColor]::Green } else { [ConsoleColor]::Yellow }

        $wdInfo = if ($hasWatchdog) {
            " | $($Config.WatchdogServiceName)=$(if ($watchdog) { $watchdog.Status } else { 'Missing' })"
        } else { '' }

        Write-RepairLog ("[{0}] ICS CHECK COMPLETED | Result={1} | Public={2} ({3}, ICS={4}) | Private={5} ({6}, ICS={7}) | SharedAccess={8}{9}" -f `
            $level, $(if ($allOk) { 'OK' } else { 'FAIL' }), `
            $publicName, $adapters.PublicIPv4, $pubOk, `
            $privateName, $privIpText, $priOk, `
            $(if ($sharedAccess) { $sharedAccess.Status } else { 'Missing' }), $wdInfo) $color

        exit $(if ($allOk) { 0 } else { 1 })
    }

    # --- Normal Repair Mode --------------------------------------------------
    # Step 2: Stop optional watchdog service so it does not rebuild ICS mid-repair
    $watchdogSvc = $null
    if ($hasWatchdog) {
        $watchdogSvc = Get-Service -Name $Config.WatchdogServiceName -ErrorAction SilentlyContinue
        if ($null -ne $watchdogSvc) {
            Write-RepairLog "[INFO] WATCHDOG STOP | Service=$($Config.WatchdogServiceName)" Yellow
            Stop-Service -Name $Config.WatchdogServiceName -Force -ErrorAction SilentlyContinue
            [void](Wait-Until -TimeoutSeconds 15 -IntervalSeconds 1 -Condition {
                (Get-Service -Name $Config.WatchdogServiceName -ErrorAction SilentlyContinue).Status -eq 'Stopped'
            })
        } else {
            Write-RepairLog "[WARNING] WATCHDOG NOT FOUND | Service=$($Config.WatchdogServiceName)" Yellow
        }
    }

    # Step 3: Check for private IP conflict on any other adapter
    Assert-NoPrivateIpConflict -PrivateIfIndex $privateIfIdx

    # Step 4: Back up and remove stale ICS/WMI entries (clears ghost adapter state)
    $wmiEntries = @(Get-WmiObject -Namespace 'root\Microsoft\HomeNet' -Class 'HNet_ConnectionProperties' -ErrorAction SilentlyContinue)
    if ($wmiEntries.Count -gt 0) {
        $backupPath = Join-Path $Config.WorkDir ("HNet_Backup_{0}.xml" -f (Get-Date -Format 'yyyyMMdd_HHmmss'))
        Write-RepairLog "[INFO] WMI BACKUP | Entries=$($wmiEntries.Count) | File=$backupPath" Yellow
        $wmiEntries | Export-Clixml -LiteralPath $backupPath -Force
        $wmiEntries | Remove-WmiObject -ErrorAction Stop
        Remove-OldBackups -Directory $Config.WorkDir -KeepCount $Config.KeepBackupCount
        Write-RepairLog '[SUCCESS] WMI CLEANUP SUCCESS | Old ICS entries removed' Green
    } else {
        Write-RepairLog '[INFO] WMI CLEANUP | No old ICS entries found' Cyan
    }

    # Step 5: Ensure ICS survives reboots and restart SharedAccess
    $icsRegPath = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\SharedAccess'
    if (Test-Path $icsRegPath) {
        New-ItemProperty -Path $icsRegPath -Name 'EnableRebootPersistConnection' -PropertyType DWord -Value 1 -Force | Out-Null
    }
    Set-Service -Name 'SharedAccess' -StartupType Automatic -ErrorAction SilentlyContinue

    Write-RepairLog '[INFO] SERVICE RESTART | Service=SharedAccess' Yellow
    Restart-Service -Name 'SharedAccess' -Force -ErrorAction Stop
    if (-not (Wait-Until -TimeoutSeconds $Config.ServiceWaitTimeoutSec -IntervalSeconds 1 -Condition { (Get-Service 'SharedAccess').Status -eq 'Running' })) {
        throw 'SharedAccess service did not return to Running state.'
    }

    # Step 6: Disable any leftover ICS on all connections
    $manager = Track-ComObject (New-Object -ComObject HNetCfg.HNetShare -ErrorAction Stop)
    $disabledCount = 0
    foreach ($connection in @($manager.EnumEveryConnection())) {
        [void](Track-ComObject $connection)
        $cfg = Track-ComObject $manager.INetSharingConfigurationForINetConnection($connection)
        if ($cfg.SharingEnabled) {
            $props = Track-ComObject $manager.NetConnectionProps($connection)
            $cfg.DisableSharing()
            $disabledCount++
            Write-RepairLog "[SUCCESS] ICS DISABLE SUCCESS | Connection=$($props.Name)" Green
        }
    }
    Write-RepairLog "[INFO] ICS DISABLE SUMMARY | DisabledConnections=$disabledCount" Cyan
    Release-AllComObjects
    Start-Sleep -Seconds 3

    # Step 7: Re-enable ICS (0 = Public, 1 = Private)
    $manager = Track-ComObject (New-Object -ComObject HNetCfg.HNetShare -ErrorAction Stop)
    $pubConn = Get-IcsConnectionByName -Manager $manager -Name $publicName
    $priConn = Get-IcsConnectionByName -Manager $manager -Name $privateName
    if ($null -eq $pubConn) { throw "Adapter '$publicName' was not found by Windows ICS." }
    if ($null -eq $priConn) { throw "Adapter '$privateName' was not found by Windows ICS." }

    $pubCfg = Track-ComObject $manager.INetSharingConfigurationForINetConnection($pubConn)
    $priCfg = Track-ComObject $manager.INetSharingConfigurationForINetConnection($priConn)

    Write-RepairLog "[INFO] ICS ENABLE STARTED | Public=$publicName | Private=$privateName" Cyan
    $pubCfg.EnableSharing(0)
    Write-RepairLog "[SUCCESS] ICS PUBLIC ENABLE SUCCESS | Adapter=$publicName | Type=Public" Green
    Start-Sleep -Seconds 2

    $priCfg.EnableSharing(1)
    Write-RepairLog "[SUCCESS] ICS PRIVATE ENABLE SUCCESS | Adapter=$privateName | Type=Private" Green

    # Step 8: Poll until expected private IP is assigned and ICS roles are confirmed
    $privateIpOk = Wait-Until -TimeoutSeconds $Config.IpWaitTimeoutSec -IntervalSeconds 2 -Condition {
        @(
            Get-NetIPAddress -InterfaceIndex $privateIfIdx -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            Where-Object { $_.IPAddress -eq $Config.ExpectedPrivateIPv4 -and $_.PrefixLength -eq $Config.ExpectedPrefixLength }
        ).Count -gt 0
    }

    $pubOk = $pubCfg.SharingEnabled -and ($pubCfg.SharingConnectionType -eq 0)
    $priOk = $priCfg.SharingEnabled -and ($priCfg.SharingConnectionType -eq 1)

    if (-not $privateIpOk) { throw "'$privateName' did not receive $($Config.ExpectedPrivateIPv4)/$($Config.ExpectedPrefixLength) within $($Config.IpWaitTimeoutSec)s." }
    if (-not $pubOk)       { throw "'$publicName' is not configured as ICS Public." }
    if (-not $priOk)       { throw "'$privateName' is not configured as ICS Private." }

    # Step 9: Restart optional watchdog service and confirm it stays Running
    if ($null -ne $watchdogSvc) {
        Start-Service -Name $Config.WatchdogServiceName -ErrorAction Stop
        if (-not (Wait-Until -TimeoutSeconds $Config.ServiceWaitTimeoutSec -IntervalSeconds 1 -Condition { (Get-Service $Config.WatchdogServiceName).Status -eq 'Running' })) {
            throw "Service '$($Config.WatchdogServiceName)' failed to start."
        }
        Start-Sleep -Seconds 5
        if ((Get-Service $Config.WatchdogServiceName).Status -ne 'Running') {
            throw "Service '$($Config.WatchdogServiceName)' started but stopped unexpectedly."
        }
    }

    $wdSummary = if ($null -ne $watchdogSvc) { " | $($Config.WatchdogServiceName)=Running" } else { '' }
    Write-RepairLog ("[SUCCESS] ICS REPAIR COMPLETED | Result=OK | Public={0} | PublicIPv4={1} | Private={2} | PrivateIPv4={3}/{4} | SharedAccess=Running{5}" -f `
        $publicName, $adapters.PublicIPv4, $privateName, $Config.ExpectedPrivateIPv4, $Config.ExpectedPrefixLength, $wdSummary) Green
    exit 0
}
catch {
    $hresult = $_.Exception.HResult
    $hex = if ($null -ne $hresult) {
        '0x{0:X8}' -f ([BitConverter]::ToUInt32([BitConverter]::GetBytes([int32]$hresult), 0))
    } else { 'N/A' }

    Write-RepairLog "[ERROR] ICS REPAIR FAILED | Message=$($_.Exception.Message) | HRESULT=$hex" Red
    if (-not $CheckOnly -and $hasWatchdog) {
        Write-RepairLog "[WARNING] WATCHDOG KEPT STOPPED | Service=$($Config.WatchdogServiceName) | Reason=PreventFailureLoop" Yellow
        Stop-Service -Name $Config.WatchdogServiceName -Force -ErrorAction SilentlyContinue
    }
    exit 1
}
finally {
    Release-AllComObjects
    if ($hasLock) { try { $mutex.ReleaseMutex() } catch {} }
    if ($null -ne $mutex) { $mutex.Dispose() }
}
