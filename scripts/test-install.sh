#!/usr/bin/env bash
# Sandboxed automated test suite for install.sh, scripts/install-omarchy.sh,
# scripts/patch-omarchy-configs.py, scripts/package-release.sh, and release helpers.
# Never modifies the host user's HOME, ~/.local/bin, or ~/.config.
set -euo pipefail
export PYTHONDONTWRITEBYTECODE=1

ROOT="$(cd -- "$(dirname -- "$0")/.." && pwd -P)"
ROOT_INSTALLER="$ROOT/install.sh"
INSTALLER="$ROOT/scripts/install-omarchy.sh"
PATCHER="$ROOT/scripts/patch-omarchy-configs.py"
PACKAGER="$ROOT/scripts/package-release.sh"
SANDBOX_ROOT="$(mktemp -d)"
export TMPDIR="$SANDBOX_ROOT/tmp"
mkdir -p "$TMPDIR"
PIDS_TO_REAP=()
declare -a _MT_ACTIVE=()
DISK_WORK=""
CLEANUP_DONE=0

_kill_tree() {
  local parent="$1"
  local proc_dir="" cpid="" line="" rest="" _st="" _ppid="" _rest=""
  for proc_dir in /proc/[0-9]*; do
    [[ -r "$proc_dir/stat" ]] || continue
    IFS= read -r line < "$proc_dir/stat" 2>/dev/null || continue
    rest="${line##*') '}"
    read -r _st _ppid _rest <<< "$rest"
    if [[ "$_ppid" == "$parent" ]]; then
      cpid="${proc_dir#/proc/}"
      _kill_tree "$cpid"
      kill -TERM "$cpid" 2>/dev/null || true
    fi
  done
}

untrack_pid() {
  local target="$1"
  local -a kept=()
  local p=""
  for p in "${PIDS_TO_REAP[@]:-}"; do
    if [[ -n "$p" && "$p" != "$target" ]]; then
      kept+=("$p")
    fi
  done
  PIDS_TO_REAP=("${kept[@]}")
}

safe_rm_dir() {
  local d="$1"
  if [[ -n "$d" && "$d" == /* && "$d" != "/" && ! -L "$d" && -d "$d" ]]; then
    find "$d" -type d ! -perm -u+rwx -exec chmod u+rwx -- {} \; 2>/dev/null || true
    rm -rf -- "$d"
  fi
}

cleanup() {
  local rc=$?
  if (( CLEANUP_DONE == 1 )); then
    return "$rc"
  fi
  CLEANUP_DONE=1
  trap '' INT TERM HUP
  set +e
  local pid=""
  for pid in "${_MT_ACTIVE[@]:-}" "${PIDS_TO_REAP[@]:-}"; do
    [[ -n "$pid" ]] || continue
    _kill_tree "$pid"
    kill -TERM "$pid" 2>/dev/null || true
  done
  for pid in "${_MT_ACTIVE[@]:-}" "${PIDS_TO_REAP[@]:-}"; do
    [[ -n "$pid" ]] || continue
    wait "$pid" 2>/dev/null || true
  done
  _MT_ACTIVE=()
  PIDS_TO_REAP=()
  safe_rm_dir "${DISK_WORK:-}"
  safe_rm_dir "${SANDBOX_ROOT:-}"
  return "$rc"
}

on_signal() {
  local sig_rc="$1"
  trap '' INT TERM HUP
  set +e
  cleanup
  exit "$sig_rc"
}

trap cleanup EXIT
trap 'on_signal 130' INT
trap 'on_signal 143' TERM
trap 'on_signal 129' HUP

pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1" >&2; exit 1; }

INSTALL_TEST_JOBS="${INSTALL_TEST_JOBS:-}"
if [[ -z "$INSTALL_TEST_JOBS" ]]; then
  _cpus="$(nproc 2>/dev/null || echo 4)"
  if [[ "$_cpus" =~ ^[1-9][0-9]*$ ]]; then
    INSTALL_TEST_JOBS="$_cpus"
  else
    INSTALL_TEST_JOBS=4
  fi
  _total_mb=0
  _avail_mb=0
  if [[ -r /proc/meminfo ]]; then
    _total_mb="$(awk '$1 == "MemTotal:" { printf "%d\n", int($2 / 1024); exit }' /proc/meminfo)"
    _avail_mb="$(awk '$1 == "MemAvailable:" { printf "%d\n", int($2 / 1024); exit }' /proc/meminfo)"
  fi
  if [[ "$_total_mb" =~ ^[0-9]+$ ]] && (( _total_mb > 0 && _total_mb < 8192 )); then
    if [[ "$_avail_mb" =~ ^[0-9]+$ ]] && (( _avail_mb > 0 && _avail_mb < 1536 )); then
      if (( INSTALL_TEST_JOBS > 2 )); then INSTALL_TEST_JOBS=2; fi
    else
      if (( INSTALL_TEST_JOBS > 3 )); then INSTALL_TEST_JOBS=3; fi
    fi
  else
    if (( INSTALL_TEST_JOBS > 6 )); then INSTALL_TEST_JOBS=6; fi
  fi
fi
[[ "$INSTALL_TEST_JOBS" =~ ^[1-9][0-9]*$ ]] || fail "INSTALL_TEST_JOBS must be a positive integer (got '$INSTALL_TEST_JOBS')"

assert_no_leftovers() {
  local home="$1"
  if [[ -n "$(find "$home" \( -name '.omatainer.*' -o -name '.*.tmp.*' \))" ]]; then
    fail "leftover temp/backup files in $home"
  fi
  if [[ -n "$(ls -A "$TMPDIR" 2>/dev/null || true)" ]]; then
    fail "leftover transaction/staging temp files in TMPDIR ($TMPDIR): $(ls -A "$TMPDIR")"
  fi
}

# Build a tiny ELF binary (if cc is available) that responds to --version with
# "omatainer 0.1.2" and sleeps when passed a numeric argument (for real ELF ETXTBSY tests).
STUB_BIN_ELF="$SANDBOX_ROOT/stub_omatainer"
if command -v cc >/dev/null 2>&1; then
  cat > "$SANDBOX_ROOT/stub_omatainer.c" <<'EOF'
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
int main(int argc, char **argv) {
  if (argc >= 2 && strcmp(argv[1], "--version") == 0) {
    puts("omatainer 0.1.2");
    return 0;
  }
  if (argc >= 2 && strcmp(argv[1], "--help") == 0) {
    puts("omatainer help");
    return 0;
  }
  if (argc >= 2) {
    int secs = atoi(argv[1]);
    if (secs > 0) {
      sleep((unsigned int)secs);
    }
  }
  return 0;
}
EOF
  cc -O2 "$SANDBOX_ROOT/stub_omatainer.c" -o "$STUB_BIN_ELF"
  rm -f -- "$SANDBOX_ROOT/stub_omatainer.c"
else
  cat > "$STUB_BIN_ELF" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then
  echo "omatainer 0.1.2"
  exit 0
fi
if [[ "${1:-}" =~ ^[0-9]+$ ]]; then
  sleep "$1"
fi
exit 0
EOF
  chmod 0755 "$STUB_BIN_ELF"
fi

make_fake_repo() {
  local dir="$1"
  mkdir -p "$dir/scripts" "$dir/contrib" "$dir/plugin" "$dir/target/release"
  cp "$ROOT_INSTALLER" "$dir/install.sh"
  cp "$INSTALLER" "$dir/scripts/install-omarchy.sh"
  cp "$PATCHER" "$dir/scripts/patch-omarchy-configs.py"
  chmod +x "$dir/install.sh" "$dir/scripts/install-omarchy.sh" "$dir/scripts/patch-omarchy-configs.py"
  cp "$ROOT/contrib/"* "$dir/contrib/"
  cp "$ROOT/plugin/"* "$dir/plugin/"
  cp "$ROOT/LICENSE" "$dir/LICENSE"
  cp "$ROOT/README.md" "$dir/README.md"
  cp "$ROOT/CHANGELOG.md" "$dir/CHANGELOG.md"
  cp "$STUB_BIN_ELF" "$dir/target/release/omatainer"
  chmod 0755 "$dir/target/release/omatainer"
}

make_stub_bin() {
  local dir="$1"
  local omarchy_rc="${2:-0}"
  local hypr_reload_rc="${3:-0}"
  local hypr_errors="${4:-ok}"
  mkdir -p "$dir"

  cat > "$dir/omarchy" <<EOF
#!/usr/bin/env bash
if [[ "\${1:-}" == "plugin" && "\${2:-}" == "validate" ]]; then
  exit $omarchy_rc
fi
exit 0
EOF
  chmod +x "$dir/omarchy"

  cat > "$dir/hyprctl" <<EOF
#!/usr/bin/env bash
case "\${1:-}" in
  version)
    exit 0
    ;;
  reload)
    if [[ -n "\${STUB_HYPR_LOG:-}" ]]; then
      echo "reload" >> "\$STUB_HYPR_LOG"
    fi
    exit $hypr_reload_rc
    ;;
  configerrors)
    if [[ -n "\${STUB_HYPR_ERR_FILE:-}" && -f "\$STUB_HYPR_ERR_FILE" ]]; then
      cat "\$STUB_HYPR_ERR_FILE"
    else
      printf '%s\n' "$hypr_errors"
    fi
    exit 0
    ;;
esac
exit 0
EOF
  chmod +x "$dir/hyprctl"
}

make_allowlist_bin() {
  local dir="$1"
  shift
  mkdir -p "$dir"
  local cmd p resolved sdir
  local -a search_dirs=()
  IFS=':' read -r -a search_dirs <<< "${PATH:-}"
  search_dirs+=("/usr/local/bin" "/usr/bin" "/bin")
  for cmd in "$@"; do
    p=""
    for sdir in "${search_dirs[@]}"; do
      [[ -n "$sdir" && -x "$sdir/$cmd" && ! -d "$sdir/$cmd" ]] || continue
      case "$sdir" in
        */mise/shims|*/.asdf/shims) continue ;;
      esac
      resolved="$(readlink -f -- "$sdir/$cmd" 2>/dev/null || true)"
      [[ -n "$resolved" && -x "$resolved" ]] || continue
      case "$(basename -- "$resolved")" in
        mise|asdf|shim) continue ;;
      esac
      p="$resolved"
      break
    done
    if [[ -z "$p" ]]; then
      p="$(command -v "$cmd" 2>/dev/null || true)"
    fi
    if [[ -n "$p" ]]; then
      ln -sf "$p" "$dir/$cmd"
    fi
  done
}

# Ensure a clean non-shim python3 is available ahead of version-manager shims
# so sandboxed tests with temporary HOME directories never hit shim trust errors.
_ensure_real_python3_path() {
  local cur="" res="" sdir="" is_shim=0
  cur="$(command -v python3 2>/dev/null || true)"
  [[ -n "$cur" ]] || return 0
  case "$cur" in
    */mise/shims/*|*/.asdf/shims/*) is_shim=1 ;;
  esac
  res="$(readlink -f -- "$cur" 2>/dev/null || true)"
  case "$(basename -- "${res:-}")" in
    mise|asdf|shim) is_shim=1 ;;
  esac
  if (( is_shim == 1 )); then
    local py_bin="$SANDBOX_ROOT/real_py_bin"
    mkdir -p "$py_bin"
    for sdir in /usr/local/bin /usr/bin /bin; do
      if [[ -x "$sdir/python3" && ! -d "$sdir/python3" ]]; then
        ln -sf "$sdir/python3" "$py_bin/python3"
        export PATH="$py_bin:$PATH"
        return 0
      fi
    done
  fi
}
_ensure_real_python3_path

seed_omarchy_home() {
  local home="$1"
  mkdir -p \
    "$home/.local/bin" \
    "$home/.config/hypr/apps" \
    "$home/.config/omarchy/extensions" \
    "$home/.config/omarchy/plugins" \
    "$home/.config/omarchy/hooks/theme-set.d"

  cat > "$home/.config/hypr/hyprland.lua" <<'EOF'
-- commented require("hypr.apps.omatainer") should be ignored
require("hypr.apps.synchro")
EOF

  cat > "$home/.config/hypr/bindings.lua" <<'EOF'
-- existing bindings
o.bind("SUPER + RETURN", "Terminal", "foot")
EOF

  cat > "$home/.config/omarchy/shell.json" <<'EOF'
{
  "plugins": [{"id": "omarchy.audio"}],
  "bar": {
    "layout": {
      "left": [],
      "right": [{"id": "omarchy.audio"}]
    }
  }
}
EOF

  cat > "$home/.config/omarchy/extensions/omarchy-menu.jsonc" <<'EOF'
// Leading comment with fake { brace and omatainer mention
/* Block comment mentioning "omatainer" and { brace } */
{
  "apps.terminal": {"icon": "t", "label": "Terminal"}
}
EOF
}

FAKE_REPO="$SANDBOX_ROOT/repo"
make_fake_repo "$FAKE_REPO"

# ---------------------------------------------------------------------------
# Existing install-omarchy.sh & patch-omarchy-configs.py tests (1–13)
# ---------------------------------------------------------------------------

# 1. --help
out="$("$FAKE_REPO/scripts/install-omarchy.sh" --help)"
grep -q -- "--bin-only" <<< "$out" || fail "--help missing --bin-only"
grep -q -- "--binary" <<< "$out" || fail "--help missing --binary"
pass "--help"

# 2. Invalid control char in HOME rejected
if HOME=$'/tmp/bad\nhome' "$FAKE_REPO/scripts/install-omarchy.sh" --bin-only --skip-build >/dev/null 2>&1; then
  fail "newline in HOME should fail"
fi
pass "control char in HOME rejected"

# 3. --dry-run causes zero mutations (no files, no dirs, no hyprctl reload)
H_DRY="$SANDBOX_ROOT/home_dry"
seed_omarchy_home "$H_DRY"
STUB_OK="$SANDBOX_ROOT/stub_ok"
make_stub_bin "$STUB_OK" 0 0 "ok"
DRY_HYPR_LOG="$SANDBOX_ROOT/dry_hypr.log"
before_snap="$(cd "$H_DRY" && find . | sort && find . -type f -exec sha256sum {} + | sort)"
dry_out="$(STUB_HYPR_LOG="$DRY_HYPR_LOG" HOME="$H_DRY" XDG_CONFIG_HOME="$H_DRY/.config" XDG_DATA_HOME="$H_DRY/.local/share" \
  HYPRLAND_INSTANCE_SIGNATURE="test" PATH="$STUB_OK:$PATH" \
  "$FAKE_REPO/scripts/install-omarchy.sh" --skip-build --dry-run)"
after_snap="$(cd "$H_DRY" && find . | sort && find . -type f -exec sha256sum {} + | sort)"
[[ "$before_snap" == "$after_snap" ]] || fail "--dry-run mutated files or directories"
[[ ! -e "$DRY_HYPR_LOG" ]] || fail "--dry-run invoked hyprctl reload"
grep -Fq "dry-run complete (no files changed)" <<< "$dry_out" || fail "--dry-run summary misleading"
assert_no_leftovers "$H_DRY"
pass "--dry-run zero mutations + zero hyprctl reloads"

# 4. --bin-only works without python3 even when Omarchy configs exist, escapes Exec= per spec,
#    and routes PATH warning strictly to stderr while printing App Launcher on stdout
H_BIN="$SANDBOX_ROOT/home \$bin"
seed_omarchy_home "$H_BIN"
NO_PY_BIN="$SANDBOX_ROOT/no_py_bin"
make_allowlist_bin "$NO_PY_BIN" bash dirname basename pwd id getent grep mktemp mkdir cp chmod mv rm rmdir stat readlink tr cut find awk sed tar gzip sha256sum cmp uname wc head tail
before_bin_cfg="$(cd "$H_BIN/.config" && find . -type f -exec sha256sum {} + | sort)"
BIN_STDOUT="$SANDBOX_ROOT/bin_stdout.txt"
BIN_STDERR="$SANDBOX_ROOT/bin_stderr.txt"
HOME="$H_BIN" XDG_CONFIG_HOME="$H_BIN/.config" XDG_DATA_HOME="$H_BIN/.local/share" \
  HYPRLAND_INSTANCE_SIGNATURE="" PATH="$NO_PY_BIN" \
  "$FAKE_REPO/scripts/install-omarchy.sh" --bin-only --skip-build >"$BIN_STDOUT" 2>"$BIN_STDERR"
after_bin_cfg="$(cd "$H_BIN/.config" && find . -type f -exec sha256sum {} + | sort)"
[[ -x "$H_BIN/.local/bin/omatainer" ]] || fail "--bin-only binary missing"
[[ "$before_bin_cfg" == "$after_bin_cfg" ]] || fail "--bin-only touched Omarchy/Hyprland configs"
expected_exec="Exec=\"$SANDBOX_ROOT/home \\\\\$bin/.local/bin/omatainer\""
grep -Fq "$expected_exec" "$H_BIN/.local/share/applications/org.omarchy.omatainer.desktop" \
  || fail "--bin-only desktop Exec= not escaped per Desktop Entry spec (expected: $expected_exec)"
