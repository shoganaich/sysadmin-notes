@echo off
setlocal EnableExtensions
chcp 65001 >nul

:: ============================================================================
:: Reset-QuectelGPS.bat
::
:: WHAT THIS SCRIPT DOES:
::   Resets and checks the Quectel GPS/GNSS hardware (modem, NMEA COM port,
::   and Location Sensor), restarts the Windows Location service (lfsvc) and
::   optional GPS Collector, and verifies everything is healthy.
::
:: HOW TO RUN:
::   - Double-click (as Admin) for a normal reset with on-screen output.
::   - Or run from Command Prompt / RMM / Scheduled Task with options:
::       Reset-QuectelGPS.bat -CheckOnly
::       Reset-QuectelGPS.bat -TestComPort
::       Reset-QuectelGPS.bat -CollectorServiceName MyGpsSvc -CollectorLogPath C:\Logs\GPS
::       Reset-QuectelGPS.bat -Silent   (no pause, no screen output - use this for RMM!)
::
:: HOW TO EDIT THIS FILE:
::   - Top part:    Windows Batch (.bat) - checks admin rights and starts PowerShell.
::   - Bottom part: PowerShell script (everything below ":: === POWERSHELL ===").
::   - Do NOT remove or rename the ":: === POWERSHELL ===" line.
::   - Save this file as UTF-8.
:: ============================================================================

:: Optional defaults (fill these in if you want double-clicking to always check your Collector)
set "DEFAULT_COLLECTOR_SERVICE="
set "DEFAULT_COLLECTOR_LOG="

:: Use native 64-bit Windows PowerShell for PnP device commands
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
set "LOG=C:\TempLogs\repair-quectel-gps.log"
set "SCRIPT_PATH=%~f0"

:: Check if -Silent was passed (skips the "pause" at the end for automated runs)
set "IS_SILENT=0"
for %%A in (%*) do if /i "%%~A"=="-Silent" set "IS_SILENT=1"

:: Verify Administrator privileges (fltmc only succeeds when elevated)
fltmc >nul 2>&1
if errorlevel 1 (
  if "%IS_SILENT%"=="0" (
    echo [ERROR] Please right-click this file and choose "Run as administrator".
    pause
  )
  exit /b 99
)

if not exist "%PS%" (
  if "%IS_SILENT%"=="0" (
    echo [ERROR] Windows PowerShell was not found.
    pause
  )
  exit /b 99
)

:: Run the PowerShell section below the marker without creating temp files
"%PS%" -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "$c = ([IO.File]::ReadAllText($env:SCRIPT_PATH, [Text.Encoding]::UTF8) -split '(?m)^:: === POWERSHELL ===\r?$', 2)[1]; & ([scriptblock]::Create($c))" %*
set "RC=%ERRORLEVEL%"

if "%IS_SILENT%"=="0" (
  echo.
  echo [INFO] Finished with exit code %RC%. Log file: %LOG%
  pause
)
exit /b %RC%

:: === POWERSHELL ===
<#
EXIT CODES:
  0  = Fixed (or all checks passed in -CheckOnly mode)
  1  = Partial (GPS hardware is OK, but Collector service or log/UDP check failed)
  2  = Not fixed (Quectel device missing, disabled, or still in error)
  3  = Target Quectel interfaces (MI_00, MI_03, Location Sensor) not found
  4  = Another copy of this script is already running
  99 = Unexpected script error
#>

param(
    [string]$CollectorServiceName = $env:DEFAULT_COLLECTOR_SERVICE,
    [string]$CollectorLogPath     = $env:DEFAULT_COLLECTOR_LOG,
    [int]$WaitSeconds             = 8,
    [string]$LogPath              = "C:\TempLogs\repair-quectel-gps.log",
    [int]$MaxLogSizeMB            = 5,
    [int]$ComBaudRate             = 115200,
    [switch]$CheckOnly,     # Read-only check: does NOT stop services or reset hardware
    [switch]$TestComPort,   # Reads the NMEA COM port directly for 5s to confirm live GPS output
    [switch]$Silent         # Hides screen output (everything still goes to the log file)
)

$ErrorActionPreference = "Stop"
$ProgressPreference    = "SilentlyContinue"

$script:Utf8NoBom = [System.Text.UTF8Encoding]::new($false)
$script:ExitCode  = 99

