#Requires -Version 5.1

<#
.SYNOPSIS
    Looks up Windows LAPS information for an Active Directory computer.

.DESCRIPTION
    Checks the computer account in Active Directory and shows LAPS metadata
    first (implementation and expiration) without triggering password
    decryption. The readable password is only requested after the technician
    chooses to copy it to the clipboard (with 60-second auto-clear) or display
    it on screen (cleared along with scrollback when dismissed).

.NOTES
    Requires ActiveDirectory and LAPS management modules plus AD permission
    to read LAPS attributes on the target computer. Read-only; never rotates
    passwords or writes secrets to logs.
#>

param([string]$Target = "")

$ErrorActionPreference = "Stop"

Import-Module (Join-Path $PSScriptRoot "..\lib\ServiceDeskToolkit.psm1") -DisableNameChecking
Reset-SdtHeaderState

if (-not (Import-SdtAdModule)) { exit 1 }

try {
    Import-Module LAPS -ErrorAction Stop
}
catch {
    Write-Host ""
    Write-Host "Failed to import the Windows LAPS module." -ForegroundColor Red
    Write-Host "Details: $($_.Exception.Message)" -ForegroundColor DarkRed
    Write-Host ""
    Write-Host "Run this option from a computer with the Windows LAPS management tools installed." -ForegroundColor Yellow
    exit 1
}

if (-not (Get-Command -Name Get-LapsADPassword -ErrorAction SilentlyContinue)) {
    Write-Host ""
    Write-Host "Get-LapsADPassword is not available." -ForegroundColor Red
    exit 1
}

Write-SdtHeader -Title "Check LAPS Information"

$ComputerRaw = if ($Target -and $Target.Trim()) { $Target } else { Read-Host "Enter the computer name" }
$ComputerInput = Resolve-SdtComputerInput -Name $ComputerRaw

if (-not $ComputerInput) {
    Write-Host ""
    Write-Host "Please enter a valid computer name." -ForegroundColor Yellow
    exit 1
}

