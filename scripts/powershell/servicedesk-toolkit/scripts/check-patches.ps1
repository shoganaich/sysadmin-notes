#Requires -Version 5.1

<#
.SYNOPSIS
    Checks a remote computer's OS build, installed Windows Updates (KBs), and pending reboot status.

.DESCRIPTION
    Uses native read-only CIM queries to read:
      - Win32_OperatingSystem (OS edition, build, architecture, last boot time)
      - StdRegProv HKLM keys (DisplayVersion/UBR and 4 pending reboot indicators)
      - Win32_QuickFixEngineering (installed Windows Update KBs, newest first)
    Supports interactive KB filtering, refresh, and copying a ticket-ready summary.

.NOTES
    Read-only; requires local admin rights on the target computer.
#>

param(
    [string]$Target = "",
    [switch]$AsLibrary
)

$ErrorActionPreference = "Stop"

Import-Module (Join-Path $PSScriptRoot "..\lib\ServiceDeskToolkit.psm1") -DisableNameChecking
Reset-SdtHeaderState

$script:HklmHive = [uint32]2147483650

function Get-RemoteRegString {
    param(
        [Parameter(Mandatory = $true)]$Session,
        [Parameter(Mandatory = $true)][string]$SubKey,
        [Parameter(Mandatory = $true)][string]$ValueName
    )
    $Res = Invoke-CimMethod -CimSession $Session -Namespace "root/default" -ClassName "StdRegProv" -MethodName "GetStringValue" -Arguments @{
        hDefKey     = $script:HklmHive
        sSubKeyName = $SubKey
        sValueName  = $ValueName
    } -ErrorAction SilentlyContinue
    if ($Res -and $Res.ReturnValue -eq 0 -and $Res.sValue) { return [string]$Res.sValue }
    return ""
}

function Get-RemoteRegDword {
    param(
        [Parameter(Mandatory = $true)]$Session,
        [Parameter(Mandatory = $true)][string]$SubKey,
        [Parameter(Mandatory = $true)][string]$ValueName
    )
    $Res = Invoke-CimMethod -CimSession $Session -Namespace "root/default" -ClassName "StdRegProv" -MethodName "GetDWORDValue" -Arguments @{
        hDefKey     = $script:HklmHive
        sSubKeyName = $SubKey
        sValueName  = $ValueName
    } -ErrorAction SilentlyContinue
    if ($Res -and $Res.ReturnValue -eq 0 -and $null -ne $Res.uValue) { return [int]$Res.uValue }
    return $null
}

function Test-RemoteRegKeyExists {
    param(
        [Parameter(Mandatory = $true)]$Session,
        [Parameter(Mandatory = $true)][string]$SubKey
    )
    $Res = Invoke-CimMethod -CimSession $Session -Namespace "root/default" -ClassName "StdRegProv" -MethodName "EnumKey" -Arguments @{
        hDefKey     = $script:HklmHive
        sSubKeyName = $SubKey
    } -ErrorAction SilentlyContinue
    return [bool]($Res -and $Res.ReturnValue -eq 0)
}

function Get-RemotePendingRebootReasons {
    param([Parameter(Mandatory = $true)]$Session)

    $Reasons = New-Object System.Collections.Generic.List[string]

    if (Test-RemoteRegKeyExists -Session $Session -SubKey "SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending") {
        $Reasons.Add("Component Based Servicing (CBS RebootPending)")
    }
    if (Test-RemoteRegKeyExists -Session $Session -SubKey "SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired") {
        $Reasons.Add("Windows Update (RebootRequired)")
    }

    $Pfr = Invoke-CimMethod -CimSession $Session -Namespace "root/default" -ClassName "StdRegProv" -MethodName "GetMultiStringValue" -Arguments @{
        hDefKey     = $script:HklmHive
        sSubKeyName = "SYSTEM\CurrentControlSet\Control\Session Manager"
        sValueName  = "PendingFileRenameOperations"
    } -ErrorAction SilentlyContinue
    if ($Pfr -and $Pfr.ReturnValue -eq 0 -and $Pfr.sValue -and @($Pfr.sValue).Count -gt 0) {
        $Reasons.Add("PendingFileRenameOperations ($((@($Pfr.sValue)).Count) entries)")
    }

    $ActiveName = Get-RemoteRegString -Session $Session -SubKey "SYSTEM\CurrentControlSet\Control\ComputerName\ActiveComputerName" -ValueName "ComputerName"
    $PendingName = Get-RemoteRegString -Session $Session -SubKey "SYSTEM\CurrentControlSet\Control\ComputerName\ComputerName" -ValueName "ComputerName"
    if ($ActiveName -and $PendingName -and $ActiveName -ine $PendingName) {
        $Reasons.Add("Pending computer rename ($ActiveName -> $PendingName)")
    }

    return $Reasons.ToArray()
}

