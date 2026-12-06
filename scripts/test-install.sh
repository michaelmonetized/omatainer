#!/usr/bin/env bash
# Sandboxed automated test suite for scripts/install-omarchy.sh and scripts/patch-omarchy-configs.py.
# Never modifies the host user's HOME, ~/.local/bin, or ~/.config.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
INSTALLER="$ROOT/scripts/install-omarchy.sh"
PATCHER="$ROOT/scripts/patch-omarchy-configs.py"
SANDBOX_ROOT="$(mktemp -d)"
export TMPDIR="$SANDBOX_ROOT/tmp"
mkdir -p "$TMPDIR"
PIDS_TO_REAP=()

cleanup() {
  local pid
  for pid in "${PIDS_TO_REAP[@]:-}"; do
    [[ -n "$pid" ]] || continue
    kill -TERM "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  done
  rm -rf "$SANDBOX_ROOT"
}
trap cleanup EXIT

pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1" >&2; exit 1; }

assert_no_leftovers() {
  local home="$1"
  if find "$home" \( -name '.omatainer.*' -o -name '.*.tmp.*' \) | grep -q .; then
    fail "leftover temp/backup files in $home"
  fi
  if [[ -n "$(ls -A "$TMPDIR" 2>/dev/null || true)" ]]; then
    fail "leftover transaction temp files in TMPDIR ($TMPDIR)"
  fi
}

