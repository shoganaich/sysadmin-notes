#Requires -Version 5.1

<#
.SYNOPSIS
    Compares Active Directory group memberships between two users.

.DESCRIPTION
    Compares a reference user (User 1) against a target user (User 2) and lists
    groups only in User 1, groups only in User 2, and the shared group count.
    Offers to copy missing group names to the clipboard for access requests.

.NOTES
    Read-only; makes no changes to Active Directory.
    Example: .\compare-user-groups.ps1 -Target "refuser targetuser"
#>

param([string]$Target = "")

$ErrorActionPreference = "Stop"

Import-Module (Join-Path $PSScriptRoot "..\lib\ServiceDeskToolkit.psm1") -DisableNameChecking
Reset-SdtHeaderState

if (-not (Import-SdtAdModule)) { exit 1 }

Write-SdtHeader -Title "Compare User AD Groups"

$User1Input = ""
$User2Input = ""
if ($Target -and $Target.Trim()) {
    $Parts = @($Target.Trim() -split '[\s,]+')
    if ($Parts.Count -ge 1) { $User1Input = $Parts[0] }
    if ($Parts.Count -ge 2) { $User2Input = $Parts[1] }
}

if (-not $User1Input) { $User1Input = Read-Host "Reference user (User 1)" }
if ([string]::IsNullOrWhiteSpace($User1Input)) {
    Write-Host "Cancelled." -ForegroundColor Yellow
    exit 0
}
if (-not $User2Input) { $User2Input = Read-Host "Target user (User 2)" }
if ([string]::IsNullOrWhiteSpace($User2Input)) {
    Write-Host "Cancelled." -ForegroundColor Yellow
    exit 0
}

try {
    $User1 = Get-ADUser -Identity $User1Input.Trim() -Properties DisplayName -ErrorAction Stop
}
catch {
    Write-Host "User '$User1Input' was not found in Active Directory." -ForegroundColor Red
    exit 1
}

try {
    $User2 = Get-ADUser -Identity $User2Input.Trim() -Properties DisplayName -ErrorAction Stop
}
catch {
    Write-Host "User '$User2Input' was not found in Active Directory." -ForegroundColor Red
    exit 1
}

Set-SdtLastTarget -Target $User2.SamAccountName -Kind "user"

$Res1 = Get-SdtAdPrincipalGroups -DistinguishedName $User1.DistinguishedName
$Res2 = Get-SdtAdPrincipalGroups -DistinguishedName $User2.DistinguishedName
$Groups1 = @($Res1.Groups | ForEach-Object { $_.Name } | Sort-Object -Unique)
$Groups2 = @($Res2.Groups | ForEach-Object { $_.Name } | Sort-Object -Unique)

$Only1 = @($Groups1 | Where-Object { $Groups2 -notcontains $_ })
$Only2 = @($Groups2 | Where-Object { $Groups1 -notcontains $_ })
$Shared = @($Groups1 | Where-Object { $Groups2 -contains $_ })

Write-Host ""
Write-SdtField -Label "User 1 (reference)" -Value ("{0} ({1}) - {2} group(s)" -f $User1.SamAccountName, $User1.DisplayName, $Groups1.Count) -Width 19
Write-SdtField -Label "User 2 (target)" -Value ("{0} ({1}) - {2} group(s)" -f $User2.SamAccountName, $User2.DisplayName, $Groups2.Count) -Width 19
Write-SdtField -Label "Shared groups" -Value $Shared.Count -Width 19 -Color "DarkGray"

Write-Host ""
Write-Host ("Only in {0} ({1}) - missing from {2}:" -f $User1.SamAccountName, $Only1.Count, $User2.SamAccountName) -ForegroundColor Yellow
if ($Only1.Count -eq 0) {
    Write-Host "  (none)" -ForegroundColor DarkGray
}
else {
    foreach ($G in $Only1) { Write-Host "  + $G" -ForegroundColor Yellow }
}

Write-Host ""
Write-Host ("Only in {0} ({1}):" -f $User2.SamAccountName, $Only2.Count) -ForegroundColor Cyan
if ($Only2.Count -eq 0) {
    Write-Host "  (none)" -ForegroundColor DarkGray
}
else {
    foreach ($G in $Only2) { Write-Host "  - $G" -ForegroundColor Cyan }
}

if ($Only1.Count -gt 0) {
    Write-Host ""
    if (Read-SdtYesNo -Prompt "Copy groups missing from $($User2.SamAccountName) to clipboard?") {
        $Text = $Only1 -join "`r`n"
        try {
            Set-Clipboard -Value $Text -ErrorAction Stop
            Write-Host "Copied $($Only1.Count) group name(s) to the clipboard." -ForegroundColor Green
        }
        catch {
            Write-Host "Could not copy to clipboard." -ForegroundColor Yellow
        }
    }
}

exit 0
