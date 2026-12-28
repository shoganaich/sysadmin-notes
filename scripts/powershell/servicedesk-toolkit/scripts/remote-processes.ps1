#Requires -Version 5.1

<#
.SYNOPSIS
    Inspects top-RAM processes (with safe end-task) and installed software on a remote PC.

.DESCRIPTION
    Queries running processes over CIM (Win32_Process) and reads the 64-bit and
    32-bit Uninstall registry hives via .NET OpenRemoteBaseKey (falling back to
    CIM StdRegProv) without ever calling Win32_Product. Blocks ending critical
    Windows OS and endpoint-security processes, and re-verifies PID-to-name
    before calling Terminate to prevent PID-reuse races.
#>

param(
    [string]$Target = "",
    [switch]$AsLibrary
)

$ErrorActionPreference = "Stop"

Import-Module (Join-Path $PSScriptRoot "..\lib\ServiceDeskToolkit.psm1") -DisableNameChecking
Reset-SdtHeaderState

$ProtectedProcesses = @(
    "system", "idle", "smss.exe", "csrss.exe", "wininit.exe", "services.exe",
    "lsass.exe", "winlogon.exe", "svchost.exe", "explorer.exe", "dwm.exe",
    "conhost.exe", "fontdrvhost.exe", "sihost.exe", "taskhostw.exe",
    "csfalconservice.exe", "csfalconcontainer.exe", "msmpeng.exe",
    "mssense.exe", "senseir.exe"
)

function Read-PromptLine {
    $Line = $null
    try {
        if (-not [System.Console]::IsInputRedirected) { $Line = [System.Console]::ReadLine() }
        else { $Line = Read-Host }
    }
    catch { $Line = Read-Host }
    return $Line
}

function Get-RemoteRegistryString {
    param(
        [Parameter(Mandatory = $true)]$Session,
        [Parameter(Mandatory = $true)][uint32]$Hive,
        [Parameter(Mandatory = $true)][string]$SubKey,
        [Parameter(Mandatory = $true)][string]$ValueName
    )

    $Res = Invoke-CimMethod -CimSession $Session -Namespace "root/default" -ClassName "StdRegProv" -MethodName "GetStringValue" -Arguments @{
        hDefKey     = $Hive
        sSubKeyName = $SubKey
        sValueName  = $ValueName
    } -ErrorAction SilentlyContinue

    if ($Res -and $Res.sValue) {
        return $Res.sValue.Trim()
    }
    return ""
}

function Get-RemoteInstalledApps {
    param(
        [Parameter(Mandatory = $true)]$Session,
        [string]$ComputerName = ""
    )

    $Roots = @(
        "SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall",
        "SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall"
    )

    $Seen = @{}
    $Apps = New-Object System.Collections.Generic.List[object]

    if ($ComputerName) {
        $BaseKey = $null
        try {
            $BaseKey = [Microsoft.Win32.RegistryKey]::OpenRemoteBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, $ComputerName)
            foreach ($Root in $Roots) {
                $RootKey = $null
                try {
                    $RootKey = $BaseKey.OpenSubKey($Root)
                    if (-not $RootKey) { continue }
                    foreach ($Sub in @($RootKey.GetSubKeyNames())) {
                        $SubKey = $null
                        try {
                            $SubKey = $RootKey.OpenSubKey($Sub)
                            if (-not $SubKey) { continue }
                            $DispRaw = $SubKey.GetValue("DisplayName")
                            if (-not $DispRaw) { continue }
                            $DispName = ([string]$DispRaw).Trim()
                            if (-not $DispName) { continue }

                            $VerRaw = $SubKey.GetValue("DisplayVersion")
                            $PubRaw = $SubKey.GetValue("Publisher")
                            $Ver = if ($VerRaw) { ([string]$VerRaw).Trim() } else { "" }
                            $Pub = if ($PubRaw) { ([string]$PubRaw).Trim() } else { "" }

                            $Sig = "$DispName|$Ver"
                            if ($Seen.ContainsKey($Sig)) { continue }
                            $Seen[$Sig] = $true

                            $Apps.Add([PSCustomObject]@{
                                Name      = $DispName
                                Version   = $Ver
                                Publisher = $Pub
                            })
                        }
                        finally {
                            if ($SubKey) { $SubKey.Close() }
                        }
                    }
                }
                finally {
                    if ($RootKey) { $RootKey.Close() }
                }
            }
            if ($Apps.Count -gt 0) {
                return @($Apps | Sort-Object Name)
            }
        }
        catch {
            $Seen.Clear()
            $Apps.Clear()
        }
        finally {
            if ($BaseKey) { $BaseKey.Close() }
        }
    }

    $HKLM = [uint32]2147483650
    foreach ($Root in $Roots) {
        $Enum = Invoke-CimMethod -CimSession $Session -Namespace "root/default" -ClassName "StdRegProv" -MethodName "EnumKey" -Arguments @{
            hDefKey     = $HKLM
            sSubKeyName = $Root
        } -ErrorAction SilentlyContinue
        if (-not $Enum -or -not $Enum.sNames) { continue }

        foreach ($Sub in @($Enum.sNames)) {
            $KeyPath = "$Root\$Sub"
            $DispName = Get-RemoteRegistryString -Session $Session -Hive $HKLM -SubKey $KeyPath -ValueName "DisplayName"
            if (-not $DispName) { continue }

            $Ver = Get-RemoteRegistryString -Session $Session -Hive $HKLM -SubKey $KeyPath -ValueName "DisplayVersion"
            $Pub = Get-RemoteRegistryString -Session $Session -Hive $HKLM -SubKey $KeyPath -ValueName "Publisher"

            $Sig = "$DispName|$Ver"
            if ($Seen.ContainsKey($Sig)) { continue }
            $Seen[$Sig] = $true

            $Apps.Add([PSCustomObject]@{
                Name      = $DispName
                Version   = $Ver
                Publisher = $Pub
            })
        }
    }

    return @($Apps | Sort-Object Name)
}