[[ ! -d "$H_BIN/.config/omarchy/plugins/omatainer" ]] || fail "--bin-only should not install plugin"
grep -Fq 'App launcher:' "$BIN_STDOUT" || fail "summary missing App launcher line on stdout"
grep -Fq 'warning:' "$BIN_STDERR" || fail "PATH warning not emitted to stderr"
! grep -Fq 'warning:' "$BIN_STDOUT" || fail "warning leaked onto stdout"
assert_no_leftovers "$H_BIN"
pass "--bin-only standalone install without python3 + spec-compliant Exec= + stdout/stderr split"

# 5. Real ELF running-binary atomic replacement (ETXTBSY test)
cp "$(command -v sleep)" "$H_BIN/.local/bin/omatainer"
chmod 0755 "$H_BIN/.local/bin/omatainer"
"$H_BIN/.local/bin/omatainer" 30 &
sleep_pid=$!
PIDS_TO_REAP+=("$sleep_pid")
old_inode="$(stat -c %i "$H_BIN/.local/bin/omatainer")"
up_out="$(HOME="$H_BIN" XDG_CONFIG_HOME="$H_BIN/.config" XDG_DATA_HOME="$H_BIN/.local/share" \
  "$FAKE_REPO/scripts/install-omarchy.sh" --bin-only --skip-build 2>/dev/null)"
new_inode="$(stat -c %i "$H_BIN/.local/bin/omatainer")"
[[ "$old_inode" != "$new_inode" ]] || fail "atomic replacement did not swap inode"
grep -Fq "upgraded omatainer 0.1.2" <<< "$up_out" || fail "upgrade summary not reported"
kill -0 "$sleep_pid" 2>/dev/null || fail "running ELF process died during atomic replacement"
kill -TERM "$sleep_pid" 2>/dev/null || true
wait "$sleep_pid" 2>/dev/null || true
untrack_pid "$sleep_pid"
pass "running ELF binary atomic replacement (inode swapped, PID survived, upgrade summary)"

# 6. Full Omarchy install + idempotency + JSONC/Lua comments + o.rebind + runtime HOME hook
H_FULL="$SANDBOX_ROOT/home_full"
seed_omarchy_home "$H_FULL"
cat > "$H_FULL/.config/hypr/hyprland.lua" <<'EOF'
--[[
  require("hypr.apps.synchro")
  require("hypr.apps.omatainer")
]]
require("hypr.apps.other")
EOF
HOME="$H_FULL" XDG_CONFIG_HOME="$H_FULL/.config" XDG_DATA_HOME="$H_FULL/.local/share" \
  HYPRLAND_INSTANCE_SIGNATURE="test" PATH="$STUB_OK:$PATH" \
  "$FAKE_REPO/scripts/install-omarchy.sh" --skip-build >/dev/null 2>&1
grep -Fq 'require("hypr.apps.omatainer")' "$H_FULL/.config/hypr/hyprland.lua" || fail "hyprland.lua not patched"
tail -n 1 "$H_FULL/.config/hypr/hyprland.lua" | grep -Fq 'require("hypr.apps.omatainer")' \
  || fail "hyprland.lua inserted inside multi-line block comment"
grep -Fq 'o.rebind("SUPER + O"' "$H_FULL/.config/hypr/bindings.lua" || fail "bindings.lua should use o.rebind"
grep -Fq 'o.rebind("SUPER + SHIFT + SPACE"' "$H_FULL/.config/hypr/bindings.lua" || fail "bindings.lua missing togglePlay rebind"
grep -Fq '"apps.omatainer"' "$H_FULL/.config/omarchy/extensions/omarchy-menu.jsonc" || fail "menu JSONC not patched (comment false-positive?)"
grep -Fq '"${HOME:?}/.local/bin/omatainer" ctl reload-theme' "$H_FULL/.config/omarchy/hooks/theme-set.d/omatainer-reload" \
  || fail "theme hook does not use runtime HOME"
[[ -f "$H_FULL/.config/omarchy/plugins/omatainer/Service.qml" ]] || fail "plugin not installed"

cat > "$H_FULL/.config/hypr/bindings_partial.lua" <<'EOF'
o.rebind("SUPER + O", "Omatainer", o.launch_sole("org.omarchy.omatainer", "omatainer"))
EOF
python3 "$PATCHER" bindings "$H_FULL/.config/hypr/bindings_partial.lua" >/dev/null
[[ "$(grep -c 'org.omarchy.omatainer' "$H_FULL/.config/hypr/bindings_partial.lua")" -eq 1 ]] \
  || fail "partial bindings.lua duplicated launch binding"
[[ "$(grep -c 'omatainer ctl togglePlay' "$H_FULL/.config/hypr/bindings_partial.lua")" -eq 1 ]] \
  || fail "partial bindings.lua did not add togglePlay binding"
rm -f "$H_FULL/.config/hypr/bindings_partial.lua"

before_idemp="$(cd "$H_FULL/.config" && find . -type f -exec sha256sum {} + | sort)"
HOME="$H_FULL" XDG_CONFIG_HOME="$H_FULL/.config" XDG_DATA_HOME="$H_FULL/.local/share" \
  HYPRLAND_INSTANCE_SIGNATURE="test" PATH="$STUB_OK:$PATH" \
  "$FAKE_REPO/scripts/install-omarchy.sh" --skip-build >/dev/null 2>&1
after_idemp="$(cd "$H_FULL/.config" && find . -type f -exec sha256sum {} + | sort)"
[[ "$before_idemp" == "$after_idemp" ]] || fail "second install was not idempotent"
assert_no_leftovers "$H_FULL"
pass "full Omarchy install + Lua block-comment & partial o.rebind idempotency + theme hook"

# 7. Missing optional Omarchy/Hyprland configs skipped cleanly without crash
H_OPT="$SANDBOX_ROOT/home_opt"
mkdir -p "$H_OPT/.config/omarchy"
HOME="$H_OPT" XDG_CONFIG_HOME="$H_OPT/.config" XDG_DATA_HOME="$H_OPT/.local/share" \
  HYPRLAND_INSTANCE_SIGNATURE="" PATH="$STUB_OK:$PATH" \
  "$FAKE_REPO/scripts/install-omarchy.sh" --skip-build >/dev/null 2>&1
[[ -x "$H_OPT/.local/bin/omatainer" ]] || fail "missing optional configs broke binary install"
[[ -f "$H_OPT/.config/omarchy/plugins/omatainer/manifest.json" ]] || fail "missing optional configs broke plugin install"
pass "missing optional configs skipped cleanly"

# 8. JSONC edge cases + shell.json guard
H_JSON="$SANDBOX_ROOT/home_json"
mkdir -p "$H_JSON"
printf '{\n}\n' > "$H_JSON/empty.jsonc"
python3 "$PATCHER" menu "$H_JSON/empty.jsonc" >/dev/null
python3 - "$H_JSON/empty.jsonc" <<'PY'
import json, sys
from pathlib import Path
data = json.loads(Path(sys.argv[1]).read_text())
assert "apps.omatainer" in data
PY

cat > "$H_JSON/tricky.jsonc" <<'EOF'
// Leading comment
{
  "apps.web": {
    "url": "https://example.com/*not-a-comment*/", // trailing comment
  },
}
EOF
python3 "$PATCHER" menu "$H_JSON/tricky.jsonc" >/dev/null
python3 - "$PATCHER" "$H_JSON/tricky.jsonc" <<'PY'
import importlib.util, sys
from pathlib import Path
spec = importlib.util.spec_from_file_location("p", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
parsed = mod.parse_jsonc(Path(sys.argv[2]).read_text())
assert "apps.omatainer" in parsed
assert parsed["apps.web"]["url"] == "https://example.com/*not-a-comment*/"
PY

printf '/* unterminated\n{\n}\n' > "$H_JSON/unterm.jsonc"
if python3 "$PATCHER" menu "$H_JSON/unterm.jsonc" >/dev/null 2>&1; then
  fail "unterminated block comment JSONC should abort"
fi

printf '{ invalid json\n' > "$H_JSON/bad.jsonc"
if python3 "$PATCHER" menu "$H_JSON/bad.jsonc" >/dev/null 2>&1; then
  fail "malformed JSONC should abort"
fi
[[ "$(cat "$H_JSON/bad.jsonc")" == "{ invalid json" ]] || fail "malformed JSONC was mutated"

cat > "$H_JSON/shell_left.json" <<'EOF'
{
  "plugins": [{"id": "omatainer"}],
  "bar": {"layout": {"left": [{"id": "omatainer"}], "right": [{"id": "omarchy.audio"}]}}
}
EOF
python3 "$PATCHER" shell "$H_JSON/shell_left.json" >/dev/null
python3 - "$H_JSON/shell_left.json" <<'PY'
import json, sys
from pathlib import Path
d = json.loads(Path(sys.argv[1]).read_text())
assert d["bar"]["layout"]["right"] == [{"id": "omarchy.audio"}], "should not duplicate bar widget"
PY
pass "JSONC edge cases (empty, trailing commas, strings, unterminated /*) + shell.json guard"

# 9. Rollback on omarchy plugin validate failure
H_RB1="$SANDBOX_ROOT/home_rb_plugin"
seed_omarchy_home "$H_RB1"
printf 'old-bin' > "$H_RB1/.local/bin/omatainer"
chmod 0755 "$H_RB1/.local/bin/omatainer"
mkdir -p "$H_RB1/.config/omarchy/plugins/omatainer"
printf 'old-plugin' > "$H_RB1/.config/omarchy/plugins/omatainer/manifest.json"
STUB_BAD_PLUGIN="$SANDBOX_ROOT/stub_bad_plugin"
make_stub_bin "$STUB_BAD_PLUGIN" 1 0 "ok"
before_rb1="$(cd "$H_RB1" && find . -type f -exec sha256sum {} + | sort)"
if HOME="$H_RB1" XDG_CONFIG_HOME="$H_RB1/.config" XDG_DATA_HOME="$H_RB1/.local/share" \
  HYPRLAND_INSTANCE_SIGNATURE="test" PATH="$STUB_BAD_PLUGIN:$PATH" \
  "$FAKE_REPO/scripts/install-omarchy.sh" --skip-build >/dev/null 2>&1; then
  fail "expected plugin validate failure to fail install"
fi
after_rb1="$(cd "$H_RB1" && find . -type f -exec sha256sum {} + | sort)"
[[ "$before_rb1" == "$after_rb1" ]] || fail "rollback on plugin validate failure did not restore byte-for-byte"
assert_no_leftovers "$H_RB1"
pass "rollback on plugin validate failure"

# 10. Rollback on hyprctl reload failure (including DIR_EXIST plugin restoration)
H_RB2="$SANDBOX_ROOT/home_rb_reload"
seed_omarchy_home "$H_RB2"
mkdir -p "$H_RB2/.config/omarchy/plugins/omatainer"
printf 'pre-reload-plugin' > "$H_RB2/.config/omarchy/plugins/omatainer/manifest.json"
STUB_BAD_RELOAD="$SANDBOX_ROOT/stub_bad_reload"
make_stub_bin "$STUB_BAD_RELOAD" 0 1 "ok"
before_rb2="$(cd "$H_RB2" && find . -type f -exec sha256sum {} + | sort)"
if HOME="$H_RB2" XDG_CONFIG_HOME="$H_RB2/.config" XDG_DATA_HOME="$H_RB2/.local/share" \
  HYPRLAND_INSTANCE_SIGNATURE="test" PATH="$STUB_BAD_RELOAD:$PATH" \
  "$FAKE_REPO/scripts/install-omarchy.sh" --skip-build >/dev/null 2>&1; then
  fail "expected hyprctl reload failure to fail install"
fi
after_rb2="$(cd "$H_RB2" && find . -type f -exec sha256sum {} + | sort)"
[[ "$before_rb2" == "$after_rb2" ]] || fail "rollback on hyprctl reload failure left modified files"
assert_no_leftovers "$H_RB2"
pass "rollback on hyprctl reload failure + DIR_EXIST plugin restoration"

# 11. Rollback on NEW hyprctl configerrors (while pre-existing error does NOT fail)
H_RB3="$SANDBOX_ROOT/home_rb_err"
seed_omarchy_home "$H_RB3"
STUB_ERR="$SANDBOX_ROOT/stub_err"
make_stub_bin "$STUB_ERR" 0 0 "preexisting warning"
HOME="$H_RB3" XDG_CONFIG_HOME="$H_RB3/.config" XDG_DATA_HOME="$H_RB3/.local/share" \
  HYPRLAND_INSTANCE_SIGNATURE="test" PATH="$STUB_ERR:$PATH" \
  "$FAKE_REPO/scripts/install-omarchy.sh" --skip-build >/dev/null 2>&1
pass "pre-existing hyprctl configerrors does not trigger false rollback"

H_RB4="$SANDBOX_ROOT/home_rb_new_err"
seed_omarchy_home "$H_RB4"
STUB_NEW_ERR="$SANDBOX_ROOT/stub_new_err"
mkdir -p "$STUB_NEW_ERR"
cp "$STUB_OK/omarchy" "$STUB_NEW_ERR/omarchy"
HYPR_LOG="$SANDBOX_ROOT/hypr_rb4.log"
cat > "$STUB_NEW_ERR/hyprctl" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  version) exit 0 ;;
  reload)
    echo "reload" >> "$HYPR_LOG"
    exit 0
    ;;
  configerrors)
    if [[ -f "$HYPR_LOG" ]]; then
      echo "Config error in omatainer.lua: bad rule"
    else
      echo "ok"
    fi
    exit 0
    ;;
esac
EOF
chmod +x "$STUB_NEW_ERR/hyprctl"
before_rb4="$(cd "$H_RB4" && find . -type f -exec sha256sum {} + | sort)"
if HYPR_LOG="$HYPR_LOG" HOME="$H_RB4" XDG_CONFIG_HOME="$H_RB4/.config" XDG_DATA_HOME="$H_RB4/.local/share" \
  HYPRLAND_INSTANCE_SIGNATURE="test" PATH="$STUB_NEW_ERR:$PATH" \
  "$FAKE_REPO/scripts/install-omarchy.sh" --skip-build >/dev/null 2>&1; then
  fail "expected new hyprctl configerrors to fail install"
fi
after_rb4="$(cd "$H_RB4" && find . -type f -exec sha256sum {} + | sort)"
[[ "$before_rb4" == "$after_rb4" ]] || fail "rollback on new configerrors did not restore byte-for-byte"
[[ "$(wc -l < "$HYPR_LOG")" -ge 2 ]] || fail "expected rollback to re-run hyprctl reload"
assert_no_leftovers "$H_RB4"
pass "rollback on new hyprctl configerrors + post-rollback hyprctl reload"

# 12. SIGTERM interruption triggers rollback cleanly (5s stub sleep avoids CI CPU jitter)
H_INT="$SANDBOX_ROOT/home_int"
seed_omarchy_home "$H_INT"
STUB_INT="$SANDBOX_ROOT/stub_int"
READY_FILE="$SANDBOX_ROOT/int_ready"
mkdir -p "$STUB_INT"
cp "$STUB_OK/omarchy" "$STUB_INT/omarchy"
cat > "$STUB_INT/hyprctl" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  version) exit 0 ;;
  configerrors) echo "ok"; exit 0 ;;
  reload)
    if [[ ! -f "$READY_FILE" ]]; then
      : > "$READY_FILE"
      exec sleep 5
    fi
    exit 0
    ;;
esac
EOF
chmod +x "$STUB_INT/hyprctl"
before_int="$(cd "$H_INT" && find . -type f -exec sha256sum {} + | sort)"
READY_FILE="$READY_FILE" HOME="$H_INT" XDG_CONFIG_HOME="$H_INT/.config" XDG_DATA_HOME="$H_INT/.local/share" \
  HYPRLAND_INSTANCE_SIGNATURE="test" PATH="$STUB_INT:$PATH" \
  "$FAKE_REPO/scripts/install-omarchy.sh" --skip-build >/dev/null 2>&1 &
inst_pid=$!
PIDS_TO_REAP+=("$inst_pid")
for _ in $(seq 1 100); do
  [[ -f "$READY_FILE" ]] && break
  sleep 0.05
done
[[ -f "$READY_FILE" ]] || fail "interruption test never reached hyprctl reload"
kill -TERM "$inst_pid" 2>/dev/null || true
inst_rc=0
wait "$inst_pid" || inst_rc=$?
untrack_pid "$inst_pid"
[[ "$inst_rc" -eq 143 ]] || fail "interrupted install should exit 143, got $inst_rc"
after_int="$(cd "$H_INT" && find . -type f -exec sha256sum {} + | sort)"
[[ "$before_int" == "$after_int" ]] || fail "interruption rollback did not restore pre-existing files"
assert_no_leftovers "$H_INT"

# 12b. Double-SIGTERM during signal-triggered rollback still completes rollback cleanly (exit 143)
H_INT2="$SANDBOX_ROOT/home_int2"
seed_omarchy_home "$H_INT2"
STUB_INT2="$SANDBOX_ROOT/stub_int2"
READY_FILE2="$SANDBOX_ROOT/int2_ready"
RB_READY2="$SANDBOX_ROOT/int2_rb_ready"
mkdir -p "$STUB_INT2"
cp "$STUB_OK/omarchy" "$STUB_INT2/omarchy"
cat > "$STUB_INT2/hyprctl" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  version) exit 0 ;;
  configerrors) echo "ok"; exit 0 ;;
  reload)
    if [[ ! -f "$READY_FILE" ]]; then
      : > "$READY_FILE"
      exec sleep 5
    fi
    : > "$RB_READY"
    sleep 0.35
    exit 0
    ;;
