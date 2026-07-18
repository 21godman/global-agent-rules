#!/bin/sh

set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

usage() {
  cat <<'EOF'
Usage:
  ./install.sh <codex|claude|all>
  ./install.sh install <codex|claude|all>
  ./install.sh uninstall <codex|claude|all>
EOF
}

fail() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

target_for() {
  case "$1" in
    codex) printf '%s/.codex/AGENTS.md\n' "$HOME" ;;
    claude) printf '%s/.claude/CLAUDE.md\n' "$HOME" ;;
    *) return 1 ;;
  esac
}

rule_for() {
  printf '%s/rules/%s.md\n' "$SCRIPT_DIR" "$1"
}

start_marker_for() {
  printf '<!-- global-agent-rules:start %s -->\n' "$1"
}

end_marker_for() {
  printf '<!-- global-agent-rules:end %s -->\n' "$1"
}

marker_count() {
  marker=$1
  file=$2
  awk -v marker="$marker" '$0 == marker { count++ } END { print count + 0 }' "$file"
}

validate_markers() {
  provider=$1
  target=$2
  start_marker=$(start_marker_for "$provider")
  end_marker=$(end_marker_for "$provider")
  start_count=$(marker_count "$start_marker" "$target")
  end_count=$(marker_count "$end_marker" "$target")

  if [ "$start_count" -eq 0 ] && [ "$end_count" -eq 0 ]; then
    printf 'absent\n'
    return 0
  fi

  if [ "$start_count" -ne 1 ] || [ "$end_count" -ne 1 ]; then
    fail "malformed managed markers in $target"
  fi

  if ! awk -v start="$start_marker" -v end="$end_marker" '
    $0 == start {
      if (started || ended) bad = 1
      started = 1
      next
    }
    $0 == end {
      if (!started || ended) bad = 1
      ended = 1
    }
    END {
      if (!started || !ended || bad) exit 1
    }
  ' "$target"; then
    fail "managed markers are out of order in $target"
  fi

  printf 'present\n'
}

new_temp_file() {
  target_dir=$1
  mktemp "$target_dir/.global-agent-rules.XXXXXX"
}

backup_target() {
  target=$1
  timestamp=$(date -u '+%Y%m%dT%H%M%SZ')
  backup="$target.bak.$timestamp.$$"
  cp -p "$target" "$backup"
  printf '%s\n' "$backup"
}

replace_if_changed() {
  target=$1
  temp=$2

  if [ -f "$target" ] && cmp -s "$target" "$temp"; then
    rm -f "$temp"
    printf 'unchanged: %s\n' "$target"
    return 0
  fi

  if [ -f "$target" ]; then
    backup=$(backup_target "$target")
    printf 'backup: %s\n' "$backup"
  fi

  chmod 600 "$temp"
  mv -f "$temp" "$target"
  printf 'updated: %s\n' "$target"
}

require_rule() {
  provider=$1
  rule=$(rule_for "$provider")
  [ -f "$rule" ] || fail "rule file not found for $provider: $rule"
}

install_provider() {
  provider=$1
  require_rule "$provider"

  rule=$(rule_for "$provider")
  target=$(target_for "$provider") || fail "unsupported provider: $provider"
  target_dir=$(dirname -- "$target")
  start_marker=$(start_marker_for "$provider")
  end_marker=$(end_marker_for "$provider")

  mkdir -p "$target_dir"
  temp=$(new_temp_file "$target_dir")
  trap 'rm -f "$temp"' EXIT HUP INT TERM

  state=absent
  if [ -f "$target" ]; then
    state=$(validate_markers "$provider" "$target")
  fi

  if [ "$state" = present ]; then
    awk -v start="$start_marker" -v end="$end_marker" -v rule="$rule" '
      $0 == start {
        print start
        while ((getline line < rule) > 0) print line
        close(rule)
        inside = 1
        next
      }
      $0 == end {
        inside = 0
        print end
        next
      }
      !inside { print }
    ' "$target" > "$temp"
  else
    if [ -f "$target" ] && [ -s "$target" ]; then
      cat "$target" > "$temp"
      printf '\n' >> "$temp"
    fi
    printf '%s\n' "$start_marker" >> "$temp"
    cat "$rule" >> "$temp"
    printf '%s\n' "$end_marker" >> "$temp"
  fi

  replace_if_changed "$target" "$temp"
  trap - EXIT HUP INT TERM
}

uninstall_provider() {
  provider=$1
  target=$(target_for "$provider") || fail "unsupported provider: $provider"

  if [ ! -f "$target" ]; then
    printf 'unchanged: %s does not exist\n' "$target"
    return 0
  fi

  state=$(validate_markers "$provider" "$target")
  if [ "$state" = absent ]; then
    printf 'unchanged: no managed %s block in %s\n' "$provider" "$target"
    return 0
  fi

  target_dir=$(dirname -- "$target")
  start_marker=$(start_marker_for "$provider")
  end_marker=$(end_marker_for "$provider")
  temp=$(new_temp_file "$target_dir")
  trap 'rm -f "$temp"' EXIT HUP INT TERM

  awk -v start="$start_marker" -v end="$end_marker" '
    $0 == start { inside = 1; next }
    $0 == end { inside = 0; next }
    !inside { print }
  ' "$target" > "$temp"

  replace_if_changed "$target" "$temp"
  trap - EXIT HUP INT TERM
}

run_for() {
  action=$1
  provider=$2

  if [ "$provider" = all ]; then
    if [ "$action" = install ]; then
      require_rule codex
      require_rule claude
    fi
    "$action"_provider codex
    "$action"_provider claude
    return 0
  fi

  case "$provider" in
    codex|claude) "$action"_provider "$provider" ;;
    *) usage >&2; fail "unsupported provider: $provider" ;;
  esac
}

if [ "$#" -eq 1 ]; then
  action=install
  provider=$1
elif [ "$#" -eq 2 ]; then
  action=$1
  provider=$2
else
  usage >&2
  exit 1
fi

case "$action" in
  install|uninstall) run_for "$action" "$provider" ;;
  *) usage >&2; fail "unsupported action: $action" ;;
esac
