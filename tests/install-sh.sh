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

assert_managed_matches() {
  provider=$1
  target=$2
  rule=$3
  extracted="$TEST_ROOT/extracted-$provider.md"
  awk -v provider="$provider" '
    $0 == "<!-- global-agent-rules:start " provider " -->" { inside = 1; next }
    $0 == "<!-- global-agent-rules:end " provider " -->" { inside = 0; next }
    inside { print }
  ' "$target" > "$extracted"
  cmp -s "$rule" "$extracted" || fail "installed $provider block does not exactly match $rule"
}

install_with_home() {
  test_home=$1
  shift
  HOME="$test_home" "$REPO_ROOT/install.sh" "$@"
}

cmp -s "$REPO_ROOT/rules/codex.md" "$REPO_ROOT/rules/claude.md" || fail 'Codex and Claude rules differ'

help_output="$TEST_ROOT/help.output"
"$REPO_ROOT/install.sh" --help > "$help_output"
assert_contains './install.sh check <codex|claude|all>' "$help_output"
"$REPO_ROOT/install.sh" -h >/dev/null
"$REPO_ROOT/install.sh" help >/dev/null

missing_home="$TEST_ROOT/missing home"
mkdir -p "$missing_home"
if install_with_home "$missing_home" check codex > "$TEST_ROOT/missing.output" 2>&1; then
  fail 'check unexpectedly reported a missing installation as current'
fi
assert_contains 'missing:' "$TEST_ROOT/missing.output"
[ ! -e "$missing_home/.codex" ] || fail 'check created a target directory'

dry_home="$TEST_ROOT/dry home"
mkdir -p "$dry_home"
install_with_home "$dry_home" --dry-run all > "$TEST_ROOT/dry-create.output"
assert_contains 'would create:' "$TEST_ROOT/dry-create.output"
[ ! -e "$dry_home/.codex" ] || fail 'dry-run created the Codex directory'
[ ! -e "$dry_home/.claude" ] || fail 'dry-run created the Claude directory'

fresh_home="$TEST_ROOT/fresh home"
mkdir -p "$fresh_home"
install_with_home "$fresh_home" all >/dev/null
fresh_codex="$fresh_home/.codex/AGENTS.md"
fresh_claude="$fresh_home/.claude/CLAUDE.md"
[ -f "$fresh_codex" ] || fail 'fresh installation did not create AGENTS.md'
[ -f "$fresh_claude" ] || fail 'fresh installation did not create CLAUDE.md'
assert_managed_matches codex "$fresh_codex" "$REPO_ROOT/rules/codex.md"
assert_managed_matches claude "$fresh_claude" "$REPO_ROOT/rules/claude.md"
install_with_home "$fresh_home" check all > "$TEST_ROOT/current.output"
assert_contains 'current:' "$TEST_ROOT/current.output"

cp "$fresh_codex" "$TEST_ROOT/fresh-codex.snapshot"
cp "$fresh_claude" "$TEST_ROOT/fresh-claude.snapshot"
install_with_home "$fresh_home" all >/dev/null
cmp -s "$fresh_codex" "$TEST_ROOT/fresh-codex.snapshot" || fail 'repeated installation changed AGENTS.md'
cmp -s "$fresh_claude" "$TEST_ROOT/fresh-claude.snapshot" || fail 'repeated installation changed CLAUDE.md'
[ "$(find "$fresh_home" -name '*.bak.*' -type f | wc -l | tr -d ' ')" -eq 0 ] || fail 'unchanged installation created a backup'

existing_home="$TEST_ROOT/existing home"
mkdir -p "$existing_home/.codex"
printf '# Personal Rules\n\nKeep this content.\n' > "$existing_home/.codex/AGENTS.md"
install_with_home "$existing_home" codex >/dev/null
existing_target="$existing_home/.codex/AGENTS.md"
assert_contains '# Personal Rules' "$existing_target"
assert_contains 'Keep this content.' "$existing_target"
[ "$(find "$existing_home/.codex" -name 'AGENTS.md.bak.*' -type f | wc -l | tr -d ' ')" -eq 1 ] || fail 'existing-file installation did not create exactly one backup'

update_repo="$TEST_ROOT/update repo"
mkdir -p "$update_repo/rules"
cp "$REPO_ROOT/install.sh" "$update_repo/install.sh"
cp "$REPO_ROOT/rules/codex.md" "$update_repo/rules/codex.md"
cp "$REPO_ROOT/rules/claude.md" "$update_repo/rules/claude.md"
printf '\n<!-- updated-test-rule -->\n' >> "$update_repo/rules/codex.md"
if HOME="$existing_home" "$update_repo/install.sh" check codex > "$TEST_ROOT/outdated.output" 2>&1; then
  fail 'check unexpectedly reported outdated rules as current'
