#!/bin/sh

set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
DRY_RUN=0

usage() {
  cat <<'EOF'
Usage:
  ./install.sh <codex|claude|all>
  ./install.sh [--dry-run] install <codex|claude|all>
  ./install.sh [--dry-run] uninstall <codex|claude|all>
  ./install.sh check <codex|claude|all>
  ./install.sh help
EOF
}

fail() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

target_for() {
  [ -n "${HOME:-}" ] || fail 'HOME is not set'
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
  awk -v marker="$marker" '
    { sub(/\r$/, "") }
    $0 == marker { count++ }
    END { print count + 0 }
  ' "$file"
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
    { sub(/\r$/, "") }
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

newline_mode_for() {
  file=$1
  if [ -f "$file" ] && awk '/\r$/ { found = 1; exit } END { exit !found }' "$file"; then
    printf 'crlf\n'
  else
    printf 'lf\n'
  fi
}

new_temp_file() {
  target_dir=$1
  mktemp "$target_dir/.global-agent-rules.XXXXXX"
}

new_dry_temp_file() {
  mktemp "${TMPDIR:-/tmp}/global-agent-rules.XXXXXX"
}

backup_target() {
  target=$1
  timestamp=$(date -u '+%Y%m%dT%H%M%SZ')
  backup="$target.bak.$timestamp.$$"
  cp -p "$target" "$backup"
  printf '%s\n' "$backup"
}

assert_safe_target() {
  target=$1
  if [ -L "$target" ]; then
    fail "refusing to modify symbolic link: $target"
  fi
  if [ -e "$target" ] && [ ! -f "$target" ]; then
    fail "target is not a regular file: $target"
  fi
}

assert_rule_exists() {
  provider=$1
  rule=$(rule_for "$provider")
  [ -f "$rule" ] || fail "rule file not found for $provider: $rule"
}

preflight_provider() {
  action=$1
  provider=$2
  target=$(target_for "$provider") || fail "unsupported provider: $provider"

  case "$action" in
    install|check) assert_rule_exists "$provider" ;;
  esac

  assert_safe_target "$target"
  if [ -f "$target" ]; then
    validate_markers "$provider" "$target" >/dev/null
  fi
}

render_rule_lines() {
  rule=$1
  mode=$2
  awk -v mode="$mode" '
    function emit(line) {
      printf "%s%s", line, (mode == "crlf" ? "\r\n" : "\n")
    }
    { sub(/\r$/, ""); emit($0) }
  ' "$rule"
}

render_install() {
  provider=$1
  rule=$2
  target=$3
  output=$4
  start_marker=$(start_marker_for "$provider")
  end_marker=$(end_marker_for "$provider")
  mode=$(newline_mode_for "$target")
  state=absent

  if [ -f "$target" ]; then
    state=$(validate_markers "$provider" "$target")
  fi

  if [ "$state" = present ]; then
    awk -v start="$start_marker" -v end="$end_marker" -v rule="$rule" -v mode="$mode" '
      function emit(line) {
        printf "%s%s", line, (mode == "crlf" ? "\r\n" : "\n")
      }
      {
        sub(/\r$/, "")
      }
      $0 == start {
        emit(start)
        while ((getline line < rule) > 0) {
          sub(/\r$/, "", line)
          emit(line)
        }
        close(rule)
        inside = 1
        next
      }
      $0 == end {
        inside = 0
        emit(end)
        next
      }
      !inside { emit($0) }
    ' "$target" > "$output"
    return
  fi

  if [ -f "$target" ] && [ -s "$target" ]; then
    awk -v mode="$mode" '
      function emit(line) {
        printf "%s%s", line, (mode == "crlf" ? "\r\n" : "\n")
      }
      { sub(/\r$/, ""); emit($0); last = $0; saw = 1 }
      END { if (saw && last != "") emit("") }
    ' "$target" > "$output"
  else
    : > "$output"
  fi

  if [ "$mode" = crlf ]; then
    printf '%s\r\n' "$start_marker" >> "$output"
    render_rule_lines "$rule" "$mode" >> "$output"
    printf '%s\r\n' "$end_marker" >> "$output"
  else
    printf '%s\n' "$start_marker" >> "$output"
    render_rule_lines "$rule" "$mode" >> "$output"
    printf '%s\n' "$end_marker" >> "$output"
  fi
}

