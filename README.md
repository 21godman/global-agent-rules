# Global Agent Rules

Install a shared, versioned rules block into the global instruction file used by Codex or Claude without overwriting personal rules.

## Features

- Preserves all content outside this project's managed block.
- Updates are atomic and idempotent.
- Creates a timestamped backup before changing an existing file.
- Refuses to modify files with malformed managed markers.
- Supports macOS, Linux, and Windows without Node.js or Python.

## Install

Cloning a repository does not execute code automatically. Clone the project, inspect the installer, and run an explicit command:

```sh
git clone <repository-url>
cd global-agent-rules
./install.sh codex
```

On Windows PowerShell:

```powershell
git clone <repository-url>
Set-Location global-agent-rules
.\install.ps1 codex
```

The Codex command installs `rules/codex.md` into `~/.codex/AGENTS.md`.

## Commands

| Purpose | macOS/Linux | Windows PowerShell |
| --- | --- | --- |
| Install Codex rules | `./install.sh codex` | `.\install.ps1 codex` |
| Install Claude rules | `./install.sh claude` | `.\install.ps1 claude` |
| Install all available rules | `./install.sh all` | `.\install.ps1 all` |
| Uninstall Codex rules | `./install.sh uninstall codex` | `.\install.ps1 uninstall codex` |
| Uninstall Claude rules | `./install.sh uninstall claude` | `.\install.ps1 uninstall claude` |
| Uninstall all managed rules | `./install.sh uninstall all` | `.\install.ps1 uninstall all` |

`all` performs a preflight check. If any required rule file is missing, no provider is modified.

## Managed Blocks

Installed content is wrapped in provider-specific markers:

```markdown
<!-- global-agent-rules:start codex -->
...
<!-- global-agent-rules:end codex -->
```

Running the installer again replaces only the content between these markers. Uninstall removes only the managed block. Existing content outside the block is preserved.

Backups are written beside the target file using a name such as `AGENTS.md.bak.20260718T120000Z.12345`.

## Adding Claude Rules

Claude support is already wired to `~/.claude/CLAUDE.md`. Add the desired content as `rules/claude.md`, then run:

```sh
./install.sh claude
```

Until `rules/claude.md` exists, the Claude install command exits with a clear error and does not change the target file.

## Updating

Pull the latest repository changes and rerun the relevant install command. Reinstallation updates the managed block without duplicating it.

## Development

Run the shell test suite on macOS or Linux:

```sh
sh -n install.sh
./tests/install-sh.sh
```

Run the PowerShell suite on Windows or wherever PowerShell is available:

```powershell
.\tests\install-ps1.ps1
```

## License

MIT