# =============================================================================
# HELPER FUNCTIONS
# =============================================================================

# Rotates the log file to .old if it gets bigger than MaxLogSizeMB
function Rotate-LogIfNeeded {
    param([string]$Path, [int]$MaxMB)
    if (Test-Path -LiteralPath $Path) {
        if ((Get-Item -LiteralPath $Path).Length -ge ($MaxMB * 1MB)) {
            Move-Item -LiteralPath $Path -Destination "$Path.old" -Force -ErrorAction SilentlyContinue
        }
    }
}

# Writes a line to the log file right away (so nothing is lost if the script crashes)
# Also prints to screen unless -Silent was used.
function Write-Log {
    param(
        [string]$Text = "",
        [ConsoleColor]$Color = [ConsoleColor]::White
    )
    [System.IO.File]::AppendAllText($LogPath, $Text + "`r`n", $script:Utf8NoBom)
    if (-not $Silent) {
        Write-Host $Text -ForegroundColor $Color
    }
}

function Write-Step {
    param([string]$Title)
    Write-Log ""
    Write-Log "==> $Title" Cyan
}

function Write-Result {
    param([string]$Name, [bool]$Passed, [string]$Details)
    $label = if ($Passed) { "OK" } else { "FAIL" }
    $color = if ($Passed) { [ConsoleColor]::Green } else { [ConsoleColor]::Red }
    Write-Log ("[{0}] {1}: {2}" -f $label, $Name, $Details) $color
}

function Write-TableToLog {
    param($InputObject, [string[]]$Properties)
    $tableText = ($InputObject | Format-Table -Property $Properties -AutoSize | Out-String -Width 4096).TrimEnd()
    if ($tableText) { Write-Log $tableText }
}

# Keeps checking a condition until it becomes true or time runs out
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

# Lists all currently connected Quectel devices in Device Manager
function Get-QuectelDevices {
    @(Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue |
        Where-Object { $_.FriendlyName -like "*Quectel*" })
}

# Reads the Windows Device Manager problem code and returns a plain-English reason
function Get-PnpProblemDescription {
    param([string]$InstanceId)
    try {
        $prop = Get-PnpDeviceProperty -InstanceId $InstanceId -KeyName 'DEVPKEY_Device_ProblemCode' -ErrorAction SilentlyContinue
        if ($null -eq $prop -or $null -eq $prop.Data) { return "" }
        $code = [int]$prop.Data
        if ($code -eq 0) { return "" }

        $meaning = switch ($code) {
            10 { "Driver failed to start" }
            14 { "Computer needs a restart" }
            22 { "Device is disabled" }
            28 { "Driver is not installed" }
            43 { "Hardware or USB fault (device stopped responding)" }
            45 { "Device is disconnected" }
            default { "Windows Device Manager error" }
        }
        return "Code $code - $meaning"
    }
    catch { return "" }
}

# Checks if Windows Location privacy is allowed in the registry
function Test-WindowsLocationAllowed {
    $regPath = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\location'
    try {
        $val = (Get-ItemProperty -Path $regPath -Name 'Value' -ErrorAction Stop).Value
        return ($val -eq 'Allow')
    }
    catch {
        # If the registry value does not exist, Windows is not explicitly blocking location
        return $true
    }
}

# Checks text for NMEA GPS sentences and whether a real satellite fix is present
# - NMEA flowing: $GPGGA / $GNGGA / $GPRMC / $GNRMC
# - Satellite fix: RMC status = 'A' (Active) or GGA fix quality = 1..5 (not 0)
function Test-NmeaText {
    param([string]$Text)
    return [pscustomobject]@{
        HasNmea = [bool]($Text -match '\$(GP|GN)(GGA|RMC),')
        HasFix  = [bool](($Text -match '\$(GP|GN)RMC,[^,]*,A,') -or ($Text -match '\$(GP|GN)GGA,[^,]*,[^,]*,[^,]*,[^,]*,[^,]*,[1-5],'))
    }
}