esac
EOF
chmod +x "$STUB_INT2/hyprctl"
before_int2="$(cd "$H_INT2" && find . -type f -exec sha256sum {} + | sort)"
READY_FILE="$READY_FILE2" RB_READY="$RB_READY2" HOME="$H_INT2" XDG_CONFIG_HOME="$H_INT2/.config" XDG_DATA_HOME="$H_INT2/.local/share" \
  HYPRLAND_INSTANCE_SIGNATURE="test" PATH="$STUB_INT2:$PATH" \
  "$FAKE_REPO/scripts/install-omarchy.sh" --skip-build >/dev/null 2>&1 &
inst2_pid=$!
PIDS_TO_REAP+=("$inst2_pid")
for _ in $(seq 1 100); do
  [[ -f "$READY_FILE2" ]] && break
  sleep 0.05
done
[[ -f "$READY_FILE2" ]] || fail "double-SIGTERM test never reached hyprctl reload"
kill -TERM "$inst2_pid" 2>/dev/null || true
for _ in $(seq 1 100); do
  [[ -f "$RB_READY2" ]] && break
  sleep 0.02
done
[[ -f "$RB_READY2" ]] || fail "double-SIGTERM test never entered rollback hyprctl reload"
kill -TERM "$inst2_pid" 2>/dev/null || true
inst2_rc=0
wait "$inst2_pid" || inst2_rc=$?
untrack_pid "$inst2_pid"
[[ "$inst2_rc" -eq 143 ]] || fail "double-SIGTERM install should exit 143, got $inst2_rc"
after_int2="$(cd "$H_INT2" && find . -type f -exec sha256sum {} + | sort)"
[[ "$before_int2" == "$after_int2" ]] || fail "double-SIGTERM aborted rollback mid-flight"
assert_no_leftovers "$H_INT2"

# 12c. SIGTERM arriving during normal-failure rollback still completes rollback cleanly (exit 1)
H_INT3="$SANDBOX_ROOT/home_int3"
seed_omarchy_home "$H_INT3"
STUB_INT3="$SANDBOX_ROOT/stub_int3"
FAIL_ONCE3="$SANDBOX_ROOT/int3_failed"
RB_READY3="$SANDBOX_ROOT/int3_rb_ready"
mkdir -p "$STUB_INT3"
cp "$STUB_OK/omarchy" "$STUB_INT3/omarchy"
cat > "$STUB_INT3/hyprctl" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  version) exit 0 ;;
  configerrors) echo "ok"; exit 0 ;;
  reload)
    if [[ ! -f "$FAIL_ONCE" ]]; then
      : > "$FAIL_ONCE"
      exit 1
    fi
    : > "$RB_READY"
    sleep 0.35
    exit 0
    ;;
esac
EOF
chmod +x "$STUB_INT3/hyprctl"
before_int3="$(cd "$H_INT3" && find . -type f -exec sha256sum {} + | sort)"
FAIL_ONCE="$FAIL_ONCE3" RB_READY="$RB_READY3" HOME="$H_INT3" XDG_CONFIG_HOME="$H_INT3/.config" XDG_DATA_HOME="$H_INT3/.local/share" \
  HYPRLAND_INSTANCE_SIGNATURE="test" PATH="$STUB_INT3:$PATH" \
  "$FAKE_REPO/scripts/install-omarchy.sh" --skip-build >/dev/null 2>&1 &
inst3_pid=$!
PIDS_TO_REAP+=("$inst3_pid")
for _ in $(seq 1 100); do
  [[ -f "$RB_READY3" ]] && break
  sleep 0.02
done
[[ -f "$RB_READY3" ]] || fail "normal-failure rollback SIGTERM test never entered rollback"
kill -TERM "$inst3_pid" 2>/dev/null || true
inst3_rc=0
wait "$inst3_pid" || inst3_rc=$?
untrack_pid "$inst3_pid"
[[ "$inst3_rc" -eq 1 ]] || fail "normal-failure rollback with SIGTERM should preserve exit 1, got $inst3_rc"
after_int3="$(cd "$H_INT3" && find . -type f -exec sha256sum {} + | sort)"
[[ "$before_int3" == "$after_int3" ]] || fail "SIGTERM during normal-failure rollback aborted rollback"
assert_no_leftovers "$H_INT3"

# 12d. SIGTERM during stub cargo build (--from-source) exits 143 immediately with zero leftovers
SRC_SIG_REPO="$SANDBOX_ROOT/src_sig_repo"
make_fake_repo "$SRC_SIG_REPO"
printf '[package]\nname = "omatainer"\nversion = "0.1.2"\n' > "$SRC_SIG_REPO/Cargo.toml"
SRC_SIG_BIN="$SANDBOX_ROOT/src_sig_bin"
make_allowlist_bin "$SRC_SIG_BIN" bash dirname basename pwd id getent grep mktemp mkdir cp chmod mv rm stat readlink tr cut find sleep
printf '#!/usr/bin/env bash\nexit 0\n' > "$SRC_SIG_BIN/cc"
printf '#!/usr/bin/env bash\nexit 0\n' > "$SRC_SIG_BIN/pkg-config"
CARGO_READY="$SANDBOX_ROOT/cargo_sig_ready"
cat > "$SRC_SIG_BIN/cargo" <<EOF
#!/usr/bin/env bash
: > "$CARGO_READY"
exec sleep 5
EOF
chmod +x "$SRC_SIG_BIN/cc" "$SRC_SIG_BIN/pkg-config" "$SRC_SIG_BIN/cargo"
H_CARGO_SIG="$SANDBOX_ROOT/home_cargo_sig"
mkdir -p "$H_CARGO_SIG"
HOME="$H_CARGO_SIG" XDG_CONFIG_HOME="$H_CARGO_SIG/.config" XDG_DATA_HOME="$H_CARGO_SIG/.local/share" \
  PATH="$SRC_SIG_BIN" "$SRC_SIG_REPO/scripts/install-omarchy.sh" --bin-only >/dev/null 2>&1 &
cargo_sig_pid=$!
PIDS_TO_REAP+=("$cargo_sig_pid")
for _ in $(seq 1 100); do
  [[ -f "$CARGO_READY" ]] && break
  sleep 0.05
done
[[ -f "$CARGO_READY" ]] || fail "stub cargo SIGTERM test never reached cargo"
cargo_sig_t0="$SECONDS"
kill -TERM "$cargo_sig_pid" 2>/dev/null || true
cargo_sig_rc=0
wait "$cargo_sig_pid" || cargo_sig_rc=$?
untrack_pid "$cargo_sig_pid"
[[ "$cargo_sig_rc" -eq 143 ]] || fail "stub cargo SIGTERM should exit 143, got $cargo_sig_rc"
(( SECONDS - cargo_sig_t0 < 4 )) || fail "stub cargo SIGTERM stalled"
assert_no_leftovers "$H_CARGO_SIG"
pass "signal interruption rollback (143, double-SIGTERM, normal-failure rollback SIGTERM, stub cargo SIGTERM) + zero leftovers"

# 13. Real plugin validation & QML lint (when host tools are installed)
if command -v omarchy >/dev/null 2>&1; then
  omarchy plugin validate "$ROOT/plugin" >/dev/null || fail "omarchy plugin validate failed on $ROOT/plugin"
  pass "real omarchy plugin validate"
fi
if command -v qmllint >/dev/null 2>&1; then
  qmllint "$ROOT/plugin/Service.qml" "$ROOT/plugin/BarWidget.qml" >/dev/null || fail "qmllint failed"
  pass "real qmllint"
fi

# ---------------------------------------------------------------------------
# New modular tests for v0.1.2 prebuilt installer, packaging & security (14–24)
# ---------------------------------------------------------------------------

test_vanilla_hyprland_standalone() {
  local h="$SANDBOX_ROOT/home_vanilla_hypr"
  local stderr_f="$SANDBOX_ROOT/vanilla_stderr.txt"
  local stdout_f="$SANDBOX_ROOT/vanilla_stdout.txt"
  mkdir -p "$h/.config/hypr"
  printf 'monitor=,preferred,auto,1\n' > "$h/.config/hypr/hyprland.conf"

  HOME="$h" XDG_CONFIG_HOME="$h/.config" XDG_DATA_HOME="$h/.local/share" \
    HYPRLAND_INSTANCE_SIGNATURE="" PATH="$h/.local/bin:$NO_PY_BIN" \
    "$FAKE_REPO/scripts/install-omarchy.sh" --skip-build >"$stdout_f" 2>"$stderr_f"

  [[ -x "$h/.local/bin/omatainer" ]] || fail "vanilla Hyprland binary missing"
  [[ ! -d "$h/.config/omarchy" ]] || fail "vanilla Hyprland falsely created ~/.config/omarchy"
  [[ ! -e "$h/.config/hypr/apps/omatainer.lua" ]] || fail "vanilla Hyprland falsely installed Omarchy Lua rule"
  [[ ! -s "$stderr_f" ]] || fail "vanilla Hyprland emitted unexpected stderr warnings: $(cat "$stderr_f")"
  grep -Fq "installed standalone Linux" "$stdout_f" || fail "vanilla Hyprland missing calm standalone info"
  assert_no_leftovers "$h"
  pass "vanilla Hyprland (no Omarchy) installs cleanly as standalone with zero warnings"
}

test_install_omarchy_binary_flag() {
  local work="$SANDBOX_ROOT/binary_flag"
  local h="$work/home"
  local spaced="$work/dir with space/omatainer"
  mkdir -p "$h" "$work/dir with space" "$work/adir"
  cp "$STUB_BIN_ELF" "$spaced"
  chmod 0755 "$spaced"
  ln -s "$spaced" "$work/sym_bin"
  : > "$work/empty_bin"

  # Dry-run with --binary on stripped PATH (no cargo/cc/pkg-config)
  local dry_out
  dry_out="$(HOME="$h" XDG_CONFIG_HOME="$h/.config" XDG_DATA_HOME="$h/.local/share" \
    PATH="$NO_PY_BIN" \
    "$FAKE_REPO/scripts/install-omarchy.sh" --bin-only --binary "$spaced" --dry-run)"
  grep -Fq "would use prebuilt binary" <<< "$dry_out" || fail "--binary --dry-run missing message"
  [[ ! -e "$h/.local/bin/omatainer" ]] || fail "--binary --dry-run mutated HOME"

  # Relative path + spaces on stripped PATH
  (cd "$work" && HOME="$h" XDG_CONFIG_HOME="$h/.config" XDG_DATA_HOME="$h/.local/share" \
    PATH="$NO_PY_BIN" \
    "$FAKE_REPO/scripts/install-omarchy.sh" --bin-only --binary "dir with space/omatainer" >/dev/null 2>&1)
  [[ "$("$h/.local/bin/omatainer" --version)" == "omatainer 0.1.2" ]] || fail "--binary install failed"

  # Negative --binary flag validation & --binary= syntax
  local eq_dry
  eq_dry="$(HOME="$h" XDG_CONFIG_HOME="$h/.config" XDG_DATA_HOME="$h/.local/share" \
    PATH="$NO_PY_BIN" "$FAKE_REPO/scripts/install-omarchy.sh" --bin-only --binary="$spaced" --dry-run)"
  grep -Fq "would use prebuilt binary" <<< "$eq_dry" || fail "--binary=<path> --dry-run failed"
  if HOME="$h" "$FAKE_REPO/scripts/install-omarchy.sh" --binary >/dev/null 2>&1; then fail "missing --binary arg should fail"; fi
  if HOME="$h" "$FAKE_REPO/scripts/install-omarchy.sh" --binary= --bin-only >/dev/null 2>&1; then fail "empty --binary= should fail"; fi
  if HOME="$h" "$FAKE_REPO/scripts/install-omarchy.sh" --binary $'/tmp/bad\nbin' --bin-only >/dev/null 2>&1; then fail "newline in --binary should fail"; fi
  if HOME="$h" "$FAKE_REPO/scripts/install-omarchy.sh" --binary "$work/sym_bin" --bin-only >/dev/null 2>&1; then fail "symlink --binary should fail"; fi
  if HOME="$h" "$FAKE_REPO/scripts/install-omarchy.sh" --binary "$work/adir" --bin-only >/dev/null 2>&1; then fail "dir --binary should fail"; fi
  if HOME="$h" "$FAKE_REPO/scripts/install-omarchy.sh" --binary "$work/empty_bin" --bin-only >/dev/null 2>&1; then fail "0-byte --binary should fail"; fi
  if HOME="$h" "$FAKE_REPO/scripts/install-omarchy.sh" --binary "$work/nope" --bin-only >/dev/null 2>&1; then fail "missing --binary should fail"; fi
  if HOME="$h" "$FAKE_REPO/scripts/install-omarchy.sh" --binary "$spaced" --skip-build --bin-only >/dev/null 2>&1; then fail "--binary + --skip-build should fail"; fi

  # Smoke test failure: glibc, libasound.so, dynamic loader, AND exit-0 wrong stdout must leave existing binary untouched
  # and must NOT emit a contradictory "rolling back changes" warning when nothing was written to MANIFEST.
  local old_hash
  old_hash="$(sha256sum "$h/.local/bin/omatainer" | awk '{print $1}')"
  cat > "$work/glibc_fail_bin" <<'EOF'
#!/usr/bin/env bash
echo "omatainer: /lib/x86_64-linux-gnu/libc.so.6: version \`GLIBC_2.39' not found" >&2
exit 127
EOF
  chmod 0755 "$work/glibc_fail_bin"
  local err_out=""
  err_out="$(HOME="$h" XDG_CONFIG_HOME="$h/.config" XDG_DATA_HOME="$h/.local/share" \
    "$FAKE_REPO/scripts/install-omarchy.sh" --bin-only --binary "$work/glibc_fail_bin" 2>&1)" && fail "broken glibc binary should fail"
  grep -Fq "incompatible with this system's glibc" <<< "$err_out" || fail "missing actionable glibc hint: $err_out"
  ! grep -Fq "rolling back changes" <<< "$err_out" || fail "contradictory rollback warning emitted before any file mutation: $err_out"
  [[ "$(sha256sum "$h/.local/bin/omatainer" | awk '{print $1}')" == "$old_hash" ]] || fail "failed smoke test mutated existing binary"

  cat > "$work/alsa_fail_bin" <<'EOF'
#!/usr/bin/env bash
echo "omatainer: error while loading shared libraries: libasound.so.2: cannot open shared object file" >&2
exit 127
EOF
  chmod 0755 "$work/alsa_fail_bin"
  err_out="$(HOME="$h" XDG_CONFIG_HOME="$h/.config" XDG_DATA_HOME="$h/.local/share" \
    "$FAKE_REPO/scripts/install-omarchy.sh" --bin-only --binary "$work/alsa_fail_bin" 2>&1)" && fail "missing libasound binary should fail"
  grep -Fq "missing ALSA runtime library" <<< "$err_out" || fail "missing ALSA hint: $err_out"
  [[ "$(sha256sum "$h/.local/bin/omatainer" | awk '{print $1}')" == "$old_hash" ]] || fail "alsa failure mutated existing binary"

  cat > "$work/loader_fail_bin" <<'EOF'
#!/usr/bin/env bash
echo "omatainer: cannot execute: required file not found" >&2
exit 127
EOF
  chmod 0755 "$work/loader_fail_bin"
  err_out="$(HOME="$h" XDG_CONFIG_HOME="$h/.config" XDG_DATA_HOME="$h/.local/share" \
    "$FAKE_REPO/scripts/install-omarchy.sh" --bin-only --binary "$work/loader_fail_bin" 2>&1)" && fail "missing loader binary should fail"
  grep -Fq "dynamic loader" <<< "$err_out" || fail "missing dynamic loader hint: $err_out"
  [[ "$(sha256sum "$h/.local/bin/omatainer" | awk '{print $1}')" == "$old_hash" ]] || fail "loader failure mutated existing binary"

  cat > "$work/bogus_bin" <<'EOF'
#!/usr/bin/env bash
echo "not-omatainer 9.9.9"
exit 0
EOF
  chmod 0755 "$work/bogus_bin"
  if HOME="$h" XDG_CONFIG_HOME="$h/.config" XDG_DATA_HOME="$h/.local/share" \
    "$FAKE_REPO/scripts/install-omarchy.sh" --bin-only --binary "$work/bogus_bin" >/dev/null 2>&1; then
    fail "exit-0 bogus --version binary should fail smoke test"
  fi
  [[ "$(sha256sum "$h/.local/bin/omatainer" | awk '{print $1}')" == "$old_hash" ]] || fail "bogus binary mutated existing binary"
  assert_no_leftovers "$h"
  pass "--binary edge cases + pre-commit smoke test (glibc hint, bogus stdout, existing binary preserved)"
}

