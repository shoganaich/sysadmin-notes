#Requires -Version 5.1

<#
.SYNOPSIS
    Resets an Active Directory user password safely.

.DESCRIPTION
    Looks up the user, shows account warnings (privileged adminCount=1,
    disabled, or locked), asks for confirmation, prompts for the new password
    (visible or hidden with unmanaged BSTR SecureString comparison), optionally
    forces a password change at next sign-in, writes an audit event, and prints
    a ticket summary.

.NOTES
    Passwords are never written to files, audit logs, or summary output.
#>

param([string]$Target = "")

$ErrorActionPreference = "Stop"

Import-Module (Join-Path $PSScriptRoot "..\lib\ServiceDeskToolkit.psm1") -DisableNameChecking
Reset-SdtHeaderState

if (-not (Import-SdtAdModule)) { exit 1 }

Write-SdtHeader -Title "Reset Active Directory Password"

$Username = if ($Target -and $Target.Trim()) { $Target } else { Read-Host "Enter the username" }

if ([string]::IsNullOrWhiteSpace($Username)) {
    Write-Host ""
    Write-Host "Please enter a valid username." -ForegroundColor Yellow
    exit 1
}

$Username = $Username.Trim()

try {
    $User = Get-ADUser `
        -Identity $Username `
        -Properties DisplayName, Enabled, LockedOut, PasswordExpired,
                    PasswordNeverExpires, PasswordLastSet, AccountExpirationDate, adminCount `
        -ErrorAction Stop
}
catch {
    Write-Host ""
    Write-Host "User '$Username' was not found in Active Directory." -ForegroundColor Red
    Write-Host "Details: $($_.Exception.Message)" -ForegroundColor DarkRed
    exit 1
}

Set-SdtLastTarget -Target $User.SamAccountName -Kind "user"

$AccountStatus = if ($User.Enabled) { "Enabled" } else { "Disabled" }
$AccountColor = if ($User.Enabled) { "Green" } else { "Red" }
$LockStatus = if ($User.LockedOut) { "Locked" } else { "Not locked" }
$LockColor = if ($User.LockedOut) { "Yellow" } else { "Green" }
$PasswordStatus = if ($User.PasswordExpired) { "Expired" } elseif ($User.PasswordNeverExpires) { "Never expires" } else { "Valid" }
$PasswordColor = if ($User.PasswordExpired) { "Red" } else { "Green" }

Write-SdtHeader -Title "Account Information"
Write-SdtField -Label "Display name" -Value $User.DisplayName -Width 22
Write-SdtField -Label "Username" -Value $User.SamAccountName -Width 22
Write-SdtField -Label "Account status" -Value $AccountStatus -Width 22 -Color $AccountColor
Write-SdtField -Label "Lock status" -Value $LockStatus -Width 22 -Color $LockColor
Write-SdtField -Label "Password status" -Value $PasswordStatus -Width 22 -Color $PasswordColor
Write-SdtField -Label "Password last set" -Value (Format-SdtDate -Value $User.PasswordLastSet) -Width 22
Write-SdtField -Label "Account expiration" -Value (Format-SdtDate -Value $User.AccountExpirationDate -Default "Never") -Width 22

if ($User.PSObject.Properties["adminCount"] -and [int]$User.adminCount -eq 1) {
    Write-Host ""
    Write-Host "[ALERT] This is a protected / privileged AD account (adminCount = 1)." -ForegroundColor Red
    Write-Host "        Confirm you are authorized to reset a privileged account before continuing." -ForegroundColor Yellow
    if (-not (Read-SdtYesNo -Prompt "Proceed with password reset for privileged account '$($User.SamAccountName)'?")) {
        Write-Host ""
        Write-Host "Password reset cancelled." -ForegroundColor Yellow
        $null = Write-SdtAuditEvent -Action "ad.password_reset" -Target $User.SamAccountName -Outcome "CANCELLED" -Details "Cancelled reset of privileged account (adminCount=1)"
        exit 0
    }
}
if (-not $User.Enabled) {
    Write-Host ""
    Write-Host "[WARNING] The account is disabled. Resetting the password will not enable it." -ForegroundColor Yellow
}
if ($User.LockedOut) {
    Write-Host ""
    Write-Host "[WARNING] The account is currently locked. Resetting the password may not unlock it." -ForegroundColor Yellow
}

Write-Host ""
if (-not (Read-SdtYesNo -Prompt "Reset this account's password?")) {
    Write-Host ""
    Write-Host "Operation cancelled." -ForegroundColor Yellow
    exit 0
}

Write-Host ""
$ShowPassword = Read-SdtYesNo -Prompt "Show the password while typing?"

$NewPassword = $null
$ConfirmedPassword = $null
$NewPasswordText = $null
$ConfirmedPasswordText = $null

if ($ShowPassword) {
    Write-Host ""
    Write-Host "[WARNING] The password will be visible on the screen." -ForegroundColor Yellow
    Write-Host "Do not use this option during screen sharing or recorded sessions." -ForegroundColor Yellow
    Write-Host ""

    $NewPasswordText = Read-Host "Enter the new password"
    if (-not $NewPasswordText -or $NewPasswordText.Length -eq 0) {
        Write-Host ""
        Write-Host "The password cannot be empty." -ForegroundColor Yellow
        exit 1
    }

    $ConfirmedPasswordText = Read-Host "Confirm the new password"
    if ($NewPasswordText -cne $ConfirmedPasswordText) {
        Write-Host ""
        Write-Host "The passwords do not match." -ForegroundColor Yellow
        $NewPasswordText = $null
        $ConfirmedPasswordText = $null
        exit 1
    }

    $NewPassword = ConvertTo-SecureString -String $NewPasswordText -AsPlainText -Force
    $NewPasswordText = $null
    $ConfirmedPasswordText = $null
}
else {
    Write-Host ""
    Write-Host "The password will be hidden while typing." -ForegroundColor DarkGray
    Write-Host ""

    $NewPassword = Read-Host "Enter the new password" -AsSecureString
    if (-not $NewPassword -or $NewPassword.Length -eq 0) {
        Write-Host ""
        Write-Host "The password cannot be empty." -ForegroundColor Yellow
        if ($NewPassword) { $NewPassword.Dispose() }
        exit 1
    }

    $ConfirmedPassword = Read-Host "Confirm the new password" -AsSecureString
    if (-not $ConfirmedPassword -or $ConfirmedPassword.Length -eq 0) {
        Write-Host ""
        Write-Host "The confirmation password cannot be empty." -ForegroundColor Yellow
        $NewPassword.Dispose()
        if ($ConfirmedPassword) { $ConfirmedPassword.Dispose() }
        $NewPassword = $null
        $ConfirmedPassword = $null
        exit 1
    }

    if (-not (Compare-SdtSecureString -First $NewPassword -Second $ConfirmedPassword)) {
        Write-Host ""
        Write-Host "The passwords do not match." -ForegroundColor Yellow
        $NewPassword.Dispose()
        $ConfirmedPassword.Dispose()
        $NewPassword = $null
        $ConfirmedPassword = $null
        exit 1
    }

    $ConfirmedPassword.Dispose()
    $ConfirmedPassword = $null
}

Write-Host ""
$ChangeAtNextLogon = Read-SdtYesNo -Prompt "Require password change at next sign-in?"
$SkippedNeverExpires = $false

if ($ChangeAtNextLogon -and $User.PasswordNeverExpires) {
    Write-Host ""
    Write-Host "[WARNING] This account is set to 'Password never expires', so AD will not" -ForegroundColor Yellow
    Write-Host "allow 'Change password at next sign-in'. The password will be reset without it." -ForegroundColor Yellow

    if (-not (Read-SdtYesNo -Prompt "Continue with the reset?")) {
        Write-Host ""
        Write-Host "Operation cancelled." -ForegroundColor Yellow
        if ($NewPassword) { $NewPassword.Dispose() }
        $NewPassword = $null
        exit 0
    }

    $ChangeAtNextLogon = $false
    $SkippedNeverExpires = $true
}

try {
    Set-ADAccountPassword `
        -Identity $User.DistinguishedName `
        -Reset `
        -NewPassword $NewPassword `
        -Confirm:$false `
        -ErrorAction Stop
}
catch {
    Write-Host ""
    Write-Host "Failed to reset the password for '$($User.SamAccountName)'." -ForegroundColor Red
    Write-Host "Details: $($_.Exception.Message)" -ForegroundColor DarkRed
    $null = Write-SdtAuditEvent -Action "ad.password_reset" -Target $User.SamAccountName -Outcome "ERROR" -Details "Failed to reset AD password"
    exit 1
}
finally {
    if ($NewPassword) { $NewPassword.Dispose() }
    if ($ConfirmedPassword) { $ConfirmedPassword.Dispose() }
    $NewPassword = $null
    $ConfirmedPassword = $null
    $NewPasswordText = $null
    $ConfirmedPasswordText = $null
}