fi
assert_contains 'outdated:' "$TEST_ROOT/outdated.output"
cp "$existing_target" "$TEST_ROOT/before-dry-update.snapshot"
backup_count_before=$(find "$existing_home/.codex" -name 'AGENTS.md.bak.*' -type f | wc -l | tr -d ' ')
HOME="$existing_home" "$update_repo/install.sh" --dry-run codex > "$TEST_ROOT/dry-update.output"
assert_contains 'would update:' "$TEST_ROOT/dry-update.output"
cmp -s "$existing_target" "$TEST_ROOT/before-dry-update.snapshot" || fail 'dry-run update changed the target'
backup_count_after=$(find "$existing_home/.codex" -name 'AGENTS.md.bak.*' -type f | wc -l | tr -d ' ')
[ "$backup_count_before" -eq "$backup_count_after" ] || fail 'dry-run update created a backup'

HOME="$existing_home" "$update_repo/install.sh" codex >/dev/null
assert_contains '<!-- updated-test-rule -->' "$existing_target"
assert_contains '# Personal Rules' "$existing_target"
cp "$existing_target" "$TEST_ROOT/before-dry-uninstall.snapshot"
HOME="$existing_home" "$update_repo/install.sh" --dry-run uninstall codex > "$TEST_ROOT/dry-uninstall.output"
assert_contains 'would remove:' "$TEST_ROOT/dry-uninstall.output"
cmp -s "$existing_target" "$TEST_ROOT/before-dry-uninstall.snapshot" || fail 'dry-run uninstall changed the target'

HOME="$existing_home" "$update_repo/install.sh" uninstall codex >/dev/null
assert_contains '# Personal Rules' "$existing_target"
assert_contains 'Keep this content.' "$existing_target"
assert_not_contains '<!-- global-agent-rules:start codex -->' "$existing_target"
assert_not_contains '<!-- updated-test-rule -->' "$existing_target"

empty_home="$TEST_ROOT/empty home"
mkdir -p "$empty_home/.codex"
: > "$empty_home/.codex/AGENTS.md"
install_with_home "$empty_home" codex >/dev/null
assert_managed_matches codex "$empty_home/.codex/AGENTS.md" "$REPO_ROOT/rules/codex.md"

no_newline_repo="$TEST_ROOT/no-newline repo"
mkdir -p "$no_newline_repo/rules"
cp "$REPO_ROOT/install.sh" "$no_newline_repo/install.sh"
printf '# Rule without final newline' > "$no_newline_repo/rules/codex.md"
printf '# Rule without final newline' > "$no_newline_repo/rules/claude.md"
no_newline_home="$TEST_ROOT/no-newline home"
mkdir -p "$no_newline_home"
HOME="$no_newline_home" "$no_newline_repo/install.sh" codex >/dev/null
grep -x '<!-- global-agent-rules:end codex -->' "$no_newline_home/.codex/AGENTS.md" >/dev/null || fail 'end marker was not written on its own line'
HOME="$no_newline_home" "$no_newline_repo/install.sh" check codex >/dev/null

crlf_home="$TEST_ROOT/crlf home"
mkdir -p "$crlf_home/.codex"
printf '# Personal\r\n\r\nKeep CRLF.\r\n' > "$crlf_home/.codex/AGENTS.md"
install_with_home "$crlf_home" codex >/dev/null
awk '{ if (substr($0, length($0), 1) != "\r") bad = 1 } END { exit bad }' "$crlf_home/.codex/AGENTS.md" || fail 'Shell installation did not preserve CRLF newlines'
install_with_home "$crlf_home" check codex >/dev/null

malformed_home="$TEST_ROOT/malformed home"
mkdir -p "$malformed_home/.codex"
printf 'personal\n<!-- global-agent-rules:start codex -->\nbroken\n' > "$malformed_home/.codex/AGENTS.md"
cp "$malformed_home/.codex/AGENTS.md" "$TEST_ROOT/malformed.snapshot"
if install_with_home "$malformed_home" codex >/dev/null 2>&1; then
  fail 'missing end marker unexpectedly succeeded'
fi
cmp -s "$malformed_home/.codex/AGENTS.md" "$TEST_ROOT/malformed.snapshot" || fail 'missing marker failure changed the target'

