$ErrorActionPreference = 'Stop'

$RepoRoot = Split-Path -Parent $PSScriptRoot
$TestRoot = Join-Path ([IO.Path]::GetTempPath()) ('global-agent-rules-tests-' + [guid]::NewGuid().ToString('N'))
$TestRepo = Join-Path $TestRoot 'repo with spaces'
$OriginalHome = $env:HOME
$PowerShellExecutable = (Get-Process -Id $PID).Path

function Test-Condition([bool]$Condition, [string]$Message) {
    if (-not $Condition) {
        throw $Message
    }
}

function Test-Contains([string]$Content, [string]$Needle, [string]$Message) {
    Test-Condition $Content.Contains($Needle) $Message
}

function Get-FileFingerprint([string]$Path) {
    $Sha256 = [Security.Cryptography.SHA256]::Create()
    try {
        return [Convert]::ToBase64String($Sha256.ComputeHash([IO.File]::ReadAllBytes($Path)))
    }
    finally {
        $Sha256.Dispose()
    }
}

function Invoke-Installer(
    [string]$TestHome,
    [string[]]$Arguments,
    [bool]$ExpectSuccess = $true,
    [string]$Installer = (Join-Path $TestRepo 'install.ps1')
) {
    $env:HOME = $TestHome
    $Output = & $PowerShellExecutable -NoProfile -File $Installer @Arguments 2>&1
    $ExitCode = $LASTEXITCODE

    if ($ExpectSuccess -and $ExitCode -ne 0) {
        throw "Installer failed unexpectedly: $($Output -join [Environment]::NewLine)"
    }
    if (-not $ExpectSuccess -and $ExitCode -eq 0) {
        throw 'Installer succeeded unexpectedly.'
    }
    return $Output
}

function Test-ManagedRules(
    [string]$Provider,
    [string]$TargetPath,
    [string]$RulePath
) {
    $TargetContent = [IO.File]::ReadAllText($TargetPath)
    $RuleContent = [IO.File]::ReadAllText($RulePath).TrimEnd([char[]]"`r`n")
    $Pattern = '(?ms)^<!-- global-agent-rules:start ' + [regex]::Escape($Provider) + ' -->\r?\n(.*?)^<!-- global-agent-rules:end ' + [regex]::Escape($Provider) + ' -->'
    $Match = [regex]::Match($TargetContent, $Pattern)
    Test-Condition $Match.Success "Unable to extract the installed $Provider block."
    $InstalledRules = $Match.Groups[1].Value.TrimEnd([char[]]"`r`n")
    $NormalizedInstalled = $InstalledRules -replace "`r`n", "`n"
    $NormalizedRules = $RuleContent -replace "`r`n", "`n"
    Test-Condition ($NormalizedInstalled -ceq $NormalizedRules) "Installed $Provider block does not match its rule file."
}

