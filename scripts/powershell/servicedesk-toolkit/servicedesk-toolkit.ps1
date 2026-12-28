#Requires -Version 5.1

<#
.SYNOPSIS
    Service Desk Toolkit main menu.

.DESCRIPTION
    Runs every tool inside one PowerShell session, sharing the
    ServiceDeskToolkit.psm1 helper module and loading Active Directory once.

    Each tool is a separate script in the "scripts" folder. You can select
    tools by menu number (1-23) or by shortcut command with an optional target
    (for example: "events PC042 48", "laps PC042", "reboot .").

    Start it with servicedesk-toolkit.bat, or from PowerShell:
        .\servicedesk-toolkit.ps1
#>

$ScriptsFolder = Join-Path -Path $PSScriptRoot -ChildPath "scripts"
$ModulePath = Join-Path -Path $PSScriptRoot -ChildPath "lib\ServiceDeskToolkit.psm1"

Import-Module $ModulePath -Force -DisableNameChecking

# ============================================================
# Menu definition
# ============================================================
# Key     = what the technician types
# Alias   = optional command shortcut (can be followed by a target, e.g. "events PC042")
# Section = heading the item is shown under
# Name    = text shown in the menu
# Script  = file name in the scripts folder ($null = shown as "planned")

$MenuItems = @(
    [PSCustomObject]@{ Key = "1";  Alias = "user";     Section = "User tools";             Name = "Search user";                Script = "search-user.ps1" }
    [PSCustomObject]@{ Key = "2";  Alias = "status";   Section = "User tools";             Name = "Check account status";       Script = "check-account-status.ps1" }
    [PSCustomObject]@{ Key = "3";  Alias = "locked";   Section = "User tools";             Name = "List locked accounts";       Script = "list-locked-accounts.ps1" }
    [PSCustomObject]@{ Key = "4";  Alias = "lockout";  Section = "User tools";             Name = "Find lockout source";        Script = "find-lockout-source.ps1" }
    [PSCustomObject]@{ Key = "5";  Alias = "groups";   Section = "User tools";             Name = "View group memberships";     Script = "view-user-groups.ps1" }
    [PSCustomObject]@{ Key = "6";  Alias = "compare";  Section = "User tools";             Name = "Compare user groups";        Script = "compare-user-groups.ps1" }
    [PSCustomObject]@{ Key = "7";  Alias = "approver"; Section = "User tools";             Name = "Find group approver";        Script = "find-group-approver.ps1" }

    [PSCustomObject]@{ Key = "8";  Alias = "computer"; Section = "Computer tools";         Name = "Search computer";            Script = "search-computer.ps1" }
    [PSCustomObject]@{ Key = "9";  Alias = "conn";     Section = "Computer tools";         Name = "Test computer connectivity"; Script = "test-computer-connectivity.ps1" }
    [PSCustomObject]@{ Key = "10"; Alias = "details";  Section = "Computer tools";         Name = "View computer details";      Script = "view-computer-details.ps1" }
    [PSCustomObject]@{ Key = "11"; Alias = "health";   Section = "Computer tools";         Name = "PC health check";            Script = "pc-health-check.ps1" }
    [PSCustomObject]@{ Key = "12"; Alias = "events";   Section = "Computer tools";         Name = "Remote event log errors";    Script = "view-remote-events.ps1" }
    [PSCustomObject]@{ Key = "13"; Alias = "patches";  Section = "Computer tools";         Name = "OS build & patches (KB)";    Script = "check-patches.ps1" }
    [PSCustomObject]@{ Key = "14"; Alias = "laps";     Section = "Computer tools";         Name = "Check LAPS information";     Script = "check-laps-information.ps1" }

    [PSCustomObject]@{ Key = "15"; Alias = "who";      Section = "Remote actions";         Name = "Signed-in users & logoff";   Script = "check-logged-on-user.ps1" }
    [PSCustomObject]@{ Key = "16"; Alias = "procs";    Section = "Remote actions";         Name = "Processes & installed apps"; Script = "remote-processes.ps1" }
    [PSCustomObject]@{ Key = "17"; Alias = "msg";      Section = "Remote actions";         Name = "Send message to user";       Script = "send-user-message.ps1" }
    [PSCustomObject]@{ Key = "18"; Alias = "gpupdate"; Section = "Remote actions";         Name = "Remote Group Policy update"; Script = "remote-gpupdate.ps1" }
    [PSCustomObject]@{ Key = "19"; Alias = "reboot";   Section = "Remote actions";         Name = "Remote reboot / shutdown";   Script = "remote-reboot.ps1" }

    [PSCustomObject]@{ Key = "20"; Alias = "dns";      Section = "Network / DNS-DHCP";     Name = "Check DNS and DHCP records"; Script = "check-dns-dhcp.ps1" }

    [PSCustomObject]@{ Key = "21"; Alias = "unlock";   Section = "Administrative actions"; Name = "Unlock account";             Script = "unlock-account.ps1" }
    [PSCustomObject]@{ Key = "22"; Alias = "reset";    Section = "Administrative actions"; Name = "Reset password";             Script = "reset-password.ps1" }
    [PSCustomObject]@{ Key = "23"; Alias = "audit";    Section = "Administrative actions"; Name = "View & verify audit log";    Script = "view-audit-log.ps1" }
)

