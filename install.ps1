[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string]$CommandOrProvider,

    [Parameter(Position = 1)]
    [string]$ProviderArgument
)

$ErrorActionPreference = 'Stop'
$ScriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$Utf8NoBom = New-Object System.Text.UTF8Encoding -ArgumentList $false

function Show-Usage {
    $Usage = @(
        'Usage:'
        '  .\install.ps1 <codex|claude|all>'
        '  .\install.ps1 install <codex|claude|all>'
        '  .\install.ps1 uninstall <codex|claude|all>'
    ) -join [Environment]::NewLine
    [Console]::Error.WriteLine($Usage)
}

function Get-HomeDirectory {
    if ([string]::IsNullOrWhiteSpace($env:HOME)) {
        throw 'HOME is not set.'
    }
    return $env:HOME
}

function Get-TargetPath([string]$Provider) {
    $HomeDirectory = Get-HomeDirectory
    switch ($Provider) {
        'codex' { return Join-Path (Join-Path $HomeDirectory '.codex') 'AGENTS.md' }
        'claude' { return Join-Path (Join-Path $HomeDirectory '.claude') 'CLAUDE.md' }
        default { throw "Unsupported provider: $Provider" }
    }
}

function Get-RulePath([string]$Provider) {
    return Join-Path (Join-Path $ScriptRoot 'rules') "$Provider.md"
}

function Get-StartMarker([string]$Provider) {
    return "<!-- global-agent-rules:start $Provider -->"
}

function Get-EndMarker([string]$Provider) {
    return "<!-- global-agent-rules:end $Provider -->"
}

function Require-Rule([string]$Provider) {
    $RulePath = Get-RulePath $Provider
    if (-not (Test-Path -LiteralPath $RulePath -PathType Leaf)) {
        throw "Rule file not found for ${Provider}: $RulePath"
    }
}

function Get-MarkerState(
    [string]$Provider,
    [string]$Content,
    [string]$TargetPath
) {
    $StartMarker = Get-StartMarker $Provider
    $EndMarker = Get-EndMarker $Provider
    $StartPattern = '(?m)^' + [regex]::Escape($StartMarker) + '\r?$'
    $EndPattern = '(?m)^' + [regex]::Escape($EndMarker) + '\r?$'
    $StartMatches = [regex]::Matches($Content, $StartPattern)
    $EndMatches = [regex]::Matches($Content, $EndPattern)

    if ($StartMatches.Count -eq 0 -and $EndMatches.Count -eq 0) {
        return 'absent'
    }

    if ($StartMatches.Count -ne 1 -or $EndMatches.Count -ne 1) {
        throw "Malformed managed markers in $TargetPath"
    }

    if ($StartMatches[0].Index -ge $EndMatches[0].Index) {
        throw "Managed markers are out of order in $TargetPath"
    }

    return 'present'
}

function Get-Newline([string]$Content) {
    if ($Content.Contains("`r`n")) {
        return "`r`n"
    }
    if ($Content.Contains("`n")) {
        return "`n"
    }
    return [Environment]::NewLine
}

function Get-ManagedBlock(
    [string]$Provider,
    [string]$RuleContent,
    [string]$Newline
) {
    $NormalizedRule = [regex]::Replace($RuleContent.TrimEnd([char[]]"`r`n"), '\r\n|\r|\n', $Newline)
    return (Get-StartMarker $Provider) + $Newline + $NormalizedRule + $Newline + (Get-EndMarker $Provider)
}

function Save-ContentAtomically(
    [string]$TargetPath,
    [string]$OldContent,
    [string]$NewContent,
    [bool]$TargetExisted
) {
    if ($TargetExisted -and [string]::Equals($OldContent, $NewContent, [StringComparison]::Ordinal)) {
        Write-Output "unchanged: $TargetPath"
        return
    }

    $TargetDirectory = Split-Path -Parent $TargetPath
    [IO.Directory]::CreateDirectory($TargetDirectory) | Out-Null
    $TemporaryPath = Join-Path $TargetDirectory ('.global-agent-rules.' + [guid]::NewGuid().ToString('N') + '.tmp')

    try {
        [IO.File]::WriteAllText($TemporaryPath, $NewContent, $Utf8NoBom)

        if ($TargetExisted) {
            $Timestamp = (Get-Date).ToUniversalTime().ToString('yyyyMMddTHHmmssZ')
            $BackupPath = "$TargetPath.bak.$Timestamp.$PID"
            [IO.File]::Copy($TargetPath, $BackupPath, $false)
            Write-Output "backup: $BackupPath"
        }

        if ($TargetExisted) {
            [IO.File]::Replace($TemporaryPath, $TargetPath, $null)
        }
        else {
            [IO.File]::Move($TemporaryPath, $TargetPath)
        }
        Write-Output "updated: $TargetPath"
    }
    finally {
        if (Test-Path -LiteralPath $TemporaryPath) {
            Remove-Item -LiteralPath $TemporaryPath -Force
        }
    }
}

