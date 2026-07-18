# Global Agent Rules

Install shared, versioned rules into the global instruction files used by Codex and Claude without overwriting personal rules.

## Features

- Preserves content outside this project's managed block.
- Supports Codex and Claude with synchronized rules.
- Updates individual target files atomically and idempotently.
- Creates a timestamped backup before changing an existing file.
- Refuses malformed managed markers and symbolic-link targets.
- Provides non-mutating status checks and dry runs.
- Supports macOS, Linux, and Windows without Node.js or Python.

## Install

Cloning a repository does not execute code automatically. Clone the project, inspect the installer, and run an explicit command:

```sh
git clone https://github.com/21godman/global-agent-rules.git
cd global-agent-rules
./install.sh all
```

On Windows PowerShell:

```powershell
git clone https://github.com/21godman/global-agent-rules.git
Set-Location global-agent-rules
.\install.ps1 all
```

The targets are:

| Provider | Rule source | Global target |
| --- | --- | --- |
| Codex | `rules/codex.md` | `~/.codex/AGENTS.md` |
| Claude | `rules/claude.md` | `~/.claude/CLAUDE.md` |

## Commands

| Purpose | macOS/Linux | Windows PowerShell |
| --- | --- | --- |
| Install one provider | `./install.sh codex` | `.\install.ps1 codex` |
| Install all providers | `./install.sh all` | `.\install.ps1 all` |
| Check installed rules | `./install.sh check all` | `.\install.ps1 check all` |
| Preview installation | `./install.sh --dry-run all` | `.\install.ps1 all -DryRun` |
| Uninstall one provider | `./install.sh uninstall codex` | `.\install.ps1 uninstall codex` |
| Preview uninstall | `./install.sh --dry-run uninstall all` | `.\install.ps1 uninstall all -DryRun` |
| Uninstall all providers | `./install.sh uninstall all` | `.\install.ps1 uninstall all` |
| Show help | `./install.sh --help` | `.\install.ps1 -Help` |

Every provider argument accepts `codex`, `claude`, or `all`. The one-argument form defaults to `install`.

`check` reports one of these states for each requested provider:

- `current`: the managed block matches the repository rule.
- `missing`: the target or managed block is absent.
- `outdated`: the managed block differs from the repository rule.
- `error`: malformed markers, an unsafe target, a missing rule, or invalid arguments are written to standard error.

Successful commands and fully current checks exit with status `0`. Missing, outdated, invalid, or unsafe states exit with status `1`.

Dry runs perform the same source, target, marker, and multi-provider preflight checks as real operations. They report `would create`, `would update`, `would remove`, or `unchanged` without creating target directories, changing targets, or writing backups.

## Managed Blocks and Safety

Installed content is wrapped in provider-specific markers:

```markdown
<!-- global-agent-rules:start codex -->
...
<!-- global-agent-rules:end codex -->
```

Reinstallation replaces only the content between these markers. Uninstall removes only the managed block. Existing content outside the block is preserved.

Before an `all` operation changes either provider, both providers are checked for available rule files, valid markers, regular-file targets, and symbolic links. Individual files are replaced atomically, but an unexpected operating-system failure during the second write is not rolled back across providers.

The installers refuse to operate when `AGENTS.md` or `CLAUDE.md` itself is a symbolic link, including a dangling link. Parent directories may be symbolic links. Replace the target link with a regular file or manage that configuration outside this installer.

## Backups and Recovery

Before changing an existing target, the installer writes a backup beside it with a name such as `AGENTS.md.bak.20260718T120000Z.12345`. Unchanged operations and dry runs do not create backups.

To restore a backup on macOS or Linux:

```sh
ls -1 ~/.codex/AGENTS.md.bak.*
cp -p /exact/path/to/AGENTS.md.bak.TIMESTAMP.PID ~/.codex/AGENTS.md
```

On Windows PowerShell:

```powershell
Get-ChildItem -LiteralPath "$HOME\.codex" -Filter 'AGENTS.md.bak.*'
Copy-Item -LiteralPath 'C:\exact\path\AGENTS.md.bak.TIMESTAMP.PID' -Destination "$HOME\.codex\AGENTS.md"
```

Inspect the selected backup before overwriting the active file. Backups are not deleted automatically. After confirming a backup is no longer needed, remove that exact file rather than using a broad wildcard.

## Updating

Pull the latest repository changes and rerun the relevant install command. Use `check all` before or after updating when integrating the rules into automation.

`rules/codex.md` and `rules/claude.md` intentionally remain identical. Update both files together; the test suite rejects drift.

## Development

Run the Shell checks on macOS or Linux:

```sh
sh -n install.sh tests/install-sh.sh
shellcheck install.sh tests/install-sh.sh
./tests/install-sh.sh
```

Run the PowerShell checks on Windows or wherever PowerShell is available:

```powershell
Install-Module PSScriptAnalyzer -RequiredVersion 1.25.0 -Scope CurrentUser
Invoke-ScriptAnalyzer -Path .\install.ps1 -Severity Warning, Error
Invoke-ScriptAnalyzer -Path .\tests\install-ps1.ps1 -Severity Warning, Error
.\tests\install-ps1.ps1
```

GitHub Actions runs Shell tests on Ubuntu and macOS, ShellCheck on Ubuntu, and PowerShell analysis and tests on Windows.

## License

MIT