render_uninstall() {
  provider=$1
  target=$2
  output=$3
  start_marker=$(start_marker_for "$provider")
  end_marker=$(end_marker_for "$provider")
  mode=$(newline_mode_for "$target")

  awk -v start="$start_marker" -v end="$end_marker" -v mode="$mode" '
    function emit(line) {
      printf "%s%s", line, (mode == "crlf" ? "\r\n" : "\n")
    }
    { sub(/\r$/, "") }
    $0 == start { inside = 1; next }
    $0 == end { inside = 0; next }
    !inside { emit($0) }
  ' "$target" > "$output"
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

install_provider() {
  provider=$1
  rule=$(rule_for "$provider")
  target=$(target_for "$provider")

  if [ "$DRY_RUN" -eq 1 ]; then
    temp=$(new_dry_temp_file)
    trap 'rm -f "$temp"' EXIT HUP INT TERM
    render_install "$provider" "$rule" "$target" "$temp"
    if [ -f "$target" ] && cmp -s "$target" "$temp"; then
      printf 'unchanged: %s\n' "$target"
    elif [ -f "$target" ]; then
      printf 'would update: %s\n' "$target"
    else
      printf 'would create: %s\n' "$target"
    fi
    rm -f "$temp"
    trap - EXIT HUP INT TERM
    return
  fi

  target_dir=$(dirname -- "$target")
  mkdir -p "$target_dir"
  temp=$(new_temp_file "$target_dir")
  trap 'rm -f "$temp"' EXIT HUP INT TERM
  render_install "$provider" "$rule" "$target" "$temp"
  replace_if_changed "$target" "$temp"
  trap - EXIT HUP INT TERM
}

uninstall_provider() {
  provider=$1
  target=$(target_for "$provider")

  if [ ! -f "$target" ]; then
    printf 'unchanged: %s does not exist\n' "$target"
    return
  fi

  state=$(validate_markers "$provider" "$target")
  if [ "$state" = absent ]; then
    printf 'unchanged: no managed %s block in %s\n' "$provider" "$target"
    return
  fi

  if [ "$DRY_RUN" -eq 1 ]; then
    printf 'would remove: %s\n' "$target"
    return
  fi

  target_dir=$(dirname -- "$target")
  temp=$(new_temp_file "$target_dir")
  trap 'rm -f "$temp"' EXIT HUP INT TERM
  render_uninstall "$provider" "$target" "$temp"
  replace_if_changed "$target" "$temp"
  trap - EXIT HUP INT TERM
}

check_provider() {
  provider=$1
  rule=$(rule_for "$provider")
  target=$(target_for "$provider")

  if [ ! -f "$target" ]; then
    printf 'missing: %s\n' "$target"
    return 1
  fi

  state=$(validate_markers "$provider" "$target")
  if [ "$state" = absent ]; then
    printf 'missing: no managed %s block in %s\n' "$provider" "$target"
    return 1
  fi

  temp=$(new_dry_temp_file)
  trap 'rm -f "$temp"' EXIT HUP INT TERM
  render_install "$provider" "$rule" "$target" "$temp"
  if cmp -s "$target" "$temp"; then
    printf 'current: %s\n' "$target"
    rm -f "$temp"
    trap - EXIT HUP INT TERM
    return 0
  else
    printf 'outdated: %s\n' "$target"
    rm -f "$temp"
    trap - EXIT HUP INT TERM
    return 1
  fi
}

run_for() {
  action=$1
  provider=$2

  case "$provider" in
    codex|claude) set -- "$provider" ;;
    all) set -- codex claude ;;
    *) usage >&2; fail "unsupported provider: $provider" ;;
  esac

  for item do
    preflight_provider "$action" "$item"
  done

  if [ "$action" = check ]; then
    result=0
    for item do
      if ! check_provider "$item"; then
        result=1
      fi
    done
    return "$result"
  fi

  for item do
    "${action}_provider" "$item"
  done
}

if [ "${1:-}" = "--dry-run" ]; then
  DRY_RUN=1
  shift
fi

if [ "$#" -eq 1 ]; then
  case "$1" in
    help|-h|--help)
      usage
      exit 0
      ;;
    *)
      action=install
      provider=$1
      ;;
  esac
elif [ "$#" -eq 2 ]; then
  action=$1
  provider=$2
else
  usage >&2
  exit 1
fi

case "$action" in
  install|uninstall) run_for "$action" "$provider" ;;
  check)
    [ "$DRY_RUN" -eq 0 ] || fail '--dry-run cannot be combined with check'
    run_for "$action" "$provider"
    ;;
  *) usage >&2; fail "unsupported action: $action" ;;
esac
