#Requires -Version 5.1

<#
.SYNOPSIS
    Shared helper and tamper-evident audit logging module for the Service Desk Toolkit.

.DESCRIPTION
    Provides common utilities used across all Service Desk Toolkit scripts:
      - Active Directory module loader and resilient group membership lookup
      - Computer/IP input normalization and WinRM/DCOM CIM session helper
      - Consistent pure-ASCII UI formatting, prompts, and date formatting
      - Auto-clearing clipboard for secrets (LAPS) and unmanaged BSTR SecureString comparison
      - Append-only, SHA-256 hash-chained JSONL audit logging with chain verification

    Plain ASCII only, Windows PowerShell 5.1 compatible, signed .NET assemblies only.
#>

# ============================================================
# Internal module state
# ============================================================

$script:HeaderShown = $false
$script:ToolkitRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$script:LastTarget = ""
$script:LastTargetKind = ""

# Box-drawing characters created via [char] codes so the file stays pure ASCII on PS 5.1.
$script:BoxChars = @{
    H  = [char]0x2500
    DH = [char]0x2550
}

# ============================================================
# Active Directory & Connection Helpers
# ============================================================

function Import-SdtAdModule {
    <# Loads the ActiveDirectory module if not already loaded. Returns $true on success. #>
    if (Get-Module -Name ActiveDirectory -ErrorAction SilentlyContinue) {
        return $true
    }

    try {
        Import-Module ActiveDirectory -ErrorAction Stop -WarningAction SilentlyContinue
        return $true
    }
    catch {
        Write-Host ""
        Write-Host "Failed to import the Active Directory module." -ForegroundColor Red
        Write-Host "Details: $($_.Exception.Message)" -ForegroundColor DarkRed
        return $false
    }
}

function Resolve-SdtComputerInput {
    <#
        Normalizes computer input: strips whitespace, trailing '$', and FQDN domain suffix
        while preserving raw IPv4/IPv6 addresses.
    #>
    param([AllowNull()][AllowEmptyString()][string]$Name = "")

    if ([string]::IsNullOrWhiteSpace($Name)) { return "" }
    $Clean = $Name.Trim().TrimEnd('$')

    # Check for a raw IP address BEFORE splitting on '.', otherwise "10.0.0.1" becomes "10".
    $ParsedIp = $null
    if ([System.Net.IPAddress]::TryParse($Clean, [ref]$ParsedIp)) {
        return $Clean
    }

    # For FQDNs like "PC042.contoso.local", keep only the short computer name ("PC042").
    $Clean = $Clean.Split('.')[0]
    $Clean = $Clean.TrimEnd('$').Trim()
    return $Clean
}

function New-SdtCimSession {
    <# Opens a CIM session to a remote host, trying DCOM first (works without WinRM) then WinRM. #>
    param(
        [Parameter(Mandatory = $true)][string]$ComputerName,
        [int]$OperationTimeoutSec = 10
    )

    try {
        $DcomOpt = New-CimSessionOption -Protocol Dcom
        return (New-CimSession -ComputerName $ComputerName -SessionOption $DcomOpt -OperationTimeoutSec $OperationTimeoutSec -ErrorAction Stop)
    }
    catch {
        return (New-CimSession -ComputerName $ComputerName -OperationTimeoutSec $OperationTimeoutSec -ErrorAction Stop)
    }
}