# Build one shared valid release dist dir using the real scripts/package-release.sh!
DIST_DIR="$SANDBOX_ROOT/dist_valid"
mkdir -p "$DIST_DIR"
THIRD_PARTY_STUB="$SANDBOX_ROOT/THIRD_PARTY_LICENSES.txt"
printf 'Omatainer Third-Party Licenses Test Fixture\n' > "$THIRD_PARTY_STUB"
VALID_TARBALL="$(bash "$PACKAGER" --third-party-licenses "$THIRD_PARTY_STUB" "v0.1.2" "x86_64-unknown-linux-gnu" "$STUB_BIN_ELF" "$DIST_DIR")"
VALID_TARBALL_NAME="$(basename "$VALID_TARBALL")"
cp "$ROOT_INSTALLER" "$DIST_DIR/install.sh"
(cd "$DIST_DIR" && LC_ALL=C sha256sum "$VALID_TARBALL_NAME" install.sh > SHA256SUMS)

test_unpacked_tarball_install() {
  local unpack="$SANDBOX_ROOT/unpacked_test"
  local h1="$unpack/home1"
  local h2="$unpack/home2"
  mkdir -p "$unpack/extract" "$h1" "$h2"
  tar -xzf "$VALID_TARBALL" -C "$unpack/extract"
  local pkg_dir="$unpack/extract/omatainer-v0.1.2-x86_64-unknown-linux-gnu"

  # Run ./install.sh --dry-run and real install from a DIFFERENT CWD (/tmp), no cargo/python3
  (cd /tmp && HOME="$h1" XDG_CONFIG_HOME="$h1/.config" XDG_DATA_HOME="$h1/.local/share" \
    PATH="$NO_PY_BIN" "$pkg_dir/install.sh" --bin-only --dry-run >/dev/null)
  [[ ! -e "$h1/.local/bin/omatainer" ]] || fail "unpacked --dry-run mutated HOME"

  (cd /tmp && HOME="$h1" XDG_CONFIG_HOME="$h1/.config" XDG_DATA_HOME="$h1/.local/share" \
    PATH="$NO_PY_BIN" "$pkg_dir/install.sh" --bin-only >/dev/null 2>&1)
  [[ "$("$h1/.local/bin/omatainer" --version)" == "omatainer 0.1.2" ]] || fail "unpacked ./install.sh failed"
  assert_no_leftovers "$h1"

  # Run ./scripts/install-omarchy.sh directly from unpacked dir without flags/cargo
  (cd /tmp && HOME="$h2" XDG_CONFIG_HOME="$h2/.config" XDG_DATA_HOME="$h2/.local/share" \
    PATH="$NO_PY_BIN" "$pkg_dir/scripts/install-omarchy.sh" --bin-only >/dev/null 2>&1)
  [[ "$("$h2/.local/bin/omatainer" --version)" == "omatainer 0.1.2" ]] || fail "unpacked ./scripts/install-omarchy.sh failed"
  assert_no_leftovers "$h2"

  # Reject symlinked bundled binary inside unpacked dir
  mv "$pkg_dir/omatainer" "$pkg_dir/omatainer.real"
  ln -s "$pkg_dir/omatainer.real" "$pkg_dir/omatainer"
  if HOME="$h2" PATH="$NO_PY_BIN" "$pkg_dir/scripts/install-omarchy.sh" --bin-only >/dev/null 2>&1; then
    fail "symlinked bundled binary should be rejected"
  fi
  pass "scripts/package-release.sh + CWD-independent unpacked tarball install + symlink rejection"
}

test_install_sh_cli_and_piped() {
  local out
  out="$(bash -s -- --help < "$ROOT_INSTALLER")"
  grep -Fq -- "--bin-only" <<< "$out" || fail "piped --help missing --bin-only"
  grep -Fq -- "--from-dir" <<< "$out" || fail "piped --help missing --from-dir"

  # Conflicting flags & missing values
  for bad_args in \
    "--unknown-flag" \
    "--version" \
    "--from-dir" \
    "--from-source --version v0.1.2" \
    "--from-source --from-dir $DIST_DIR" \
    "--from-dir $DIST_DIR --version v0.1.2"; do
    # shellcheck disable=SC2086
    if bash "$ROOT_INSTALLER" $bad_args >/dev/null 2>&1; then
      fail "install.sh should reject args: $bad_args"
    fi
  done
  if bash "$ROOT_INSTALLER" --version --bin-only >/dev/null 2>&1; then fail "--version --bin-only should fail"; fi
  if bash "$ROOT_INSTALLER" --version= >/dev/null 2>&1; then fail "empty --version= should fail"; fi
  if bash "$ROOT_INSTALLER" --from-dir= >/dev/null 2>&1; then fail "empty --from-dir= should fail"; fi
  if OMATAINER_VERSION=v0.1.2 bash "$ROOT_INSTALLER" --from-dir "$DIST_DIR" --dry-run >/dev/null 2>&1; then
    fail "OMATAINER_VERSION + --from-dir should fail"
  fi

  # Online --dry-run (default, --version=, and OMATAINER_VERSION) with stub curl on PATH (zero network/HOME mutations)
  local dry_dl_bin="$SANDBOX_ROOT/dry_dl_bin"
  mkdir -p "$dry_dl_bin"
  cp -a "$NO_PY_BIN"/* "$dry_dl_bin/"
  printf '#!/usr/bin/env bash\necho "curl should not run during --dry-run" >&2; exit 99\n' > "$dry_dl_bin/curl"
  chmod +x "$dry_dl_bin/curl"
  local online_dry=""
  online_dry="$(PATH="$dry_dl_bin" bash "$ROOT_INSTALLER" --dry-run)"
  grep -Fq "dry-run: would resolve release tag (latest)" <<< "$online_dry" || fail "online --dry-run missing latest preview"
  online_dry="$(PATH="$dry_dl_bin" bash "$ROOT_INSTALLER" --version=v0.1.2 --dry-run)"
  grep -Fq "releases/download/v0.1.2/SHA256SUMS" <<< "$online_dry" || fail "--version= --dry-run missing tag URL"
  online_dry="$(OMATAINER_VERSION=v0.1.2 PATH="$dry_dl_bin" bash "$ROOT_INSTALLER" --dry-run)"
  grep -Fq "releases/download/v0.1.2/SHA256SUMS" <<< "$online_dry" || fail "OMATAINER_VERSION --dry-run missing tag URL"

  # Dangerous --version inputs
  local v
  for v in "../v0.1.2" "v0.1.2/../../evil" "v0.1.2?x=1" "v0.1.2;id" "v0.1.2-.." "v01.2.3" "0.1.2" ""; do
    if bash "$ROOT_INSTALLER" --version "$v" --dry-run >/dev/null 2>&1; then
      fail "dangerous --version '$v' should be rejected"
    fi
  done

  # --from-source inside fake source checkout (--dry-run + --bin-only)
  local src_repo="$SANDBOX_ROOT/src_checkout"
  make_fake_repo "$src_repo"
  printf '[package]\nname = "omatainer"\nversion = "0.1.2"\n' > "$src_repo/Cargo.toml"
  local src_bin="$SANDBOX_ROOT/src_stub_bin"
  make_allowlist_bin "$src_bin" bash dirname basename pwd id getent grep mktemp mkdir cp chmod mv rm stat readlink tr cut find
  for tool in cargo cc pkg-config; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "$src_bin/$tool"
    chmod +x "$src_bin/$tool"
  done
  local src_out
  mkdir -p "$SANDBOX_ROOT/home_src_dry"
  src_out="$(HOME="$SANDBOX_ROOT/home_src_dry" PATH="$src_bin" \
    bash "$src_repo/install.sh" --from-source --bin-only --dry-run)"
  grep -Fq "would run cargo build --release" <<< "$src_out" || fail "--from-source --dry-run did not delegate"

  # --from-source outside checkout (piped stdin) fails cleanly with git clone hint
  local no_src_err=""
  no_src_err="$(bash -s -- --from-source < "$ROOT_INSTALLER" 2>&1)" && fail "piped --from-source should fail"
  grep -Fq "git clone" <<< "$no_src_err" || fail "missing git clone hint on --from-source outside repo"
  grep -Fq "./scripts/install-omarchy.sh" <<< "$no_src_err" || fail "missing install-omarchy.sh hint on --from-source"
  if grep -Fq -- "--bin-only" <<< "$no_src_err"; then
    fail "piped --from-source without --bin-only unexpectedly included --bin-only hint: $no_src_err"
  fi
  local no_src_bin_err=""
  no_src_bin_err="$(bash -s -- --from-source --bin-only < "$ROOT_INSTALLER" 2>&1)" && fail "piped --from-source --bin-only should fail"
  grep -Fq -- "./scripts/install-omarchy.sh --bin-only" <<< "$no_src_bin_err" || fail "missing --bin-only hint on --from-source --bin-only"

  # Piped stdin + --from-dir + --bin-only (verifies BASH_SOURCE safe under set -u + read-only --from-dir)
  local h_pipe="$SANDBOX_ROOT/home_piped"
  mkdir -p "$h_pipe"
  HOME="$h_pipe" XDG_CONFIG_HOME="$h_pipe/.config" XDG_DATA_HOME="$h_pipe/.local/share" \
    PATH="$NO_PY_BIN" bash -s -- --from-dir "$DIST_DIR" --bin-only < "$ROOT_INSTALLER" >/dev/null 2>&1
  [[ "$("$h_pipe/.local/bin/omatainer" --version)" == "omatainer 0.1.2" ]] || fail "piped --from-dir install failed"
  [[ -f "$VALID_TARBALL" ]] || fail "--from-dir deleted caller's tarball"
  assert_no_leftovers "$h_pipe"

  # --from-dir --dry-run zero mutations
  local h_fdry="$SANDBOX_ROOT/home_fdry"
  mkdir -p "$h_fdry"
  HOME="$h_fdry" PATH="$NO_PY_BIN" bash "$ROOT_INSTALLER" --from-dir "$DIST_DIR" --dry-run >/dev/null
  [[ ! -e "$h_fdry/.local/bin/omatainer" ]] || fail "--from-dir --dry-run mutated HOME"

  # --from-dir full Omarchy install
  local h_foma="$SANDBOX_ROOT/home_foma"
  seed_omarchy_home "$h_foma"
  HOME="$h_foma" XDG_CONFIG_HOME="$h_foma/.config" XDG_DATA_HOME="$h_foma/.local/share" \
    HYPRLAND_INSTANCE_SIGNATURE="test" PATH="$STUB_OK:$PATH" \
    bash "$ROOT_INSTALLER" --from-dir "$DIST_DIR" >/dev/null 2>&1
  [[ "$("$h_foma/.local/bin/omatainer" --version)" == "omatainer 0.1.2" ]] || fail "--from-dir Omarchy install failed"
  [[ -f "$h_foma/.config/omarchy/plugins/omatainer/manifest.json" ]] || fail "--from-dir Omarchy plugin missing"
  assert_no_leftovers "$h_foma"

  # --from-dir rejects symlinks inside dir or symlinked dir itself
  local sym_dir="$SANDBOX_ROOT/dist_with_sym"
  mkdir -p "$sym_dir"
  ln -s "$VALID_TARBALL" "$sym_dir/$VALID_TARBALL_NAME"
  cp "$DIST_DIR/SHA256SUMS" "$sym_dir/SHA256SUMS"
  if HOME="$h_fdry" bash "$ROOT_INSTALLER" --from-dir "$sym_dir" --bin-only >/dev/null 2>&1; then
    fail "--from-dir with symlink inside should fail"
  fi
  ln -s "$DIST_DIR" "$SANDBOX_ROOT/dist_symlink"
  if HOME="$h_fdry" bash "$ROOT_INSTALLER" --from-dir "$SANDBOX_ROOT/dist_symlink" --bin-only >/dev/null 2>&1; then
    fail "symlinked --from-dir should fail"
  fi

  # POSIX dash check (if dash is installed)
  if command -v dash >/dev/null 2>&1; then
    local dash_err=""
    dash_err="$(dash "$ROOT_INSTALLER" 2>&1)" && fail "dash should fail cleanly"
    grep -Fq "requires bash" <<< "$dash_err" || fail "dash did not print clear bash-required message: $dash_err"
  fi
  pass "install.sh CLI flags, dangerous --version, --from-source, piped bash -s, --from-dir read-only/symlinks"
}

test_sha256sums_edge_cases() {
  local work="$SANDBOX_ROOT/sums_cases"
  local h="$work/home"
  mkdir -p "$work" "$h"
  local good_hash
  good_hash="$(sha256sum "$VALID_TARBALL" | awk '{print $1}')"

  # 1. Missing SHA256SUMS
  mkdir -p "$work/no_sums"
  cp "$VALID_TARBALL" "$work/no_sums/"
  if HOME="$h" bash "$ROOT_INSTALLER" --from-dir "$work/no_sums" --bin-only >/dev/null 2>&1; then
    fail "missing SHA256SUMS should fail"
  fi

  # 2. Empty / missing target entry
  mkdir -p "$work/empty_sums"
  cp "$VALID_TARBALL" "$work/empty_sums/"
  printf '%s  install.sh\n' "$good_hash" > "$work/empty_sums/SHA256SUMS"
  if HOME="$h" bash "$ROOT_INSTALLER" --from-dir "$work/empty_sums" --bin-only >/dev/null 2>&1; then
    fail "SHA256SUMS missing tarball entry should fail"
  fi

  # 3. Corrupted tarball / hash mismatch
  mkdir -p "$work/bad_hash"
  cp "$VALID_TARBALL" "$work/bad_hash/"
  printf '0000000000000000000000000000000000000000000000000000000000000000  %s\n' "$VALID_TARBALL_NAME" > "$work/bad_hash/SHA256SUMS"
  if HOME="$h" bash "$ROOT_INSTALLER" --from-dir "$work/bad_hash" --bin-only >/dev/null 2>&1; then
    fail "SHA-256 mismatch should fail"
  fi

  # 4. Malformed line (non-64-hex)
  mkdir -p "$work/malformed"
  cp "$VALID_TARBALL" "$work/malformed/"
  printf 'notahash  %s\n' "$VALID_TARBALL_NAME" > "$work/malformed/SHA256SUMS"
  if HOME="$h" bash "$ROOT_INSTALLER" --from-dir "$work/malformed" --bin-only >/dev/null 2>&1; then
    fail "malformed SHA256SUMS line should fail"
  fi

  # 5. Duplicate matching entries
  mkdir -p "$work/dup"
  cp "$VALID_TARBALL" "$work/dup/"
  printf '%s  %s\n%s  %s\n' "$good_hash" "$VALID_TARBALL_NAME" "$good_hash" "$VALID_TARBALL_NAME" > "$work/dup/SHA256SUMS"
  if HOME="$h" bash "$ROOT_INSTALLER" --from-dir "$work/dup" --bin-only >/dev/null 2>&1; then
    fail "duplicate SHA256SUMS entries should fail"
  fi

  # 6. Substring collisions (evil-omatainer-... and .bak)
  mkdir -p "$work/substr"
  cp "$VALID_TARBALL" "$work/substr/"
  printf '%s  evil-%s\n%s  %s.bak\n' "$good_hash" "$VALID_TARBALL_NAME" "$good_hash" "$VALID_TARBALL_NAME" > "$work/substr/SHA256SUMS"
  if HOME="$h" bash "$ROOT_INSTALLER" --from-dir "$work/substr" --bin-only >/dev/null 2>&1; then
    fail "substring collision SHA256SUMS should fail"
  fi

  # 7. Valid CRLF + binary-mode '*filename' + extra install.sh entry succeeds
  mkdir -p "$work/crlf"
  cp "$VALID_TARBALL" "$work/crlf/"
  printf '%s *%s\r\n%s  install.sh\r\n' "$good_hash" "$VALID_TARBALL_NAME" "$good_hash" > "$work/crlf/SHA256SUMS"
  HOME="$h" XDG_CONFIG_HOME="$h/.config" XDG_DATA_HOME="$h/.local/share" \
    PATH="$NO_PY_BIN" bash "$ROOT_INSTALLER" --from-dir "$work/crlf" --bin-only >/dev/null 2>&1
  [[ "$("$h/.local/bin/omatainer" --version)" == "omatainer 0.1.2" ]] || fail "CRLF/*filename SHA256SUMS should succeed"

  # 7b. Oversized SHA256SUMS (> 65536 bytes) rejected fail-closed
  mkdir -p "$work/oversized"
  cp "$VALID_TARBALL" "$work/oversized/"
  python3 -c 'import sys; sys.stdout.write((sys.argv[1] + "  " + sys.argv[2] + "\n") * 700)' "$good_hash" "$VALID_TARBALL_NAME" > "$work/oversized/SHA256SUMS"
  if HOME="$h" bash "$ROOT_INSTALLER" --from-dir "$work/oversized" --bin-only >/dev/null 2>&1; then
    fail "oversized SHA256SUMS should fail closed"
  fi

  # 8. shasum -a 256 fallback (no sha256sum) AND hard fail when neither exists
  local shasum_bin="$work/shasum_only_bin"
  local real_sha256sum
  real_sha256sum="$(command -v sha256sum)"
  make_allowlist_bin "$shasum_bin" bash dirname basename pwd id getent grep mktemp mkdir cp chmod mv rm rmdir stat readlink tr cut find awk sed tar gzip cmp uname wc head tail
  cat > "$shasum_bin/shasum" <<EOF
#!/usr/bin/env bash
if [[ "\${1:-}" == "-a" && "\${2:-}" == "256" ]]; then
  exec "$real_sha256sum"
fi
exit 1
EOF
  chmod +x "$shasum_bin/shasum"
  local h2="$work/home_shasum"
  mkdir -p "$h2"
  HOME="$h2" XDG_CONFIG_HOME="$h2/.config" XDG_DATA_HOME="$h2/.local/share" \
    PATH="$shasum_bin" bash "$ROOT_INSTALLER" --from-dir "$DIST_DIR" --bin-only >/dev/null 2>&1
  [[ -x "$h2/.local/bin/omatainer" ]] || fail "shasum fallback failed"

  rm -f "$shasum_bin/shasum"
  if HOME="$h2" PATH="$shasum_bin" bash "$ROOT_INSTALLER" --from-dir "$DIST_DIR" --bin-only >/dev/null 2>&1; then
    fail "missing both sha256sum and shasum should fail closed"
  fi
  assert_no_leftovers "$h"
  assert_no_leftovers "$h2"
  pass "SHA256SUMS edge cases (missing, mismatch, malformed, dupes, substring, CRLF/*, shasum fallback, no-hasher)"
}

test_tarball_security() {
  local work="$SANDBOX_ROOT/tar_sec"
  local h="$work/home"
  local outside="$work/outside_target"
  mkdir -p "$work" "$h" "$outside"

  # Craft malicious archives in Python with VALID SHA256SUMS so tar validation is exercised directly!
  python3 - "$work" "$outside" "$VALID_TARBALL_NAME" <<'PY'
import hashlib, io, sys, tarfile
from pathlib import Path

work = Path(sys.argv[1])
outside = sys.argv[2]
tb_name = sys.argv[3]
stem = tb_name[:-len(".tar.gz")]

def write_case(case_name, builder):
    cdir = work / case_name
    cdir.mkdir(parents=True, exist_ok=True)
    tb = cdir / tb_name
    builder(tb)
    digest = hashlib.sha256(tb.read_bytes()).hexdigest()
    (cdir / "SHA256SUMS").write_text(f"{digest}  {tb_name}\n")

def add_file(tf, name, data=b"x", mode=0o644):
    ti = tarfile.TarInfo(name)
    ti.size = len(data)
    ti.mode = mode
    tf.addfile(ti, io.BytesIO(data))

# 1. Symlinked file
def c_symlink(tb):
    with tarfile.open(tb, "w:gz") as tf:
        ti = tarfile.TarInfo(f"{stem}/omatainer")
        ti.type = tarfile.SYMTYPE
        ti.linkname = "/etc/passwd"
        tf.addfile(ti)

# 2. Directory symlink escape
def c_dir_symlink(tb):
    with tarfile.open(tb, "w:gz") as tf:
        ti = tarfile.TarInfo(f"{stem}/escape")
        ti.type = tarfile.SYMTYPE
        ti.linkname = outside
        tf.addfile(ti)
        add_file(tf, f"{stem}/escape/pwned", b"pwn")

# 3. Hardlink
def c_hardlink(tb):
    with tarfile.open(tb, "w:gz") as tf:
        add_file(tf, f"{stem}/omatainer", b"bin", 0o755)
        ti = tarfile.TarInfo(f"{stem}/hl")
        ti.type = tarfile.LNKTYPE
        ti.linkname = f"{stem}/omatainer"
        tf.addfile(ti)

# 4. Absolute path
def c_abs(tb):
    with tarfile.open(tb, "w:gz") as tf:
        add_file(tf, "/tmp/omatainer_abs_evil", b"evil")

# 5. Mid-path traversal
def c_trav(tb):
    with tarfile.open(tb, "w:gz") as tf:
        add_file(tf, f"{stem}/../../evil", b"evil")

# 6. Duplicate member paths
def c_dup(tb):
    with tarfile.open(tb, "w:gz") as tf:
        add_file(tf, f"{stem}/omatainer", b"first", 0o755)
        add_file(tf, f"{stem}/omatainer", b"second", 0o755)

# 7. Corrupt non-gzip archive
def c_corrupt(tb):
    tb.write_bytes(b"not a gzip archive at all\n")

# 8. Incomplete tarball (missing binary & installer)
def c_incomplete(tb):
    with tarfile.open(tb, "w:gz") as tf:
        add_file(tf, f"{stem}/README.md", b"hello")

# 9. Setuid bit
def c_setuid(tb):
    with tarfile.open(tb, "w:gz") as tf:
        add_file(tf, f"{stem}/omatainer", b"bin", 0o4755)

# 10. Unexpected top-level root dir
def c_wrong_root(tb):
    with tarfile.open(tb, "w:gz") as tf:
        add_file(tf, "wrong-root/omatainer", b"bin", 0o755)

# 11. Mid-path /./ duplicate bypass attempt
def c_dot_dup(tb):
    with tarfile.open(tb, "w:gz") as tf:
        add_file(tf, f"{stem}/omatainer", b"first", 0o755)
        add_file(tf, f"{stem}/./omatainer", b"second", 0o755)

for name, fn in [
    ("symlink", c_symlink),
    ("dir_symlink", c_dir_symlink),
    ("hardlink", c_hardlink),
    ("abs_path", c_abs),
    ("traversal", c_trav),
    ("duplicate", c_dup),
    ("corrupt", c_corrupt),
    ("incomplete", c_incomplete),
    ("setuid", c_setuid),
    ("wrong_root", c_wrong_root),
    ("dot_dup", c_dot_dup),
]:
    write_case(name, fn)
PY

  local cname
  for cname in symlink dir_symlink hardlink abs_path traversal duplicate corrupt incomplete setuid wrong_root dot_dup; do
    if HOME="$h" XDG_CONFIG_HOME="$h/.config" XDG_DATA_HOME="$h/.local/share" \
      PATH="$NO_PY_BIN" bash "$ROOT_INSTALLER" --from-dir "$work/$cname" --bin-only >/dev/null 2>&1; then
      fail "malicious/invalid tarball case '$cname' was NOT rejected"
    fi
    [[ ! -e "$outside/pwned" ]] || fail "dir_symlink case wrote outside sandbox!"
    [[ ! -e "$h/.local/bin/omatainer" ]] || fail "case '$cname' mutated HOME"
    assert_no_leftovers "$h"
  done
  pass "tarball security (symlink, dir-symlink escape, hardlink, abs path, traversal, duplicate, corrupt, incomplete)"
}

test_downloader_stubs_and_signals() {
  local work="$SANDBOX_ROOT/dl_tests"
  local base_bin="$work/base_bin"
  mkdir -p "$work" "$base_bin"
  make_allowlist_bin "$base_bin" bash dirname basename pwd id getent grep mktemp mkdir cp chmod mv rm rmdir stat readlink tr cut find awk sed tar gzip sha256sum cmp uname wc head tail sleep kill

  # 1. Stub curl: default latest + explicit --version + logged URLs + version mismatch
  local curl_bin="$work/curl_bin"
  local curl_log="$work/curl.log"
  mkdir -p "$curl_bin"
  cp -a "$base_bin"/* "$curl_bin/"
  cat > "$curl_bin/curl" <<EOF
#!/usr/bin/env bash
out_file=""
write_out=""
url=""
proto=""
proto_redir=""
tlsv12=0
max_fs=""
while [[ \$# -gt 0 ]]; do
  case "\$1" in
    -o) out_file="\$2"; shift 2 ;;
    -w) write_out="\$2"; shift 2 ;;
    --proto) proto="\$2"; shift 2 ;;
    --proto-redir) proto_redir="\$2"; shift 2 ;;
    --tlsv1.2) tlsv12=1; shift ;;
    --max-filesize) max_fs="\$2"; shift 2 ;;
    --max-redirs|--connect-timeout|--max-time|--speed-limit|--speed-time|--retry|--retry-delay) shift 2 ;;
    --) shift; url="\$1"; break ;;
    -*) shift ;;
    *) url="\$1"; shift ;;
  esac
done
if [[ "\$proto" != "=https" || "\$proto_redir" != "=https" || "\$tlsv12" -ne 1 ]]; then
  echo "curl stub error: missing HTTPS/TLSv1.2 flags (proto=\$proto proto_redir=\$proto_redir tlsv12=\$tlsv12)" >&2
  exit 97
fi
if [[ "\$url" == */SHA256SUMS && -z "\$max_fs" ]]; then
  echo "curl stub error: missing --max-filesize on SHA256SUMS" >&2
  exit 96