# ============================================================
# Helper functions
# ============================================================

function Wait-ForKey {
    param(
        [string]$Message = "Press any key to return to the menu..."
    )

    Write-Host ""
    Write-Host "========================================" -ForegroundColor DarkGray
    Write-Host $Message -ForegroundColor DarkGray
    Write-Host "========================================" -ForegroundColor DarkGray

    try {
        $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
    }
    catch {
        $null = Read-Host
    }
}

function Show-Menu {
    param(
        [string]$ModuleStatus
    )

    Clear-Host

    $CurrentId = Get-SdtCurrentIdentity
    $Last = Get-SdtLastTarget

    Write-Host "Service Desk Toolkit" -ForegroundColor Cyan
    Write-Host "====================" -ForegroundColor Cyan
    Write-Host ("Technician: {0}" -f $CurrentId) -ForegroundColor DarkGray
    Write-Host $ModuleStatus -ForegroundColor DarkGray
    if ($Last.Target) {
        Write-Host ("Last target (.): {0}" -f $Last.Target) -ForegroundColor DarkGray
    }

    $CurrentSection = $null

    foreach ($Item in $MenuItems) {
        if ($Item.Section -ne $CurrentSection) {
            $CurrentSection = $Item.Section
            Write-Host ""
            Write-Host $CurrentSection -ForegroundColor Cyan
            Write-Host ("-" * $CurrentSection.Length) -ForegroundColor DarkGray
        }

        $AliasTag = if ($Item.Alias) { " ({0})" -f $Item.Alias } else { "" }
        $Label = "{0,3}. {1}{2}" -f $Item.Key, $Item.Name, $AliasTag

        if ($Item.Script) {
            Write-Host $Label
        }
        else {
            Write-Host ("{0}  (planned)" -f $Label) -ForegroundColor DarkGray
        }
    }

    Write-Host ""
    Write-Host "  Tip: type a number or shortcut with an optional target (e.g. 'events PC042 48' or 'laps .')" -ForegroundColor DarkGray
    Write-Host "  Q. Exit"
    Write-Host ""
}

function Test-ScriptAcceptsTarget {
    param([Parameter(Mandatory = $true)][string]$ScriptPath)

    try {
        $CmdInfo = Get-Command -Name $ScriptPath -ErrorAction Stop
        return [bool]($CmdInfo.Parameters -and $CmdInfo.Parameters.ContainsKey("Target"))
    }
    catch {
        return $false
    }
}