function Get-SdtAdPrincipalGroups {
    <#
        Retrieves AD group memberships for a user or computer DN, falling back to memberOf
        when Get-ADPrincipalGroupMembership fails (e.g. slash in group name or cross-domain).
    #>
    param([Parameter(Mandatory = $true)][string]$DistinguishedName)

    try {
        $Groups = @(
            Get-ADPrincipalGroupMembership -Identity $DistinguishedName -ErrorAction Stop |
                Sort-Object Name
        )
        return [PSCustomObject]@{ Groups = $Groups; Note = $null; Error = $null }
    }
    catch {
        $FirstError = $_.Exception.Message
        try {
            $MemberOf = @(
                (Get-ADObject -Identity $DistinguishedName -Properties memberOf -ErrorAction Stop).memberOf
            )
            $Groups = @(
                $MemberOf |
                    Where-Object { $_ } |
                    ForEach-Object {
                        try { Get-ADGroup -Identity $_ -ErrorAction Stop } catch { $null }
                    } |
                    Where-Object { $_ } |
                    Sort-Object Name
            )
            return [PSCustomObject]@{
                Groups = $Groups
                Note   = "Read from the memberOf attribute. The primary group (usually Domain Users/Computers) is not listed."
                Error  = $null
            }
        }
        catch {
            return [PSCustomObject]@{ Groups = @(); Note = $null; Error = $FirstError }
        }
    }
}

# ============================================================
# Session Target Memory (supports '.' shortcut in the launcher)
# ============================================================

function Set-SdtLastTarget {
    param(
        [Parameter(Mandatory = $true)][string]$Target,
        [ValidateSet("user", "pc", "")][string]$Kind = ""
    )

    if (-not $Target -or -not $Target.Trim()) { return }
    $script:LastTarget = $Target.Trim()
    $script:LastTargetKind = $Kind
}

function Get-SdtLastTarget {
    return [PSCustomObject]@{
        Target = $script:LastTarget
        Kind   = $script:LastTargetKind
    }
}

function Reset-SdtHeaderState {
    $script:HeaderShown = $false
}

# ============================================================
# Console UI & Formatting Helpers
# ============================================================

function Get-SdtDisplayWidth {
    try {
        $W = [int]$Host.UI.RawUI.WindowSize.Width
        if ($W -ge 60) { return [Math]::Min(140, $W - 2) }
    }
    catch { $null = $_ }
    return 100
}

function Write-SdtRule {
    param(
        [string]$Color = "DarkGray",
        [switch]$Double,
        [int]$Width = 0
    )

    if ($Width -lt 1) { $Width = Get-SdtDisplayWidth }
    $Ch = if ($Double) { [string]$script:BoxChars.DH } else { [string]$script:BoxChars.H }
    Write-Host ($Ch * $Width) -ForegroundColor $Color
}

function Format-SdtCell {
    <# Truncates text cleanly with '..' so table columns never overflow the terminal width. #>
    param(
        [AllowNull()][AllowEmptyString()]$Value,
        [Parameter(Mandatory = $true)][int]$MaxWidth,
        [string]$Default = "N/A"
    )

    $Text = if ($null -eq $Value -or [string]::IsNullOrWhiteSpace([string]$Value)) { $Default } else { ([string]$Value).Trim() }
    if ($MaxWidth -le 2) { return $Text.Substring(0, [Math]::Min($Text.Length, $MaxWidth)) }
    if ($Text.Length -gt $MaxWidth) { return $Text.Substring(0, $MaxWidth - 2) + ".." }
    return $Text
}

function Write-SdtHeader {
    <#
        Consistent top banner and section dividers across all toolkit scripts.
        The first call per tool (or -Banner) draws the top banner; later calls
        (or -SubSection) draw a section divider.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Title,
        [switch]$SubSection,
        [switch]$Banner
    )

    $Width = Get-SdtDisplayWidth
    if ($Banner -or (-not $SubSection -and -not $script:HeaderShown)) {
        $script:HeaderShown = $true
        Write-Host " SDT " -ForegroundColor Black -BackgroundColor Cyan -NoNewline
        Write-Host " $Title" -ForegroundColor Cyan
        Write-SdtRule -Double -Color "DarkCyan" -Width $Width
        Write-Host ""
        return
    }

    $H = [string]$script:BoxChars.H
    $Prefix = " $H$H "
    $Label = "$Title "
    $Fill = [Math]::Max(2, $Width - $Prefix.Length - $Label.Length)

    Write-Host ""
    Write-Host $Prefix -ForegroundColor DarkGray -NoNewline
    Write-Host $Label -ForegroundColor Cyan -NoNewline
    Write-Host ($H * $Fill) -ForegroundColor DarkGray
    if (-not $SubSection) { Write-Host "" }
}