fi
echo "\$url" >> "$curl_log"
if [[ -n "\${STUB_CURL_READY:-}" ]]; then
  : > "\$STUB_CURL_READY"
  exec sleep 5
fi
if [[ "\${STUB_CURL_FAIL_ON:-}" != "" && "\$url" == *"\$STUB_CURL_FAIL_ON"* ]]; then
  if [[ -n "\$out_file" ]]; then printf 'partial' > "\$out_file"; fi
  echo "simulated 404" >&2
  exit 22
fi
if [[ "\$url" == */releases/latest ]]; then
  printf 'https://github.com/michaelmonetized/omatainer/releases/tag/v0.1.2'
  exit 0
fi
if [[ "\$url" == */SHA256SUMS ]]; then
  if [[ -n "\${STUB_SUMS_OVERRIDE:-}" ]]; then
    cp "\$STUB_SUMS_OVERRIDE" "\$out_file"
  else
    cp "$DIST_DIR/SHA256SUMS" "\$out_file"
  fi
  exit 0
fi
if [[ "\$url" == */$VALID_TARBALL_NAME ]]; then
  cp "$VALID_TARBALL" "\$out_file"
  exit 0
fi
exit 22
EOF
  chmod +x "$curl_bin/curl"

  local h_c1="$work/home_curl_latest"
  local h_c2="$work/home_curl_ver"
  mkdir -p "$h_c1" "$h_c2"
  HOME="$h_c1" XDG_CONFIG_HOME="$h_c1/.config" XDG_DATA_HOME="$h_c1/.local/share" \
    PATH="$curl_bin" bash "$ROOT_INSTALLER" --bin-only >/dev/null 2>&1
  [[ "$("$h_c1/.local/bin/omatainer" --version)" == "omatainer 0.1.2" ]] || fail "stub curl latest failed"
  grep -Fq "/releases/latest" "$curl_log" || fail "curl did not resolve /releases/latest"
  grep -Fq "/releases/download/v0.1.2/SHA256SUMS" "$curl_log" || fail "curl did not fetch pinned SHA256SUMS"
  grep -Fq "/releases/download/v0.1.2/$VALID_TARBALL_NAME" "$curl_log" || fail "curl did not fetch pinned tarball"
  assert_no_leftovers "$h_c1"

  : > "$curl_log"
  HOME="$h_c2" XDG_CONFIG_HOME="$h_c2/.config" XDG_DATA_HOME="$h_c2/.local/share" \
    PATH="$curl_bin" bash "$ROOT_INSTALLER" --version v0.1.2 --bin-only >/dev/null 2>&1
  ! grep -Fq "/releases/latest" "$curl_log" || fail "--version should not hit /releases/latest"
  assert_no_leftovers "$h_c2"

  # Fail on SHA256SUMS and fail on tarball after partial write -> zero leftovers
  local h_cfail="$work/home_curl_fail"
  mkdir -p "$h_cfail"
  if STUB_CURL_FAIL_ON="SHA256SUMS" HOME="$h_cfail" PATH="$curl_bin" bash "$ROOT_INSTALLER" --version v0.1.2 --bin-only >/dev/null 2>&1; then
    fail "SHA256SUMS fetch failure should fail"
  fi
  assert_no_leftovers "$h_cfail"
  if STUB_CURL_FAIL_ON="$VALID_TARBALL_NAME" HOME="$h_cfail" PATH="$curl_bin" bash "$ROOT_INSTALLER" --version v0.1.2 --bin-only >/dev/null 2>&1; then
    fail "tarball fetch failure should fail"
  fi
  [[ ! -e "$h_cfail/.local/bin/omatainer" ]] || fail "failed download mutated HOME"
  assert_no_leftovers "$h_cfail"

  # Tag downgrade mismatch inside SHA256SUMS when --version v0.1.3 requested
  if HOME="$h_cfail" PATH="$curl_bin" bash "$ROOT_INSTALLER" --version v0.1.3 --bin-only >/dev/null 2>&1; then
    fail "version mismatch in SHA256SUMS should fail closed"
  fi
  assert_no_leftovers "$h_cfail"

  # SIGTERM during install.sh download cleans TMPDIR immediately with exit 143
  local dl_ready="$work/dl_ready"
  STUB_CURL_READY="$dl_ready" HOME="$h_cfail" PATH="$curl_bin" \
    bash "$ROOT_INSTALLER" --version v0.1.2 --bin-only >/dev/null 2>&1 &
  local dl_pid=$!
  PIDS_TO_REAP+=("$dl_pid")
  for _ in $(seq 1 100); do
    [[ -f "$dl_ready" ]] && break
    sleep 0.05
  done
  [[ -f "$dl_ready" ]] || fail "SIGTERM download test never reached curl"
  local dl_t0="$SECONDS"
  kill -TERM "$dl_pid" 2>/dev/null || true
  local dl_rc=0
  wait "$dl_pid" || dl_rc=$?
  untrack_pid "$dl_pid"
  [[ "$dl_rc" -eq 143 ]] || fail "SIGTERM install.sh download should exit 143, got $dl_rc"
  (( SECONDS - dl_t0 < 4 )) || fail "SIGTERM install.sh download stalled"
  assert_no_leftovers "$h_cfail"

  # SIGTERM during default install.sh (resolve_latest_tag, no --version) exits 143 immediately
  local latest_ready="$work/latest_ready"
  STUB_CURL_READY="$latest_ready" HOME="$h_cfail" PATH="$curl_bin" \
    bash "$ROOT_INSTALLER" --bin-only >/dev/null 2>&1 &
  local latest_pid=$!
  PIDS_TO_REAP+=("$latest_pid")
  for _ in $(seq 1 100); do
    [[ -f "$latest_ready" ]] && break
    sleep 0.05
  done
  [[ -f "$latest_ready" ]] || fail "SIGTERM latest-tag test never reached curl"
  local latest_t0="$SECONDS"
  kill -TERM "$latest_pid" 2>/dev/null || true
  local latest_rc=0
  wait "$latest_pid" || latest_rc=$?
  untrack_pid "$latest_pid"
  [[ "$latest_rc" -eq 143 ]] || fail "SIGTERM install.sh resolve_latest_tag should exit 143, got $latest_rc"
  (( SECONDS - latest_t0 < 4 )) || fail "SIGTERM install.sh resolve_latest_tag stalled"
  assert_no_leftovers "$h_cfail"

  # 2. Stub wget (NO curl): tests 302 relative & case-insensitive HTTPS redirect AND rejects HTTP downgrade
  local wget_bin="$work/wget_bin"
  mkdir -p "$wget_bin"
  cp -a "$base_bin"/* "$wget_bin/"
  cat > "$wget_bin/wget" <<EOF
#!/usr/bin/env bash
out_file=""
url=""
max_redir_zero=0
tls12=0
while [[ \$# -gt 0 ]]; do
  case "\$1" in
    -O) out_file="\$2"; shift 2 ;;
    --max-redirect=0) max_redir_zero=1; shift ;;
    --secure-protocol=TLSv1_2) tls12=1; shift ;;
    --) shift; url="\$1"; break ;;
    -*) shift ;;
    *) url="\$1"; shift ;;
  esac
done
if [[ "\$max_redir_zero" -ne 1 || "\$tls12" -ne 1 ]]; then
  echo "wget stub error: missing --max-redirect=0 or --secure-protocol=TLSv1_2" >&2
  exit 95
fi
if [[ "\${STUB_WGET_READY:-}" != "" ]]; then
  : > "\$STUB_WGET_READY"
  exec sleep 5
fi
if [[ "\${STUB_WGET_DOWNGRADE:-0}" == "1" ]]; then
  printf '  HTTP/1.1 302 Found\r\n  location: http://insecure.example.com/evil.tar.gz\r\n' >&2
  exit 8
fi
if [[ "\$url" == */releases/latest ]]; then
  printf '  HTTP/2 302 \r\n  location: /michaelmonetized/omatainer/releases/tag/v0.1.2\r\n' >&2
  exit 8
fi
if [[ "\$url" == */SHA256SUMS ]]; then
  printf '  HTTP/1.1 302 Found\r\n  Location: https://cdn.example.com/sums\r\n' >&2
  exit 8
fi
if [[ "\$url" == "https://cdn.example.com/sums" ]]; then
  printf '  HTTP/1.1 200 OK\r\n' >&2
  cp "$DIST_DIR/SHA256SUMS" "\$out_file"
  exit 0
fi
if [[ "\$url" == */$VALID_TARBALL_NAME ]]; then
  printf '  HTTP/1.1 200 OK\r\n' >&2
  cp "$VALID_TARBALL" "\$out_file"
  exit 0
