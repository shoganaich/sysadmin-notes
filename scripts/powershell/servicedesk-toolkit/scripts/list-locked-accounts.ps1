#Requires -Version 5.1

<#
.SYNOPSIS
    Lists all currently locked-out Active Directory user accounts.

.DESCRIPTION
    Queries the PDC emulator (when reachable) for all locked-out user accounts,
    shows username, display name, lockout time, and department sorted newest
    first, and lets you unlock one from the list if needed.

.NOTES
    Read-only unless you pick an account number to unlock.
#>

param([string]$Target = "")

$ErrorActionPreference = "Stop"

Import-Module (Join-Path $PSScriptRoot "..\lib\ServiceDeskToolkit.psm1") -DisableNameChecking
Reset-SdtHeaderState

if (-not (Import-SdtAdModule)) { exit 1 }

Write-SdtHeader -Title "Currently Locked-Out Accounts"

# Query the PDC emulator when possible because account lockouts replicate to it immediately.
$TargetServer = $null
try {
    $TargetServer = (Get-ADDomain -ErrorAction Stop).PDCEmulator
}
catch {
    $TargetServer = $null
}

$SearchParams = @{
    LockedOut   = $true
    UsersOnly   = $true
    ErrorAction = "Stop"
}
if ($TargetServer) { $SearchParams.Server = $TargetServer }

try {
    $LockedUsers = @(Search-ADAccount @SearchParams)
}
catch {
    Write-Host "Failed to query locked-out accounts." -ForegroundColor Red
    Write-Host "Details: $($_.Exception.Message)" -ForegroundColor DarkRed
    exit 1
}

if ($LockedUsers.Count -eq 0) {
    Write-Host "No Active Directory user accounts are currently locked out." -ForegroundColor Green
    exit 0
}

$Rows = New-Object System.Collections.Generic.List[object]
foreach ($Account in $LockedUsers) {
    $DetailsParams = @{
        Identity    = $Account.DistinguishedName
        Properties  = @("DisplayName", "Department", "LockoutTime", "Enabled")
        ErrorAction = "SilentlyContinue"
    }
    if ($TargetServer) { $DetailsParams.Server = $TargetServer }

    $User = Get-ADUser @DetailsParams

    $LockTime = $null
    $LockText = "N/A"
    if ($User -and $User.LockoutTime -and [int64]$User.LockoutTime -gt 0) {
        try {
            $LockTime = [DateTime]::FromFileTime([int64]$User.LockoutTime)
            $LockText = Format-SdtDate -Value $LockTime -Format "dd-MM HH:mm:ss"
        }
        catch {
            $LockText = "N/A"
        }
    }

    $Rows.Add([PSCustomObject]@{
        SamAccountName    = $Account.SamAccountName
        DistinguishedName = $Account.DistinguishedName
        DisplayName       = if ($User -and $User.DisplayName) { $User.DisplayName } else { $Account.Name }
        Department        = if ($User -and $User.Department) { $User.Department } else { "" }
        Enabled           = if ($null -ne $User) { [bool]$User.Enabled } else { $true }
        LockoutTime       = $LockTime
        LockoutText       = $LockText
    })
}

$Sorted = @($Rows | Sort-Object LockoutTime -Descending)

$W = Get-SdtDisplayWidth
$ColLock = 16
$Flex = [Math]::Max(48, $W - 7 - $ColLock - 3)
$ColUser = [Math]::Max(18, [int][Math]::Floor($Flex * 0.28))
$ColName = [Math]::Max(20, [int][Math]::Floor($Flex * 0.40))
$ColDept = [Math]::Max(10, $Flex - $ColUser - $ColName)

Write-Host ("  Found {0} locked-out account(s):" -f $Sorted.Count) -ForegroundColor Yellow
Write-Host ""
Write-Host ("  {0,3}  {1,-$ColUser} {2,-$ColName} {3,-$ColLock} {4,-$ColDept}" -f "#", "Username", "Display Name", "Locked At", "Department") -ForegroundColor Cyan
Write-SdtRule

for ($i = 0; $i -lt $Sorted.Count; $i++) {
    $Row = $Sorted[$i]
    $UserCol = Format-SdtCell -Value $Row.SamAccountName -MaxWidth $ColUser
    $NameText = Format-SdtCell -Value $Row.DisplayName -MaxWidth $ColName
    $DeptText = Format-SdtCell -Value $Row.Department -MaxWidth $ColDept -Default ""

    $Color = if ($Row.Enabled) { "White" } else { "DarkGray" }
    Write-Host ("  {0,3}  {1,-$ColUser} {2,-$ColName} {3,-$ColLock} {4,-$ColDept}" -f ($i + 1), $UserCol, $NameText, $Row.LockoutText, $DeptText) -ForegroundColor $Color
}

Write-Host ""
$Pick = Read-Host "Enter a number to unlock that account (or press Enter to return)"
if (-not $Pick -or -not $Pick.Trim()) {
    exit 0
}

$PickNum = 0
if (-not [int]::TryParse($Pick.Trim(), [ref]$PickNum) -or $PickNum -lt 1 -or $PickNum -gt $Sorted.Count) {
    Write-Host "Invalid selection." -ForegroundColor Yellow
    exit 1
}

$Selected = $Sorted[$PickNum - 1]
Set-SdtLastTarget -Target $Selected.SamAccountName -Kind "user"

if (-not (Read-SdtYesNo -Prompt "Unlock '$($Selected.SamAccountName)' ($($Selected.DisplayName))?")) {
    Write-Host "Cancelled." -ForegroundColor Yellow
    exit 0
}

try {
    $UnlockParams = @{
        Identity    = $Selected.DistinguishedName
        Confirm     = $false
        ErrorAction = "Stop"
    }
    if ($TargetServer) { $UnlockParams.Server = $TargetServer }

    Unlock-ADAccount @UnlockParams
    Write-Host ""
    Write-Host "Account '$($Selected.SamAccountName)' unlocked successfully." -ForegroundColor Green
    $null = Write-SdtAuditEvent -Action "ad.unlock" -Target $Selected.SamAccountName -Outcome "OK" -Details "Unlocked AD account from locked-accounts list"
}
catch {
    Write-Host ""
    Write-Host "Failed to unlock '$($Selected.SamAccountName)': $($_.Exception.Message)" -ForegroundColor Red
    $null = Write-SdtAuditEvent -Action "ad.unlock" -Target $Selected.SamAccountName -Outcome "ERROR" -Details $_.Exception.Message
    exit 1
}

exit 0