function Write-SdtField {
    <# Prints one aligned "  Label : Value" field. #>
    param(
        [Parameter(Mandatory = $true)][string]$Label,
        [AllowNull()][AllowEmptyString()]$Value,
        [int]$Width = 24,
        [string]$Color = "",
        [string]$Default = "N/A"
    )

    $Text = if ($null -eq $Value -or [string]::IsNullOrWhiteSpace([string]$Value)) {
        $Default
    }
    else {
        [string]$Value
    }

    Write-Host ("  {0,-$Width} : " -f $Label) -ForegroundColor DarkGray -NoNewline
    if ($Color) {
        Write-Host $Text -ForegroundColor $Color
    }
    else {
        Write-Host $Text -ForegroundColor White
    }
}

function Read-SdtYesNo {
    <# Prompts for Y/N and returns $true only for Y or YES. #>
    param([Parameter(Mandatory = $true)][string]$Prompt)

    $Answer = Read-Host "$Prompt (Y/N)"
    return [bool]($Answer -and $Answer.Trim().ToUpperInvariant() -in @("Y", "YES"))
}

function Format-SdtDate {
    <# Formats a DateTime or Windows FileTime consistently, returning Default ("N/A") when missing. #>
    param(
        $Value,
        [string]$Format = "dd-MM-yyyy HH:mm",
        [string]$Default = "N/A",
        [switch]$FromFileTime
    )

    if ($null -eq $Value -or [string]::IsNullOrWhiteSpace([string]$Value)) {
        return $Default
    }

    $Culture = [System.Globalization.CultureInfo]::InvariantCulture

    if ($FromFileTime) {
        try {
            $Ticks = [long]$Value
            if ($Ticks -le 0 -or $Ticks -eq [long]::MaxValue) { return $Default }
            return [DateTime]::FromFileTime($Ticks).ToString($Format, $Culture)
        }
        catch {
            return $Default
        }
    }

    if ($Value -is [datetime]) {
        return $Value.ToString($Format, $Culture)
    }

    try {
        return ([datetime]$Value).ToString($Format, $Culture)
    }
    catch {
        return [string]$Value
    }
}

# ============================================================
# Credential & Clipboard Safety Helpers
# ============================================================