duplicate_home="$TEST_ROOT/duplicate home"
mkdir -p "$duplicate_home/.codex"
printf '<!-- global-agent-rules:start codex -->\na\n<!-- global-agent-rules:end codex -->\n<!-- global-agent-rules:start codex -->\nb\n<!-- global-agent-rules:end codex -->\n' > "$duplicate_home/.codex/AGENTS.md"
if install_with_home "$duplicate_home" check codex >/dev/null 2>&1; then
  fail 'duplicate markers unexpectedly passed check'
fi

order_home="$TEST_ROOT/order home"
mkdir -p "$order_home/.codex"
printf '<!-- global-agent-rules:end codex -->\nbroken\n<!-- global-agent-rules:start codex -->\n' > "$order_home/.codex/AGENTS.md"
if install_with_home "$order_home" check codex >/dev/null 2>&1; then
  fail 'out-of-order markers unexpectedly passed check'
fi

symlink_home="$TEST_ROOT/symlink home"
mkdir -p "$symlink_home/.codex"
printf 'linked personal content\n' > "$symlink_home/linked-AGENTS.md"
ln -s "$symlink_home/linked-AGENTS.md" "$symlink_home/.codex/AGENTS.md"
cp "$symlink_home/linked-AGENTS.md" "$TEST_ROOT/symlink-referent.snapshot"
if install_with_home "$symlink_home" codex >/dev/null 2>&1; then
  fail 'symbolic-link target unexpectedly succeeded'
fi
[ -L "$symlink_home/.codex/AGENTS.md" ] || fail 'installer replaced the symbolic link'
cmp -s "$symlink_home/linked-AGENTS.md" "$TEST_ROOT/symlink-referent.snapshot" || fail 'installer changed the symlink referent'

dangling_home="$TEST_ROOT/dangling home"
mkdir -p "$dangling_home/.codex"
ln -s "$dangling_home/missing.md" "$dangling_home/.codex/AGENTS.md"
if install_with_home "$dangling_home" codex >/dev/null 2>&1; then
  fail 'dangling symbolic-link target unexpectedly succeeded'
fi
[ -L "$dangling_home/.codex/AGENTS.md" ] || fail 'installer replaced the dangling symbolic link'

missing_rule_repo="$TEST_ROOT/missing-rule repo"
mkdir -p "$missing_rule_repo/rules"
cp "$REPO_ROOT/install.sh" "$missing_rule_repo/install.sh"
cp "$REPO_ROOT/rules/codex.md" "$missing_rule_repo/rules/codex.md"
all_home="$TEST_ROOT/all missing-rule home"
mkdir -p "$all_home"
if HOME="$all_home" "$missing_rule_repo/install.sh" all >/dev/null 2>&1; then
  fail 'all unexpectedly succeeded without rules/claude.md'
fi
[ ! -e "$all_home/.codex/AGENTS.md" ] || fail 'all modified Codex before detecting a missing Claude rule'

all_malformed_home="$TEST_ROOT/all malformed home"
mkdir -p "$all_malformed_home/.codex" "$all_malformed_home/.claude"
printf 'codex personal\n' > "$all_malformed_home/.codex/AGENTS.md"
printf '<!-- global-agent-rules:start claude -->\nbroken\n' > "$all_malformed_home/.claude/CLAUDE.md"
cp "$all_malformed_home/.codex/AGENTS.md" "$TEST_ROOT/all-malformed-codex.snapshot"
if install_with_home "$all_malformed_home" all >/dev/null 2>&1; then
  fail 'all unexpectedly succeeded with malformed Claude markers'
fi
cmp -s "$all_malformed_home/.codex/AGENTS.md" "$TEST_ROOT/all-malformed-codex.snapshot" || fail 'all modified Codex before detecting malformed Claude markers'

all_symlink_home="$TEST_ROOT/all symlink home"
mkdir -p "$all_symlink_home/.claude"
printf 'linked Claude content\n' > "$all_symlink_home/linked-CLAUDE.md"
ln -s "$all_symlink_home/linked-CLAUDE.md" "$all_symlink_home/.claude/CLAUDE.md"
if install_with_home "$all_symlink_home" all >/dev/null 2>&1; then
  fail 'all unexpectedly succeeded with a Claude symlink'
fi
[ ! -e "$all_symlink_home/.codex/AGENTS.md" ] || fail 'all modified Codex before detecting a Claude symlink'

install_with_home "$fresh_home" uninstall all >/dev/null
assert_not_contains '<!-- global-agent-rules:start codex -->' "$fresh_codex"
assert_not_contains '<!-- global-agent-rules:start claude -->' "$fresh_claude"

printf 'ok: shell installer functional tests passed\n'