function Parse-HotFixDate {
    param($RawDate)
    if ($null -eq $RawDate) { return [datetime]::MinValue }
    if ($RawDate -is [datetime]) { return $RawDate }
    $Text = ([string]$RawDate).Trim()
    if (-not $Text) { return [datetime]::MinValue }
    $Dt = [datetime]::MinValue
    if ([datetime]::TryParse($Text, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$Dt)) {
        return $Dt
    }
    if ([datetime]::TryParse($Text, [ref]$Dt)) { return $Dt }
    return [datetime]::MinValue
}

if ($AsLibrary) { return }

Write-SdtHeader -Title "OS Build, Patches & Pending Reboot"

$RawInput = if ($Target -and $Target.Trim()) { $Target.Trim() } else { Read-Host "Enter computer name or IP (Enter to cancel)" }
if ([string]::IsNullOrWhiteSpace($RawInput)) {
    Write-Host "Operation cancelled." -ForegroundColor Yellow
    exit 0
}

$Computer = Resolve-SdtComputerInput -Name $RawInput
if (-not $Computer) { exit 1 }

Set-SdtLastTarget -Target $Computer -Kind "pc"

$Filter = ""
$NeedReload = $true
$OsInfo = $null
$DisplayVer = ""
$Ubr = $null
$RebootReasons = @()
$HotFixes = @()