function Compare-SdtSecureString {
    <#
        Compares two SecureString values case-sensitively directly in unmanaged BSTR
        memory (via Marshal.ReadInt16) so no plaintext managed String is ever allocated
        on the .NET heap. ZeroFreeBSTR overwrites both buffers with zeros in finally.
    #>
    param(
        [Parameter(Mandatory = $true)][System.Security.SecureString]$First,
        [Parameter(Mandatory = $true)][System.Security.SecureString]$Second
    )

    if ($First.Length -ne $Second.Length) { return $false }

    $FirstPointer = [System.IntPtr]::Zero
    $SecondPointer = [System.IntPtr]::Zero

    try {
        $FirstPointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($First)
        $SecondPointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Second)

        # Constant-time scan across all UTF-16 code units (2 bytes per char).
        $Diff = 0
        for ($i = 0; $i -lt $First.Length; $i++) {
            $Offset = $i * 2
            $C1 = [Runtime.InteropServices.Marshal]::ReadInt16($FirstPointer, $Offset)
            $C2 = [Runtime.InteropServices.Marshal]::ReadInt16($SecondPointer, $Offset)
            $Diff = $Diff -bor ($C1 -bxor $C2)
        }
        return ($Diff -eq 0)
    }
    finally {
        if ($FirstPointer -ne [System.IntPtr]::Zero) {
            [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($FirstPointer)
        }
        if ($SecondPointer -ne [System.IntPtr]::Zero) {
            [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($SecondPointer)
        }
    }
}

function Clear-SdtClipboard {
    <# Clears the Windows clipboard using the signed System.Windows.Forms assembly. #>
    param(
        [switch]$Force,
        [switch]$Silent
    )

    if (-not $Force) {
        try {
            if (Get-Command -Name Get-Clipboard -ErrorAction SilentlyContinue) {
                $ExistingText = Get-Clipboard -ErrorAction Stop
                if ($null -eq $ExistingText -or [string]::IsNullOrEmpty([string]$ExistingText)) {
                    if (-not $Silent) {
                        Write-Host ""
                        Write-Host "Clipboard already empty." -ForegroundColor DarkGray
                    }
                    return
                }
            }
        }
        catch { $null = $_ }
    }

    try {
        Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
        [System.Windows.Forms.Clipboard]::Clear()
        if (-not $Silent) {
            Write-Host ""
            Write-Host "Clipboard cleared." -ForegroundColor Green
        }
    }
    catch {
        $ExceptionMessage = $_.Exception.Message
        if ($ExceptionMessage -match "Value cannot be null|Parameter name: text") {
            if (-not $Silent) {
                Write-Host ""
                Write-Host "Clipboard already empty." -ForegroundColor DarkGray
            }
            return
        }

        if (-not $Silent) {
            Write-Host ""
            Write-Host "Unable to clear the clipboard." -ForegroundColor Yellow
            Write-Host "Details: $ExceptionMessage" -ForegroundColor DarkYellow
        }
    }
}

function Copy-SdtSecretWithAutoClear {
    <#
        Copies a secret (such as a LAPS password) to the clipboard and automatically clears it
        after TimeoutSeconds (default 60) OR immediately when the technician presses any key.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Secret,
        [int]$TimeoutSeconds = 60
    )

    if ($TimeoutSeconds -lt 1) { $TimeoutSeconds = 60 }

    $Copied = $false
    try {
        Set-Clipboard -Value $Secret -ErrorAction Stop
        $Copied = $true

        Write-Host ""
        Write-Host "Password copied to the clipboard." -ForegroundColor Green
        Write-Host ""
        Write-Host "Clipboard will auto-clear in $TimeoutSeconds seconds, or press any key to clear now." -ForegroundColor Yellow

        $CanReadConsole = $false
        try {
            $CanReadConsole = -not [System.Console]::IsInputRedirected
            if ($CanReadConsole) {
                while ([System.Console]::KeyAvailable) { $null = [System.Console]::ReadKey($true) }
            }
        }
        catch { $CanReadConsole = $false }

        if (-not $CanReadConsole) {
            $null = Read-Host "Press Enter after using the password"
        }
        else {
            # Ignore Ctrl/Alt chords so pressing Ctrl+V in another window does not clear early.
            $CtrlAltMask = [System.ConsoleModifiers]::Control -bor [System.ConsoleModifiers]::Alt
            $Deadline = (Get-Date).AddSeconds($TimeoutSeconds)
            $LastShownSec = -1
            $ClearedEarly = $false

            while ((Get-Date) -lt $Deadline) {
                $Remaining = [int][Math]::Ceiling(($Deadline - (Get-Date)).TotalSeconds)
                if ($Remaining -lt 0) { $Remaining = 0 }
                if ($Remaining -ne $LastShownSec) {
                    Write-Host ("`r Auto-clearing clipboard in {0,2}s... (press any key to clear now)   " -f $Remaining) -ForegroundColor DarkGray -NoNewline
                    $LastShownSec = $Remaining
                }

                if ([System.Console]::KeyAvailable) {
                    $KeyInfo = [System.Console]::ReadKey($true)
                    if (($KeyInfo.Modifiers -band $CtrlAltMask) -ne 0) { continue }
                    $ClearedEarly = $true
                    break
                }
                Start-Sleep -Milliseconds 100
            }
            Write-Host ""
            if (-not $ClearedEarly) {
                Write-Host "Auto-clear timeout reached ($TimeoutSeconds seconds)." -ForegroundColor DarkGray
            }
        }
        return $true
    }
    catch {
        Write-Host ""
        Write-Host "Unable to copy the password." -ForegroundColor Red
        Write-Host "Details: $($_.Exception.Message)" -ForegroundColor DarkRed
        return $false
    }
    finally {
        if ($Copied) {
            Clear-SdtClipboard -Force
        }
    }
}