try {
    $Computer = Get-ADComputer `
        -Identity $ComputerInput `
        -Properties DNSHostName, Enabled, OperatingSystem, Description `
        -ErrorAction Stop
}
catch {
    Write-Host ""
    Write-Host "Computer '$ComputerInput' was not found in Active Directory." -ForegroundColor Red
    Write-Host "Details: $($_.Exception.Message)" -ForegroundColor DarkRed
    exit 1
}

Set-SdtLastTarget -Target $Computer.Name -Kind "pc"

$EnabledText = if ($Computer.Enabled) { "Yes" } else { "No" }
$EnabledColor = if ($Computer.Enabled) { "Green" } else { "Red" }

Write-SdtHeader -Title "Computer Information"
Write-SdtField -Label "Computer" -Value $Computer.Name
Write-SdtField -Label "DNS hostname" -Value $Computer.DNSHostName
Write-SdtField -Label "Enabled in AD" -Value $EnabledText -Color $EnabledColor
Write-SdtField -Label "Operating system" -Value $Computer.OperatingSystem
Write-SdtField -Label "Description" -Value $Computer.Description

# Pull ONLY non-secret LAPS expiration attributes first so AD does not decrypt
# the LAPS secret (or fire DC Event 4662) until the technician explicitly asks.
$LapsImplementation = "Not configured"
$PasswordExpiration = "N/A"
try {
    $AdMeta = Get-ADComputer -Identity $Computer.DistinguishedName -Properties "msLAPS-PasswordExpirationTime", "ms-Mcs-AdmPwdExpirationTime" -ErrorAction Stop
    $WinLapsExp = $AdMeta."msLAPS-PasswordExpirationTime"
    $LegacyExp = $AdMeta."ms-Mcs-AdmPwdExpirationTime"
    if ($WinLapsExp -and [int64]$WinLapsExp -gt 0) {
        $LapsImplementation = "Windows LAPS"
        $PasswordExpiration = Format-SdtDate -Value ([datetime]::FromFileTime([int64]$WinLapsExp)) -Format "dd-MM-yyyy HH:mm:ss"
    }
    elseif ($LegacyExp -and [int64]$LegacyExp -gt 0) {
        $LapsImplementation = "Legacy Microsoft LAPS"
        $PasswordExpiration = Format-SdtDate -Value ([datetime]::FromFileTime([int64]$LegacyExp)) -Format "dd-MM-yyyy HH:mm:ss"
    }
}
catch {
    Write-Host ""
    Write-Host "Could not read LAPS expiration metadata from Active Directory." -ForegroundColor Yellow
    Write-Host "Details: $($_.Exception.Message)" -ForegroundColor DarkGray
}

Write-SdtHeader -Title "LAPS Information (Metadata Only - Password Not Yet Decrypted)"
Write-SdtField -Label "LAPS implementation" -Value $LapsImplementation
Write-SdtField -Label "Password expiration" -Value $PasswordExpiration

$null = Write-SdtAuditEvent -Action "laps.metadata" -Target $Computer.Name -Outcome "OK" -Details "Viewed LAPS metadata ($LapsImplementation)"

while ($true) {
    Write-SdtHeader -Title "LAPS Actions"
    Write-Host "1. Copy password to clipboard (auto-clears in 60s or on keypress)"
    Write-Host "2. Display password on screen"
    Write-Host "3. Clear clipboard"
    Write-Host "4. Return"
    Write-Host ""

    $Choice = Read-Host "Select an option"
    if ($null -eq $Choice) { $Choice = "" }
    $Choice = $Choice.Trim()

    if ($Choice -eq "4" -or $Choice -eq "") {
        exit 0
    }

    if ($Choice -eq "3") {
        Clear-SdtClipboard
        continue
    }

    if ($Choice -notin @("1", "2")) {
        Write-Host ""
        Write-Host "Invalid option." -ForegroundColor Yellow
        continue
    }

    $ReadableResult = $null
    $PlainTextPassword = $null
    try {
        try {
            $ReadableResult = Get-LapsADPassword `
                -Identity $Computer.Name `
                -AsPlainText `
                -ErrorAction Stop

            $PlainTextPassword = [string]$ReadableResult.Password
        }
        catch {
            Write-Host ""
            Write-Host "Unable to retrieve the readable LAPS password." -ForegroundColor Red
            Write-Host "Details: $($_.Exception.Message)" -ForegroundColor DarkRed
            Write-Host ""
            Write-Host "The current account may not have permission to read or decrypt the LAPS password." -ForegroundColor Yellow
            $null = Write-SdtAuditEvent -Action "laps.read" -Target $Computer.Name -Outcome "DENIED" -Details "Failed to retrieve LAPS credential"
            continue
        }

        if ([string]::IsNullOrEmpty($PlainTextPassword)) {
            Write-Host ""
            Write-Host "No readable password was returned." -ForegroundColor Yellow
            continue
        }

        if ($Choice -eq "1") {
            $Copied = Copy-SdtSecretWithAutoClear -Secret $PlainTextPassword -TimeoutSeconds 60
            if ($Copied) {
                $null = Write-SdtAuditEvent -Action "laps.copy" -Target $Computer.Name -Outcome "OK" -Details "Decrypted and copied LAPS credential to auto-clearing clipboard (60s)"
            }
        }
        elseif ($Choice -eq "2") {
            Write-Host ""
            Write-Host "[WARNING] The password will be visible on screen." -ForegroundColor Yellow
            Write-Host "Do not continue during screen sharing or recording." -ForegroundColor Yellow
            Write-Host ""

            if (Read-SdtYesNo -Prompt "Display it?") {
                try {
                    Clear-Host
                    Write-SdtHeader -Title "LAPS Password" -Banner
                    Write-SdtField -Label "Computer" -Value $Computer.Name -Width 16

                    if ($ReadableResult.Account) {
                        Write-SdtField -Label "Account" -Value $ReadableResult.Account -Width 16
                    }

                    Write-Host ("  {0,-16} : " -f "Password") -ForegroundColor DarkGray -NoNewline
                    Write-Host $PlainTextPassword -ForegroundColor Yellow
                    Write-Host ""
                    Write-Host "Press any key to clear the password from the screen." -ForegroundColor DarkGray
                    $null = Write-SdtAuditEvent -Action "laps.display" -Target $Computer.Name -Outcome "OK" -Details "Decrypted and displayed LAPS credential on screen"
                    try {
                        $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
                    }
                    catch {
                        $null = Read-Host "Press Enter to clear the password from the screen"
                    }
                }
                finally {
                    # Clear both screen and scrollback buffer (ANSI ESC[3J where supported) even on Ctrl+C.
                    try { [Console]::Write("$([char]27)[3J") } catch { $null = $_ }
                    Clear-Host
                    Write-SdtHeader -Title "Check LAPS Information" -Banner
                    Write-Host "The displayed password was cleared from the screen." -ForegroundColor Green
                }
            }
            else {
                Write-Host ""
                Write-Host "Display cancelled." -ForegroundColor Yellow
                $null = Write-SdtAuditEvent -Action "laps.read" -Target $Computer.Name -Outcome "CANCELLED" -Details "LAPS credential decrypted in AD but display was cancelled"
            }
        }
    }
    finally {
        if ($ReadableResult -and $ReadableResult.PSObject.Properties["Password"] -and ($ReadableResult.Password -is [System.Security.SecureString])) {
            $ReadableResult.Password.Dispose()
        }
        $PlainTextPassword = $null
        $ReadableResult = $null
    }
}