Write-Host ""
Write-Host "The password for '$($User.SamAccountName)' was reset successfully." -ForegroundColor Green

$ChangeAtLogonText = if ($SkippedNeverExpires) { "Not set (password never expires)" } else { "Not required" }
$ChangeAtLogonFailed = $false

if ($ChangeAtNextLogon) {
    try {
        Set-ADUser -Identity $User.DistinguishedName -ChangePasswordAtLogon $true -ErrorAction Stop
        $ChangeAtLogonText = "Required"
    }
    catch {
        $ChangeAtLogonFailed = $true
        $ChangeAtLogonText = "FAILED to set"
        Write-Host ""
        Write-Host "[WARNING] The password was reset, but 'Change password at next sign-in' could not be set." -ForegroundColor Yellow
        Write-Host "Details: $($_.Exception.Message)" -ForegroundColor DarkYellow
        Write-Host "Do NOT reset the password again. Set the option manually in ADUC." -ForegroundColor Yellow
    }
}

$null = Write-SdtAuditEvent -Action "ad.password_reset" -Target $User.SamAccountName -Outcome "OK" -Details "Reset AD password (changeAtLogon=$ChangeAtLogonText)"

$ChangeAtLogonColor = if ($ChangeAtLogonFailed) { "Yellow" } else { "" }
$LockedIssueText = if ($User.LockedOut) { "Account was locked" } else { "None" }
$LockedIssueColor = if ($User.LockedOut) { "Yellow" } else { "" }

Write-SdtHeader -Title "Ticket Summary"
Write-SdtField -Label "User" -Value $User.SamAccountName -Width 18
Write-SdtField -Label "Action performed" -Value "Password reset" -Width 18
Write-SdtField -Label "Result" -Value "Successful" -Width 18
Write-SdtField -Label "Change at sign-in" -Value $ChangeAtLogonText -Width 18 -Color $ChangeAtLogonColor
Write-SdtField -Label "Additional issue" -Value $LockedIssueText -Width 18 -Color $LockedIssueColor

exit 0