function Show-InstalledAppsView {
    param([Parameter(Mandatory = $true)][string]$ComputerName)

    Clear-Host
    Write-SdtHeader -Title "Installed Apps - $ComputerName" -Banner
    Write-Host " Reading Uninstall registry keys..." -ForegroundColor DarkGray

    $Apps = @()
    $Session = $null
    try {
        $Session = New-SdtCimSession -ComputerName $ComputerName
        $Apps = @(Get-RemoteInstalledApps -Session $Session -ComputerName $ComputerName)
    }
    catch {
        Write-Host " Could not query installed apps on ${ComputerName}: $($_.Exception.Message)" -ForegroundColor Red
        Read-Host " Press Enter to return" | Out-Null
        return
    }
    finally {
        if ($Session) { Remove-CimSession -CimSession $Session -ErrorAction SilentlyContinue }
    }

    $AppFilter = ""
    while ($true) {
        $Title = if ($AppFilter) { "Installed Apps - $ComputerName (filter: $AppFilter)" } else { "Installed Apps - $ComputerName ($($Apps.Count) total)" }
        Clear-Host
        Write-SdtHeader -Title $Title -Banner

        $Filtered = @($Apps | Where-Object {
            -not $AppFilter -or
            $_.Name.IndexOf($AppFilter, [System.StringComparison]::OrdinalIgnoreCase) -ge 0 -or
            $_.Publisher.IndexOf($AppFilter, [System.StringComparison]::OrdinalIgnoreCase) -ge 0 -or
            $_.Version.IndexOf($AppFilter, [System.StringComparison]::OrdinalIgnoreCase) -ge 0
        })

        $W = Get-SdtDisplayWidth
        $VerW = 18
        $PubW = 28
        $NameW = [Math]::Max(26, $W - 8 - $VerW - $PubW)

        Write-Host ("  {0,-$NameW} {1,-$VerW} {2}" -f "Application", "Version", "Publisher") -ForegroundColor Cyan
        Write-SdtRule -Color "DarkGray" -Width $W

        $Limit = 35
        $ToShow = @($Filtered | Select-Object -First $Limit)
        if ($ToShow.Count -eq 0) {
            Write-Host "  No applications matched '$AppFilter'." -ForegroundColor Yellow
        }
        else {
            foreach ($A in $ToShow) {
                $Nm = Format-SdtCell -Value $A.Name -MaxWidth $NameW -Default ""
                $Vr = Format-SdtCell -Value $A.Version -MaxWidth $VerW -Default ""
                $Pb = Format-SdtCell -Value $A.Publisher -MaxWidth $PubW -Default ""
                Write-Host ("  {0,-$NameW} " -f $Nm) -ForegroundColor White -NoNewline
                Write-Host ("{0,-$VerW} " -f $Vr) -ForegroundColor Cyan -NoNewline
                Write-Host $Pb -ForegroundColor DarkGray
            }
            if ($Filtered.Count -gt $Limit) {
                Write-Host ""
                Write-Host "  Showing $Limit of $($Filtered.Count) apps. Type a keyword to filter." -ForegroundColor DarkGray
            }
        }

        Write-Host ""
        Write-Host "  [/text] Filter   [/] Clear   [Enter] Return to Processes > " -ForegroundColor Cyan -NoNewline
        $Pick = Read-PromptLine
        if (-not $Pick -or -not $Pick.Trim()) { return }
        $Pick = $Pick.Trim()
        if ($Pick -eq "/") { $AppFilter = "" }
        elseif ($Pick.StartsWith("/")) { $AppFilter = $Pick.Substring(1).Trim() }
        else { $AppFilter = $Pick }
    }
}