try {
    [IO.Directory]::CreateDirectory((Join-Path $TestRepo 'rules')) | Out-Null
    Copy-Item -LiteralPath (Join-Path $RepoRoot 'install.ps1') -Destination (Join-Path $TestRepo 'install.ps1')
    Copy-Item -LiteralPath (Join-Path (Join-Path $RepoRoot 'rules') 'codex.md') -Destination (Join-Path (Join-Path $TestRepo 'rules') 'codex.md')
    Copy-Item -LiteralPath (Join-Path (Join-Path $RepoRoot 'rules') 'claude.md') -Destination (Join-Path (Join-Path $TestRepo 'rules') 'claude.md')
    $Installer = Join-Path $TestRepo 'install.ps1'
    $CodexRule = Join-Path (Join-Path $TestRepo 'rules') 'codex.md'
    $ClaudeRule = Join-Path (Join-Path $TestRepo 'rules') 'claude.md'

    $CodexFingerprint = Get-FileFingerprint $CodexRule
    $ClaudeFingerprint = Get-FileFingerprint $ClaudeRule
    Test-Condition ($CodexFingerprint -ceq $ClaudeFingerprint) 'Codex and Claude rules differ.'

    $HelpOutput = (Invoke-Installer $TestRoot @('-Help')) -join [Environment]::NewLine
    Test-Contains $HelpOutput '.\install.ps1 check <codex|claude|all>' 'Help output does not describe check.'
    Invoke-Installer $TestRoot @('help') | Out-Null

    $MissingHome = Join-Path $TestRoot 'missing home'
    [IO.Directory]::CreateDirectory($MissingHome) | Out-Null
    $MissingOutput = (Invoke-Installer $MissingHome @('check', 'codex') $false) -join [Environment]::NewLine
    Test-Contains $MissingOutput 'missing:' 'Check did not report a missing installation.'
    Test-Condition (-not (Test-Path -LiteralPath (Join-Path $MissingHome '.codex'))) 'Check created the Codex directory.'

    $DryHome = Join-Path $TestRoot 'dry home'
    [IO.Directory]::CreateDirectory($DryHome) | Out-Null
    $DryCreateOutput = (Invoke-Installer $DryHome @('all', '-DryRun')) -join [Environment]::NewLine
    Test-Contains $DryCreateOutput 'would create:' 'Dry-run did not report a create operation.'
    Test-Condition (-not (Test-Path -LiteralPath (Join-Path $DryHome '.codex'))) 'Dry-run created the Codex directory.'
    Test-Condition (-not (Test-Path -LiteralPath (Join-Path $DryHome '.claude'))) 'Dry-run created the Claude directory.'

    $FreshHome = Join-Path $TestRoot 'fresh home'
    [IO.Directory]::CreateDirectory($FreshHome) | Out-Null
    Invoke-Installer $FreshHome @('all') | Out-Null
    $FreshCodex = Join-Path (Join-Path $FreshHome '.codex') 'AGENTS.md'
    $FreshClaude = Join-Path (Join-Path $FreshHome '.claude') 'CLAUDE.md'
    Test-Condition (Test-Path -LiteralPath $FreshCodex) 'Fresh installation did not create AGENTS.md.'
    Test-Condition (Test-Path -LiteralPath $FreshClaude) 'Fresh installation did not create CLAUDE.md.'
    Test-ManagedRules 'codex' $FreshCodex $CodexRule
    Test-ManagedRules 'claude' $FreshClaude $ClaudeRule
    $CurrentOutput = (Invoke-Installer $FreshHome @('check', 'all')) -join [Environment]::NewLine
    Test-Contains $CurrentOutput 'current:' 'Check did not report current rules.'

    $FreshCodexSnapshot = Get-FileFingerprint $FreshCodex
    $FreshClaudeSnapshot = Get-FileFingerprint $FreshClaude
    Invoke-Installer $FreshHome @('all') | Out-Null
    Test-Condition ($FreshCodexSnapshot -ceq (Get-FileFingerprint $FreshCodex)) 'Repeated installation changed AGENTS.md.'
    Test-Condition ($FreshClaudeSnapshot -ceq (Get-FileFingerprint $FreshClaude)) 'Repeated installation changed CLAUDE.md.'
    $FreshBackups = @(Get-ChildItem -LiteralPath $FreshHome -Filter '*.bak.*' -File -Recurse)
    Test-Condition ($FreshBackups.Count -eq 0) 'Unchanged installation created a backup.'

    $ExistingHome = Join-Path $TestRoot 'existing home'
    $ExistingDirectory = Join-Path $ExistingHome '.codex'
    [IO.Directory]::CreateDirectory($ExistingDirectory) | Out-Null
    $ExistingTarget = Join-Path $ExistingDirectory 'AGENTS.md'
    [IO.File]::WriteAllText($ExistingTarget, "# Personal Rules`r`n`r`nKeep this content.`r`n")
    Invoke-Installer $ExistingHome @('codex') | Out-Null
    $ExistingContent = [IO.File]::ReadAllText($ExistingTarget)
    Test-Contains $ExistingContent '# Personal Rules' 'Existing heading was not preserved.'
    Test-Contains $ExistingContent 'Keep this content.' 'Existing content was not preserved.'
    $ExistingBackups = @(Get-ChildItem -LiteralPath $ExistingDirectory -Filter 'AGENTS.md.bak.*' -File)
    Test-Condition ($ExistingBackups.Count -eq 1) 'Existing-file installation did not create exactly one backup.'

    [IO.File]::AppendAllText($CodexRule, "`n<!-- updated-test-rule -->`n")
    $OutdatedOutput = (Invoke-Installer $ExistingHome @('check', 'codex') $false) -join [Environment]::NewLine
    Test-Contains $OutdatedOutput 'outdated:' 'Check did not report outdated rules.'
    $BeforeDryUpdate = Get-FileFingerprint $ExistingTarget
    $BackupCountBefore = @(Get-ChildItem -LiteralPath $ExistingDirectory -Filter 'AGENTS.md.bak.*' -File).Count
    $DryUpdateOutput = (Invoke-Installer $ExistingHome @('codex', '-DryRun')) -join [Environment]::NewLine
    Test-Contains $DryUpdateOutput 'would update:' 'Dry-run did not report an update.'
    Test-Condition ($BeforeDryUpdate -ceq (Get-FileFingerprint $ExistingTarget)) 'Dry-run update changed the target.'
    $BackupCountAfter = @(Get-ChildItem -LiteralPath $ExistingDirectory -Filter 'AGENTS.md.bak.*' -File).Count
    Test-Condition ($BackupCountBefore -eq $BackupCountAfter) 'Dry-run update created a backup.'

    Invoke-Installer $ExistingHome @('codex') | Out-Null
    $UpdatedContent = [IO.File]::ReadAllText($ExistingTarget)
    Test-Contains $UpdatedContent '<!-- updated-test-rule -->' 'Managed-block update was not installed.'
    $BeforeDryUninstall = Get-FileFingerprint $ExistingTarget
    $DryUninstallOutput = (Invoke-Installer $ExistingHome @('uninstall', 'codex', '-DryRun')) -join [Environment]::NewLine
    Test-Contains $DryUninstallOutput 'would remove:' 'Dry-run did not report a removal.'
    Test-Condition ($BeforeDryUninstall -ceq (Get-FileFingerprint $ExistingTarget)) 'Dry-run uninstall changed the target.'

    Invoke-Installer $ExistingHome @('uninstall', 'codex') | Out-Null
    $UninstalledContent = [IO.File]::ReadAllText($ExistingTarget)
    Test-Contains $UninstalledContent '# Personal Rules' 'Uninstall removed personal content.'
    Test-Condition (-not $UninstalledContent.Contains('<!-- global-agent-rules:start codex -->')) 'Uninstall left the managed block.'

    $EmptyHome = Join-Path $TestRoot 'empty home'
    $EmptyDirectory = Join-Path $EmptyHome '.codex'
    [IO.Directory]::CreateDirectory($EmptyDirectory) | Out-Null
    $EmptyTarget = Join-Path $EmptyDirectory 'AGENTS.md'
    [IO.File]::WriteAllText($EmptyTarget, '')
    Invoke-Installer $EmptyHome @('codex') | Out-Null
    Test-ManagedRules 'codex' $EmptyTarget $CodexRule

    $NoNewlineRepo = Join-Path $TestRoot 'no-newline repo'
    [IO.Directory]::CreateDirectory((Join-Path $NoNewlineRepo 'rules')) | Out-Null
    Copy-Item -LiteralPath $Installer -Destination (Join-Path $NoNewlineRepo 'install.ps1')
    [IO.File]::WriteAllText((Join-Path (Join-Path $NoNewlineRepo 'rules') 'codex.md'), '# Rule without final newline')
    [IO.File]::WriteAllText((Join-Path (Join-Path $NoNewlineRepo 'rules') 'claude.md'), '# Rule without final newline')
    $NoNewlineHome = Join-Path $TestRoot 'no-newline home'
    [IO.Directory]::CreateDirectory($NoNewlineHome) | Out-Null
    $NoNewlineInstaller = Join-Path $NoNewlineRepo 'install.ps1'
    Invoke-Installer $NoNewlineHome @('codex') $true $NoNewlineInstaller | Out-Null
    $NoNewlineTarget = Join-Path (Join-Path $NoNewlineHome '.codex') 'AGENTS.md'
    $NoNewlineContent = [IO.File]::ReadAllText($NoNewlineTarget)
    Test-Condition ([regex]::IsMatch($NoNewlineContent, '(?m)^<!-- global-agent-rules:end codex -->\r?$')) 'End marker was not written on its own line.'
    Invoke-Installer $NoNewlineHome @('check', 'codex') $true $NoNewlineInstaller | Out-Null

    $CrLfHome = Join-Path $TestRoot 'crlf home'
    $CrLfDirectory = Join-Path $CrLfHome '.codex'
    [IO.Directory]::CreateDirectory($CrLfDirectory) | Out-Null
    $CrLfTarget = Join-Path $CrLfDirectory 'AGENTS.md'
    [IO.File]::WriteAllText($CrLfTarget, "# Personal`r`n`r`nKeep CRLF.`r`n")
    Invoke-Installer $CrLfHome @('codex') | Out-Null
    $CrLfContent = [IO.File]::ReadAllText($CrLfTarget)
    Test-Condition (-not [regex]::IsMatch($CrLfContent, '(?<!\r)\n')) 'PowerShell installation did not preserve CRLF newlines.'
    Invoke-Installer $CrLfHome @('check', 'codex') | Out-Null

    $MalformedHome = Join-Path $TestRoot 'malformed home'
    $MalformedDirectory = Join-Path $MalformedHome '.codex'
    [IO.Directory]::CreateDirectory($MalformedDirectory) | Out-Null
    $MalformedTarget = Join-Path $MalformedDirectory 'AGENTS.md'
    [IO.File]::WriteAllText($MalformedTarget, "personal`n<!-- global-agent-rules:start codex -->`nbroken`n")
    $MalformedSnapshot = Get-FileFingerprint $MalformedTarget
    Invoke-Installer $MalformedHome @('codex') $false | Out-Null
    Test-Condition ($MalformedSnapshot -ceq (Get-FileFingerprint $MalformedTarget)) 'Missing-marker failure changed the target.'

    $DuplicateHome = Join-Path $TestRoot 'duplicate home'
    $DuplicateDirectory = Join-Path $DuplicateHome '.codex'
    [IO.Directory]::CreateDirectory($DuplicateDirectory) | Out-Null
    $DuplicateTarget = Join-Path $DuplicateDirectory 'AGENTS.md'
    [IO.File]::WriteAllText($DuplicateTarget, "<!-- global-agent-rules:start codex -->`na`n<!-- global-agent-rules:end codex -->`n<!-- global-agent-rules:start codex -->`nb`n<!-- global-agent-rules:end codex -->`n")
    Invoke-Installer $DuplicateHome @('check', 'codex') $false | Out-Null

    $OrderHome = Join-Path $TestRoot 'order home'
    $OrderDirectory = Join-Path $OrderHome '.codex'
    [IO.Directory]::CreateDirectory($OrderDirectory) | Out-Null
    $OrderTarget = Join-Path $OrderDirectory 'AGENTS.md'
    [IO.File]::WriteAllText($OrderTarget, "<!-- global-agent-rules:end codex -->`nbroken`n<!-- global-agent-rules:start codex -->`n")
    Invoke-Installer $OrderHome @('check', 'codex') $false | Out-Null

    $SymlinkHome = Join-Path $TestRoot 'symlink home'
    $SymlinkDirectory = Join-Path $SymlinkHome '.codex'
    [IO.Directory]::CreateDirectory($SymlinkDirectory) | Out-Null
    $SymlinkReferent = Join-Path $SymlinkHome 'linked-AGENTS.md'
    $SymlinkTarget = Join-Path $SymlinkDirectory 'AGENTS.md'
    [IO.File]::WriteAllText($SymlinkReferent, "linked personal content`n")
    New-Item -ItemType SymbolicLink -Path $SymlinkTarget -Target $SymlinkReferent | Out-Null
    $SymlinkSnapshot = Get-FileFingerprint $SymlinkReferent
    Invoke-Installer $SymlinkHome @('codex') $false | Out-Null
    Test-Condition ((Get-Item -LiteralPath $SymlinkTarget -Force).LinkType -eq 'SymbolicLink') 'Installer replaced the symbolic link.'
    Test-Condition ($SymlinkSnapshot -ceq (Get-FileFingerprint $SymlinkReferent)) 'Installer changed the symlink referent.'

    $DanglingHome = Join-Path $TestRoot 'dangling home'
    $DanglingDirectory = Join-Path $DanglingHome '.codex'
    [IO.Directory]::CreateDirectory($DanglingDirectory) | Out-Null
    $DanglingTarget = Join-Path $DanglingDirectory 'AGENTS.md'
    New-Item -ItemType SymbolicLink -Path $DanglingTarget -Target (Join-Path $DanglingHome 'missing.md') | Out-Null
    Invoke-Installer $DanglingHome @('codex') $false | Out-Null
    Test-Condition ((Get-Item -LiteralPath $DanglingTarget -Force).LinkType -eq 'SymbolicLink') 'Installer replaced the dangling symbolic link.'

    $MissingRuleRepo = Join-Path $TestRoot 'missing-rule repo'
    [IO.Directory]::CreateDirectory((Join-Path $MissingRuleRepo 'rules')) | Out-Null
    Copy-Item -LiteralPath $Installer -Destination (Join-Path $MissingRuleRepo 'install.ps1')
    Copy-Item -LiteralPath $CodexRule -Destination (Join-Path (Join-Path $MissingRuleRepo 'rules') 'codex.md')
    $AllMissingHome = Join-Path $TestRoot 'all missing-rule home'
    [IO.Directory]::CreateDirectory($AllMissingHome) | Out-Null
    Invoke-Installer $AllMissingHome @('all') $false (Join-Path $MissingRuleRepo 'install.ps1') | Out-Null
    $AllMissingCodex = Join-Path (Join-Path $AllMissingHome '.codex') 'AGENTS.md'
    Test-Condition (-not (Test-Path -LiteralPath $AllMissingCodex)) 'All modified Codex before detecting a missing Claude rule.'

    $AllMalformedHome = Join-Path $TestRoot 'all malformed home'
    $AllMalformedCodexDirectory = Join-Path $AllMalformedHome '.codex'
    $AllMalformedClaudeDirectory = Join-Path $AllMalformedHome '.claude'
    [IO.Directory]::CreateDirectory($AllMalformedCodexDirectory) | Out-Null
    [IO.Directory]::CreateDirectory($AllMalformedClaudeDirectory) | Out-Null
    $AllMalformedCodex = Join-Path $AllMalformedCodexDirectory 'AGENTS.md'
    [IO.File]::WriteAllText($AllMalformedCodex, "codex personal`n")
    [IO.File]::WriteAllText((Join-Path $AllMalformedClaudeDirectory 'CLAUDE.md'), "<!-- global-agent-rules:start claude -->`nbroken`n")
    $AllMalformedSnapshot = Get-FileFingerprint $AllMalformedCodex
    Invoke-Installer $AllMalformedHome @('all') $false | Out-Null
    Test-Condition ($AllMalformedSnapshot -ceq (Get-FileFingerprint $AllMalformedCodex)) 'All modified Codex before detecting malformed Claude markers.'

    $AllSymlinkHome = Join-Path $TestRoot 'all symlink home'
    $AllSymlinkClaudeDirectory = Join-Path $AllSymlinkHome '.claude'
    [IO.Directory]::CreateDirectory($AllSymlinkClaudeDirectory) | Out-Null
    $AllSymlinkReferent = Join-Path $AllSymlinkHome 'linked-CLAUDE.md'
    [IO.File]::WriteAllText($AllSymlinkReferent, "linked Claude content`n")
    New-Item -ItemType SymbolicLink -Path (Join-Path $AllSymlinkClaudeDirectory 'CLAUDE.md') -Target $AllSymlinkReferent | Out-Null
    Invoke-Installer $AllSymlinkHome @('all') $false | Out-Null
    $AllSymlinkCodex = Join-Path (Join-Path $AllSymlinkHome '.codex') 'AGENTS.md'
    Test-Condition (-not (Test-Path -LiteralPath $AllSymlinkCodex)) 'All modified Codex before detecting a Claude symlink.'

    Invoke-Installer $FreshHome @('uninstall', 'all') | Out-Null
    Test-Condition (-not ([IO.File]::ReadAllText($FreshCodex).Contains('<!-- global-agent-rules:start codex -->'))) 'All uninstall left the Codex block.'
    Test-Condition (-not ([IO.File]::ReadAllText($FreshClaude).Contains('<!-- global-agent-rules:start claude -->'))) 'All uninstall left the Claude block.'

    $env:HOME = $null
    $FallbackOutput = & $PowerShellExecutable -NoProfile -File $Installer codex -DryRun 2>&1
    $FallbackExitCode = $LASTEXITCODE
    Test-Condition ($FallbackExitCode -eq 0) "HOME fallback dry-run failed: $($FallbackOutput -join [Environment]::NewLine)"
    Test-Contains ($FallbackOutput -join [Environment]::NewLine) ':' 'HOME fallback did not reach dry-run evaluation.'

    Write-Output 'ok: PowerShell installer functional tests passed'
}
finally {
    $env:HOME = $OriginalHome
    if (Test-Path -LiteralPath $TestRoot) {
        Remove-Item -LiteralPath $TestRoot -Recurse -Force
    }
}
