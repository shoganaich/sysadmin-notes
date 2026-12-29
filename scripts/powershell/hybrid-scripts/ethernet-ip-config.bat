@echo off
setlocal EnableExtensions
chcp 65001 >nul

:: ============================================================================
:: ethernet-ip-config.bat
::
:: WHAT THIS SCRIPT DOES:
::   Interactive tool to configure Ethernet IPv4 settings on numbered hosts.
::   - Static mode: sets <SubnetPrefix>.<Host#>/24, gateway, and DNS, with
::     IP-conflict detection and automatic rollback if applying fails.
::   - DHCP mode:   switches IP and DNS back to automatic.
::
:: HOW TO MAINTAIN THIS FILE:
::   1. Top part (Batch):  Checks Admin rights and launches PowerShell.
::   2. Bottom part (PS1): Everything below ":: === POWERSHELL ===".
::   3. To change IPs, DNS, or host numbering, edit ONLY the $Config block at
::      the top of the PowerShell section.
::   4. Do NOT remove or rename the ":: === POWERSHELL ===" marker line.
::   5. Always save this file as UTF-8.
:: ============================================================================

set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
set "SCRIPT_PATH=%~f0"

:: Check for Administrator rights ("fltmc" fails if not run as Admin)
fltmc >nul 2>&1
if errorlevel 1 (
  echo [ERROR] Please right-click this file and choose "Run as administrator".
  pause
  exit /b 1
)

if not exist "%PS%" (
  echo [ERROR] Windows PowerShell was not found on this computer.
  pause
  exit /b 2
)

:: Run the PowerShell section interactively (do NOT add -NonInteractive, Read-Host needs input)
"%PS%" -NoLogo -NoProfile -ExecutionPolicy Bypass -Command "$c = ([IO.File]::ReadAllText($env:SCRIPT_PATH, [Text.Encoding]::UTF8) -split '(?m)^:: === POWERSHELL ===\r?$', 2)[1]; & ([scriptblock]::Create($c))"
set "RC=%ERRORLEVEL%"

if not "%RC%"=="0" (
  echo.
  echo [ERROR] Script exited with error code %RC%.
  pause
  exit /b %RC%
)

exit /b 0

:: === POWERSHELL ===
# Catch typos and undefined variables early
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# =============================================================================
# 1. SETTINGS - Edit values here to match your network and host numbering
# =============================================================================
$Config = @{
    DefaultAdapterName = 'Ethernet'
    HostPrefix         = 'HOST'
    HostMinNumber      = 1
    HostMaxNumber      = 20
    SubnetPrefix       = '192.168.10'
    DefaultPrefixLen   = 24
    DefaultGateway     = '192.168.10.254'
    DefaultDnsServers  = @('192.168.10.10', '192.168.10.11')
    LogPath            = 'C:\TempLogs\ethernet-ip-config.log'
    MaxLogSizeMB       = 5
}

# =============================================================================
# 2. LOGGING HELPERS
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

