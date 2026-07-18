$ErrorActionPreference = 'Stop'

$RepoRoot = Split-Path -Parent $PSScriptRoot
$TestRoot = Join-Path ([IO.Path]::GetTempPath()) ('global-agent-rules-tests-' + [guid]::NewGuid().ToString('N'))
$TestRepo = Join-Path $TestRoot 'repo with spaces'
$OriginalHome = $env:HOME
$PowerShellExecutable = (Get-Process -Id $PID).Path

function Assert-True([bool]$Condition, [string]$Message) {
    if (-not $Condition) {
        throw $Message
    }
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

try {
    [IO.Directory]::CreateDirectory($TestRoot) | Out-Null
    Copy-Item -LiteralPath $RepoRoot -Destination $TestRepo -Recurse
    $Installer = Join-Path $TestRepo 'install.ps1'

    $FreshHome = Join-Path $TestRoot 'fresh home'
    [IO.Directory]::CreateDirectory($FreshHome) | Out-Null
    Invoke-Installer $FreshHome @('codex') | Out-Null
    $FreshTarget = Join-Path (Join-Path $FreshHome '.codex') 'AGENTS.md'
    Assert-True (Test-Path -LiteralPath $FreshTarget) 'Fresh installation did not create AGENTS.md.'
    $FreshContent = [IO.File]::ReadAllText($FreshTarget)
    Assert-True $FreshContent.Contains('<!-- global-agent-rules:start codex -->') 'Start marker is missing.'
    Assert-True $FreshContent.Contains('<!-- global-agent-rules:end codex -->') 'End marker is missing.'

    $RuleContent = [IO.File]::ReadAllText((Join-Path (Join-Path $TestRepo 'rules') 'codex.md')).TrimEnd([char[]]"`r`n")
    $Pattern = '(?ms)^<!-- global-agent-rules:start codex -->\r?\n(.*?)^<!-- global-agent-rules:end codex -->'
    $Match = [regex]::Match($FreshContent, $Pattern)
    Assert-True $Match.Success 'Unable to extract the installed Codex block.'
    $InstalledRules = $Match.Groups[1].Value.TrimEnd([char[]]"`r`n")
    $NormalizedInstalled = $InstalledRules -replace "`r`n", "`n"
    $NormalizedRules = $RuleContent -replace "`r`n", "`n"
    Assert-True ($NormalizedInstalled -ceq $NormalizedRules) 'Installed block does not exactly match rules/codex.md.'

    $FreshSnapshot = Get-FileFingerprint $FreshTarget
    Invoke-Installer $FreshHome @('codex') | Out-Null
    $FreshAfter = Get-FileFingerprint $FreshTarget
    Assert-True ($FreshSnapshot -ceq $FreshAfter) 'Repeated installation changed identical content.'
    $MarkerCount = [regex]::Matches([IO.File]::ReadAllText($FreshTarget), '(?m)^<!-- global-agent-rules:start codex -->\r?$').Count
    Assert-True ($MarkerCount -eq 1) 'Repeated installation duplicated the managed block.'

    $ExistingHome = Join-Path $TestRoot 'existing home'
    $ExistingDirectory = Join-Path $ExistingHome '.codex'
    [IO.Directory]::CreateDirectory($ExistingDirectory) | Out-Null
    $ExistingTarget = Join-Path $ExistingDirectory 'AGENTS.md'
    [IO.File]::WriteAllText($ExistingTarget, "# Personal Rules`r`n`r`nKeep this content.`r`n")
    Invoke-Installer $ExistingHome @('codex') | Out-Null
    $ExistingContent = [IO.File]::ReadAllText($ExistingTarget)
    Assert-True $ExistingContent.Contains('# Personal Rules') 'Existing heading was not preserved.'
    Assert-True $ExistingContent.Contains('Keep this content.') 'Existing content was not preserved.'
    $Backups = @(Get-ChildItem -LiteralPath $ExistingDirectory -Filter 'AGENTS.md.bak.*')
    Assert-True ($Backups.Count -eq 1) 'Existing-file installation did not create exactly one backup.'

    $CodexRule = Join-Path (Join-Path $TestRepo 'rules') 'codex.md'
    [IO.File]::AppendAllText($CodexRule, "`n<!-- updated-test-rule -->`n")
    Invoke-Installer $ExistingHome @('codex') | Out-Null
    $UpdatedContent = [IO.File]::ReadAllText($ExistingTarget)
    Assert-True $UpdatedContent.Contains('<!-- updated-test-rule -->') 'Managed-block update was not installed.'
    Assert-True $UpdatedContent.Contains('# Personal Rules') 'Managed-block update removed personal content.'

    $MalformedHome = Join-Path $TestRoot 'malformed home'
    $MalformedDirectory = Join-Path $MalformedHome '.codex'
    [IO.Directory]::CreateDirectory($MalformedDirectory) | Out-Null
    $MalformedTarget = Join-Path $MalformedDirectory 'AGENTS.md'
    [IO.File]::WriteAllText($MalformedTarget, "personal`n<!-- global-agent-rules:start codex -->`nbroken`n")
    $MalformedSnapshot = Get-FileFingerprint $MalformedTarget
    Invoke-Installer $MalformedHome @('codex') $false | Out-Null
    $MalformedAfter = Get-FileFingerprint $MalformedTarget
    Assert-True ($MalformedSnapshot -ceq $MalformedAfter) 'Malformed marker failure changed the target.'

    Invoke-Installer $ExistingHome @('uninstall', 'codex') | Out-Null
    $UninstalledContent = [IO.File]::ReadAllText($ExistingTarget)
    Assert-True $UninstalledContent.Contains('# Personal Rules') 'Uninstall removed personal content.'
    Assert-True (-not $UninstalledContent.Contains('<!-- global-agent-rules:start codex -->')) 'Uninstall left the managed block.'
    Assert-True (-not $UninstalledContent.Contains('<!-- updated-test-rule -->')) 'Uninstall left managed rule content.'

    $ClaudeHome = Join-Path $TestRoot 'claude home'
    $ClaudeDirectory = Join-Path $ClaudeHome '.claude'
    [IO.Directory]::CreateDirectory($ClaudeDirectory) | Out-Null
    $ClaudeTarget = Join-Path $ClaudeDirectory 'CLAUDE.md'
    [IO.File]::WriteAllText($ClaudeTarget, "@RTK.md`n`n# Personal Claude Rules`n")
    $ClaudeSnapshot = Get-FileFingerprint $ClaudeTarget
    Invoke-Installer $ClaudeHome @('claude') $false | Out-Null
    $ClaudeAfter = Get-FileFingerprint $ClaudeTarget
    Assert-True ($ClaudeSnapshot -ceq $ClaudeAfter) 'Missing Claude rule changed CLAUDE.md.'

    $AllHome = Join-Path $TestRoot 'all home'
    [IO.Directory]::CreateDirectory($AllHome) | Out-Null
    Invoke-Installer $AllHome @('all') $false | Out-Null
    $AllCodexTarget = Join-Path (Join-Path $AllHome '.codex') 'AGENTS.md'
    Assert-True (-not (Test-Path -LiteralPath $AllCodexTarget)) 'All preflight modified Codex before detecting missing Claude rules.'

    $ClaudeRule = Join-Path (Join-Path $TestRepo 'rules') 'claude.md'
    [IO.File]::WriteAllText($ClaudeRule, "# Shared Claude Rules`n")
    Invoke-Installer $ClaudeHome @('claude') | Out-Null
    $InstalledClaude = [IO.File]::ReadAllText($ClaudeTarget)
    Assert-True $InstalledClaude.Contains('@RTK.md') 'Claude installation removed existing content.'
    Assert-True $InstalledClaude.Contains('<!-- global-agent-rules:start claude -->') 'Claude installation did not create a managed block.'
    Assert-True $InstalledClaude.Contains('# Shared Claude Rules') 'Claude installation did not install the rule file.'

    $ReadyAllHome = Join-Path $TestRoot 'ready all home'
    [IO.Directory]::CreateDirectory($ReadyAllHome) | Out-Null
    Invoke-Installer $ReadyAllHome @('all') | Out-Null
    $ReadyCodexTarget = Join-Path (Join-Path $ReadyAllHome '.codex') 'AGENTS.md'
    $ReadyClaudeTarget = Join-Path (Join-Path $ReadyAllHome '.claude') 'CLAUDE.md'
    Assert-True (Test-Path -LiteralPath $ReadyCodexTarget) 'All installation did not create the Codex target.'
    Assert-True (Test-Path -LiteralPath $ReadyClaudeTarget) 'All installation did not create the Claude target.'
    Invoke-Installer $ReadyAllHome @('uninstall', 'all') | Out-Null
    Assert-True (-not ([IO.File]::ReadAllText($ReadyCodexTarget).Contains('<!-- global-agent-rules:start codex -->'))) 'All uninstall left the Codex block.'
    Assert-True (-not ([IO.File]::ReadAllText($ReadyClaudeTarget).Contains('<!-- global-agent-rules:start claude -->'))) 'All uninstall left the Claude block.'

    Write-Output 'ok: PowerShell installer functional tests passed'
}
finally {
    $env:HOME = $OriginalHome
    if (Test-Path -LiteralPath $TestRoot) {
        Remove-Item -LiteralPath $TestRoot -Recurse -Force
    }
}