# ============================================================
# Tamper-Evident Audit Log (SHA-256 Hash-Chained JSONL)
# ============================================================

function Get-SdtCurrentIdentity {
    <# Resolves the real Windows process token identity rather than spoofable $env:USERNAME. #>
    try {
        $WinId = [System.Security.Principal.WindowsIdentity]::GetCurrent()
        if ($WinId -and $WinId.Name) { return [string]$WinId.Name }
    }
    catch { $null = $_ }

    if ($env:USERDOMAIN) { return "$($env:USERDOMAIN)\$($env:USERNAME)" }
    return [string]$env:USERNAME
}

function Get-SdtAuditDir {
    $Dir = Join-Path $script:ToolkitRoot "logs\audit"
    if (-not (Test-Path -LiteralPath $Dir)) {
        [void][System.IO.Directory]::CreateDirectory($Dir)
    }
    return $Dir
}

function Get-SdtAuditFilePath {
    param(
        [string]$AuditDir = "",
        [datetime]$Date = (Get-Date)
    )

    if (-not $AuditDir) { $AuditDir = Get-SdtAuditDir }
    return (Join-Path $AuditDir ("sdt-audit-{0}.jsonl" -f $Date.ToUniversalTime().ToString("yyyy-MM")))
}

function Get-SdtAuditEntryHash {
    param(
        [int]$Seq,
        [string]$Utc,
        [string]$User,
        [string]$Workstation,
        [string]$Action,
        [string]$Target,
        [string]$Outcome,
        [string]$Details,
        [string]$PrevHash
    )

    $Canonical = "{0}|{1}|{2}|{3}|{4}|{5}|{6}|{7}|{8}" -f $Seq, $Utc, $User, $Workstation, $Action, $Target, $Outcome, $Details, $PrevHash
    $Bytes = [System.Text.Encoding]::UTF8.GetBytes($Canonical)
    $Sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $Digest = $Sha.ComputeHash($Bytes)
        return ([System.BitConverter]::ToString($Digest).Replace("-", "").ToLowerInvariant())
    }
    finally {
        $Sha.Dispose()
    }
}

function Protect-SdtAuditText {
    <# Strips control characters and redacts accidental secret patterns before writing an audit record. #>
    param([AllowNull()][AllowEmptyString()][string]$Text = "")

    if (-not $Text) { return "" }
    $Clean = ($Text -replace '[\r\n\t\x00-\x1F]+', ' ').Trim()
    $Clean = $Clean -replace '(?i)(-p:|password\s*[:=]\s*|pwd\s*[:=]\s*|secret\s*[:=]\s*)\S+', '$1[REDACTED]'
    if ($Clean.Length -gt 300) { $Clean = $Clean.Substring(0, 297) + "..." }
    return $Clean
}