if ($AsLibrary) { return }

Write-SdtHeader -Title "Remote Processes & Installed Apps"

$RawInput = if ($Target -and $Target.Trim()) { $Target.Trim() } else { Read-Host "Enter computer name (optional filter, e.g. 'PC042 chrome' or 'PC042 apps')" }
if ([string]::IsNullOrWhiteSpace($RawInput)) {
    Write-Host "Operation cancelled." -ForegroundColor Yellow
    exit 0
}

$Parts = @($RawInput -split '\s+' | Where-Object { $_ })
$Computer = Resolve-SdtComputerInput -Name $Parts[0]
$InlineFilter = if ($Parts.Count -ge 2) { ($Parts[1..($Parts.Count - 1)] -join " ").Trim() } else { "" }

if (-not $Computer) {
    Write-Host "Please enter a valid computer name." -ForegroundColor Yellow
    exit 1
}

Set-SdtLastTarget -Target $Computer -Kind "pc"

if ($InlineFilter -ieq "apps") {
    Show-InstalledAppsView -ComputerName $Computer
    exit 0
}

$ProcFilter = $InlineFilter

while ($true) {
    $Heading = if ($ProcFilter) { "Remote Processes - $Computer (filter: $ProcFilter)" } else { "Remote Processes - $Computer (Top 15 by RAM)" }
    Clear-Host
    Write-SdtHeader -Title $Heading -Banner

    $Procs = @()
    $ErrMsg = ""
    $Session = $null
    try {
        $Session = New-SdtCimSession -ComputerName $Computer
        $AllProcs = @(Get-CimInstance -CimSession $Session -ClassName Win32_Process -ErrorAction Stop)
        $Procs = @($AllProcs | Where-Object {
            -not $ProcFilter -or ($_.Name -and $_.Name.IndexOf($ProcFilter, [System.StringComparison]::OrdinalIgnoreCase) -ge 0)
        } | Sort-Object WorkingSetSize -Descending | Select-Object -First 15)
    }
    catch {
        $ErrMsg = $_.Exception.Message
    }
    finally {
        if ($Session) { Remove-CimSession -CimSession $Session -ErrorAction SilentlyContinue }
    }

    if ($ErrMsg) {
        Write-Host " Could not query processes on ${Computer}: $ErrMsg" -ForegroundColor Red
        exit 1
    }

    $W = Get-SdtDisplayWidth
    Write-Host ("  {0,2}  {1,7}  {2,-30} {3,10}  {4,9}  {5,8}" -f "#", "PID", "Process Name", "RAM (MB)", "Handles", "Threads") -ForegroundColor Cyan
    Write-SdtRule -Color "DarkGray" -Width $W

    if ($Procs.Count -eq 0) {
        Write-Host "  No processes matched '$ProcFilter'." -ForegroundColor Yellow
    }
    else {
        for ($i = 0; $i -lt $Procs.Count; $i++) {
            $P = $Procs[$i]
            $RamMB = [Math]::Round(([double]$P.WorkingSetSize) / 1MB, 1)
            $RamCol = if ($RamMB -ge 1024) { "Red" } elseif ($RamMB -ge 400) { "Yellow" } else { "White" }
            $Name = Format-SdtCell -Value $P.Name -MaxWidth 30 -Default ""
            $IsProt = $ProtectedProcesses -contains ([string]$P.Name).ToLowerInvariant()
            $NameCol = if ($IsProt) { "DarkGray" } else { "White" }

            Write-Host ("  {0,2}  " -f ($i + 1)) -ForegroundColor Yellow -NoNewline
            Write-Host ("{0,7}  " -f $P.ProcessId) -ForegroundColor DarkGray -NoNewline
            Write-Host ("{0,-30} " -f $Name) -ForegroundColor $NameCol -NoNewline
            Write-Host ("{0,10:N1}  " -f $RamMB) -ForegroundColor $RamCol -NoNewline
            Write-Host ("{0,9}  " -f $P.HandleCount) -ForegroundColor Gray -NoNewline
            Write-Host ("{0,8}" -f $P.ThreadCount) -ForegroundColor DarkGray
        }
    }

    Write-Host ""
    Write-Host "  [K] End process #   [A] Installed apps   [/text] Filter   [/] Clear   [R] Refresh   [Enter] Back" -ForegroundColor Gray
    Write-Host " Choice > " -ForegroundColor Cyan -NoNewline
    $Act = Read-PromptLine
    if (-not $Act -or -not $Act.Trim()) { break }
    $Act = $Act.Trim()

    if ($Act -ieq "R") { continue }
    if ($Act -ieq "A") {
        Show-InstalledAppsView -ComputerName $Computer
        continue
    }
    if ($Act.StartsWith("/")) {
        $ProcFilter = $Act.Substring(1).Trim()
        continue
    }
    if ($Act -ieq "K") {
        $PickNumStr = Read-Host " Enter process # (1-$($Procs.Count)) to end (Enter to cancel)"
        if (-not $PickNumStr -or -not $PickNumStr.Trim()) { continue }
        $Idx = 0
        if (-not [int]::TryParse($PickNumStr.Trim(), [ref]$Idx) -or $Idx -lt 1 -or $Idx -gt $Procs.Count) {
            Write-Host " Invalid selection." -ForegroundColor Yellow
            Start-Sleep -Milliseconds 800
            continue
        }
        $Victim = $Procs[$Idx - 1]
        if ($ProtectedProcesses -contains ([string]$Victim.Name).ToLowerInvariant()) {
            Write-Host " Blocked: '$($Victim.Name)' is a protected system/security process." -ForegroundColor Red
            $null = Write-SdtAuditEvent -Action "remote.kill_process" -Target $Computer -Outcome "BLOCKED" -Details "Blocked termination of protected process $($Victim.Name)"
            Start-Sleep -Milliseconds 1200
            continue
        }
        if (-not (Read-SdtYesNo -Prompt "End process '$($Victim.Name)' (PID $($Victim.ProcessId)) on $Computer?")) { continue }

        $KillSession = $null
        try {
            $KillSession = New-SdtCimSession -ComputerName $Computer
            $LiveProc = Get-CimInstance -CimSession $KillSession -ClassName Win32_Process -Filter "ProcessId=$($Victim.ProcessId)" -ErrorAction Stop
            if ($LiveProc) {
                if (([string]$LiveProc.Name) -ine ([string]$Victim.Name)) {
                    Write-Host " Aborted: PID $($Victim.ProcessId) now belongs to '$($LiveProc.Name)' (expected '$($Victim.Name)')." -ForegroundColor Yellow
                }
                elseif ($ProtectedProcesses -contains ([string]$LiveProc.Name).ToLowerInvariant()) {
                    Write-Host " Blocked: '$($LiveProc.Name)' is a protected system/security process." -ForegroundColor Red
                }
                else {
                    $Res = Invoke-CimMethod -InputObject $LiveProc -MethodName Terminate -ErrorAction Stop
                    if ($Res.ReturnValue -eq 0) {
                        Write-Host " Ended '$($Victim.Name)' (PID $($Victim.ProcessId)) on $Computer." -ForegroundColor Green
                        $null = Write-SdtAuditEvent -Action "remote.kill_process" -Target $Computer -Outcome "OK" -Details "Ended $($Victim.Name) (PID $($Victim.ProcessId))"
                    }
                    else {
                        Write-Host " Terminate returned code $($Res.ReturnValue) (access denied or already exited)." -ForegroundColor Yellow
                    }
                }
            }
        }
        catch {
            Write-Host " Could not end process: $($_.Exception.Message)" -ForegroundColor Red
        }
        finally {
            if ($KillSession) { Remove-CimSession -CimSession $KillSession -ErrorAction SilentlyContinue }
        }
        Start-Sleep -Milliseconds 1000
        continue
    }

    $ProcFilter = $Act
}