# Opens the Quectel COM port briefly to see if raw NMEA data is coming out of the GPS chip
function Test-NmeaComPort {
    param([string]$PortName, [int]$BaudRate = 115200, [int]$Seconds = 5)
    $port = $null
    $buffer = New-Object System.Text.StringBuilder
    try {
        $port = New-Object System.IO.Ports.SerialPort($PortName, $BaudRate, [System.IO.Ports.Parity]::None, 8, [System.IO.Ports.StopBits]::One)
        $port.ReadTimeout = 500
        $port.Open()

        $deadline = (Get-Date).AddSeconds($Seconds)
        while ((Get-Date) -lt $deadline) {
            try {
                $line = $port.ReadLine()
                [void]$buffer.AppendLine($line)
                $check = Test-NmeaText -Text $buffer.ToString()
                if ($check.HasNmea -and $check.HasFix) { break }
            }
            catch [System.TimeoutException] {
                # Normal when waiting for the next GPS sentence
            }
        }

        $result = Test-NmeaText -Text $buffer.ToString()
        return [pscustomobject]@{
            PortBusy = $false
            Error    = ""
            HasNmea  = $result.HasNmea
            HasFix   = $result.HasFix
        }
    }
    catch [System.UnauthorizedAccessException] {
        return [pscustomobject]@{
            PortBusy = $true
            Error    = "Port $PortName is currently in use by another program"
            HasNmea  = $false
            HasFix   = $false
        }
    }
    catch {
        return [pscustomobject]@{
            PortBusy = $false
            Error    = $_.Exception.Message
            HasNmea  = $false
            HasFix   = $false
        }
    }
    finally {
        if ($null -ne $port) {
            try { if ($port.IsOpen) { $port.Close() } } catch {}
            $port.Dispose()
        }
    }
}

# Stops a Windows service with a hard timeout (never hangs forever on StopPending)
function Stop-ServiceSafe {
    param([string]$Name, [int]$TimeoutSeconds = 10)
    $svc = Get-Service -Name $Name -ErrorAction SilentlyContinue
    if ($null -eq $svc) {
        Write-Log "[WARNING] Service '$Name' was not found." Yellow
        return $false
    }
    if ($svc.Status -eq "Stopped") { return $true }

    Write-Log "Stopping service: $Name" Yellow
    try {
        # .Stop() is non-blocking, unlike Stop-Service which can hang forever
        $svc.Stop()
    }
    catch {
        Write-Log "[WARNING] Stop request for '$Name' returned: $($_.Exception.Message)" Yellow
    }

    $stopped = Wait-Until -TimeoutSeconds $TimeoutSeconds -IntervalSeconds 1 -Condition {
        (Get-Service -Name $Name -ErrorAction SilentlyContinue).Status -eq "Stopped"
    }
    if ($stopped) { return $true }

    # Service is stuck in StopPending (often because lfsvc is hung on the frozen GPS sensor).
    # Only force-close its process if no other Windows service shares that PID.
    Write-Log "[WARNING] '$Name' did not stop within ${TimeoutSeconds}s (likely hung on GPS sensor)." Yellow
    try {
        $safeName = $Name.Replace("'", "''")
        $wmiSvc = Get-WmiObject -Class Win32_Service -Filter "Name='$safeName'" -ErrorAction SilentlyContinue
        if ($wmiSvc -and $wmiSvc.ProcessId -gt 0) {
            $sharedCount = @(Get-WmiObject -Class Win32_Service -Filter "ProcessId=$($wmiSvc.ProcessId)" -ErrorAction SilentlyContinue).Count
            if ($sharedCount -eq 1) {
                Write-Log "[WARNING] Force-closing dedicated process PID $($wmiSvc.ProcessId) for '$Name'." Yellow
                Stop-Process -Id $wmiSvc.ProcessId -Force -ErrorAction SilentlyContinue
                return (Wait-Until -TimeoutSeconds 5 -IntervalSeconds 1 -Condition {
                    (Get-Service -Name $Name -ErrorAction SilentlyContinue).Status -eq "Stopped"
                })
            } else {
                Write-Log "[WARNING] '$Name' shares PID $($wmiSvc.ProcessId) with $sharedCount services; skipping kill and continuing reset." Yellow
            }
        }
    }
    catch {
        Write-Log "[WARNING] Could not force-close '$Name': $($_.Exception.Message)" Yellow
    }
    return $false
}

