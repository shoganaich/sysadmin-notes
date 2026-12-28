#Requires -Version 5.1

<#
.SYNOPSIS
    Compatibility, security, and unit tests for the Service Desk Toolkit.

.DESCRIPTION
    Verifies:
      - PowerShell 5.1 syntax and pure-ASCII / UTF-8 BOM encoding across all scripts
      - Static AST security audit (no Invoke-Expression, no inline C#, no outbound HTTP,
        no Win32_Product, no PsTools/LOLBins)
      - Menu wiring (every script referenced in servicedesk-toolkit.ps1 exists on disk)
      - Shared module unit tests (input normalization, date/cell formatting, BSTR
        SecureString comparison, audit log redaction, and SHA-256 hash-chain tamper detection)

    Run with Pester:
        Invoke-Pester .\tests\ServiceDeskToolkit.Tests.ps1
#>

BeforeAll {
    $script:ToolkitRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
    $script:AllFiles = @(
        Get-ChildItem -Path $script:ToolkitRoot -Include "*.ps1", "*.psm1" -Recurse |
            Sort-Object FullName
    )
    $script:ProdFiles = @(
        $script:AllFiles | Where-Object { $_.FullName -notlike (Join-Path $script:ToolkitRoot "tests\*") }
    )

    $script:ParsedProd = @(
        foreach ($File in $script:ProdFiles) {
            $Tokens = $null
            $Errors = $null
            [PSCustomObject]@{
                File   = $File
                Ast    = [System.Management.Automation.Language.Parser]::ParseFile($File.FullName, [ref]$Tokens, [ref]$Errors)
                Errors = $Errors
                Raw    = Get-Content -LiteralPath $File.FullName -Raw -Encoding UTF8
            }
        }
    )

    Import-Module (Join-Path $script:ToolkitRoot "lib\ServiceDeskToolkit.psm1") -Force -DisableNameChecking

    $script:TempDir = Join-Path ([System.IO.Path]::GetTempPath()) ("sdt-test-" + [Guid]::NewGuid().ToString("N"))
    [void][System.IO.Directory]::CreateDirectory($script:TempDir)
}