# Writes a single timestamped audit line to the log file
function Write-ChangeLog {
    param([string]$Message)
    try {
        $dir = Split-Path -Path $Config.LogPath -Parent
        if ($dir -and -not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
        Rotate-LogIfNeeded -Path $Config.LogPath -MaxMB $Config.MaxLogSizeMB
        $line = "{0} | {1} | {2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $env:COMPUTERNAME, $Message
        Add-Content -LiteralPath $Config.LogPath -Value $line -Encoding UTF8
    }
    catch {
        Write-Host "[WARNING] Could not write to log file: $($_.Exception.Message)" -ForegroundColor Yellow
    }
}

# =============================================================================
# 3. USER INPUT HELPERS
# =============================================================================

# Prompts until the user enters one of the allowed options
function Read-Choice {
    param([string]$Prompt, [string[]]$Allowed)
    do {
        $value = (Read-Host $Prompt).Trim()
        if ($value -cin $Allowed) { return $value }
        Write-Host "Invalid choice. Choose: $($Allowed -join ', ')" -ForegroundColor Yellow
    } while ($true)
}

# Prompts with a default value when the user just presses Enter
function Read-Default {
    param([string]$Prompt, [string]$Default)
    $value = (Read-Host "$Prompt [$Default]").Trim()
    if ([string]::IsNullOrWhiteSpace($value)) { return $Default }
    return $value
}

# Prompts until the user enters a whole number between Min and Max
function Read-IntegerInRange {
    param(
        [string]$Prompt,
        [int]$Min,
        [int]$Max,
        [string]$Default = ''
    )
    do {
        $raw = if ($Default) { Read-Default $Prompt $Default } else { (Read-Host $Prompt).Trim() }
        $num = 0
        if ([int]::TryParse($raw, [ref]$num) -and $num -ge $Min -and $num -le $Max) {
            return $num
        }
        Write-Host "Please enter a number from $Min through $Max." -ForegroundColor Yellow
    } while ($true)
}

# Validates a full 4-part IPv4 address.
# WHY REGEX + TRYPARSE: .NET TryParse alone accepts partial typos like "192.168.10".
function Test-IPv4 {
    param([string]$Value)
    if ($Value -notmatch '^\d{1,3}(\.\d{1,3}){3}$') { return $false }
    $parsed = $null
    return [System.Net.IPAddress]::TryParse($Value, [ref]$parsed) -and
           $parsed.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork
}

function Read-IPv4 {
    param([string]$Prompt, [string]$Default)
    do {
        $value = Read-Default $Prompt $Default
        if (Test-IPv4 $value) { return $value }
        Write-Host "Please enter a valid 4-part IPv4 address (example: $($Config.SubnetPrefix).1)." -ForegroundColor Yellow
    } while ($true)
}

# =============================================================================
# 4. NETWORK INSPECTION & BACKUP HELPERS
# =============================================================================

# Tries to guess the host number from the computer name (e.g., "HOST5" or "PC-HOST05")
function Get-SuggestedHostNumber {
    $pattern = [regex]::Escape($Config.HostPrefix) + '0?(\d{1,3})'
    if ($env:COMPUTERNAME -match $pattern) {
        $num = [int]$Matches[1]
        if ($num -ge $Config.HostMinNumber -and $num -le $Config.HostMaxNumber) {
            return [string]$num
        }
    }
    return ''
}

# Returns a short readable summary of current IPv4 addresses on an adapter
function Get-CurrentIPv4Summary {
    param([int]$InterfaceIndex)
    $ips = @(Get-NetIPAddress -InterfaceIndex $InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress -ne '127.0.0.1' } |
        ForEach-Object { "$($_.IPAddress)/$($_.PrefixLength)" })
    if ($ips.Count -gt 0) { return ($ips -join ', ') }
    return 'None'
}

function Show-CurrentConfiguration {
    param([string]$Alias)
    Write-Host "`nCurrent configuration for '$Alias':" -ForegroundColor Cyan
    Get-NetIPConfiguration -InterfaceAlias $Alias -ErrorAction Stop |
        Format-List InterfaceAlias, IPv4Address, IPv4DefaultGateway, DNSServer
}

# Displays a numbered list of adapters so the user never has to type adapter names
function Select-NetworkAdapter {
    $adapters = @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Sort-Object Name)
    if ($adapters.Count -eq 0) {
        $adapters = @(Get-NetAdapter -ErrorAction Stop | Sort-Object Name)
    }
    if ($adapters.Count -eq 0) {
        throw 'No network adapters were found on this computer.'
    }

    Write-Host "`nAvailable network adapters:" -ForegroundColor Cyan
    $defaultChoice = 1
    for ($i = 0; $i -lt $adapters.Count; $i++) {
        $num = $i + 1
        $a   = $adapters[$i]
        if ($a.Name -eq $Config.DefaultAdapterName) { $defaultChoice = $num }
        Write-Host ("  {0}. {1}  [Status: {2} | {3}]" -f $num, $a.Name, $a.Status, $a.InterfaceDescription)
    }

    $picked = Read-IntegerInRange -Prompt 'Select adapter number' -Min 1 -Max $adapters.Count -Default ([string]$defaultChoice)
    return $adapters[$picked - 1]
}

# Pings an IP to see if another device on the network is already using it
function Test-IpInUse {
    param([int]$InterfaceIndex, [string]$IpAddress)
    $alreadyHere = @(Get-NetIPAddress -InterfaceIndex $InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress -eq $IpAddress }).Count -gt 0
    if ($alreadyHere) { return $false }

    Write-Host "Checking if $IpAddress is already used by another machine..." -ForegroundColor DarkGray
    return [bool](Test-Connection -ComputerName $IpAddress -Count 1 -Quiet -ErrorAction SilentlyContinue)
}