make_fake_repo() {
  local dir="$1"
  mkdir -p "$dir/scripts" "$dir/contrib" "$dir/plugin" "$dir/target/release"
  cp "$INSTALLER" "$dir/scripts/install-omarchy.sh"
  cp "$PATCHER" "$dir/scripts/patch-omarchy-configs.py"
  chmod +x "$dir/scripts/install-omarchy.sh" "$dir/scripts/patch-omarchy-configs.py"
  cp "$ROOT/contrib/"* "$dir/contrib/"
  cp "$ROOT/plugin/"* "$dir/plugin/"
  # Real ELF binary (copy of /bin/sleep) for realistic executable + ETXTBSY tests
  cp /bin/sleep "$dir/target/release/omatainer"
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

# 1. --help
out="$("$FAKE_REPO/scripts/install-omarchy.sh" --help)"
grep -q -- "--bin-only" <<< "$out" || fail "--help missing --bin-only"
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

# 4. --bin-only works without python3 even when Omarchy configs exist, and escapes Exec= per spec
H_BIN="$SANDBOX_ROOT/home \$bin"
seed_omarchy_home "$H_BIN"
NO_PY_BIN="$SANDBOX_ROOT/no_py_bin"
mkdir -p "$NO_PY_BIN"
for cmd in bash dirname pwd id getent grep mktemp mkdir cp chmod mv rm stat readlink tr cut find; do
  p="$(command -v "$cmd" 2>/dev/null || true)"
  [[ -n "$p" ]] && ln -sf "$p" "$NO_PY_BIN/$cmd"
done
before_bin_cfg="$(cd "$H_BIN/.config" && find . -type f -exec sha256sum {} + | sort)"
HOME="$H_BIN" XDG_CONFIG_HOME="$H_BIN/.config" XDG_DATA_HOME="$H_BIN/.local/share" \
  HYPRLAND_INSTANCE_SIGNATURE="" PATH="$NO_PY_BIN" \
  "$FAKE_REPO/scripts/install-omarchy.sh" --bin-only --skip-build >/dev/null
after_bin_cfg="$(cd "$H_BIN/.config" && find . -type f -exec sha256sum {} + | sort)"
[[ -x "$H_BIN/.local/bin/omatainer" ]] || fail "--bin-only binary missing"
[[ "$before_bin_cfg" == "$after_bin_cfg" ]] || fail "--bin-only touched Omarchy/Hyprland configs"
expected_exec="Exec=\"$SANDBOX_ROOT/home \\\\\$bin/.local/bin/omatainer\""
grep -Fq "$expected_exec" "$H_BIN/.local/share/applications/org.omarchy.omatainer.desktop" \
  || fail "--bin-only desktop Exec= not escaped per Desktop Entry spec (expected: $expected_exec)"
[[ ! -d "$H_BIN/.config/omarchy/plugins/omatainer" ]] || fail "--bin-only should not install plugin"
assert_no_leftovers "$H_BIN"
pass "--bin-only standalone install without python3 + spec-compliant Exec= escaping"

# 5. Real ELF running-binary atomic replacement (ETXTBSY test)
"$H_BIN/.local/bin/omatainer" 30 &
sleep_pid=$!
PIDS_TO_REAP+=("$sleep_pid")
old_inode="$(stat -c %i "$H_BIN/.local/bin/omatainer")"
HOME="$H_BIN" XDG_CONFIG_HOME="$H_BIN/.config" XDG_DATA_HOME="$H_BIN/.local/share" \
  "$FAKE_REPO/scripts/install-omarchy.sh" --bin-only --skip-build >/dev/null
new_inode="$(stat -c %i "$H_BIN/.local/bin/omatainer")"
[[ "$old_inode" != "$new_inode" ]] || fail "atomic replacement did not swap inode"
kill -0 "$sleep_pid" 2>/dev/null || fail "running ELF process died during atomic replacement"
kill -TERM "$sleep_pid" 2>/dev/null || true
wait "$sleep_pid" 2>/dev/null || true
pass "running ELF binary atomic replacement (inode swapped, PID survived)"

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
  "$FAKE_REPO/scripts/install-omarchy.sh" --skip-build >/dev/null
grep -Fq 'require("hypr.apps.omatainer")' "$H_FULL/.config/hypr/hyprland.lua" || fail "hyprland.lua not patched"
# Ensure require("hypr.apps.omatainer") was appended outside the multi-line --[[ ... ]] block comment
tail -n 1 "$H_FULL/.config/hypr/hyprland.lua" | grep -Fq 'require("hypr.apps.omatainer")' \
  || fail "hyprland.lua inserted inside multi-line block comment"
grep -Fq 'o.rebind("SUPER + O"' "$H_FULL/.config/hypr/bindings.lua" || fail "bindings.lua should use o.rebind"
grep -Fq 'o.rebind("SUPER + SHIFT + SPACE"' "$H_FULL/.config/hypr/bindings.lua" || fail "bindings.lua missing togglePlay rebind"
grep -Fq '"apps.omatainer"' "$H_FULL/.config/omarchy/extensions/omarchy-menu.jsonc" || fail "menu JSONC not patched (comment false-positive?)"
grep -Fq '"${HOME:?}/.local/bin/omatainer" ctl reload-theme' "$H_FULL/.config/omarchy/hooks/theme-set.d/omatainer-reload" \
  || fail "theme hook does not use runtime HOME"
[[ -f "$H_FULL/.config/omarchy/plugins/omatainer/Service.qml" ]] || fail "plugin not installed"

# Partial pre-existing bindings.lua should only add the missing binding (no duplicate)
cat > "$H_FULL/.config/hypr/bindings_partial.lua" <<'EOF'
o.rebind("SUPER + O", "Omatainer", o.launch_sole("org.omarchy.omatainer", "omatainer"))
EOF
python3 "$PATCHER" bindings "$H_FULL/.config/hypr/bindings_partial.lua" >/dev/null
[[ "$(grep -c 'org.omarchy.omatainer' "$H_FULL/.config/hypr/bindings_partial.lua")" -eq 1 ]] \
  || fail "partial bindings.lua duplicated launch binding"
[[ "$(grep -c 'omatainer ctl togglePlay' "$H_FULL/.config/hypr/bindings_partial.lua")" -eq 1 ]] \
  || fail "partial bindings.lua did not add togglePlay binding"
rm -f "$H_FULL/.config/hypr/bindings_partial.lua"

# Idempotent second run produces byte-identical configs
before_idemp="$(cd "$H_FULL/.config" && find . -type f -exec sha256sum {} + | sort)"
HOME="$H_FULL" XDG_CONFIG_HOME="$H_FULL/.config" XDG_DATA_HOME="$H_FULL/.local/share" \
  HYPRLAND_INSTANCE_SIGNATURE="test" PATH="$STUB_OK:$PATH" \
  "$FAKE_REPO/scripts/install-omarchy.sh" --skip-build >/dev/null
after_idemp="$(cd "$H_FULL/.config" && find . -type f -exec sha256sum {} + | sort)"
[[ "$before_idemp" == "$after_idemp" ]] || fail "second install was not idempotent"
assert_no_leftovers "$H_FULL"
pass "full Omarchy install + Lua block-comment & partial o.rebind idempotency + theme hook"

# 7. Missing optional Omarchy/Hyprland configs skipped cleanly without crash
H_OPT="$SANDBOX_ROOT/home_opt"
mkdir -p "$H_OPT/.config/omarchy"
HOME="$H_OPT" XDG_CONFIG_HOME="$H_OPT/.config" XDG_DATA_HOME="$H_OPT/.local/share" \
  HYPRLAND_INSTANCE_SIGNATURE="" PATH="$STUB_OK:$PATH" \
  "$FAKE_REPO/scripts/install-omarchy.sh" --skip-build >/dev/null
[[ -x "$H_OPT/.local/bin/omatainer" ]] || fail "missing optional configs broke binary install"
[[ -f "$H_OPT/.config/omarchy/plugins/omatainer/manifest.json" ]] || fail "missing optional configs broke plugin install"
pass "missing optional configs skipped cleanly"

# 8. JSONC edge cases (empty {}, trailing commas, // and /* in strings, unterminated /*) + shell.json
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
# Pre-existing error present before AND after -> succeeds
HOME="$H_RB3" XDG_CONFIG_HOME="$H_RB3/.config" XDG_DATA_HOME="$H_RB3/.local/share" \
  HYPRLAND_INSTANCE_SIGNATURE="test" PATH="$STUB_ERR:$PATH" \
  "$FAKE_REPO/scripts/install-omarchy.sh" --skip-build >/dev/null
pass "pre-existing hyprctl configerrors does not trigger false rollback"

# New error appearing only after reload -> fails and rolls back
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

# 12. SIGTERM/SIGINT interruption triggers rollback cleanly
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
    : > "$READY_FILE"
    sleep 1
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
for _ in $(seq 1 50); do
  [[ -f "$READY_FILE" ]] && break
  sleep 0.05
done
[[ -f "$READY_FILE" ]] || fail "interruption test never reached hyprctl reload"
kill -TERM "$inst_pid" 2>/dev/null || true
if wait "$inst_pid"; then
  fail "interrupted install should exit non-zero"
fi
after_int="$(cd "$H_INT" && find . -type f -exec sha256sum {} + | sort)"
[[ "$before_int" == "$after_int" ]] || fail "interruption rollback did not restore pre-existing files"
assert_no_leftovers "$H_INT"
pass "signal interruption rollback + zero leftover temp files"

# 13. Real plugin validation & QML lint (when host tools are installed)
if command -v omarchy >/dev/null 2>&1; then
  omarchy plugin validate "$ROOT/plugin" >/dev/null || fail "omarchy plugin validate failed on $ROOT/plugin"
  pass "real omarchy plugin validate"
fi
if command -v qmllint >/dev/null 2>&1; then
  qmllint "$ROOT/plugin/Service.qml" "$ROOT/plugin/BarWidget.qml" >/dev/null || fail "qmllint failed"
  pass "real qmllint"
fi

echo "ALL INSTALLER TESTS PASSED"