AfterAll {
    if (Test-Path -LiteralPath $script:TempDir) {
        Get-ChildItem -LiteralPath $script:TempDir -Recurse -Force -ErrorAction SilentlyContinue | ForEach-Object {
            try { $_.Attributes = "Normal" } catch { $null = $_ }
        }
        Remove-Item -LiteralPath $script:TempDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe "PowerShell 5.1 Compatibility & Structure" {
    It "Parses every .ps1 and .psm1 file with zero syntax errors" {
        $Failures = @()
        foreach ($File in $script:AllFiles) {
            $Tokens = $null
            $Errors = $null
            $null = [System.Management.Automation.Language.Parser]::ParseFile($File.FullName, [ref]$Tokens, [ref]$Errors)
            if ($Errors -and $Errors.Count -gt 0) {
                foreach ($Err in $Errors) {
                    $Failures += "$($File.Name):$($Err.Extent.StartLineNumber) $($Err.Message)"
                }
            }
        }
        $Failures | Should -BeNullOrEmpty
    }

    It "Uses pure ASCII or UTF-8 with BOM on every script (PS 5.1 encoding safety)" {
        $BadFiles = @()
        foreach ($File in $script:AllFiles) {
            $Bytes = [System.IO.File]::ReadAllBytes($File.FullName)
            $HasBom = ($Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF)
            $HasNonAscii = $false
            for ($i = 0; $i -lt $Bytes.Length; $i++) {
                if ($Bytes[$i] -gt 127) { $HasNonAscii = $true; break }
            }
            if ($HasNonAscii -and -not $HasBom) {
                $BadFiles += $File.FullName
            }
        }
        $BadFiles | Should -BeNullOrEmpty
    }

    It "Has every script referenced in servicedesk-toolkit.ps1 present on disk" {
        $Launcher = Get-Content -LiteralPath (Join-Path $script:ToolkitRoot "servicedesk-toolkit.ps1") -Raw -Encoding UTF8
        $MatchesList = [regex]::Matches($Launcher, 'Script\s*=\s*"([^"]+\.ps1)"')
        $MatchesList.Count | Should -BeGreaterOrEqual 23

        $Missing = @()
        foreach ($Match in $MatchesList) {
            $ScriptPath = Join-Path $script:ToolkitRoot ("scripts\" + $Match.Groups[1].Value)
            if (-not (Test-Path -LiteralPath $ScriptPath)) {
                $Missing += $Match.Groups[1].Value
            }
        }
        $Missing | Should -BeNullOrEmpty
    }

    It "Has zero PS 5.1 syntax compatibility issues via PSScriptAnalyzer" {
        if (-not (Get-Module -ListAvailable -Name PSScriptAnalyzer)) {
            Set-ItResult -Skipped -Because "PSScriptAnalyzer is not installed"
            return
        }

        $Settings = @{
            IncludeRules = @("PSUseCompatibleSyntax")
            Rules        = @{
                PSUseCompatibleSyntax = @{
                    Enable         = $true
                    TargetVersions = @("5.1")
                }
            }
        }
        $Issues = @(Invoke-ScriptAnalyzer -Path $script:ToolkitRoot -Recurse -Settings $Settings)
        $Issues | Should -BeNullOrEmpty
    }
}

Describe "Security & EDR-Hygiene Static AST Audit" {
    It "Contains zero dynamic execution, inline C# compilation, or encoded command primitives" {
        $BlockedCommands = @("Invoke-Expression", "iex", "Invoke-ScriptBlock")
        $BlockedAddTypeParams = @("TypeDefinition", "MemberDefinition", "CodeDomProvider")
        $BlockedEncodedParams = @("EncodedCommand", "enc")
        $Violations = @()

        foreach ($Item in $script:ParsedProd) {
            $Commands = $Item.Ast.FindAll({ param($Node) $Node -is [System.Management.Automation.Language.CommandAst] }, $true)
            foreach ($Cmd in $Commands) {
                $Name = $Cmd.GetCommandName()
                if ($Name -and $BlockedCommands -contains $Name) {
                    $Violations += "$($Item.File.Name):$($Cmd.Extent.StartLineNumber) blocked command '$Name'"
                }
                foreach ($Param in ($Cmd.CommandElements | Where-Object { $_ -is [System.Management.Automation.Language.CommandParameterAst] })) {
                    if ($Name -ieq "Add-Type" -and $BlockedAddTypeParams -contains $Param.ParameterName) {
                        $Violations += "$($Item.File.Name):$($Cmd.Extent.StartLineNumber) Add-Type -$($Param.ParameterName)"
                    }
                    if ($BlockedEncodedParams -contains $Param.ParameterName) {
                        $Violations += "$($Item.File.Name):$($Cmd.Extent.StartLineNumber) -$($Param.ParameterName)"
                    }
                }
            }
        }
        $Violations | Should -BeNullOrEmpty
    }

    It "Contains zero outbound PowerShell HTTP calls, PsTools, or Win32_Product queries" {
        $BlockedCommands = @("Invoke-WebRequest", "Invoke-RestMethod", "iwr", "irm", "curl", "wget", "psexec", "pskill", "psshutdown")
        $Violations = @()

        foreach ($Item in $script:ParsedProd) {
            $Commands = $Item.Ast.FindAll({ param($Node) $Node -is [System.Management.Automation.Language.CommandAst] }, $true)
            foreach ($Cmd in $Commands) {
                $Name = $Cmd.GetCommandName()
                if ($Name -and $BlockedCommands -contains $Name) {
                    $Violations += "$($Item.File.Name):$($Cmd.Extent.StartLineNumber) blocked command '$Name'"
                }
            }
            if ($Item.Raw -match '(?i)\bWin32_Product\b') {
                $Violations += "$($Item.File.Name) references Win32_Product"
            }
        }
        $Violations | Should -BeNullOrEmpty
    }
}

Describe "ServiceDeskToolkit.psm1 Unit Tests" {
    It "Normalizes computer names, FQDNs, trailing '$', and preserves raw IP addresses" {
        Resolve-SdtComputerInput -Name "  PC042$  " | Should -Be "PC042"
        Resolve-SdtComputerInput -Name "PC042.contoso.local" | Should -Be "PC042"
        Resolve-SdtComputerInput -Name "10.20.30.40" | Should -Be "10.20.30.40"
        Resolve-SdtComputerInput -Name "" | Should -Be ""
    }

    It "Truncates long table cells cleanly with '..'" {
        Format-SdtCell -Value "Short" -MaxWidth 10 | Should -Be "Short"
        Format-SdtCell -Value "VeryLongComputerName" -MaxWidth 10 | Should -Be "VeryLong.."
        Format-SdtCell -Value $null -MaxWidth 10 | Should -Be "N/A"
    }

    It "Formats dates and handles missing/never FileTime values" {
        $Dt = [datetime]::new(2026, 6, 15, 14, 30, 0)
        Format-SdtDate -Value $Dt | Should -Be "15-06-2026 14:30"
        Format-SdtDate -Value 0 -FromFileTime -Default "Never" | Should -Be "Never"
        Format-SdtDate -Value ([long]::MaxValue) -FromFileTime -Default "Never" | Should -Be "Never"
    }

    It "Compares SecureStrings case-sensitively in unmanaged BSTR memory" {
        $A = ConvertTo-SecureString -String "P@ssw0rd1!" -AsPlainText -Force
        $B = ConvertTo-SecureString -String "P@ssw0rd1!" -AsPlainText -Force
        $C = ConvertTo-SecureString -String "p@ssw0rd1!" -AsPlainText -Force
        $D = ConvertTo-SecureString -String "Short" -AsPlainText -Force
        try {
            Compare-SdtSecureString -First $A -Second $B | Should -BeTrue
            Compare-SdtSecureString -First $A -Second $C | Should -BeFalse
            Compare-SdtSecureString -First $A -Second $D | Should -BeFalse
        }
        finally {
            $A.Dispose(); $B.Dispose(); $C.Dispose(); $D.Dispose()
        }
    }

    It "Redacts accidental secret patterns in audit text" {
        $Sanitized = Protect-SdtAuditText -Text "Reset failed password=SuperSecret123`r`nnextline"
        $Sanitized | Should -Not -Match "SuperSecret123"
        $Sanitized | Should -Match "\[REDACTED\]"
        $Sanitized | Should -Not -Match "[\r\n]"
    }

    It "Writes a valid SHA-256 hash-chained audit log and detects tampering" {
        $AuditFile = Join-Path $script:TempDir "test-audit.jsonl"

        $E1 = Write-SdtAuditEvent -Action "laps.copy" -Target "PC042" -Outcome "OK" -Details "Copied LAPS" -AuditFilePath $AuditFile
        $E2 = Write-SdtAuditEvent -Action "ad.unlock" -Target "jsmith" -Outcome "OK" -Details "Unlocked account" -AuditFilePath $AuditFile

        $E1.seq | Should -Be 1
        $E1.prevHash | Should -Be "GENESIS"
        $E2.seq | Should -Be 2
        $E2.prevHash | Should -Be $E1.hash

        $CheckOk = Test-SdtAuditChain -AuditFilePath $AuditFile
        $CheckOk.Status | Should -Be "OK"
        $CheckOk.Count | Should -Be 2
        $CheckOk.ReadOnlyLocked | Should -BeTrue

        # Tamper with line 1 and confirm chain verification catches it
        $Item = Get-Item -LiteralPath $AuditFile -Force
        $Item.Attributes = "Normal"
        $Raw = Get-Content -LiteralPath $AuditFile -Raw -Encoding UTF8
        [System.IO.File]::WriteAllText($AuditFile, $Raw.Replace("PC042", "PC999"), (New-Object System.Text.UTF8Encoding($false)))

        $CheckBad = Test-SdtAuditChain -AuditFilePath $AuditFile
        $CheckBad.Status | Should -Be "TAMPERED"
        $CheckBad.BrokenLine | Should -Be 1
    }
}