function Write-SdtAuditEvent {
    <#
        Appends one hash-chained audit record to the monthly JSONL file and re-locks
        the file Read-Only immediately in finally. Never writes passwords or secrets.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Action,
        [string]$Target = "",
        [string]$Outcome = "OK",
        [string]$Details = "",
        [string]$AuditFilePath = ""
    )

    try {
        if (-not $AuditFilePath) { $AuditFilePath = Get-SdtAuditFilePath }
        $ParentDir = Split-Path -Parent $AuditFilePath
        if ($ParentDir -and -not (Test-Path -LiteralPath $ParentDir)) {
            [void][System.IO.Directory]::CreateDirectory($ParentDir)
        }

        $Mutex = $null
        $Acquired = $false
        try {
            $Mutex = New-Object System.Threading.Mutex($false, "Local\SDT_AuditLog_Mutex")
            try { $Acquired = $Mutex.WaitOne(3000) } catch [System.Threading.AbandonedMutexException] { $Acquired = $true }
        }
        catch { $null = $_ }

        try {
            $PrevSeq = 0
            $PrevHash = "GENESIS"
            if (Test-Path -LiteralPath $AuditFilePath) {
                $LastLine = Get-Content -LiteralPath $AuditFilePath -Tail 1 -Encoding UTF8 -ErrorAction SilentlyContinue
                if ($LastLine -and ([string]$LastLine).Trim()) {
                    $PrevObj = ([string]$LastLine) | ConvertFrom-Json
                    if ($PrevObj -and $PrevObj.PSObject.Properties["seq"] -and $PrevObj.PSObject.Properties["hash"]) {
                        $PrevSeq = [int]$PrevObj.seq
                        $PrevHash = [string]$PrevObj.hash
                    }
                }
            }

            $Seq = $PrevSeq + 1
            $Utc = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
            $User = Get-SdtCurrentIdentity
            $HostName = [string]$env:COMPUTERNAME
            $CleanAction = Protect-SdtAuditText -Text $Action
            $CleanTarget = Protect-SdtAuditText -Text $Target
            $CleanOutcome = Protect-SdtAuditText -Text $Outcome
            $CleanDetails = Protect-SdtAuditText -Text $Details

            $Hash = Get-SdtAuditEntryHash -Seq $Seq -Utc $Utc -User $User -Workstation $HostName `
                -Action $CleanAction -Target $CleanTarget -Outcome $CleanOutcome -Details $CleanDetails -PrevHash $PrevHash

            $Entry = [ordered]@{
                seq         = $Seq
                utc         = $Utc
                user        = $User
                workstation = $HostName
                action      = $CleanAction
                target      = $CleanTarget
                outcome     = $CleanOutcome
                details     = $CleanDetails
                prevHash    = $PrevHash
                hash        = $Hash
            }
            $JsonLine = ($Entry | ConvertTo-Json -Compress) + "`n"
            $Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

            if (Test-Path -LiteralPath $AuditFilePath) {
                $Item = Get-Item -LiteralPath $AuditFilePath -Force
                if (($Item.Attributes -band [System.IO.FileAttributes]::ReadOnly) -ne 0) {
                    $Item.Attributes = ($Item.Attributes -band (-bnot [System.IO.FileAttributes]::ReadOnly))
                }
            }
            try {
                [System.IO.File]::AppendAllText($AuditFilePath, $JsonLine, $Utf8NoBom)
            }
            finally {
                if (Test-Path -LiteralPath $AuditFilePath) {
                    try {
                        $ItemLock = Get-Item -LiteralPath $AuditFilePath -Force
                        $ItemLock.Attributes = ($ItemLock.Attributes -bor [System.IO.FileAttributes]::ReadOnly)
                    }
                    catch { $null = $_ }
                }
            }
        }
        finally {
            if ($Acquired -and $Mutex) {
                try { $Mutex.ReleaseMutex() } catch { $null = $_ }
            }
            if ($Mutex) {
                try { $Mutex.Dispose() } catch { $null = $_ }
            }
        }

        return [PSCustomObject]$Entry
    }
    catch {
        # Audit logging must never crash an active operator workflow.
        return $null
    }
}