# Starts a Windows service with a hard timeout (stops it safely first if not Stopped)
function Start-ServiceSafe {
    param([string]$Name, [int]$TimeoutSeconds = 15)
    try {
        $svc = Get-Service -Name $Name -ErrorAction Stop
        if ($svc.Status -ne "Stopped") {
            [void](Stop-ServiceSafe -Name $Name -TimeoutSeconds 10)
            $svc.Refresh()
        }
        if ($svc.Status -eq "Stopped") {
            $svc.Start()
        }
        return (Wait-Until -TimeoutSeconds $TimeoutSeconds -IntervalSeconds 1 -Condition {
            (Get-Service -Name $Name -ErrorAction SilentlyContinue).Status -eq "Running"
        })
    }
    catch {
        Write-Log "[WARNING] Could not start service '$Name': $($_.Exception.Message)" Yellow
        return $false
    }
}

# Saves current Collector log sizes before reset so we only inspect NEW lines afterward
function Get-LogSnapshot {
    param([string]$Path)
    $snapshot = @{}
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return $snapshot }

    $files = if ((Get-Item -LiteralPath $Path).PSIsContainer) {
        @(Get-ChildItem -LiteralPath $Path -File -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTime -Descending | Select-Object -First 10)
    } else {
        @(Get-Item -LiteralPath $Path)
    }

    foreach ($file in $files) { $snapshot[$file.FullName] = $file.Length }
    return $snapshot
}

# Reads only newly added text from the Collector logs after the snapshot
function Get-NewLogText {
    param([string]$Path, [hashtable]$BeforeSnapshot)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return "" }

    $files = if ((Get-Item -LiteralPath $Path).PSIsContainer) {
        @(Get-ChildItem -LiteralPath $Path -File -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTime -Descending | Select-Object -First 5)
    } else {
        @(Get-Item -LiteralPath $Path)
    }

    $chunks = New-Object System.Collections.Generic.List[string]
    foreach ($file in $files) {
        try {
            $startOffset = 0L
            if ($BeforeSnapshot.ContainsKey($file.FullName) -and $file.Length -ge $BeforeSnapshot[$file.FullName]) {
                $startOffset = [long]$BeforeSnapshot[$file.FullName]
            }
            if ($file.Length -le $startOffset) { continue }

            $fs = [System.IO.File]::Open($file.FullName, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
            try {
                [void]$fs.Seek($startOffset, [System.IO.SeekOrigin]::Begin)
                $reader = New-Object System.IO.StreamReader($fs)
                [void]$chunks.Add($reader.ReadToEnd())
                $reader.Dispose()
            }
            finally { $fs.Dispose() }
        }
        catch {
            Write-Log "[WARNING] Could not read log file '$($file.FullName)': $($_.Exception.Message)" Yellow
        }
    }
    return ($chunks -join "`n")
}

function Restart-PnpTargets {
    param([array]$Targets, [int]$DelaySeconds)

    foreach ($device in $Targets) {
        try {
            Write-Log ("Disabling: {0}" -f $device.FriendlyName) Yellow
            Disable-PnpDevice -InstanceId $device.InstanceId -Confirm:$false -ErrorAction Stop
        }
        catch {
            Write-Log ("[WARNING] Could not disable {0}: {1}" -f $device.FriendlyName, $_.Exception.Message) Yellow
        }
    }

    Start-Sleep -Seconds $DelaySeconds

    foreach ($device in $Targets) {
        try {
            Write-Log ("Enabling: {0}" -f $device.FriendlyName) Yellow
            Enable-PnpDevice -InstanceId $device.InstanceId -Confirm:$false -ErrorAction Stop
        }
        catch {
            Write-Log ("[WARNING] Could not enable {0}: {1}" -f $device.FriendlyName, $_.Exception.Message) Yellow
        }
    }
}

# =============================================================================
# STARTUP: LOG SETUP & SINGLE-RUN LOCK
# =============================================================================
$logDirectory = Split-Path -Path $LogPath -Parent
if (-not [string]::IsNullOrWhiteSpace($logDirectory)) {
    New-Item -ItemType Directory -Path $logDirectory -Force -ErrorAction Stop | Out-Null
}
Rotate-LogIfNeeded -Path $LogPath -MaxMB $MaxLogSizeMB

# Prevent two copies of this script from colliding at the same time
$mutex   = New-Object System.Threading.Mutex($false, "Global\Reset-QuectelGPS")
$hasLock = $false
try {
    $hasLock = $mutex.WaitOne(0, $false)
}
catch [System.Threading.AbandonedMutexException] {
    # Previous run crashed without releasing the lock; safe to take over
    $hasLock = $true
}

