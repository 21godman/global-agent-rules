#!/bin/sh

set -eu

REPO_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TEST_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/global-agent-rules-tests.XXXXXX")

cleanup() {
  if [ -n "${TEST_ROOT:-}" ] && [ -d "$TEST_ROOT" ]; then
    rm -rf "$TEST_ROOT"
  fi
}
trap cleanup EXIT HUP INT TERM

fail() {
  printf 'not ok: %s\n' "$*" >&2
  exit 1
}

assert_contains() {
  needle=$1
  file=$2
  grep -F -- "$needle" "$file" >/dev/null || fail "$file does not contain: $needle"
}

assert_not_contains() {
  needle=$1
  file=$2
  if grep -F -- "$needle" "$file" >/dev/null; then
    fail "$file unexpectedly contains: $needle"
  fi
}

install_with_home() {
  test_home=$1
  shift
  HOME="$test_home" "$REPO_ROOT/install.sh" "$@"
}

fresh_home="$TEST_ROOT/fresh home"
mkdir -p "$fresh_home"
install_with_home "$fresh_home" codex >/dev/null
fresh_target="$fresh_home/.codex/AGENTS.md"
[ -f "$fresh_target" ] || fail 'fresh installation did not create AGENTS.md'
assert_contains '<!-- global-agent-rules:start codex -->' "$fresh_target"
assert_contains '<!-- global-agent-rules:end codex -->' "$fresh_target"

extracted="$TEST_ROOT/extracted-codex.md"
awk '
  $0 == "<!-- global-agent-rules:start codex -->" { inside = 1; next }
  $0 == "<!-- global-agent-rules:end codex -->" { inside = 0; next }
  inside { print }
' "$fresh_target" > "$extracted"
cmp -s "$REPO_ROOT/rules/codex.md" "$extracted" || fail 'installed block does not exactly match rules/codex.md'

fresh_snapshot="$TEST_ROOT/fresh.snapshot"
cp "$fresh_target" "$fresh_snapshot"
install_with_home "$fresh_home" codex >/dev/null
cmp -s "$fresh_target" "$fresh_snapshot" || fail 'repeated installation changed identical content'
marker_count=$(grep -F -c '<!-- global-agent-rules:start codex -->' "$fresh_target")
[ "$marker_count" -eq 1 ] || fail 'repeated installation duplicated the managed block'

existing_home="$TEST_ROOT/existing home"
mkdir -p "$existing_home/.codex"
printf '# Personal Rules\n\nKeep this content.\n' > "$existing_home/.codex/AGENTS.md"
install_with_home "$existing_home" codex >/dev/null
existing_target="$existing_home/.codex/AGENTS.md"
assert_contains '# Personal Rules' "$existing_target"
assert_contains 'Keep this content.' "$existing_target"
backup_count=$(find "$existing_home/.codex" -name 'AGENTS.md.bak.*' -type f | wc -l | tr -d ' ')
[ "$backup_count" -eq 1 ] || fail 'existing-file installation did not create exactly one backup'

update_repo="$TEST_ROOT/repo with spaces"
mkdir -p "$update_repo/rules"
cp "$REPO_ROOT/install.sh" "$update_repo/install.sh"
cp "$REPO_ROOT/rules/codex.md" "$update_repo/rules/codex.md"
printf '\n<!-- updated-test-rule -->\n' >> "$update_repo/rules/codex.md"
HOME="$existing_home" "$update_repo/install.sh" codex >/dev/null
assert_contains '<!-- updated-test-rule -->' "$existing_target"
assert_contains '# Personal Rules' "$existing_target"

malformed_home="$TEST_ROOT/malformed home"
mkdir -p "$malformed_home/.codex"
printf 'personal\n<!-- global-agent-rules:start codex -->\nbroken\n' > "$malformed_home/.codex/AGENTS.md"
cp "$malformed_home/.codex/AGENTS.md" "$TEST_ROOT/malformed.snapshot"
if install_with_home "$malformed_home" codex >/dev/null 2>&1; then
  fail 'malformed marker installation unexpectedly succeeded'
fi
cmp -s "$malformed_home/.codex/AGENTS.md" "$TEST_ROOT/malformed.snapshot" || fail 'malformed marker failure changed the target'

install_with_home "$existing_home" uninstall codex >/dev/null
assert_contains '# Personal Rules' "$existing_target"
assert_contains 'Keep this content.' "$existing_target"
assert_not_contains '<!-- global-agent-rules:start codex -->' "$existing_target"
assert_not_contains '<!-- updated-test-rule -->' "$existing_target"

claude_home="$TEST_ROOT/claude home"
mkdir -p "$claude_home/.claude"
printf '@RTK.md\n\n# Personal Claude Rules\n' > "$claude_home/.claude/CLAUDE.md"
cp "$claude_home/.claude/CLAUDE.md" "$TEST_ROOT/claude.snapshot"
if install_with_home "$claude_home" claude >/dev/null 2>&1; then
  fail 'missing Claude rule installation unexpectedly succeeded'
fi
cmp -s "$claude_home/.claude/CLAUDE.md" "$TEST_ROOT/claude.snapshot" || fail 'missing Claude rule changed CLAUDE.md'

all_home="$TEST_ROOT/all home"
mkdir -p "$all_home"
if install_with_home "$all_home" all >/dev/null 2>&1; then
  fail 'all installation unexpectedly succeeded without rules/claude.md'
fi
[ ! -e "$all_home/.codex/AGENTS.md" ] || fail 'all preflight modified Codex before detecting missing Claude rules'

provider_repo="$TEST_ROOT/provider-ready repo"
mkdir -p "$provider_repo/rules"
cp "$REPO_ROOT/install.sh" "$provider_repo/install.sh"
cp "$REPO_ROOT/rules/codex.md" "$provider_repo/rules/codex.md"
printf '# Shared Claude Rules\n' > "$provider_repo/rules/claude.md"

HOME="$claude_home" "$provider_repo/install.sh" claude >/dev/null
assert_contains '@RTK.md' "$claude_home/.claude/CLAUDE.md"
assert_contains '<!-- global-agent-rules:start claude -->' "$claude_home/.claude/CLAUDE.md"
assert_contains '# Shared Claude Rules' "$claude_home/.claude/CLAUDE.md"

ready_all_home="$TEST_ROOT/ready all home"
mkdir -p "$ready_all_home"
HOME="$ready_all_home" "$provider_repo/install.sh" all >/dev/null
[ -f "$ready_all_home/.codex/AGENTS.md" ] || fail 'all installation did not create Codex target'
[ -f "$ready_all_home/.claude/CLAUDE.md" ] || fail 'all installation did not create Claude target'
HOME="$ready_all_home" "$provider_repo/install.sh" uninstall all >/dev/null
assert_not_contains '<!-- global-agent-rules:start codex -->' "$ready_all_home/.codex/AGENTS.md"
assert_not_contains '<!-- global-agent-rules:start claude -->' "$ready_all_home/.claude/CLAUDE.md"

printf 'ok: shell installer functional tests passed\n'