function Test-SdtAuditChain {
    <#
        Verifies the entire SHA-256 hash chain of an audit JSONL file.
        Catches deleted lines, edited fields, sequence gaps, corrupted JSON, or forged hashes.
    #>
    param([string]$AuditFilePath = "")

    if (-not $AuditFilePath) { $AuditFilePath = Get-SdtAuditFilePath }
    if (-not (Test-Path -LiteralPath $AuditFilePath)) {
        return [PSCustomObject]@{
            Status         = "EMPTY"
            Count          = 0
            BrokenLine     = 0
            ReadOnlyLocked = $false
            Details        = "No audit events recorded yet for this month."
            Path           = $AuditFilePath
        }
    }

    $Item = Get-Item -LiteralPath $AuditFilePath -Force
    $IsLocked = (($Item.Attributes -band [System.IO.FileAttributes]::ReadOnly) -ne 0)
    $Lines = @(Get-Content -LiteralPath $AuditFilePath -Encoding UTF8 | Where-Object { $_ -and $_.Trim() })

    if ($Lines.Count -eq 0) {
        return [PSCustomObject]@{
            Status         = "EMPTY"
            Count          = 0
            BrokenLine     = 0
            ReadOnlyLocked = $IsLocked
            Details        = "Audit file exists but contains 0 entries."
            Path           = $AuditFilePath
        }
    }

    $ExpectedSeq = 1
    $ExpectedPrev = "GENESIS"

    for ($i = 0; $i -lt $Lines.Count; $i++) {
        $LineNum = $i + 1
        try {
            $Obj = $Lines[$i] | ConvertFrom-Json
        }
        catch {
            return [PSCustomObject]@{
                Status         = "TAMPERED"
                Count          = $Lines.Count
                BrokenLine     = $LineNum
                ReadOnlyLocked = $IsLocked
                Details        = "Corrupted JSON at line $LineNum."
                Path           = $AuditFilePath
            }
        }

        if ([int]$Obj.seq -ne $ExpectedSeq) {
            return [PSCustomObject]@{
                Status         = "TAMPERED"
                Count          = $Lines.Count
                BrokenLine     = $LineNum
                ReadOnlyLocked = $IsLocked
                Details        = "Sequence break at line $LineNum (expected seq $ExpectedSeq, found $($Obj.seq))."
                Path           = $AuditFilePath
            }
        }

        if ([string]$Obj.prevHash -cne $ExpectedPrev) {
            return [PSCustomObject]@{
                Status         = "TAMPERED"
                Count          = $Lines.Count
                BrokenLine     = $LineNum
                ReadOnlyLocked = $IsLocked
                Details        = "Broken hash chain at line $LineNum (prevHash mismatch)."
                Path           = $AuditFilePath
            }
        }

        $UtcStr = if ($Obj.utc -is [datetime]) {
            $Obj.utc.ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
        }
        else {
            [string]$Obj.utc
        }
        $Recomputed = Get-SdtAuditEntryHash -Seq ([int]$Obj.seq) -Utc $UtcStr -User ([string]$Obj.user) `
            -Workstation ([string]$Obj.workstation) -Action ([string]$Obj.action) -Target ([string]$Obj.target) `
            -Outcome ([string]$Obj.outcome) -Details ([string]$Obj.details) -PrevHash ([string]$Obj.prevHash)

        if ([string]$Obj.hash -cne $Recomputed) {
            return [PSCustomObject]@{
                Status         = "TAMPERED"
                Count          = $Lines.Count
                BrokenLine     = $LineNum
                ReadOnlyLocked = $IsLocked
                Details        = "Entry modified at line $LineNum (SHA-256 mismatch on seq $($Obj.seq))."
                Path           = $AuditFilePath
            }
        }

        $ExpectedSeq++
        $ExpectedPrev = [string]$Obj.hash
    }

    $LockText = if ($IsLocked) { "Read-Only locked" } else { "unlocked" }
    return [PSCustomObject]@{
        Status         = "OK"
        Count          = $Lines.Count
        BrokenLine     = 0
        ReadOnlyLocked = $IsLocked
        Details        = "Chain verified ($($Lines.Count) entries, $LockText)"
        Path           = $AuditFilePath
    }
}

Export-ModuleMember -Function @(
    "Import-SdtAdModule",
    "Resolve-SdtComputerInput",
    "New-SdtCimSession",
    "Get-SdtAdPrincipalGroups",
    "Set-SdtLastTarget",
    "Get-SdtLastTarget",
    "Reset-SdtHeaderState",
    "Get-SdtDisplayWidth",
    "Write-SdtRule",
    "Format-SdtCell",
    "Write-SdtHeader",
    "Write-SdtField",
    "Read-SdtYesNo",
    "Format-SdtDate",
    "Compare-SdtSecureString",
    "Clear-SdtClipboard",
    "Copy-SdtSecretWithAutoClear",
    "Get-SdtCurrentIdentity",
    "Get-SdtAuditDir",
    "Get-SdtAuditFilePath",
    "Get-SdtAuditEntryHash",
    "Protect-SdtAuditText",
    "Write-SdtAuditEvent",
    "Test-SdtAuditChain"
)