if (-not $hasLock) {
    Write-Log ("[{0}] Another copy of Reset-QuectelGPS is already running. Exiting." -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss")) Yellow
    $mutex.Dispose()
    exit 4
}

# =============================================================================
# MAIN WORKFLOW
# =============================================================================
$modeLabel = if ($CheckOnly) { "CHECK ONLY (NO RESET)" } else { "RESET AND DIAGNOSTICS" }
Write-Log ""
Write-Log ("################ RUN {0} | {1} | {2} ################" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $env:COMPUTERNAME, $modeLabel)

try {
    Write-Log "QUECTEL GPS/GNSS - $modeLabel" Cyan
    Write-Log ("Computer: {0} | Date: {1}" -f $env:COMPUTERNAME, (Get-Date -Format "yyyy-MM-dd HH:mm:ss"))

    # --- Step 1: Check what Quectel devices are currently connected ----------
    Write-Step "Initial device check"
    $before = Get-QuectelDevices
    Write-TableToLog -InputObject ($before | Sort-Object FriendlyName) -Properties Status, Class, FriendlyName, InstanceId

    if (-not $before) {
        Write-Log "No Quectel device was found on this computer." Red
        $script:ExitCode = 2
        return
    }

    # --- Step 2: Reset hardware (skipped if -CheckOnly is used) --------------
    $logSnapshot = $null
    if (-not $CheckOnly) {
        # Only reset the modem (MI_00), NMEA port (MI_03), and Location Sensor.
        # WHY: MI_08 may be disabled by policy, and resetting the PCIe parent can drop everything.
        $targets = @($before | Where-Object {
            $_.InstanceId -match 'MI_00|MI_03' -or
            $_.FriendlyName -eq 'Quectel Wireless Location Sensor'
        } | Sort-Object InstanceId -Unique)

        Write-Step "Devices selected for reset"
        Write-TableToLog -InputObject $targets -Properties Status, Class, FriendlyName, InstanceId

        if (-not $targets) {
            Write-Log "Could not find the MI_00 modem, MI_03 NMEA port, or Location Sensor." Red
            $script:ExitCode = 3
            return
        }

        # Stop services BEFORE resetting so nothing holds the GPS COM port open
        Write-Step "Stopping services that use GPS"
        if ($CollectorServiceName) { [void](Stop-ServiceSafe -Name $CollectorServiceName) }
        [void](Stop-ServiceSafe -Name "lfsvc")

        # Save Collector log sizes now so we only check NEW lines written after restart
        $logSnapshot = Get-LogSnapshot -Path $CollectorLogPath

        Write-Step "Resetting Quectel GPS/GNSS devices"
        Restart-PnpTargets -Targets $targets -DelaySeconds $WaitSeconds

        # Wait until modem, NMEA port, and Location Sensor all come back as OK (up to 30s)
        $waitTimeout = [Math]::Max(30, $WaitSeconds * 3)
        [void](Wait-Until -TimeoutSeconds $waitTimeout -IntervalSeconds 2 -Condition {
            $current = Get-QuectelDevices
            $mOk = [bool]($current | Where-Object { $_.Status -eq "OK" -and $_.InstanceId -match "MI_00" })
            $nOk = [bool]($current | Where-Object { $_.Status -eq "OK" -and $_.FriendlyName -like "*NMEA*" })
            $sOk = [bool]($current | Where-Object { $_.Status -eq "OK" -and $_.FriendlyName -eq "Quectel Wireless Location Sensor" })
            ($mOk -and $nOk -and $sOk)
        })
    }

    # --- Step 3: Check hardware status & Windows Device Manager error codes --
    Write-Step "Hardware and COM port check"
    $after = Get-QuectelDevices
    Write-TableToLog -InputObject ($after | Sort-Object FriendlyName) -Properties Status, Class, FriendlyName, InstanceId

    $modemOk = [bool]($after | Where-Object { $_.Status -eq "OK" -and $_.InstanceId -match "MI_00" })
    $nmeaDevices = @($after | Where-Object { $_.Status -eq "OK" -and $_.FriendlyName -like "*NMEA*" })
    $nmeaOk   = ($nmeaDevices.Count -gt 0)
    $sensorOk = [bool]($after | Where-Object { $_.Status -eq "OK" -and $_.FriendlyName -eq "Quectel Wireless Location Sensor" })

    $comNames = @($nmeaDevices | ForEach-Object {
        if ($_.FriendlyName -match '\((COM\d+)\)') { $Matches[1] }
    } | Sort-Object -Unique)
    $comOk = ($comNames.Count -gt 0)

    # Log exact Device Manager problem codes for any Quectel device not in OK state
    foreach ($dev in ($after | Where-Object { $_.Status -ne "OK" })) {
        $problem = Get-PnpProblemDescription -InstanceId $dev.InstanceId
        if ($problem) {
            Write-Log ("[INFO] Device error on '{0}': {1}" -f $dev.FriendlyName, $problem) Yellow
        }
    }

    # --- Step 4: Optional direct COM port test (run BEFORE starting Collector)
    # WHY BEFORE COLLECTOR: Only one program can open a COM port at a time.
    $comTestOk = $true
    if ($TestComPort) {
        Write-Step "Direct COM port NMEA test"
        if ($comOk) {
            $portToTest = $comNames[0]
            Write-Log "Reading from $portToTest for up to 5 seconds (baud $ComBaudRate)..." Yellow
            $comResult = Test-NmeaComPort -PortName $portToTest -BaudRate $ComBaudRate -Seconds 5

            if ($comResult.PortBusy) {
                Write-Log "[WARNING] $($comResult.Error). Stop the Collector first to test directly." Yellow
            }
            elseif ($comResult.Error) {
                Write-Result "COM port read ($portToTest)" $false $comResult.Error
                $comTestOk = $false
            }
            else {
                Write-Result "COM port NMEA data ($portToTest)" $comResult.HasNmea $(if ($comResult.HasNmea) { "GPS chip is sending NMEA data" } else { "No NMEA data received" })
                if ($comResult.HasNmea) {
                    Write-Log ("[INFO] Satellite fix on {0}: {1}" -f $portToTest, $(if ($comResult.HasFix) { "YES (locked onto satellites)" } else { "NO (normal if indoors)" })) Cyan
                }
                $comTestOk = $comResult.HasNmea
            }
        }
        else {
            Write-Result "COM port read" $false "Skipped because no NMEA COM port was found"
            $comTestOk = $false
        }
    }

    # --- Step 5: Start or check Windows Location (lfsvc) & Collector ---------
    if (-not $CheckOnly) {
        Write-Step "Starting services"
        $geoServiceOk = Start-ServiceSafe -Name "lfsvc" -TimeoutSeconds 15
        $collectorOk  = if ($CollectorServiceName) { Start-ServiceSafe -Name $CollectorServiceName -TimeoutSeconds 15 } else { $true }
    }
    else {
        $geoSvc       = Get-Service -Name "lfsvc" -ErrorAction SilentlyContinue
        $geoServiceOk = ($null -ne $geoSvc -and $geoSvc.Status -eq "Running")
        if ($CollectorServiceName) {
            $colSvc      = Get-Service -Name $CollectorServiceName -ErrorAction SilentlyContinue
            $collectorOk = ($null -ne $colSvc -and $colSvc.Status -eq "Running")
        } else {
            $collectorOk = $true
        }
    }

    # Check Windows Location privacy setting
    $locationAllowed = Test-WindowsLocationAllowed

    Write-Step "Component summary"
    Write-Result "Quectel modem (MI_00)"   $modemOk      $(if ($modemOk)      { "Active" } else { "Missing or in error" })
    Write-Result "NMEA device"             $nmeaOk       $(if ($nmeaOk)       { "Active" } else { "Missing or in error" })
    Write-Result "GPS COM port"            $comOk        $(if ($comOk)        { $comNames -join ", " } else { "COM port not found" })
    Write-Result "Location sensor"         $sensorOk     $(if ($sensorOk)     { "Active" } else { "Missing or in error" })
    Write-Result "Windows Location svc"    $geoServiceOk $(if ($geoServiceOk) { "Running" } else { "Not running" })

    if (-not $locationAllowed) {
        Write-Log "[WARNING] Windows Location privacy is set to Deny. Apps may be blocked from reading the GPS sensor." Yellow
    } else {
        Write-Result "Windows Location privacy" $true "Allowed"
    }

    if ($CollectorServiceName) {
        $collectorState = Get-Service -Name $CollectorServiceName -ErrorAction SilentlyContinue
        Write-Result "GPS Collector service" $collectorOk $(if ($collectorState) { [string]$collectorState.Status } else { "Service not found" })
    }

    # --- Step 6: Check Collector log (if a log path was provided) ------------
    $logCheckOk = $true
    if ($CollectorLogPath) {
        Write-Step "Checking Collector log"
        if (Test-Path -LiteralPath $CollectorLogPath) {
            $logText = ""
            if ($CheckOnly) {
                # In CheckOnly mode no reset happened, so read the last 500 lines
                $files = if ((Get-Item -LiteralPath $CollectorLogPath).PSIsContainer) {
                    @(Get-ChildItem -LiteralPath $CollectorLogPath -File -ErrorAction SilentlyContinue |
                        Sort-Object LastWriteTime -Descending | Select-Object -First 3)
                } else {
                    @(Get-Item -LiteralPath $CollectorLogPath)
                }
                $logText = ($files | ForEach-Object { Get-Content -LiteralPath $_.FullName -Tail 500 -ErrorAction SilentlyContinue }) -join "`n"
            }
            else {
                # After a reset, wait up to 15s for fresh lines written AFTER the reset
                $script:latestNewText = ""
                [void](Wait-Until -TimeoutSeconds 15 -IntervalSeconds 3 -Condition {
                    $script:latestNewText = Get-NewLogText -Path $CollectorLogPath -BeforeSnapshot $logSnapshot
                    ($script:latestNewText -match '\$(GP|GN)(GGA|RMC),') -or
                    ($script:latestNewText -match 'UdpConnectionException|Failed to create socket')
                })
                $logText = [string]$script:latestNewText
            }

            $nmeaInfo      = Test-NmeaText -Text $logText
            $udpErrorFound = [bool]($logText -match 'UdpConnectionException|Failed to create socket')
            $logCheckOk    = ($nmeaInfo.HasNmea -and -not $udpErrorFound)

            Write-Result "NMEA data in log" $nmeaInfo.HasNmea    $(if ($nmeaInfo.HasNmea) { "GGA/RMC data found" } else { "No GGA/RMC data found" })
            if ($nmeaInfo.HasNmea) {
                Write-Log ("[INFO] Satellite fix in log: {0}" -f $(if ($nmeaInfo.HasFix) { "YES (locked onto satellites)" } else { "NO (normal if indoors)" })) Cyan
            }
            Write-Result "UDP network send" (-not $udpErrorFound) $(if ($udpErrorFound) { "UDP socket error found" } else { "No UDP socket errors" })
        }
        else {
            Write-Log "[WARNING] Collector log path does not exist: $CollectorLogPath" Yellow
            $logCheckOk = $false
        }
    }

    # --- Step 7: Final verdict -----------------------------------------------
    $hardwareOk = $modemOk -and $nmeaOk -and $comOk -and $sensorOk -and $geoServiceOk -and $comTestOk

    Write-Log ""
    Write-Log "============================================================"
    if ($hardwareOk -and $collectorOk -and $logCheckOk) {
        Write-Log "RESULT: FIXED - All GPS components are working." Green
        if (-not $CollectorLogPath -and -not $TestComPort) {
            Write-Log "Note: Hardware is OK. Use -TestComPort or -CollectorLogPath to also verify live GPS data." Yellow
        }
        $script:ExitCode = 0
    }
    elseif ($hardwareOk) {
        Write-Log "RESULT: PARTIAL - GPS hardware is OK, but the Collector service or UDP/log check failed." Yellow
        $script:ExitCode = 1
    }
    else {
        Write-Log "RESULT: NOT FIXED - One or more GPS/GNSS hardware components are still missing or in error." Red
        $script:ExitCode = 2
    }
}
catch {
    Write-Log "[ERROR] Unexpected script failure:" Red
    Write-Log (($_ | Format-List * -Force | Out-String -Width 4096).TrimEnd()) Red
    Write-Log "RESULT: SCRIPT ERROR" Red
    $script:ExitCode = 99
}
finally {
    Write-Log ("################ END | ExitCode={0} ################" -f $script:ExitCode)
    if ($hasLock) { try { $mutex.ReleaseMutex() } catch {} }
    if ($null -ne $mutex) { $mutex.Dispose() }
}

exit $script:ExitCode