function Install-Provider([string]$Provider) {
    Require-Rule $Provider

    $RulePath = Get-RulePath $Provider
    $TargetPath = Get-TargetPath $Provider
    $TargetExisted = Test-Path -LiteralPath $TargetPath -PathType Leaf
    $OldContent = if ($TargetExisted) { [IO.File]::ReadAllText($TargetPath) } else { '' }
    $MarkerState = Get-MarkerState $Provider $OldContent $TargetPath
    $Newline = Get-Newline $OldContent
    $RuleContent = [IO.File]::ReadAllText($RulePath)
    $ManagedBlock = Get-ManagedBlock $Provider $RuleContent $Newline

    if ($MarkerState -eq 'present') {
        $StartMarker = Get-StartMarker $Provider
        $EndMarker = Get-EndMarker $Provider
        $Pattern = '(?ms)^' + [regex]::Escape($StartMarker) + '\r?\n.*?^' + [regex]::Escape($EndMarker) + '(?=\r?$|\r?\n)'
        $Evaluator = [System.Text.RegularExpressions.MatchEvaluator]{ param($Match) $ManagedBlock }
        $ManagedRegex = New-Object System.Text.RegularExpressions.Regex -ArgumentList $Pattern
        $NewContent = $ManagedRegex.Replace($OldContent, $Evaluator, 1)
    }
    else {
        $Prefix = $OldContent
        if ($Prefix.Length -gt 0) {
            if (-not ($Prefix.EndsWith("`n") -or $Prefix.EndsWith("`r"))) {
                $Prefix += $Newline
            }
            if (-not $Prefix.EndsWith($Newline + $Newline)) {
                $Prefix += $Newline
            }
        }
        $NewContent = $Prefix + $ManagedBlock + $Newline
    }

    Save-ContentAtomically $TargetPath $OldContent $NewContent $TargetExisted
}

function Uninstall-Provider([string]$Provider) {
    $TargetPath = Get-TargetPath $Provider
    if (-not (Test-Path -LiteralPath $TargetPath -PathType Leaf)) {
        Write-Output "unchanged: $TargetPath does not exist"
        return
    }

    $OldContent = [IO.File]::ReadAllText($TargetPath)
    $MarkerState = Get-MarkerState $Provider $OldContent $TargetPath
    if ($MarkerState -eq 'absent') {
        Write-Output "unchanged: no managed $Provider block in $TargetPath"
        return
    }

    $StartMarker = Get-StartMarker $Provider
    $EndMarker = Get-EndMarker $Provider
    $Pattern = '(?ms)^' + [regex]::Escape($StartMarker) + '\r?\n.*?^' + [regex]::Escape($EndMarker) + '(?:\r?\n)?'
    $ManagedRegex = New-Object System.Text.RegularExpressions.Regex -ArgumentList $Pattern
    $NewContent = $ManagedRegex.Replace($OldContent, '', 1)
    Save-ContentAtomically $TargetPath $OldContent $NewContent $true
}

function Invoke-For(
    [string]$Action,
    [string]$Provider
) {
    if ($Provider -eq 'all') {
        if ($Action -eq 'install') {
            Require-Rule 'codex'
            Require-Rule 'claude'
        }
        if ($Action -eq 'install') {
            Install-Provider 'codex'
            Install-Provider 'claude'
        }
        else {
            Uninstall-Provider 'codex'
            Uninstall-Provider 'claude'
        }
        return
    }

    if ($Provider -notin @('codex', 'claude')) {
        throw "Unsupported provider: $Provider"
    }

    if ($Action -eq 'install') {
        Install-Provider $Provider
    }
    else {
        Uninstall-Provider $Provider
    }
}

try {
    if ([string]::IsNullOrWhiteSpace($CommandOrProvider)) {
        Show-Usage
        exit 1
    }

    if ([string]::IsNullOrWhiteSpace($ProviderArgument)) {
        $Action = 'install'
        $Provider = $CommandOrProvider.ToLowerInvariant()
    }
    else {
        $Action = $CommandOrProvider.ToLowerInvariant()
        $Provider = $ProviderArgument.ToLowerInvariant()
    }

    if ($Action -notin @('install', 'uninstall')) {
        Show-Usage
        throw "Unsupported action: $Action"
    }

    Invoke-For $Action $Provider
}
catch {
    [Console]::Error.WriteLine("error: $($_.Exception.Message)")
    exit 1
}