fi
printf '  HTTP/1.1 404 Not Found\r\n' >&2
exit 8
EOF
  chmod +x "$wget_bin/wget"

  local h_w="$work/home_wget"
  mkdir -p "$h_w"
  HOME="$h_w" XDG_CONFIG_HOME="$h_w/.config" XDG_DATA_HOME="$h_w/.local/share" \
    PATH="$wget_bin" bash "$ROOT_INSTALLER" --bin-only >/dev/null 2>&1
  [[ "$("$h_w/.local/bin/omatainer" --version)" == "omatainer 0.1.2" ]] || fail "wget fallback failed"
  assert_no_leftovers "$h_w"

  local h_wd="$work/home_wget_down"
  mkdir -p "$h_wd"
  if STUB_WGET_DOWNGRADE=1 HOME="$h_wd" PATH="$wget_bin" bash "$ROOT_INSTALLER" --version v0.1.2 --bin-only >/dev/null 2>&1; then
    fail "wget HTTPS->HTTP redirect downgrade MUST fail closed"
  fi
  assert_no_leftovers "$h_wd"

  # SIGTERM during wget download exits 143 immediately with zero leftovers
  local wget_ready="$work/wget_ready"
  STUB_WGET_READY="$wget_ready" HOME="$h_wd" PATH="$wget_bin" \
    bash "$ROOT_INSTALLER" --version v0.1.2 --bin-only >/dev/null 2>&1 &
  local wg_pid=$!
  PIDS_TO_REAP+=("$wg_pid")
  for _ in $(seq 1 100); do
    [[ -f "$wget_ready" ]] && break
    sleep 0.05
  done
  [[ -f "$wget_ready" ]] || fail "SIGTERM wget test never reached wget"
  local wg_t0="$SECONDS"
  kill -TERM "$wg_pid" 2>/dev/null || true
  local wg_rc=0
  wait "$wg_pid" || wg_rc=$?
  untrack_pid "$wg_pid"
  [[ "$wg_rc" -eq 143 ]] || fail "SIGTERM install.sh wget should exit 143, got $wg_rc"
  (( SECONDS - wg_t0 < 4 )) || fail "SIGTERM install.sh wget stalled"
  assert_no_leftovers "$h_wd"

  # 3. No downloader (neither curl nor wget)
  if HOME="$h_wd" PATH="$base_bin" bash "$ROOT_INSTALLER" --bin-only >/dev/null 2>&1; then
    fail "missing curl and wget should fail cleanly"
  fi
  assert_no_leftovers "$h_wd"
  pass "offline downloader tests (curl latest/--version/fail/SIGTERM, wget HTTPS redirects + HTTP downgrade block, no-downloader)"
}