while ($true) {
    if ($NeedReload) {
        $NeedReload = $false
        Clear-Host
        Write-SdtHeader -Title "OS Build & Patches - $Computer" -Banner
        Write-Host " Querying OS build, pending reboot flags, and Windows Updates via CIM..." -ForegroundColor DarkGray

        $Session = $null
        try {
            $Session = New-SdtCimSession -ComputerName $Computer
            $OsInfo = Get-CimInstance -CimSession $Session -ClassName Win32_OperatingSystem -ErrorAction Stop

            $DisplayVer = Get-RemoteRegString -Session $Session -SubKey "SOFTWARE\Microsoft\Windows NT\CurrentVersion" -ValueName "DisplayVersion"
            if (-not $DisplayVer) {
                $DisplayVer = Get-RemoteRegString -Session $Session -SubKey "SOFTWARE\Microsoft\Windows NT\CurrentVersion" -ValueName "ReleaseId"
            }

            $Ubr = Get-RemoteRegDword -Session $Session -SubKey "SOFTWARE\Microsoft\Windows NT\CurrentVersion" -ValueName "UBR"
            $RebootReasons = @(Get-RemotePendingRebootReasons -Session $Session)

            $RawQfe = @(Get-CimInstance -CimSession $Session -ClassName Win32_QuickFixEngineering -ErrorAction SilentlyContinue)
            $HotFixes = @($RawQfe | ForEach-Object {
                $Dt = Parse-HotFixDate -RawDate $_.InstalledOn
                [PSCustomObject]@{
                    HotFixID    = [string]$_.HotFixID
                    Description = [string]$_.Description
                    InstalledBy = [string]$_.InstalledBy
                    DateObj     = $Dt
                    DateText    = if ($Dt -gt [datetime]::MinValue) { $Dt.ToString("dd-MM-yyyy") } else { "Unknown" }
                }
            } | Sort-Object DateObj, HotFixID -Descending)
        }
        catch {
            Write-Host ""
            Write-Host " Could not query ${Computer} via CIM: $($_.Exception.Message)" -ForegroundColor Red
            exit 1
        }
        finally {
            if ($Session) { Remove-CimSession -CimSession $Session -ErrorAction SilentlyContinue }
        }
    }

    $Title = if ($Filter) { "OS Build & Patches - $Computer (filter: $Filter)" } else { "OS Build & Patches - $Computer" }
    Clear-Host
    Write-SdtHeader -Title $Title -Banner

    $BuildText = [string]$OsInfo.BuildNumber
    if ($null -ne $Ubr) { $BuildText = "$BuildText.$Ubr" }
    $VerSuffix = if ($DisplayVer) { "$DisplayVer (Build $BuildText)" } else { "Build $BuildText" }
    $BootText = Format-SdtDate -Value $OsInfo.LastBootUpTime
    $Span = (Get-Date) - [datetime]$OsInfo.LastBootUpTime
    $UptimeText = "{0}d {1}h {2}m (boot {3})" -f [int]$Span.TotalDays, $Span.Hours, $Span.Minutes, $BootText
    $UptimeColor = if ($Span.TotalDays -ge 7) { "Yellow" } else { "Green" }

    Write-SdtField -Label "Operating System" -Value ("$($OsInfo.Caption)".Trim()) -Color "White" -Width 18
    Write-SdtField -Label "Version / Build"  -Value "$VerSuffix | $($OsInfo.OSArchitecture)" -Color "Cyan" -Width 18
    Write-SdtField -Label "Uptime"           -Value $UptimeText -Color $UptimeColor -Width 18
    Write-SdtField -Label "Total KBs Found"  -Value "$($HotFixes.Count)" -Color "White" -Width 18

    if ($RebootReasons.Count -eq 0) {
        Write-SdtField -Label "Pending Reboot" -Value "No" -Color "Green" -Width 18
    }
    else {
        Write-SdtField -Label "Pending Reboot" -Value "YES ($($RebootReasons.Count) indicator(s))" -Color "Yellow" -Width 18
        foreach ($Reason in $RebootReasons) {
            Write-Host "    - $Reason" -ForegroundColor Yellow
        }
    }

    $Shown = @($HotFixes | Where-Object {
        -not $Filter -or
        $_.HotFixID.IndexOf($Filter, [System.StringComparison]::OrdinalIgnoreCase) -ge 0 -or
        $_.Description.IndexOf($Filter, [System.StringComparison]::OrdinalIgnoreCase) -ge 0 -or
        $_.DateText.IndexOf($Filter, [System.StringComparison]::OrdinalIgnoreCase) -ge 0
    })

    $Limit = 15
    $TopList = @($Shown | Select-Object -First $Limit)
    Write-SdtHeader -Title "Installed Updates (showing $($TopList.Count) of $($Shown.Count), newest first)" -SubSection

    $W = Get-SdtDisplayWidth
    Write-Host ("  {0,-14} {1,-14} {2,-26} {3}" -f "KB ID", "Installed", "Type", "Installed By") -ForegroundColor Cyan
    Write-SdtRule -Color "DarkGray" -Width $W

    if ($TopList.Count -eq 0) {
        Write-Host "  No updates matched '$Filter'." -ForegroundColor Yellow
    }
    else {
        foreach ($Kb in $TopList) {
            $Desc = Format-SdtCell -Value $Kb.Description -MaxWidth 26 -Default "Update"
            $By = Format-SdtCell -Value $Kb.InstalledBy -MaxWidth 32 -Default "-"
            Write-Host ("  {0,-14} " -f $Kb.HotFixID) -ForegroundColor Yellow -NoNewline
            Write-Host ("{0,-14} " -f $Kb.DateText) -ForegroundColor White -NoNewline
            Write-Host ("{0,-26} " -f $Desc) -ForegroundColor Gray -NoNewline
            Write-Host $By -ForegroundColor DarkGray
        }
    }

    Write-Host ""
    Write-Host "  [/text] Filter KBs   [/] Clear   [C] Copy summary   [R] Refresh   [Enter] Back" -ForegroundColor DarkGray
    Write-Host " Choice > " -ForegroundColor Cyan -NoNewline
    $Pick = $null
    try {
        if (-not [System.Console]::IsInputRedirected) { $Pick = [System.Console]::ReadLine() }
        else { $Pick = Read-Host }
    }
    catch { $Pick = Read-Host }
    if (-not $Pick -or -not $Pick.Trim()) { break }
    $Pick = $Pick.Trim()

    if ($Pick -ieq "R") { $NeedReload = $true; continue }
    if ($Pick -eq "/") { $Filter = ""; continue }
    if ($Pick.StartsWith("/")) { $Filter = $Pick.Substring(1).Trim(); continue }

    if ($Pick -ieq "C") {
        $PendingSummary = if ($RebootReasons.Count -gt 0) { "YES (" + ($RebootReasons -join "; ") + ")" } else { "No" }
        $CopyLines = New-Object System.Collections.Generic.List[string]
        $CopyLines.Add("Host: $Computer")
        $CopyLines.Add("OS: $($OsInfo.Caption) - $VerSuffix")
        $CopyLines.Add("Uptime: $UptimeText")
        $CopyLines.Add("Pending Reboot: $PendingSummary")
        $CopyLines.Add("Latest KBs:")
        foreach ($Kb in @($HotFixes | Select-Object -First 5)) {
            $CopyLines.Add("- $($Kb.HotFixID) ($($Kb.DateText)) $($Kb.Description)")
        }
        try {
            Set-Clipboard -Value ($CopyLines -join "`r`n") -ErrorAction Stop
            Write-Host " Patch summary copied to clipboard." -ForegroundColor Green
        }
        catch {
            Write-Host " Could not copy to clipboard." -ForegroundColor Yellow
        }
        Start-Sleep -Milliseconds 900
        continue
    }

    $Filter = $Pick
}