function Invoke-ToolkitScript {
    param(
        [Parameter(Mandatory = $true)]
        [PSCustomObject]$Item,
        [string]$TargetArg = ""
    )

    Clear-Host

    if (-not $Item.Script) {
        Write-Host "[INFO] '$($Item.Name)' is planned but not available yet." -ForegroundColor Yellow
        return
    }

    $ScriptPath = Join-Path -Path $ScriptsFolder -ChildPath $Item.Script

    if (-not (Test-Path -LiteralPath $ScriptPath)) {
        Write-Host "[ERROR] Script not found:" -ForegroundColor Red
        Write-Host ""
        Write-Host $ScriptPath
        return
    }

    # Expand leading '.' to the last inspected target (e.g. "events . 48" -> "PC042 48").
    if ($TargetArg) {
        $Last = Get-SdtLastTarget
        if ($TargetArg -eq "." -and $Last.Target) {
            $TargetArg = $Last.Target
        }
        elseif ($TargetArg -match '^\.\s+(.+)$' -and $Last.Target) {
            $TargetArg = "$($Last.Target) $($Matches[1])"
        }
    }

    $Host.UI.RawUI.WindowTitle = "Service Desk Toolkit - $($Item.Name)"
    $global:LASTEXITCODE = 0

    try {
        if ($TargetArg -and (Test-ScriptAcceptsTarget -ScriptPath $ScriptPath)) {
            & $ScriptPath -Target $TargetArg
        }
        else {
            & $ScriptPath
        }

        if ($LASTEXITCODE -ne 0) {
            Write-Host ""
            Write-Host "[WARNING] The tool finished with an error (exit code $LASTEXITCODE)." -ForegroundColor Yellow
        }
    }
    catch {
        Write-Host ""
        Write-Host "[ERROR] The tool stopped unexpectedly." -ForegroundColor Red
        Write-Host "Details: $($_.Exception.Message)" -ForegroundColor DarkRed
    }
    finally {
        $Host.UI.RawUI.WindowTitle = "Service Desk Toolkit"
    }
}

# ============================================================
# Start-up
# ============================================================

$Host.UI.RawUI.WindowTitle = "Service Desk Toolkit"

Write-Host ""
Write-Host "Loading the Active Directory module..." -ForegroundColor DarkGray

try {
    Import-Module ActiveDirectory -ErrorAction Stop -WarningAction SilentlyContinue
    $ModuleStatus = "Active Directory module: loaded"
}
catch {
    $ModuleStatus = "Active Directory module: NOT available - AD tools will not work"
    Write-Host ""
    Write-Host "[WARNING] The Active Directory module could not be loaded." -ForegroundColor Yellow
    Write-Host "Details: $($_.Exception.Message)" -ForegroundColor DarkYellow
    Write-Host "Install RSAT: Active Directory Domain Services and Lightweight Directory Tools." -ForegroundColor Yellow
    Wait-ForKey -Message "Press any key to open the menu anyway..."
}

$null = Write-SdtAuditEvent -Action "session.start" -Outcome "OK" -Details "Service Desk Toolkit started"

# ============================================================
# Main loop
# ============================================================

try {
    while ($true) {
        Show-Menu -ModuleStatus $ModuleStatus

        $Choice = Read-Host "Select an option"

        if ($null -eq $Choice) {
            continue
        }

        $Choice = $Choice.Trim()
        if (-not $Choice) {
            continue
        }

        if ($Choice -match '^(q|quit|exit)$') {
            break
        }

        $Tokens = @($Choice -split '\s+', 2)
        $CommandToken = $Tokens[0]
        $ArgToken = if ($Tokens.Count -ge 2) { $Tokens[1].Trim() } else { "" }

        $SelectedItem = $MenuItems | Where-Object {
            $_.Key -eq $CommandToken -or ($_.Alias -and $_.Alias -ieq $CommandToken)
        } | Select-Object -First 1

        if (-not $SelectedItem) {
            Write-Host ""
            Write-Host "[ERROR] Invalid option." -ForegroundColor Red
            Start-Sleep -Seconds 1
            continue
        }

        Invoke-ToolkitScript -Item $SelectedItem -TargetArg $ArgToken
        Wait-ForKey
    }
}
finally {
    $null = Write-SdtAuditEvent -Action "session.end" -Outcome "OK" -Details "Service Desk Toolkit closed"
}

Clear-Host
Write-Host "Service Desk Toolkit closed." -ForegroundColor DarkGray