# Saves the adapter's current IP/DHCP/DNS settings so we can roll back if an error occurs
function Get-AdapterBackup {
    param([int]$InterfaceIndex)
    $ipIf = Get-NetIPInterface -InterfaceIndex $InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue
    $ips  = @(Get-NetIPAddress -InterfaceIndex $InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress -ne '127.0.0.1' -and $_.PrefixOrigin -eq 'Manual' })
    $gw   = @(Get-NetRoute -InterfaceIndex $InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.DestinationPrefix -eq '0.0.0.0/0' -and $_.Protocol -eq 'NetMgmt' } |
        Select-Object -First 1)
    $dns  = @(Get-DnsClientServerAddress -InterfaceIndex $InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Select-Object -ExpandProperty ServerAddresses)

    return [pscustomobject]@{
        InterfaceIndex = $InterfaceIndex
        DhcpEnabled    = ($null -ne $ipIf -and $ipIf.Dhcp -eq 'Enabled')
        ManualIps      = $ips
        Gateway        = if ($gw.Count -gt 0) { $gw[0].NextHop } else { $null }
        DnsServers     = $dns
    }
}

# Best-effort rollback to previous settings if applying the new configuration fails
function Restore-AdapterBackup {
    param($Backup, [string]$AdapterAlias)
    Write-Host 'Trying to restore previous network settings...' -ForegroundColor Yellow
    try {
        if ($Backup.DhcpEnabled) {
            Apply-DhcpConfiguration -InterfaceIndex $Backup.InterfaceIndex -AdapterAlias $AdapterAlias
        }
        elseif ($Backup.ManualIps.Count -gt 0) {
            $firstIp = $Backup.ManualIps[0]
            Apply-StaticConfiguration `
                -InterfaceIndex $Backup.InterfaceIndex `
                -IpAddress $firstIp.IPAddress `
                -PrefixLength $firstIp.PrefixLength `
                -Gateway $Backup.Gateway `
                -DnsServers $Backup.DnsServers
        }
        Write-Host 'Previous settings were restored.' -ForegroundColor Green
    }
    catch {
        Write-Host "[WARNING] Rollback also failed: $($_.Exception.Message)" -ForegroundColor Red
    }
}

# =============================================================================
# 5. APPLY & VERIFY FUNCTIONS
# =============================================================================

# Switches the adapter to automatic IP (DHCP) and automatic DNS
function Apply-DhcpConfiguration {
    param([int]$InterfaceIndex, [string]$AdapterAlias)

    Set-NetIPInterface -InterfaceIndex $InterfaceIndex -AddressFamily IPv4 -Dhcp Enabled

    # Remove old manual IPs and static default gateways so DHCP takes over cleanly
    Get-NetIPAddress -InterfaceIndex $InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object PrefixOrigin -eq 'Manual' |
        Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue

    Get-NetRoute -InterfaceIndex $InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.DestinationPrefix -eq '0.0.0.0/0' -and $_.Protocol -eq 'NetMgmt' } |
        Remove-NetRoute -Confirm:$false -ErrorAction SilentlyContinue

    Set-DnsClientServerAddress -InterfaceIndex $InterfaceIndex -ResetServerAddresses
    ipconfig.exe /renew "$AdapterAlias" | Out-Null
    Start-Sleep -Seconds 2
}

# Applies static IPv4, subnet mask, gateway, and DNS servers
function Apply-StaticConfiguration {
    param(
        [int]$InterfaceIndex,
        [string]$IpAddress,
        [int]$PrefixLength,
        [string]$Gateway,
        [string[]]$DnsServers
    )

    Set-NetIPInterface -InterfaceIndex $InterfaceIndex -AddressFamily IPv4 -Dhcp Disabled

    # Clear existing IPv4 addresses and default gateways (0.0.0.0/0) before adding the new one
    Get-NetIPAddress -InterfaceIndex $InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress -ne '127.0.0.1' } |
        Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue

    Get-NetRoute -InterfaceIndex $InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object DestinationPrefix -eq '0.0.0.0/0' |
        Remove-NetRoute -Confirm:$false -ErrorAction SilentlyContinue

    $ipParams = @{
        InterfaceIndex = $InterfaceIndex
        IPAddress      = $IpAddress
        PrefixLength   = $PrefixLength
    }
    if ($Gateway) { $ipParams.DefaultGateway = $Gateway }

    New-NetIPAddress @ipParams | Out-Null

    if ($DnsServers -and $DnsServers.Count -gt 0) {
        Set-DnsClientServerAddress -InterfaceIndex $InterfaceIndex -ServerAddresses $DnsServers
    } else {
        Set-DnsClientServerAddress -InterfaceIndex $InterfaceIndex -ResetServerAddresses
    }
    Start-Sleep -Seconds 2
}

# Pings the gateway and DNS servers to confirm the link works
function Test-Connectivity {
    param([string]$Gateway, [string[]]$DnsList)
    Write-Host "`nTesting connectivity..." -ForegroundColor Cyan

    if ($Gateway) {
        $gwOk = Test-Connection -ComputerName $Gateway -Count 1 -Quiet -ErrorAction SilentlyContinue
        if ($gwOk) { Write-Host "  [OK]   Gateway ($Gateway) replied." -ForegroundColor Green }
        else       { Write-Host "  [WARN] Gateway ($Gateway) did not reply to ping." -ForegroundColor Yellow }
    }

    foreach ($dns in $DnsList) {
        if (-not $dns) { continue }
        $dnsOk = Test-Connection -ComputerName $dns -Count 1 -Quiet -ErrorAction SilentlyContinue
        if ($dnsOk) { Write-Host "  [OK]   DNS ($dns) replied." -ForegroundColor Green }
        else        { Write-Host "  [WARN] DNS ($dns) did not reply to ping." -ForegroundColor Yellow }
    }
}

# =============================================================================
# 6. MAIN WORKFLOW
# =============================================================================
function Invoke-Main {
    Clear-Host
    Write-Host '=================================================' -ForegroundColor Cyan
    Write-Host '        LOCAL ETHERNET IP CONFIGURATOR' -ForegroundColor Cyan
    Write-Host '=================================================' -ForegroundColor Cyan
    Write-Host "Computer: $env:COMPUTERNAME"

    # Step 1: Select adapter and inspect current settings
    $adapter      = Select-NetworkAdapter
    $adapterAlias = $adapter.Name
    $index        = $adapter.ifIndex

    if ($adapter.Status -ne 'Up') {
        Write-Host "`n[WARNING] Adapter '$adapterAlias' is '$($adapter.Status)' (cable may be unplugged)." -ForegroundColor Yellow
    }

    Show-CurrentConfiguration $adapterAlias
    $oldIpSummary = Get-CurrentIPv4Summary -InterfaceIndex $index

    # Step 2: Choose Static vs DHCP
    Write-Host '1. Apply static IPv4 configuration'
    Write-Host '2. Enable DHCP and automatic DNS'
    Write-Host '3. Exit'
    $choice = Read-Choice 'Select an option' @('1', '2', '3')
    if ($choice -eq '3') {
        Write-Host 'No changes made.'
        Read-Host 'Press Enter to close' | Out-Null
        return
    }

    $mode         = if ($choice -eq '1') { 'Static' } else { 'DHCP' }
    $ipAddress    = $null
    $prefixLength = $Config.DefaultPrefixLen
    $gateway      = $Config.DefaultGateway
    $dnsServers   = @($Config.DefaultDnsServers)

    # Step 3: Collect Static IP inputs
    if ($mode -eq 'Static') {
        $suggestedHost = Get-SuggestedHostNumber
        Write-Host "`nChoose the host number for this machine ($($Config.HostMinNumber)-$($Config.HostMaxNumber)):" -ForegroundColor Cyan
        $hostNumber = Read-IntegerInRange `
            -Prompt "Enter host number ($($Config.HostMinNumber)-$($Config.HostMaxNumber))" `
            -Min $Config.HostMinNumber `
            -Max $Config.HostMaxNumber `
            -Default $suggestedHost

        $suggestedIp = "$($Config.SubnetPrefix).$hostNumber"
        Write-Host "Selected: $($Config.HostPrefix)$hostNumber -> $suggestedIp" -ForegroundColor Green
        $ipAddress = Read-IPv4 'IPv4 address' $suggestedIp

        # Warn if another device already answers at this IP
        if (Test-IpInUse -InterfaceIndex $index -IpAddress $ipAddress) {
            Write-Host "[WARNING] Another device on the network replied at $ipAddress!" -ForegroundColor Red
            $ignoreConflict = Read-Choice 'Continue anyway? (Y/N)' @('Y', 'y', 'N', 'n')
            if ($ignoreConflict -in @('N', 'n')) {
                Write-Host 'Cancelled to avoid an IP conflict. No changes made.'
                Read-Host 'Press Enter to close' | Out-Null
                return
            }
        }

        $prefixLength = Read-IntegerInRange -Prompt 'CIDR prefix length' -Min 1 -Max 30 -Default ([string]$Config.DefaultPrefixLen)

        do {
            $gateway = Read-IPv4 'Default gateway' $Config.DefaultGateway
            if ($gateway -eq $ipAddress) {
                Write-Host 'Gateway cannot be the same as the IPv4 address.' -ForegroundColor Yellow
            }
        } while ($gateway -eq $ipAddress)

        $dns1 = Read-IPv4 'Primary DNS'   $Config.DefaultDnsServers[0]
        $dns2 = Read-IPv4 'Secondary DNS' $Config.DefaultDnsServers[1]
        $dnsServers = @($dns1, $dns2 | Select-Object -Unique)
    }

    # Step 4: Confirm before applying
    Write-Host "`nProposed configuration:" -ForegroundColor Cyan
    Write-Host "  Computer: $env:COMPUTERNAME"
    Write-Host "  Adapter:  $adapterAlias"
    Write-Host "  Mode:     $mode"
    if ($mode -eq 'Static') {
        Write-Host "  IPv4:     $ipAddress/$prefixLength"
        Write-Host "  Gateway:  $gateway"
        Write-Host "  DNS:      $($dnsServers -join ', ')"
    } else {
        Write-Host '  IPv4:     Obtain automatically (DHCP)'
        Write-Host '  DNS:      Obtain automatically'
    }

    $confirm = Read-Choice 'Apply this configuration? (Y/N)' @('Y', 'y', 'N', 'n')
    if ($confirm -in @('N', 'n')) {
        Write-Host 'Cancelled. No changes made.'
        Read-Host 'Press Enter to close' | Out-Null
        return
    }

    # Step 5: Back up current settings, apply new settings, and roll back on failure
    $backup = Get-AdapterBackup -InterfaceIndex $index
    try {
        if ($mode -eq 'DHCP') {
            Apply-DhcpConfiguration -InterfaceIndex $index -AdapterAlias $adapterAlias
        } else {
            Apply-StaticConfiguration `
                -InterfaceIndex $index `
                -IpAddress $ipAddress `
                -PrefixLength $prefixLength `
                -Gateway $gateway `
                -DnsServers $dnsServers
        }

        $newIpSummary = Get-CurrentIPv4Summary -InterfaceIndex $index
        Write-ChangeLog "Adapter='$adapterAlias' | Mode=$mode | OldIP=$oldIpSummary -> NewIP=$newIpSummary"

        Write-Host "`nConfiguration applied successfully." -ForegroundColor Green
        Show-CurrentConfiguration $adapterAlias

        # Step 6: Verify connectivity
        if ($mode -eq 'Static') {
            Test-Connectivity -Gateway $gateway -DnsList $dnsServers
        } else {
            $cfg    = Get-NetIPConfiguration -InterfaceAlias $adapterAlias -ErrorAction SilentlyContinue
            $dhcpGw = if ($cfg -and $cfg.IPv4DefaultGateway) { $cfg.IPv4DefaultGateway.NextHop } else { $null }
            Test-Connectivity -Gateway $dhcpGw -DnsList @()
        }
    }
    catch {
        Write-Host "`nConfiguration failed: $($_.Exception.Message)" -ForegroundColor Red
        Write-ChangeLog "FAILED | Adapter='$adapterAlias' | Mode=$mode | Error=$($_.Exception.Message)"
        Restore-AdapterBackup -Backup $backup -AdapterAlias $adapterAlias
        exit 1
    }

    Write-Host "`nLog saved to: $($Config.LogPath)" -ForegroundColor DarkGray
    Read-Host 'Press Enter to close' | Out-Null
}

Invoke-Main
exit 0