test_os_arch_detection() {
  local work="$SANDBOX_ROOT/arch_tests"
  local h="$work/home"
  mkdir -p "$work" "$h"

  local arm_bin="$work/arm_bin"
  mkdir -p "$arm_bin"
  cp -a "$NO_PY_BIN"/* "$arm_bin/"
  rm -f -- "$arm_bin/uname"
  cat > "$arm_bin/uname" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  -s) echo "Linux" ;;
  -m) echo "aarch64" ;;
  *) echo "Linux" ;;
esac
EOF
  chmod +x "$arm_bin/uname"

  local arm_err=""
  arm_err="$(HOME="$h" PATH="$arm_bin" bash "$ROOT_INSTALLER" --from-dir "$DIST_DIR" --bin-only 2>&1)" && fail "aarch64 prebuilt should fail"
  grep -Fq "aarch64" <<< "$arm_err" || fail "aarch64 error missing detected arch"
  grep -Fq "Build from source" <<< "$arm_err" || fail "aarch64 error missing source-build hint"
  assert_no_leftovers "$h"

  # --from-source --dry-run must NOT be blocked on aarch64 (self-contained fixture)
  local src_repo="$work/src_checkout"
  make_fake_repo "$src_repo"
  printf '[package]\nname = "omatainer"\nversion = "0.1.2"\n' > "$src_repo/Cargo.toml"
  for tool in cargo cc pkg-config; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "$arm_bin/$tool"
    chmod +x "$arm_bin/$tool"
  done
  HOME="$h" PATH="$arm_bin" bash "$src_repo/install.sh" --from-source --bin-only --dry-run >/dev/null

  # Non-Linux OS (Darwin) rejected cleanly
  cat > "$arm_bin/uname" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  -s) echo "Darwin" ;;
  -m) echo "x86_64" ;;
  *) echo "Darwin" ;;
esac
EOF
  chmod +x "$arm_bin/uname"
  if HOME="$h" PATH="$arm_bin" bash "$ROOT_INSTALLER" --from-dir "$DIST_DIR" --bin-only >/dev/null 2>&1; then
    fail "Darwin OS should be rejected"
  fi
  assert_no_leftovers "$h"
  pass "OS/arch detection (aarch64 rejected w/ hint, --from-source allowed, Darwin rejected)"
}

test_delegated_rollback() {
  local work="$SANDBOX_ROOT/del_rb"
  local h1="$work/home_plugin_fail"
  local h2="$work/home_reload_fail"
  seed_omarchy_home "$h1"
  seed_omarchy_home "$h2"
  printf 'old-bin-1' > "$h1/.local/bin/omatainer"
  chmod 0755 "$h1/.local/bin/omatainer"
  printf 'old-bin-2' > "$h2/.local/bin/omatainer"
  chmod 0755 "$h2/.local/bin/omatainer"

  local before1 before2 after1 after2
  before1="$(cd "$h1" && find . -type f -exec sha256sum {} + | sort)"
  if HOME="$h1" XDG_CONFIG_HOME="$h1/.config" XDG_DATA_HOME="$h1/.local/share" \
    HYPRLAND_INSTANCE_SIGNATURE="test" PATH="$STUB_BAD_PLUGIN:$PATH" \
    bash "$ROOT_INSTALLER" --from-dir "$DIST_DIR" >/dev/null 2>&1; then
    fail "delegated plugin validate failure should fail"
  fi
  after1="$(cd "$h1" && find . -type f -exec sha256sum {} + | sort)"
  [[ "$before1" == "$after1" ]] || fail "delegated plugin rollback did not restore byte-for-byte"
  assert_no_leftovers "$h1"

  before2="$(cd "$h2" && find . -type f -exec sha256sum {} + | sort)"
  if HOME="$h2" XDG_CONFIG_HOME="$h2/.config" XDG_DATA_HOME="$h2/.local/share" \
    HYPRLAND_INSTANCE_SIGNATURE="test" PATH="$STUB_BAD_RELOAD:$PATH" \
    bash "$ROOT_INSTALLER" --from-dir "$DIST_DIR" >/dev/null 2>&1; then
    fail "delegated hyprctl reload failure should fail"
  fi
  after2="$(cd "$h2" && find . -type f -exec sha256sum {} + | sort)"
  [[ "$before2" == "$after2" ]] || fail "delegated reload rollback did not restore byte-for-byte"
  assert_no_leftovers "$h2"

  # Delegated SIGTERM forwarding (CHILD_PID): interrupt install.sh while child install-omarchy.sh is in hyprctl reload
  local h3="$work/home_sigterm"
  local del_ready="$work/del_ready"
  seed_omarchy_home "$h3"
  printf 'old-bin-3' > "$h3/.local/bin/omatainer"
  chmod 0755 "$h3/.local/bin/omatainer"
  local before3 after3
  before3="$(cd "$h3" && find . -type f -exec sha256sum {} + | sort)"
  READY_FILE="$del_ready" HOME="$h3" XDG_CONFIG_HOME="$h3/.config" XDG_DATA_HOME="$h3/.local/share" \
    HYPRLAND_INSTANCE_SIGNATURE="test" PATH="$STUB_INT:$PATH" \
    bash "$ROOT_INSTALLER" --from-dir "$DIST_DIR" >/dev/null 2>&1 &
  local del_pid=$!
  PIDS_TO_REAP+=("$del_pid")
  for _ in $(seq 1 100); do
    [[ -f "$del_ready" ]] && break
    sleep 0.05
  done
  [[ -f "$del_ready" ]] || fail "delegated SIGTERM test never reached hyprctl reload"
  local del_t0="$SECONDS"
  kill -TERM "$del_pid" 2>/dev/null || true
  local del_rc=0
  wait "$del_pid" || del_rc=$?
  untrack_pid "$del_pid"
  [[ "$del_rc" -eq 143 ]] || fail "interrupted delegated install.sh should exit 143, got $del_rc"
  (( SECONDS - del_t0 < 4 )) || fail "delegated SIGTERM stalled"
  after3="$(cd "$h3" && find . -type f -exec sha256sum {} + | sort)"
  [[ "$before3" == "$after3" ]] || fail "delegated SIGTERM rollback did not restore byte-for-byte"
  assert_no_leftovers "$h3"
  pass "delegated rollback (plugin fail, reload fail, SIGTERM CHILD_PID forwarding + empty TMPDIR)"
}

test_release_helper_scripts() {
  local cargo_ver
  cargo_ver="$(python3 -I -B -c 'import pathlib, tomllib, sys; print(tomllib.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))["package"]["version"])' "$ROOT/Cargo.toml")"
  python3 -I -B "$ROOT/scripts/render-release-notes.py" --self-test >/dev/null
  python3 -I -B "$ROOT/scripts/check-release-integrity.py" --root "$ROOT" --expected-tag "v${cargo_ver}" >/dev/null
  pass "render-release-notes.py self-test + check-release-integrity.py (--expected-tag v${cargo_ver})"
}

assert_no_ansi_file() {
  local f="$1"
  local label="$2"
  [[ -f "$f" && -r "$f" ]] || fail "missing or unreadable file for ANSI check: $label ($f)"
  local rc=0
  LC_ALL=C grep -aFq -e $'\x1b' -- "$f" || rc=$?
  case "$rc" in
    0) fail "raw ANSI escape found in $label" ;;
    1) return 0 ;;
    *) fail "ANSI check grep failed (rc=$rc) on $label ($f)" ;;
  esac
}

test_release_local_cli_and_guards() {
  local rel_script="$ROOT/scripts/release-local.sh"
  bash -n "$rel_script" || fail "release-local.sh failed bash -n syntax check"

  # 1. --help: stdout only, empty stderr, zero ANSI
  local h_out="$SANDBOX_ROOT/rel_help_out.txt"
  local h_err="$SANDBOX_ROOT/rel_help_err.txt"
  bash "$rel_script" --help >"$h_out" 2>"$h_err" || fail "release-local.sh --help exited non-zero"
  grep -Fq -- "--publish" "$h_out" || fail "release-local.sh --help missing --publish"
  grep -Fq -- "--verify-published" "$h_out" || fail "release-local.sh --help missing --verify-published"
  [[ ! -s "$h_err" ]] || fail "release-local.sh --help wrote unexpected stderr: $(cat "$h_err")"
  assert_no_ansi_file "$h_out" "release-local.sh --help stdout"

  # 2. POSIX dash rejection (if dash installed)
  if command -v dash >/dev/null 2>&1; then
    local dash_err=""
    dash_err="$(dash "$rel_script" 2>&1)" && fail "dash should reject release-local.sh"
    grep -Fq "requires bash" <<< "$dash_err" || fail "dash missing requires-bash error"
  fi

  # 3. Negative CLI flags, tags, target, runtime, jobs, network, mutual exclusion, positional args
  local o_f="$SANDBOX_ROOT/rel_neg_out.txt"
  local e_f="$SANDBOX_ROOT/rel_neg_err.txt"
  local -a bad_invocations=(
    "--unknown-flag"
    "unexpected-pos"
    "--tag"
    "--tag="
    "--tag 0.1.2"
    "--tag ../v0.1.2"
    "--tag v01.2.3"
    "--tag v0.1.2;id"
    "--tag v0.1.1"
    "--target"
    "--target="
    "--target aarch64-unknown-linux-gnu"
    "--target bad"
    "--runtime"
    "--runtime="
    "--runtime bogus"
    "--jobs"
    "--jobs="
    "--jobs 0"
    "--jobs -1"
    "--jobs abc"
    "--cache-dir"
    "--cache-dir="
    "--out-dir"
    "--out-dir="
    "--container-network"
    "--container-network="
    "--container-network --bad"
    "--skip-checks --publish"
    "--verify-published --publish"
    "--verify-published --skip-checks"
  )
  local spec
  for spec in "${bad_invocations[@]}"; do
    local -a argv=()
    read -r -a argv <<< "$spec"
    if bash "$rel_script" "${argv[@]}" >"$o_f" 2>"$e_f"; then
      fail "release-local.sh should reject args: $spec"
    fi
    [[ ! -s "$o_f" ]] || fail "release-local.sh wrote stdout on error ($spec): $(cat "$o_f")"
    grep -Fq "error:" "$e_f" || fail "release-local.sh error missing 'error:' prefix ($spec): $(cat "$e_f")"
    assert_no_ansi_file "$e_f" "release-local.sh stderr ($spec)"
  done

  # 4. Path safety: symlinks, /, ///, //root, //tmp, $ROOT, nested overlap
  mkdir -p "$DISK_WORK/real_dir" "$DISK_WORK/ok_cache" "$DISK_WORK/ok_out"
  ln -s "$DISK_WORK/real_dir" "$DISK_WORK/sym_out"
  ln -s "$DISK_WORK/real_dir" "$DISK_WORK/sym_cache"

  assert_rel_rejects() {
    if bash "$rel_script" "$@" >"$o_f" 2>"$e_f"; then
      fail "release-local.sh should reject unsafe paths: $*"
    fi
    [[ ! -s "$o_f" ]] || fail "release-local.sh wrote stdout on unsafe path ($*)"
    grep -Fq "error:" "$e_f" || fail "release-local.sh missing error on unsafe path ($*)"
  }

  assert_rel_rejects --out-dir "$DISK_WORK/sym_out" --cache-dir "$DISK_WORK/ok_cache"
  assert_rel_rejects --cache-dir "$DISK_WORK/sym_cache" --out-dir "$DISK_WORK/ok_out"
  assert_rel_rejects --out-dir "/" --cache-dir "$DISK_WORK/ok_cache"
  assert_rel_rejects --out-dir "///" --cache-dir "$DISK_WORK/ok_cache"
  assert_rel_rejects --out-dir "$ROOT" --cache-dir "$DISK_WORK/ok_cache"
  assert_rel_rejects --out-dir "//${ROOT#/}" --cache-dir "$DISK_WORK/ok_cache"
  assert_rel_rejects --cache-dir "/tmp/omatainer-bad-cache" --out-dir "$DISK_WORK/ok_out"
  assert_rel_rejects --cache-dir "//tmp/omatainer-bad-cache" --out-dir "$DISK_WORK/ok_out"
  assert_rel_rejects --cache-dir "$DISK_WORK/ok_cache" --out-dir "$DISK_WORK/ok_cache"
  assert_rel_rejects --cache-dir "$DISK_WORK/ok_cache" --out-dir "$DISK_WORK/ok_cache/nested"
  assert_rel_rejects --cache-dir "$DISK_WORK/ok_out/nested" --out-dir "$DISK_WORK/ok_out"

  # 5. Runtime auto-detection: podman unavailable -> fallback to docker; neither -> clean error
  local rt_bin="$DISK_WORK/rt_bin"
  make_allowlist_bin "$rt_bin" bash sh uname dirname basename pwd id getent grep awk sed tr cut head tail wc cat mktemp mkdir cp chmod mv rm rmdir stat readlink find tar gzip sha256sum cmp git python3 curl flock file readelf ldd ldconfig df date
  local fake_sysroot="$DISK_WORK/fake_sysroot"
  mkdir -p "$fake_sysroot/bin"
  cat > "$fake_sysroot/bin/rustc" <<EOF
#!/usr/bin/env bash
case "\${1:-}" in
  --print) echo "$fake_sysroot" ;;
  -vV) echo "rustc 1.98.0"; echo "host: x86_64-unknown-linux-gnu" ;;
esac
exit 0
EOF
  cat > "$fake_sysroot/bin/cargo" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "fmt" ]]; then exit 1; fi
if [[ "${1:-}" == "clippy" ]]; then echo "STUB_CLIPPY_REACHED" >&2; exit 77; fi
exit 0
EOF
  chmod 0755 "$fake_sysroot/bin/rustc" "$fake_sysroot/bin/cargo"
  ln -sf "$fake_sysroot/bin/rustc" "$rt_bin/rustc"
  ln -sf "$fake_sysroot/bin/cargo" "$rt_bin/cargo"

  # Both podman and docker missing -> clean error
  if PATH="$rt_bin" bash "$rel_script" --cache-dir "$DISK_WORK/rt_cache1" --out-dir "$DISK_WORK/rt_out1" >"$o_f" 2>"$e_f"; then
    fail "missing both podman and docker should fail"
  fi
  grep -Fq "neither 'podman' nor 'docker' is usable" "$e_f" || fail "missing runtime diagnostic: $(cat "$e_f")"

  # Stub podman fails -> auto falls back to stub docker, then verify --strict-fmt vs default advisory warn
  printf '#!/usr/bin/env bash\nexit 1\n' > "$rt_bin/podman"
  cat > "$rt_bin/docker" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  --version) echo "Docker version 29.0.0" ;;
  info) echo '[]' ;;
esac
exit 0
EOF
  chmod 0755 "$rt_bin/podman" "$rt_bin/docker"

  if PATH="$rt_bin" bash "$rel_script" --strict-fmt --cache-dir "$DISK_WORK/rt_cache2" --out-dir "$DISK_WORK/rt_out2" >"$o_f" 2>"$e_f"; then
    fail "--strict-fmt should fail when cargo fmt --check returns 1"
  fi
  grep -Fq "container runtime: docker" "$o_f" || fail "--runtime auto did not fall back from failing podman to docker: $(cat "$o_f")"
  grep -Fq "cargo fmt --check failed" "$e_f" || fail "--strict-fmt missing error message: $(cat "$e_f")"

  if PATH="$rt_bin" bash "$rel_script" --cache-dir "$DISK_WORK/rt_cache3" --out-dir "$DISK_WORK/rt_out3" >"$o_f" 2>"$e_f"; then
    fail "stub clippy exit 77 should stop run"
  fi
  grep -Fq "warning: cargo fmt --check reported formatting diffs" "$e_f" || fail "default mode missing advisory fmt warning: $(cat "$e_f")"
  grep -Fq "STUB_CLIPPY_REACHED" "$e_f" || fail "default mode did not continue past advisory fmt warning to clippy"

  pass "release-local.sh CLI, path guards, runtime auto-fallback, and --strict-fmt vs advisory fmt"
}

test_release_local_publish_sandbox() {
  local work="$DISK_WORK/pub_sb"
  local bare_origin="$work/origin.git"
  local repo="$work/repo"
  local gh_log="$work/gh.log"
  local stub_bin="$work/stub_bin"
  mkdir -p "$work" "$stub_bin"

  git init --bare -b main "$bare_origin" >/dev/null 2>&1
  git init -b main "$repo" >/dev/null 2>&1
  git -C "$repo" config user.name "Michael C. Hurley"
  git -C "$repo" config user.email "michaelmonetized@gmail.com"
  git -C "$repo" config "url.${bare_origin}.insteadOf" "https://github.com/michaelmonetized/omatainer.git"
  git -C "$repo" remote add origin "https://github.com/michaelmonetized/omatainer.git"

  # Seed minimal valid repo structure
  mkdir -p "$repo/.github/workflows" "$repo/scripts" "$repo/docs/screenshots" "$repo/drafts" "$repo/plugin" "$repo/contrib"
  cp "$ROOT/Cargo.toml" "$ROOT/Cargo.lock" "$ROOT/CHANGELOG.md" "$ROOT/README.md" "$ROOT/LICENSE" "$ROOT/.gitignore" "$ROOT/install.sh" "$repo/"
  cp "$ROOT/.github/workflows/release.yml" "$repo/.github/workflows/release.yml"
  cp "$ROOT/docs/RELEASING.md" "$repo/docs/RELEASING.md"
  cp "$ROOT/docs/screenshots/"* "$repo/docs/screenshots/"
  cp "$ROOT/drafts/README.md" "$repo/drafts/README.md"
  cp "$ROOT/plugin/"* "$repo/plugin/"
  cp "$ROOT/contrib/"* "$repo/contrib/"
  cp "$ROOT/scripts/release-local.sh" "$ROOT/scripts/check-release-integrity.py" "$ROOT/scripts/render-release-notes.py" "$ROOT/scripts/package-release.sh" "$ROOT/scripts/install-omarchy.sh" "$ROOT/scripts/patch-omarchy-configs.py" "$repo/scripts/"
  chmod 0755 "$repo/install.sh" "$repo/scripts/release-local.sh" "$repo/scripts/package-release.sh" "$repo/scripts/install-omarchy.sh" "$repo/scripts/patch-omarchy-configs.py"

  git -C "$repo" add -A
  GIT_AUTHOR_NAME="Michael C. Hurley" GIT_AUTHOR_EMAIL="michaelmonetized@gmail.com" \
    GIT_COMMITTER_NAME="Michael C. Hurley" GIT_COMMITTER_EMAIL="michaelmonetized@gmail.com" \
    git -C "$repo" commit -m "seed test repo" >/dev/null 2>&1
  git -C "$repo" push -u origin main >/dev/null 2>&1

  # Stub gh + gitleaks + offline git remote get-url shim (zero network)
  local real_git
  real_git="$(command -v git)"
  cat > "$stub_bin/git" <<EOF
#!/usr/bin/env bash
if [[ "\$*" == *"remote get-url origin"* ]]; then
  echo "https://github.com/michaelmonetized/omatainer.git"
  exit 0
fi
exec "$real_git" "\$@"
EOF
  printf '#!/usr/bin/env bash\nexit 0\n' > "$stub_bin/gitleaks"
  cat > "$stub_bin/gh" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$gh_log"
if [[ "\${1:-}" == "auth" && "\${2:-}" == "status" ]]; then
  exit 0
fi
if [[ "\${1:-}" == "release" && "\${2:-}" == "view" ]]; then
  exit 1
fi
if [[ "\${1:-}" == "api" ]]; then
  if [[ "\$*" == *"/git/ref/tags/"* ]]; then
    echo "\${STUB_REF_TAG_JSON:-}"
    exit "\${STUB_REF_TAG_RC:-0}"
  fi
  if [[ "\$*" == *"/git/tags/"* ]]; then
    echo "\${STUB_GIT_TAG_JSON:-}"
    exit "\${STUB_GIT_TAG_RC:-0}"
  fi
  if [[ "\$*" == *"/actions/workflows/release.yml/runs"* ]]; then
    echo '{"workflow_runs":[]}'
    exit "\${STUB_WF_RUNS_RC:-0}"
  fi
  if [[ "\$*" == *"/actions/workflows/release.yml"* ]]; then
    echo "\${STUB_WF_STATE:-disabled_manually}"
    exit "\${STUB_WF_STATE_RC:-0}"
  fi
  if [[ "\$*" == *"-X DELETE"* ]]; then
    exit 0
  fi
  if [[ "\$*" == *"/releases/99"* ]]; then
    echo "\${STUB_REL99_DRAFT:-true}"
    exit 0
  fi
  if [[ "\$*" == *"/releases"* ]]; then
    echo "\${STUB_RELEASES_JSON:-[[]]}"
    exit 0
  fi
fi
exit 0
EOF
  chmod 0755 "$stub_bin/git" "$stub_bin/gitleaks" "$stub_bin/gh"

  local err_f="$work/err.txt"
  local cache_d="$work/cache"
  local out_d="$work/out"
  local repo_tag=""
  repo_tag="v$(python3 -I -B -c 'import pathlib, tomllib, sys; print(tomllib.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))["package"]["version"])' "$repo/Cargo.toml")"

  # a) Dirty tree refused
  printf 'dirty\n' > "$repo/untracked.txt"
  : > "$gh_log"
  if PATH="$stub_bin:$PATH" bash "$repo/scripts/release-local.sh" --publish --cache-dir "$cache_d" --out-dir "$out_d" >/dev/null 2>"$err_f"; then
    fail "--publish should refuse dirty tree"
  fi
  grep -Fq "working tree is dirty" "$err_f" || fail "dirty tree error mismatch: $(cat "$err_f")"
  [[ ! -s "$gh_log" ]] || fail "dirty tree invoked gh unexpectedly"
  rm -f "$repo/untracked.txt"

  # b) Non-main branch & detached HEAD refused
  git -C "$repo" checkout -b feature-test >/dev/null 2>&1
  if PATH="$stub_bin:$PATH" bash "$repo/scripts/release-local.sh" --publish --cache-dir "$cache_d" --out-dir "$out_d" >/dev/null 2>"$err_f"; then
    fail "--publish should refuse non-main branch"
  fi
  grep -Fq "must run from branch 'main'" "$err_f" || fail "non-main error mismatch: $(cat "$err_f")"
  git -C "$repo" checkout --detach HEAD >/dev/null 2>&1
  if PATH="$stub_bin:$PATH" bash "$repo/scripts/release-local.sh" --publish --cache-dir "$cache_d" --out-dir "$out_d" >/dev/null 2>"$err_f"; then
    fail "--publish should refuse detached HEAD"
  fi
  git -C "$repo" checkout main >/dev/null 2>&1

  # c) Active workflow, unknown state, and failed API query all refused fail-closed
  : > "$gh_log"
  if STUB_WF_STATE="active" PATH="$stub_bin:$PATH" bash "$repo/scripts/release-local.sh" --publish --cache-dir "$cache_d" --out-dir "$out_d" >/dev/null 2>"$err_f"; then
    fail "--publish should refuse active release.yml workflow"
  fi
  grep -Fq "release.yml is still active" "$err_f" || fail "active workflow error mismatch: $(cat "$err_f")"

  if STUB_WF_STATE="unknown" PATH="$stub_bin:$PATH" bash "$repo/scripts/release-local.sh" --publish --cache-dir "$cache_d" --out-dir "$out_d" >/dev/null 2>"$err_f"; then
    fail "--publish should fail closed on unknown workflow state"
  fi
  grep -Fq "unexpected state 'unknown'" "$err_f" || fail "unknown workflow state error mismatch: $(cat "$err_f")"

  if STUB_WF_STATE_RC=1 PATH="$stub_bin:$PATH" bash "$repo/scripts/release-local.sh" --publish --cache-dir "$cache_d" --out-dir "$out_d" >/dev/null 2>"$err_f"; then
    fail "--publish should fail closed when workflow state API fails"
  fi
  grep -Fq "failed to query .github/workflows/release.yml state" "$err_f" || fail "failed workflow API error mismatch: $(cat "$err_f")"

  if STUB_WF_RUNS_RC=1 PATH="$stub_bin:$PATH" bash "$repo/scripts/release-local.sh" --publish --cache-dir "$cache_d" --out-dir "$out_d" >/dev/null 2>"$err_f"; then
    fail "--publish should fail closed when workflow runs API fails"
  fi
  grep -Fq "failed to query GitHub Actions runs" "$err_f" || fail "failed workflow runs API error mismatch: $(cat "$err_f")"

  # d) Existing published release refused (zero mutating DELETE/PATCH calls)
  : > "$gh_log"
  if STUB_RELEASES_JSON="[ [{\"id\":42,\"tag_name\":\"${repo_tag}\",\"draft\":false}] ]" \
    PATH="$stub_bin:$PATH" bash "$repo/scripts/release-local.sh" --publish --cache-dir "$cache_d" --out-dir "$out_d" >/dev/null 2>"$err_f"; then
    fail "--publish should refuse existing published release"
  fi
  grep -Fq "already exists" "$err_f" || fail "existing published release error mismatch: $(cat "$err_f")"
  ! grep -Eq -- '-X (DELETE|PATCH)' "$gh_log" || fail "refusing existing published release made mutating gh call: $(cat "$gh_log")"

  # e) Existing draft release refused (zero mutating DELETE/PATCH calls)
  : > "$gh_log"
  if STUB_RELEASES_JSON="[ [{\"id\":43,\"tag_name\":\"${repo_tag}\",\"draft\":true}] ]" \
    PATH="$stub_bin:$PATH" bash "$repo/scripts/release-local.sh" --publish --cache-dir "$cache_d" --out-dir "$out_d" >/dev/null 2>"$err_f"; then
    fail "--publish should refuse existing draft release"
  fi
  grep -Fq "already exists" "$err_f" || fail "existing draft release error mismatch: $(cat "$err_f")"
  ! grep -Eq -- '-X (DELETE|PATCH)' "$gh_log" || fail "refusing existing draft release made mutating gh call: $(cat "$gh_log")"

  # f) Existing lightweight tag AND mismatched-commit annotated tag refused
  git -C "$repo" tag "$repo_tag" HEAD
  if PATH="$stub_bin:$PATH" bash "$repo/scripts/release-local.sh" --publish --cache-dir "$cache_d" --out-dir "$out_d" >/dev/null 2>"$err_f"; then
    fail "--publish should refuse lightweight tag"
  fi
  grep -Fq "not an annotated tag" "$err_f" || fail "lightweight tag error mismatch: $(cat "$err_f")"
  git -C "$repo" tag -d "$repo_tag" >/dev/null 2>&1

  printf '\n' >> "$repo/README.md"
  git -C "$repo" add README.md
  GIT_AUTHOR_NAME="Michael C. Hurley" GIT_AUTHOR_EMAIL="michaelmonetized@gmail.com" \
    GIT_COMMITTER_NAME="Michael C. Hurley" GIT_COMMITTER_EMAIL="michaelmonetized@gmail.com" \
    git -C "$repo" commit -m "second commit for tag mismatch test" >/dev/null 2>&1
  GIT_AUTHOR_NAME="Michael C. Hurley" GIT_AUTHOR_EMAIL="michaelmonetized@gmail.com" \
    GIT_COMMITTER_NAME="Michael C. Hurley" GIT_COMMITTER_EMAIL="michaelmonetized@gmail.com" \
    git -C "$repo" tag -a "$repo_tag" -m "omatainer ${repo_tag}" HEAD~1
  if PATH="$stub_bin:$PATH" bash "$repo/scripts/release-local.sh" --publish --cache-dir "$cache_d" --out-dir "$out_d" >/dev/null 2>"$err_f"; then
    fail "--publish should refuse annotated tag pointing to a non-HEAD commit"
  fi
  grep -Fq "points to" "$err_f" || fail "mismatched annotated tag error mismatch: $(cat "$err_f")"
  git -C "$repo" tag -d "$repo_tag" >/dev/null 2>&1
  git -C "$repo" reset --hard origin/main >/dev/null 2>&1

  # g) Wrong author commit refused
  printf '\n' >> "$repo/README.md"
  git -C "$repo" add README.md
  GIT_AUTHOR_NAME="Wrong Author" GIT_AUTHOR_EMAIL="wrong@example.com" \
    GIT_COMMITTER_NAME="Wrong Author" GIT_COMMITTER_EMAIL="wrong@example.com" \
    git -C "$repo" commit -m "wrong author" >/dev/null 2>&1
  if PATH="$stub_bin:$PATH" bash "$repo/scripts/release-local.sh" --publish --cache-dir "$cache_d" --out-dir "$out_d" >/dev/null 2>"$err_f"; then
    fail "--publish should refuse wrong commit author"
  fi
  grep -Fq "author/committer" "$err_f" || fail "wrong author error mismatch: $(cat "$err_f")"
  git -C "$repo" reset --hard origin/main >/dev/null 2>&1

  # h) Default non-publish mode makes ZERO gh calls and creates zero tags
  : > "$gh_log"
  local no_rt_bin="$work/no_rt_bin"
  make_allowlist_bin "$no_rt_bin" bash sh uname dirname basename pwd id getent grep awk sed tr cut head tail wc cat mktemp mkdir cp chmod mv rm rmdir stat readlink find tar gzip sha256sum cmp git python3 curl flock file readelf ldd ldconfig df date rustc cargo
  ln -sf "$stub_bin/gh" "$no_rt_bin/gh"
  PATH="$no_rt_bin" bash "$repo/scripts/release-local.sh" --cache-dir "$cache_d" --out-dir "$out_d" >/dev/null 2>&1 || true
  [[ ! -s "$gh_log" ]] || fail "default build-only mode unexpectedly called gh: $(cat "$gh_log")"
  [[ -z "$(git -C "$repo" tag -l)" ]] || fail "default build-only mode created a git tag"

  # i) Test real cleanup() draft-deletion trap AND verify_tag_pinned() directly against stub gh:
  local helper_fn="$work/helper_harness.sh"
  python3 -I -B - "$ROOT/scripts/release-local.sh" "$helper_fn" <<'PY'
import pathlib, re, sys
src = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
parts = []
for fn in ("log_line", "info", "die", "run_unlocked", "cleanup", "verify_tag_pinned", "create_annotated_release_tag"):
    m = re.search(rf"^{fn}\(\) \{{.*?^\}}", src, re.M | re.S)
    assert m, f"failed to extract {fn}() from release-local.sh"
    parts.append(m.group(0))
readonly_lines = [
    ln for ln in src.splitlines()
    if ln.startswith("readonly EXPECTED_GIT_AUTHOR_")
]
assert len(readonly_lines) == 2, f"expected 2 EXPECTED_GIT_AUTHOR_* readonly lines, got {readonly_lines}"
pathlib.Path(sys.argv[2]).write_text(
    "#!/usr/bin/env bash\nset -euo pipefail\n" + "\n".join(readonly_lines + parts) + "\n",
    encoding="utf-8",
)
PY

  # i.1) Unpublished draft (CREATED_DRAFT_ID=99, live draft=true) -> deletes ID 99 only, preserves tag
  : > "$gh_log"
  local cln_err="$work/cln_err.txt"
  PATH="$stub_bin:$PATH" bash -c '
    source "$1"
    REPO_SLUG="michaelmonetized/omatainer"
    TAG="$2"
    LOG_FILE=""
    CONTAINER_NAME=""
    RUNTIME=""
    LOCK_HELD=0
    RUN_TMP=""
    STAGING_TEMPS=()
    CLEANUP_DONE=0
    DRAFT_CREATE_STARTED=1
    CREATED_DRAFT_ID="99"
    PUBLISHED=0
    cleanup
  ' _ "$helper_fn" "$repo_tag" 2>"$cln_err"
  grep -Fq -- "-X DELETE repos/michaelmonetized/omatainer/releases/99" "$gh_log" || fail "cleanup trap did not delete unpublished draft 99"
  grep -Fq "git tag ${repo_tag} intentionally preserved" "$cln_err" || fail "cleanup trap missing tag-preserved stderr notice"

  # i.2) Crash-after-PATCH safety: PUBLISHED=0 locally, but live API reports draft=false -> ZERO DELETE calls
  : > "$gh_log"
  STUB_REL99_DRAFT="false" PATH="$stub_bin:$PATH" bash -c '
    source "$1"
    REPO_SLUG="michaelmonetized/omatainer"
    TAG="$2"
    LOG_FILE=""
    CONTAINER_NAME=""
    RUNTIME=""
    LOCK_HELD=0
    RUN_TMP=""
    STAGING_TEMPS=()
    CLEANUP_DONE=0
    DRAFT_CREATE_STARTED=1
    CREATED_DRAFT_ID="99"
    PUBLISHED=0
    cleanup
  ' _ "$helper_fn" "$repo_tag" 2>"$cln_err"
  ! grep -Fq -- "-X DELETE" "$gh_log" || fail "cleanup trap deleted an already-published release (live draft=false): $(cat "$gh_log")"

  # i.3) Post-publish failure (PUBLISHED=1) -> ZERO gh calls
  : > "$gh_log"
  PATH="$stub_bin:$PATH" bash -c '
    source "$1"
    REPO_SLUG="michaelmonetized/omatainer"
    TAG="$2"
    LOG_FILE=""
    CONTAINER_NAME=""
    RUNTIME=""
    LOCK_HELD=0
    RUN_TMP=""
    STAGING_TEMPS=()
    CLEANUP_DONE=0
    DRAFT_CREATE_STARTED=1
    CREATED_DRAFT_ID="99"
    PUBLISHED=1
    cleanup
  ' _ "$helper_fn" "$repo_tag" 2>"$cln_err"
  [[ ! -s "$gh_log" ]] || fail "cleanup trap touched GitHub when PUBLISHED=1: $(cat "$gh_log")"

  # i.4) Orphan draft sweep (independent tag_name & draft predicates): deletes ONLY id 101
  : > "$gh_log"
  STUB_RELEASES_JSON="[ [{\"id\":101,\"tag_name\":\"${repo_tag}\",\"draft\":true},{\"id\":102,\"tag_name\":\"v0.1.1\",\"draft\":false},{\"id\":103,\"tag_name\":\"${repo_tag}\",\"draft\":false},{\"id\":104,\"tag_name\":\"v9.9.9\",\"draft\":true}] ]" \
    PATH="$stub_bin:$PATH" bash -c '
      source "$1"
      REPO_SLUG="michaelmonetized/omatainer"
      TAG="$2"
      LOG_FILE=""
      CONTAINER_NAME=""
      RUNTIME=""
      LOCK_HELD=0
      RUN_TMP=""
      STAGING_TEMPS=()
      CLEANUP_DONE=0
      DRAFT_CREATE_STARTED=1
      CREATED_DRAFT_ID=""
      PUBLISHED=0
      cleanup
    ' _ "$helper_fn" "$repo_tag" 2>"$cln_err"
  grep -Fq -- "-X DELETE repos/michaelmonetized/omatainer/releases/101" "$gh_log" || fail "orphan sweep did not delete draft 101"
  ! grep -Fq -- "releases/102" "$gh_log" || fail "orphan sweep touched published release 102"
  ! grep -Fq -- "releases/103" "$gh_log" || fail "orphan sweep touched same-tag published release 103"
  ! grep -Fq -- "releases/104" "$gh_log" || fail "orphan sweep touched other-tag draft release 104"

  # i.5) verify_tag_pinned() 1-hop annotated tag dereference (matching commit passes, mismatched commit fails)
  local good_sha="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  local bad_sha="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
  local tag_obj_sha="cccccccccccccccccccccccccccccccccccccccc"
  STUB_REF_TAG_JSON="{\"ref\":\"refs/tags/${repo_tag}\",\"object\":{\"type\":\"tag\",\"sha\":\"${tag_obj_sha}\"}}" \
    STUB_GIT_TAG_JSON="{\"object\":{\"type\":\"commit\",\"sha\":\"${good_sha}\"}}" \
    PATH="$stub_bin:$PATH" bash -c '
      source "$1"
      REPO_SLUG="michaelmonetized/omatainer"
      TAG="$2"
      EXPECTED_COMMIT_SHA="$3"
      LOG_FILE=""
      LOCK_HELD=0
      verify_tag_pinned
    ' _ "$helper_fn" "$repo_tag" "$good_sha" || fail "verify_tag_pinned() failed on valid 1-hop annotated tag"

  if STUB_REF_TAG_JSON="{\"ref\":\"refs/tags/${repo_tag}\",\"object\":{\"type\":\"tag\",\"sha\":\"${tag_obj_sha}\"}}" \
    STUB_GIT_TAG_JSON="{\"object\":{\"type\":\"commit\",\"sha\":\"${bad_sha}\"}}" \
    PATH="$stub_bin:$PATH" bash -c '
      source "$1"
      REPO_SLUG="michaelmonetized/omatainer"
      TAG="$2"
      EXPECTED_COMMIT_SHA="$3"
      LOG_FILE=""
      LOCK_HELD=0
      verify_tag_pinned
    ' _ "$helper_fn" "$repo_tag" "$good_sha" >/dev/null 2>"$cln_err"; then
    fail "verify_tag_pinned() should reject mismatched dereferenced commit SHA"
  fi
  grep -Fq "resolves to commit ${bad_sha}" "$cln_err" || fail "verify_tag_pinned() mismatch error unclear: $(cat "$cln_err")"

  # i.6) create_annotated_release_tag() works even with conflicting ambient GIT_AUTHOR_NAME/EMAIL
  local head_sha=""
  head_sha="$(git -C "$repo" rev-parse HEAD)"
  GIT_AUTHOR_NAME="Ambient Wrong" GIT_AUTHOR_EMAIL="ambient@example.com" \
    GIT_COMMITTER_NAME="Ambient Wrong" GIT_COMMITTER_EMAIL="ambient@example.com" \
    bash -c '
      source "$1"
      ROOT="$2"
      TAG="$3"
      EXPECTED_COMMIT_SHA="$4"
      LOG_FILE=""
      C_CYAN=""
      C_RESET=""
      create_annotated_release_tag
    ' _ "$helper_fn" "$repo" "$repo_tag" "$head_sha" >/dev/null || fail "create_annotated_release_tag() failed"
  local tag_check=""
  tag_check="$(git -C "$repo" for-each-ref --format='%(objecttype)|%(taggername)|%(taggeremail)' "refs/tags/${repo_tag}")"
  [[ "$tag_check" == "tag|Michael C. Hurley|<michaelmonetized@gmail.com>" ]] \
    || fail "create_annotated_release_tag() produced wrong tagger metadata: ${tag_check}"
  [[ "$(git -C "$repo" rev-parse "refs/tags/${repo_tag}^{commit}")" == "$head_sha" ]] \
    || fail "create_annotated_release_tag() pointed to wrong commit"
  git -C "$repo" tag -d "$repo_tag" >/dev/null 2>&1

  pass "release-local.sh offline --publish guards, verify_tag_pinned(), tag creation, default isolation, and draft-only cleanup trap"
}

test_check_release_integrity_negative_fixtures() {
  local work="$SANDBOX_ROOT/integrity_neg"
  local mut="$work/repo"
  mkdir -p "$mut/.github/workflows" "$mut/scripts" "$mut/docs/screenshots" "$mut/drafts" "$mut/plugin"
  cp "$ROOT/Cargo.toml" "$ROOT/Cargo.lock" "$ROOT/CHANGELOG.md" "$ROOT/README.md" "$ROOT/CONTRACT.md" "$ROOT/LICENSE" "$ROOT/install.sh" "$mut/"
  cp "$ROOT/.github/workflows/release.yml" "$mut/.github/workflows/release.yml"
  cp "$ROOT/docs/RELEASING.md" "$mut/docs/RELEASING.md"
  cp "$ROOT/docs/screenshots/"* "$mut/docs/screenshots/"
  cp "$ROOT/drafts/README.md" "$ROOT/drafts/pr-consolidation-plan.md" "$ROOT/drafts/triage-issues-and-prs.md" "$ROOT/drafts/release-notes-v0.1.1.md" "$mut/drafts/"
  cp "$ROOT/plugin/"* "$mut/plugin/"
  cp "$ROOT/scripts/release-local.sh" "$ROOT/scripts/render-release-notes.py" "$mut/scripts/"

  local cargo_ver
  cargo_ver="$(python3 -I -B -c 'import pathlib, tomllib, sys; print(tomllib.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))["package"]["version"])' "$mut/Cargo.toml")"

  # Control: unmodified copy must pass
  python3 -I -B "$ROOT/scripts/check-release-integrity.py" --root "$mut" --expected-tag "v${cargo_ver}" >/dev/null \
    || fail "negative fixture control copy failed check-release-integrity.py"

  # 1. Forbidden flag in release-local.sh (synthesized dynamically)
  cp "$mut/scripts/release-local.sh" "$work/orig_rel.sh"
  printf '# test %s%s\n' '--clob' 'ber' >> "$mut/scripts/release-local.sh"
  if python3 -I -B "$ROOT/scripts/check-release-integrity.py" --root "$mut" --expected-tag "v${cargo_ver}" >/dev/null 2>&1; then
    fail "check-release-integrity.py failed to catch forbidden flag in release-local.sh"
  fi
  cp "$work/orig_rel.sh" "$mut/scripts/release-local.sh"

  # 2. Divergent CONTAINER_IMAGE digest in release-local.sh
  sed -i 's/@sha256:[0-9a-f]\{64\}/@sha256:0000000000000000000000000000000000000000000000000000000000000000/' "$mut/scripts/release-local.sh"
  if python3 -I -B "$ROOT/scripts/check-release-integrity.py" --root "$mut" --expected-tag "v${cargo_ver}" >/dev/null 2>&1; then
    fail "check-release-integrity.py failed to catch divergent container digest"
  fi
  cp "$work/orig_rel.sh" "$mut/scripts/release-local.sh"

  # 3. Broken relative link in docs/RELEASING.md
  cp "$mut/docs/RELEASING.md" "$work/orig_releasing.md"
  printf '\nSee [missing](does-not-exist.md)\n' >> "$mut/docs/RELEASING.md"
  if python3 -I -B "$ROOT/scripts/check-release-integrity.py" --root "$mut" --expected-tag "v${cargo_ver}" >/dev/null 2>&1; then
    fail "check-release-integrity.py failed to catch broken link in docs/RELEASING.md"
  fi
  cp "$work/orig_releasing.md" "$mut/docs/RELEASING.md"

  # 4. Skipped heading level in docs/RELEASING.md
  printf '\n#### Skipped Heading Level\n' >> "$mut/docs/RELEASING.md"
  if python3 -I -B "$ROOT/scripts/check-release-integrity.py" --root "$mut" --expected-tag "v${cargo_ver}" >/dev/null 2>&1; then
    fail "check-release-integrity.py failed to catch skipped heading in docs/RELEASING.md"
  fi
  cp "$work/orig_releasing.md" "$mut/docs/RELEASING.md"

  # 5. Empty Markdown image alt text in docs/RELEASING.md
  printf '\n![](https://example.com/test.png)\n' >> "$mut/docs/RELEASING.md"
  if python3 -I -B "$ROOT/scripts/check-release-integrity.py" --root "$mut" --expected-tag "v${cargo_ver}" >/dev/null 2>&1; then
    fail "check-release-integrity.py failed to catch empty alt text in docs/RELEASING.md"
  fi
  cp "$work/orig_releasing.md" "$mut/docs/RELEASING.md"

  # 6. Disallowed policy term in docs/RELEASING.md (synthesized dynamically)
  printf '\nNote on %s%s status.\n' 'bill' 'ing' >> "$mut/docs/RELEASING.md"
  if python3 -I -B "$ROOT/scripts/check-release-integrity.py" --root "$mut" --expected-tag "v${cargo_ver}" >/dev/null 2>&1; then
    fail "check-release-integrity.py failed to catch disallowed policy term in docs/RELEASING.md"
  fi
  cp "$work/orig_releasing.md" "$mut/docs/RELEASING.md"

  # 7. --check-text mode (clean passes, ANSI escape & policy term fail)
  printf 'Clean release text\n' > "$work/clean.txt"
  python3 -I -B "$ROOT/scripts/check-release-integrity.py" --check-text "$work/clean.txt" >/dev/null \
    || fail "--check-text rejected clean text"
  printf 'Bad \033[31mANSI\033[0m text\n' > "$work/ansi.txt"
  if python3 -I -B "$ROOT/scripts/check-release-integrity.py" --check-text "$work/ansi.txt" >/dev/null 2>&1; then
    fail "--check-text failed to reject raw ANSI escape"
  fi
  printf 'Forbidden %s%s token\n' 'ne' 'on/test' > "$work/policy.txt"
  if python3 -I -B "$ROOT/scripts/check-release-integrity.py" --check-text "$work/policy.txt" >/dev/null 2>&1; then
    fail "--check-text failed to reject disallowed token"
  fi

  pass "check-release-integrity.py negative fixtures (release-local.sh, digest parity, RELEASING.md, --check-text)"
}

# Pre-create disk-backed work dir before parallel modular tests run.
mkdir -p "$ROOT/target"
DISK_WORK="$(mktemp -d "$ROOT/target/.test-release-local.XXXXXX")"

MODULAR_TESTS=(
  test_vanilla_hyprland_standalone
  test_install_omarchy_binary_flag
  test_unpacked_tarball_install
  test_install_sh_cli_and_piped
  test_sha256sums_edge_cases
  test_tarball_security
  test_downloader_stubs_and_signals
  test_os_arch_detection
  test_delegated_rollback
  test_release_helper_scripts
  test_release_local_cli_and_guards
  test_release_local_publish_sandbox
  test_check_release_integrity_negative_fixtures
)

declare -A _MT_BY_PID=()
declare -A _MT_RCS=()

_mt_reap_one() {
  (( ${#_MT_ACTIVE[@]} > 0 )) || return 0
  local done_pid="" rc=0
  if (( BASH_VERSINFO[0] > 5 || (BASH_VERSINFO[0] == 5 && BASH_VERSINFO[1] >= 1) )); then
    wait -n -p done_pid "${_MT_ACTIVE[@]}" || rc=$?
    if [[ -z "$done_pid" || -z "${_MT_BY_PID[$done_pid]+x}" ]]; then
      done_pid="${_MT_ACTIVE[0]}"
      rc=0
      wait "$done_pid" || rc=$?
    fi
  else
    done_pid="${_MT_ACTIVE[0]}"
    wait "$done_pid" || rc=$?
  fi
  local done_name="${_MT_BY_PID[$done_pid]}"
  _MT_RCS["$done_name"]="$rc"
  unset '_MT_BY_PID[$done_pid]'
  local -a next_active=()
  local p=""
  for p in "${_MT_ACTIVE[@]}"; do
    if [[ "$p" != "$done_pid" ]]; then
      next_active+=("$p")
    fi
  done
  _MT_ACTIVE=("${next_active[@]}")
}

for _mt in "${MODULAR_TESTS[@]}"; do
  while (( ${#_MT_ACTIVE[@]} >= INSTALL_TEST_JOBS )); do
    _mt_reap_one
  done
  rm -f -- "$SANDBOX_ROOT/_${_mt}.ok"
  (
    trap - EXIT INT TERM HUP
    PIDS_TO_REAP=()
    _worker_cleanup() {
      local wrc=$?
      trap '' INT TERM HUP
      set +e
      local wp=""
      for wp in "${PIDS_TO_REAP[@]:-}"; do
        [[ -n "$wp" ]] || continue
        _kill_tree "$wp"
        kill -TERM "$wp" 2>/dev/null || true
      done
      for wp in "${PIDS_TO_REAP[@]:-}"; do
        [[ -n "$wp" ]] || continue
        wait "$wp" 2>/dev/null || true
      done
      PIDS_TO_REAP=()
      return "$wrc"
    }
    trap _worker_cleanup EXIT
    export TMPDIR="$SANDBOX_ROOT/tmp_${_mt}"
    mkdir -p "$TMPDIR"
    "$_mt"
    : > "$SANDBOX_ROOT/_${_mt}.ok"
  ) >"$SANDBOX_ROOT/_${_mt}.log" 2>&1 &
  _pid=$!
  _MT_BY_PID["$_pid"]="$_mt"
  _MT_ACTIVE+=("$_pid")
done

while (( ${#_MT_ACTIVE[@]} > 0 )); do
  _mt_reap_one
done

_mt_failed=0
_mt_passed=0
for _mt in "${MODULAR_TESTS[@]}"; do
  _rc="${_MT_RCS[$_mt]:-1}"
  _has_ok=0
  if [[ -f "$SANDBOX_ROOT/_${_mt}.ok" ]]; then
    _has_ok=1
  fi
  if (( _rc == 0 && _has_ok == 1 )); then
    cat -- "$SANDBOX_ROOT/_${_mt}.log"
    _mt_passed=$((_mt_passed + 1))
  else
    if [[ -s "$SANDBOX_ROOT/_${_mt}.log" ]]; then
      cat -- "$SANDBOX_ROOT/_${_mt}.log" >&2
    fi
    printf 'FAIL: %s failed (exit=%s, ok_sentinel=%d)\n' "$_mt" "$_rc" "$_has_ok" >&2
    _mt_failed=1
  fi
done
if (( _mt_failed != 0 || _mt_passed != ${#MODULAR_TESTS[@]} )); then
  exit 1
fi

echo "ALL INSTALLER TESTS PASSED"
