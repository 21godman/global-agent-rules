[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string]$CommandOrProvider,

    [Parameter(Position = 1)]
    [string]$ProviderArgument,

    [switch]$DryRun,

    [Alias('h', '?')]
    [switch]$Help
)

$ErrorActionPreference = 'Stop'
$ScriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$Utf8NoBom = New-Object System.Text.UTF8Encoding -ArgumentList $false

function Show-Usage {
    $Usage = @(
        'Usage:'
        '  .\install.ps1 <codex|claude|all>'
        '  .\install.ps1 [-DryRun] install <codex|claude|all>'
        '  .\install.ps1 [-DryRun] uninstall <codex|claude|all>'
        '  .\install.ps1 check <codex|claude|all>'
        '  .\install.ps1 help'
    ) -join [Environment]::NewLine
    Write-Output $Usage
}

function Get-HomeDirectory {
    if (-not [string]::IsNullOrWhiteSpace($env:HOME)) {
        return $env:HOME
    }
    if (-not [string]::IsNullOrWhiteSpace($HOME)) {
        return $HOME
    }

    $UserProfile = [Environment]::GetFolderPath([Environment+SpecialFolder]::UserProfile)
    if (-not [string]::IsNullOrWhiteSpace($UserProfile)) {
        return $UserProfile
    }
    throw 'Unable to determine the user home directory.'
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

function Confirm-RuleExists([string]$Provider) {
    $RulePath = Get-RulePath $Provider
    if (-not (Test-Path -LiteralPath $RulePath -PathType Leaf)) {
        throw "Rule file not found for ${Provider}: $RulePath"
    }
}

function Confirm-SafeTarget([string]$TargetPath) {
    $TargetItem = Get-Item -LiteralPath $TargetPath -Force -ErrorAction SilentlyContinue
    if ($null -eq $TargetItem) {
        return
    }

    $IsReparsePoint = ($TargetItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0
    if ($IsReparsePoint -or -not [string]::IsNullOrWhiteSpace($TargetItem.LinkType)) {
        throw "Refusing to modify symbolic link: $TargetPath"
    }
    if ($TargetItem.PSIsContainer) {
        throw "Target is not a regular file: $TargetPath"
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

function Get-InstalledContent(
    [string]$Provider,
    [string]$RuleContent,
    [string]$OldContent,
    [string]$MarkerState
) {
    $Newline = Get-Newline $OldContent
    $ManagedBlock = Get-ManagedBlock $Provider $RuleContent $Newline

    if ($MarkerState -eq 'present') {
        $StartMarker = Get-StartMarker $Provider
        $EndMarker = Get-EndMarker $Provider
        $Pattern = '(?ms)^' + [regex]::Escape($StartMarker) + '\r?\n.*?^' + [regex]::Escape($EndMarker) + '(?=\r?$|\r?\n)'
        $Evaluator = [System.Text.RegularExpressions.MatchEvaluator]{ $ManagedBlock }
        $ManagedRegex = New-Object System.Text.RegularExpressions.Regex -ArgumentList $Pattern
        return $ManagedRegex.Replace($OldContent, $Evaluator, 1)
    }

    $Prefix = $OldContent
    if ($Prefix.Length -gt 0) {
        if (-not ($Prefix.EndsWith("`n") -or $Prefix.EndsWith("`r"))) {
            $Prefix += $Newline
        }
        if (-not $Prefix.EndsWith($Newline + $Newline)) {
            $Prefix += $Newline
        }
    }
    return $Prefix + $ManagedBlock + $Newline
}

function Get-UninstalledContent(
    [string]$Provider,
    [string]$OldContent
) {
    $StartMarker = Get-StartMarker $Provider
    $EndMarker = Get-EndMarker $Provider
    $Pattern = '(?ms)^' + [regex]::Escape($StartMarker) + '\r?\n.*?^' + [regex]::Escape($EndMarker) + '(?:\r?\n)?'
    $ManagedRegex = New-Object System.Text.RegularExpressions.Regex -ArgumentList $Pattern
    return $ManagedRegex.Replace($OldContent, '', 1)
}

function Save-ContentAtomically {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [string]$TargetPath,

        [Parameter(Mandatory)]
        [string]$OldContent,

        [Parameter(Mandatory)]
        [string]$NewContent,

        [Parameter(Mandatory)]
        [bool]$TargetExisted
    )

    if ($TargetExisted -and [string]::Equals($OldContent, $NewContent, [StringComparison]::Ordinal)) {
        Write-Output "unchanged: $TargetPath"
        return
    }

    if (-not $PSCmdlet.ShouldProcess($TargetPath, 'Replace target content atomically')) {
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

function Test-ProviderPreflight(
    [string]$Action,
    [string]$Provider
) {
    if ($Action -in @('install', 'check')) {
        Confirm-RuleExists $Provider
    }

    $TargetPath = Get-TargetPath $Provider
    Confirm-SafeTarget $TargetPath
    if (Test-Path -LiteralPath $TargetPath -PathType Leaf) {
        $Content = [IO.File]::ReadAllText($TargetPath)
        Get-MarkerState $Provider $Content $TargetPath | Out-Null
    }
}

function Install-Provider {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [string]$Provider
    )

    $RulePath = Get-RulePath $Provider
    $TargetPath = Get-TargetPath $Provider
    $TargetExisted = Test-Path -LiteralPath $TargetPath -PathType Leaf
    $OldContent = if ($TargetExisted) { [IO.File]::ReadAllText($TargetPath) } else { '' }
    $MarkerState = Get-MarkerState $Provider $OldContent $TargetPath
    $RuleContent = [IO.File]::ReadAllText($RulePath)
    $NewContent = Get-InstalledContent $Provider $RuleContent $OldContent $MarkerState

    if (-not $PSCmdlet.ShouldProcess($TargetPath, "Install managed $Provider rules")) {
        return
    }

    if ($DryRun) {
        if ($TargetExisted -and [string]::Equals($OldContent, $NewContent, [StringComparison]::Ordinal)) {
            Write-Output "unchanged: $TargetPath"
        }
        elseif ($TargetExisted) {
            Write-Output "would update: $TargetPath"
        }
        else {
            Write-Output "would create: $TargetPath"
        }
        return
    }

    Save-ContentAtomically $TargetPath $OldContent $NewContent $TargetExisted
}

function Uninstall-Provider {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [string]$Provider
    )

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

    if (-not $PSCmdlet.ShouldProcess($TargetPath, "Uninstall managed $Provider rules")) {
        return
    }

    if ($DryRun) {
        Write-Output "would remove: $TargetPath"
        return
    }

    $NewContent = Get-UninstalledContent $Provider $OldContent
    Save-ContentAtomically $TargetPath $OldContent $NewContent $true
}

function Get-ProviderStatus([string]$Provider) {
    $RulePath = Get-RulePath $Provider
    $TargetPath = Get-TargetPath $Provider
    if (-not (Test-Path -LiteralPath $TargetPath -PathType Leaf)) {
        return [pscustomobject]@{ Current = $false; Message = "missing: $TargetPath" }
    }

    $OldContent = [IO.File]::ReadAllText($TargetPath)
    $MarkerState = Get-MarkerState $Provider $OldContent $TargetPath
    if ($MarkerState -eq 'absent') {
        return [pscustomobject]@{ Current = $false; Message = "missing: no managed $Provider block in $TargetPath" }
    }

    $RuleContent = [IO.File]::ReadAllText($RulePath)
    $DesiredContent = Get-InstalledContent $Provider $RuleContent $OldContent $MarkerState
    if ([string]::Equals($OldContent, $DesiredContent, [StringComparison]::Ordinal)) {
        return [pscustomobject]@{ Current = $true; Message = "current: $TargetPath" }
    }

    return [pscustomobject]@{ Current = $false; Message = "outdated: $TargetPath" }
}

function Invoke-For(
    [string]$Action,
    [string]$Provider
) {
    $Providers = switch ($Provider) {
        'codex' { @('codex') }
        'claude' { @('claude') }
        'all' { @('codex', 'claude') }
        default { throw "Unsupported provider: $Provider" }
    }

    foreach ($Item in $Providers) {
        Test-ProviderPreflight $Action $Item
    }

    if ($Action -eq 'check') {
        $AllCurrent = $true
        foreach ($Item in $Providers) {
            $Status = Get-ProviderStatus $Item
            Write-Output $Status.Message
            if (-not $Status.Current) {
                $AllCurrent = $false
            }
        }
        if (-not $AllCurrent) {
            exit 1
        }
        return
    }

    foreach ($Item in $Providers) {
        if ($Action -eq 'install') {
            Install-Provider $Item
        }
        else {
            Uninstall-Provider $Item
        }
    }
}

try {
    if ($Help -or $CommandOrProvider -in @('help', '-h', '--help')) {
        Show-Usage
        exit 0
    }
    if ([string]::IsNullOrWhiteSpace($CommandOrProvider)) {
        Show-Usage | ForEach-Object { [Console]::Error.WriteLine($_) }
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

    if ($Action -notin @('install', 'uninstall', 'check')) {
        Show-Usage | ForEach-Object { [Console]::Error.WriteLine($_) }
        throw "Unsupported action: $Action"
    }
    if ($Action -eq 'check' -and $DryRun) {
        throw '-DryRun cannot be combined with check.'
    }

    Invoke-For $Action $Provider
}
catch {
    [Console]::Error.WriteLine("error: $($_.Exception.Message)")
    exit 1
}
