#!/usr/bin/env bash
if [ -z "${BASH_VERSION:-}" ]; then
  printf 'error: install-omarchy.sh requires bash (run: bash scripts/install-omarchy.sh)\n' >&2
  exit 1
fi
# Install omatainer transactionally on Omarchy (full desktop integration)
# or standalone Linux (--bin-only or auto-detected when Omarchy is absent).
set -euo pipefail

ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)"
BIN_ONLY=0
SKIP_BUILD=0
DRY_RUN=0
BINARY_ARG=""
BINARY_MODE=""
BINARY_SRC=""
COMMITTED=0
ROLLBACK_DONE=0
HYPR_MODIFIED=0
BINDINGS_PATCHED=0
WAS_UPGRADE=0
INSTALLED_VERSION=""
INSTALL_MODE="standalone Linux"
TX_DIR=""
MANIFEST=""
BACKUP_SEQ=0
PLUGIN_BAK=""
HYPR_BASELINE_ERRORS=""
CHILD_PID=""
CLEANUP_DONE=0
STAGING_TEMPS=()

usage() {
  cat <<'EOF'
Usage: scripts/install-omarchy.sh [OPTIONS]

Install omatainer locally on Omarchy (binary, desktop launcher, icon, Quickshell
bar plugin, Hyprland rules/keybinds, theme hook) or standalone Linux (binary,
desktop launcher, icon, config dir).

For prebuilt Linux x86_64 downloads without Rust, run ./install.sh instead.

Options:
  --bin-only       Install only binary, .desktop entry, icon, and config dir
                   (no Omarchy plugin, Hyprland rules, or python3 required)
  --binary <path>  Install a specific prebuilt omatainer binary (skips cargo)
  --skip-build     Install existing target/release/omatainer without cargo
  --dry-run        Print planned actions without modifying any files
  -h, --help       Show this help message
EOF
}

die() {
  echo "error: $*" >&2
  exit 1
}

warn() {
  echo "warning: $*" >&2
}

info() {
  echo "==> $*"
}

reject_root() {
  if [[ "$(id -u)" -eq 0 ]]; then
    die "refusing to run as root; run as your normal desktop user (installs under \$HOME/.local and \$XDG_CONFIG_HOME)"
  fi
}

resolve_home() {
  if [[ -z "${HOME:-}" ]]; then
    if command -v getent >/dev/null 2>&1; then
      HOME="$(getent passwd "$(id -u)" | cut -d: -f6 || true)"
    fi
  fi
  [[ -n "${HOME:-}" ]] || die "HOME is unset and could not be resolved from passwd"
  # Reject newlines or ASCII control characters in HOME.
  if [[ "$HOME" == *$'\n'* || "$HOME" == *$'\r'* ]] || printf '%s' "$HOME" | LC_ALL=C grep -q '[[:cntrl:]]'; then
    die "HOME contains invalid control characters"
  fi
  [[ -d "$HOME" ]] || die "HOME directory does not exist: $HOME"
  if [[ "$HOME" != "/" ]]; then
    HOME="${HOME%/}"
  fi
  export HOME
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --bin-only)
        BIN_ONLY=1
        ;;
      --binary)
        [[ $# -ge 2 && -n "$2" && "$2" != --* ]] || die "--binary requires a file path (run with --help for usage)"
        BINARY_ARG="$2"
        shift
        ;;
      --binary=*)
        BINARY_ARG="${1#--binary=}"
        [[ -n "$BINARY_ARG" ]] || die "--binary requires a non-empty file path"
        ;;
      --skip-build)
        SKIP_BUILD=1
        ;;
      --dry-run)
        DRY_RUN=1
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        die "unknown option '$1' (run with --help for usage)"
        ;;
    esac
    shift
  done

  if [[ -n "$BINARY_ARG" && "$SKIP_BUILD" -eq 1 ]]; then
    die "--binary and --skip-build cannot be combined (run with --help for usage)"
  fi

  if [[ -n "$BINARY_ARG" ]]; then
    if [[ "$BINARY_ARG" == *$'\n'* || "$BINARY_ARG" == *$'\r'* ]] || printf '%s' "$BINARY_ARG" | LC_ALL=C grep -q '[[:cntrl:]]'; then
      die "--binary path contains invalid control characters"
    fi
  fi
}

validate_regular_input() {
  local path="$1"
  local label="$2"
  [[ ! -L "$path" ]] || die "refusing symlinked ${label}: $path"
  [[ -f "$path" ]] || die "${label} is not a regular file: $path"
  [[ -r "$path" ]] || die "${label} is not readable: $path"
  [[ -s "$path" ]] || die "${label} is empty (0 bytes): $path"
}

resolve_binary_source() {
  if [[ -n "$BINARY_ARG" ]]; then
    BINARY_MODE="binary"
    BINARY_SRC="$BINARY_ARG"
    SKIP_BUILD=1
    validate_regular_input "$BINARY_SRC" "prebuilt binary"
  elif [[ "$SKIP_BUILD" -eq 0 && ! -f "$ROOT/Cargo.toml" && ( -e "$ROOT/omatainer" || -L "$ROOT/omatainer" ) ]]; then
    BINARY_MODE="tarball"
    BINARY_SRC="$ROOT/omatainer"
    SKIP_BUILD=1
    validate_regular_input "$BINARY_SRC" "bundled binary"
  elif [[ "$SKIP_BUILD" -eq 1 ]]; then
    BINARY_MODE="skip-build"
    if [[ ! -f "$ROOT/Cargo.toml" && ( -e "$ROOT/omatainer" || -L "$ROOT/omatainer" ) && ! -e "$ROOT/target/release/omatainer" ]]; then
      BINARY_SRC="$ROOT/omatainer"
      validate_regular_input "$BINARY_SRC" "bundled binary"
    else
      BINARY_SRC="$ROOT/target/release/omatainer"
      [[ -e "$BINARY_SRC" || -L "$BINARY_SRC" ]] || die "--skip-build requested but $BINARY_SRC does not exist"
      validate_regular_input "$BINARY_SRC" "release binary"
    fi
  else
    BINARY_MODE="source"
    BINARY_SRC="$ROOT/target/release/omatainer"
  fi
}

detect_omarchy() {
  command -v omarchy >/dev/null 2>&1 \
    || [[ -d "$XDG_CONFIG_HOME/omarchy" ]] \
    || [[ -f "$XDG_CONFIG_HOME/hypr/hyprland.lua" ]]
}

check_prereqs() {
  if [[ "$BINARY_MODE" == "source" ]]; then
    [[ -f "$ROOT/Cargo.toml" ]] || die "Cargo.toml not found in $ROOT (pass --binary <path> or run ./install.sh for a prebuilt download)"
    command -v cargo >/dev/null 2>&1 || die "cargo not found (run ./install.sh for a prebuilt Linux x86_64 binary, or install Rust via https://rustup.rs)"
    command -v cc >/dev/null 2>&1 || die "C compiler 'cc' not found (Arch/Omarchy: sudo pacman -S base-devel | Debian/Ubuntu: sudo apt install build-essential | Fedora: sudo dnf install gcc)"
    command -v pkg-config >/dev/null 2>&1 || die "pkg-config not found (Arch/Omarchy: sudo pacman -S pkgconf | Debian/Ubuntu: sudo apt install pkg-config | Fedora: sudo dnf install pkgconf-pkg-config)"
    if ! pkg-config --exists alsa; then
      die "ALSA development headers not found (Arch/Omarchy: sudo pacman -S alsa-lib | Debian/Ubuntu: sudo apt install libasound2-dev | Fedora: sudo dnf install alsa-lib-devel)"
    fi
  fi

  if [[ "$BIN_ONLY" -eq 0 ]] && detect_omarchy; then
    local p
    for p in \
      "$XDG_CONFIG_HOME/hypr/hyprland.lua" \
      "$XDG_CONFIG_HOME/hypr/bindings.lua" \
      "$XDG_CONFIG_HOME/omarchy/shell.json" \
      "$XDG_CONFIG_HOME/omarchy/extensions/omarchy-menu.jsonc"; do
      if [[ -f "$p" ]]; then
        command -v python3 >/dev/null 2>&1 || die "python3 is required to patch Omarchy/Hyprland configs (or run with --bin-only)"
        break
      fi
    done
  fi
}

register_temp() {
  STAGING_TEMPS+=("$1")
}

init_transaction() {
  if [[ "$DRY_RUN" -eq 1 ]]; then
    return 0
  fi
  local old_umask
  old_umask="$(umask)"
  umask 077
  TX_DIR="$(mktemp -d)"
  mkdir -p "$TX_DIR/backups"
  MANIFEST="$TX_DIR/manifest.tsv"
  : > "$MANIFEST"
  umask "$old_umask"
}

record_file_target() {
  local target="$1"
  [[ "$DRY_RUN" -eq 0 ]] || return 0
  if [[ -e "$target" || -L "$target" ]]; then
    BACKUP_SEQ=$((BACKUP_SEQ + 1))
    local bak="$TX_DIR/backups/f_${BACKUP_SEQ}"
    local real_target="$target"
    if [[ -L "$target" ]]; then
      real_target="$(readlink -f "$target")"
    fi
    cp -p -- "$real_target" "$bak"
    printf 'EXIST\t%s\t%s\n' "$real_target" "$bak" >> "$MANIFEST"
  else
    printf 'NEW\t%s\t\n' "$target" >> "$MANIFEST"
  fi
}

record_dir_new() {
  local dir="$1"
  [[ "$DRY_RUN" -eq 0 ]] || return 0
  printf 'DIR_NEW\t%s\t\n' "$dir" >> "$MANIFEST"
}

record_dir_swap() {
  local target="$1"
  local bak="$2"
  [[ "$DRY_RUN" -eq 0 ]] || return 0
  printf 'DIR_EXIST\t%s\t%s\n' "$target" "$bak" >> "$MANIFEST"
}

hyprland_reachable() {
  [[ -n "${HYPRLAND_INSTANCE_SIGNATURE:-}" ]] || return 1
  command -v hyprctl >/dev/null 2>&1 || return 1
  hyprctl version >/dev/null 2>&1
}

capture_hypr_errors() {
  local out rc=0
  out="$(hyprctl configerrors 2>&1)" || rc=$?
  if [[ "$rc" -ne 0 ]]; then
    printf '%s\n' "$out"
    return "$rc"
  fi
  # Filter blank lines and benign "ok" status.
  local line
  while IFS= read -r line; do
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    if [[ -n "$line" && "$line" != "ok" ]]; then
      printf '%s\n' "$line"
    fi
  done <<< "$out"
  return 0
}

rollback() {
  if [[ "$ROLLBACK_DONE" -eq 1 || "$DRY_RUN" -eq 1 || -z "$MANIFEST" || ( ! -s "$MANIFEST" && "$HYPR_MODIFIED" -eq 0 ) ]]; then
    return 0
  fi
  ROLLBACK_DONE=1
  warn "installation failed or interrupted; rolling back changes"

  local -a lines=()
  local line
  if [[ -f "$MANIFEST" ]]; then
    while IFS= read -r line; do
      lines+=("$line")
    done < "$MANIFEST"
  fi

  local i kind target bak tmp_restore
  for ((i = ${#lines[@]} - 1; i >= 0; i--)); do
    IFS=$'\t' read -r kind target bak <<< "${lines[$i]}"
    case "$kind" in
      EXIST)
        if [[ -f "$bak" ]]; then
          tmp_restore="$(mktemp "$(dirname "$target")/.omatainer.restore.XXXXXX" 2>/dev/null || true)"
          if [[ -n "$tmp_restore" ]]; then
            cp -p -- "$bak" "$tmp_restore" && mv -f -- "$tmp_restore" "$target" || rm -f -- "$tmp_restore"
          fi
        fi
        ;;
      NEW)
        rm -f -- "$target" || true
        ;;
      DIR_EXIST)
        if [[ -d "$bak" ]]; then
          rm -rf -- "$target" || true
          mv -- "$bak" "$target" || true
        fi
        ;;
      DIR_NEW)
        rm -rf -- "$target" || true
        ;;
    esac
  done

  if [[ "$HYPR_MODIFIED" -eq 1 ]] && hyprland_reachable; then
    hyprctl reload >/dev/null 2>&1 || true
  fi
}

cleanup_tx() {
  local rc=$?
  if (( CLEANUP_DONE == 1 )); then
    return "$rc"
  fi
  CLEANUP_DONE=1
  trap '' INT TERM HUP
  set +e
  if [[ "$COMMITTED" -eq 0 ]]; then
    rollback
  elif [[ -n "$PLUGIN_BAK" && -d "$PLUGIN_BAK" ]]; then
    rm -rf -- "$PLUGIN_BAK" || true
  fi
  local t
  for t in "${STAGING_TEMPS[@]:-}"; do
    [[ -n "$t" ]] || continue
    rm -rf -- "$t" 2>/dev/null || true
  done
  if [[ -n "$TX_DIR" && -d "$TX_DIR" ]]; then
    rm -rf -- "$TX_DIR" || true
  fi
  return "$rc"
}

on_signal() {
  local code="$1"
  trap '' INT TERM HUP
  set +e
  if [[ -n "${CHILD_PID:-}" ]]; then
    kill -TERM "$CHILD_PID" 2>/dev/null || true
    wait "$CHILD_PID" 2>/dev/null || true
  fi
  CHILD_PID=""
  exit "$code"
}

trap cleanup_tx EXIT
trap 'on_signal 130' INT
trap 'on_signal 143' TERM
trap 'on_signal 129' HUP

# Pure-bash Desktop Entry Exec value escaping (no sed, no python3).
escape_desktop_exec() {
  local raw="$1"
  local escaped=""
  local i ch
  local needs_quote=0
  for ((i = 0; i < ${#raw}; i++)); do
    ch="${raw:$i:1}"
    case "$ch" in
      ' '| $'\t' | '"' | "'" | '\' | '>' | '<' | '~' | '|' | '&' | ';' | '$' | '*' | '?' | '#' | '(' | ')' | '`')
        needs_quote=1
        ;;
    esac
  done
  if [[ "$needs_quote" -eq 1 ]]; then
    escaped='"'
    for ((i = 0; i < ${#raw}; i++)); do
      ch="${raw:$i:1}"
      case "$ch" in
        '\')
          # Desktop Entry string unescaping runs before Exec quoting, so literal '\' needs '\\\\'.
          escaped+='\\\\'
          ;;
        '"'|'`'|'$')
          # Literal '"', '`', '$' inside Exec quotes need '\\' + char after string unescaping.
          escaped+="\\\\$ch"
          ;;
        '%')
          escaped+="%%"
          ;;
        *)
          escaped+="$ch"
          ;;
      esac
    done
    escaped+='"'
  else
    escaped="${raw//%/%%}"
  fi
  printf '%s' "$escaped"
}

atomic_install_file() {
  local src="$1"
  local dst="$2"
  local mode="$3"
  validate_regular_input "$src" "installer asset"
  if [[ -L "$dst" ]]; then
    die "refusing to overwrite symlinked app target: $dst"
  fi
  if [[ "$DRY_RUN" -eq 1 ]]; then
    echo "dry-run: would install $dst (mode $mode)"
    return 0
  fi
  mkdir -p "$(dirname "$dst")"
  record_file_target "$dst"
  local tmp
  tmp="$(mktemp "$(dirname "$dst")/.omatainer.tmp.XXXXXX")"
  register_temp "$tmp"
  cp -P -- "$src" "$tmp"
  [[ ! -L "$tmp" && -f "$tmp" && -s "$tmp" ]] || die "staged file verification failed: $tmp"
  chmod "$mode" "$tmp"
  mv -f -- "$tmp" "$dst"
}

build_binary() {
  case "$BINARY_MODE" in
    binary|tarball)
      if [[ "$DRY_RUN" -eq 1 ]]; then
        echo "dry-run: would use prebuilt binary: $BINARY_SRC"
      else
        info "using prebuilt binary: $BINARY_SRC"
      fi
      return 0
      ;;
    skip-build)
      if [[ "$DRY_RUN" -eq 1 ]]; then
        echo "dry-run: would reuse existing binary: $BINARY_SRC (--skip-build)"
      else
        info "skipping cargo build (--skip-build)"
      fi
      return 0
      ;;
    source)
      if [[ "$DRY_RUN" -eq 1 ]]; then
        echo "dry-run: would run cargo build --release --manifest-path $ROOT/Cargo.toml"
        return 0
      fi
      info "building omatainer (release)"
      local build_rc=0
      cargo build --release --manifest-path "$ROOT/Cargo.toml" < /dev/null &
      CHILD_PID=$!
      wait "$CHILD_PID" || build_rc=$?
      CHILD_PID=""
      return "$build_rc"
      ;;
  esac
}

smoke_test_staged_binary() {
  local bin="$1"
  local out=""
  local rc=0
  out="$("$bin" --version 2>&1)" || rc=$?
  if [[ "$rc" -ne 0 ]]; then
    if [[ "$out" == *"GLIBC_"* ]]; then
      die "prebuilt binary is incompatible with this system's glibc ($out). No files were changed. Build from source instead: git clone https://github.com/michaelmonetized/omatainer.git && cd omatainer && ./scripts/install-omarchy.sh"
    elif [[ "$out" == *"libasound.so"* ]]; then
      die "missing ALSA runtime library ($out). No files were changed. Install it first (Arch/Omarchy: sudo pacman -S alsa-lib | Ubuntu 24.04+: sudo apt install libasound2t64 | Debian 12 / Ubuntu 22.04: sudo apt install libasound2 | Fedora: sudo dnf install alsa-lib) and retry."
    elif [[ "$out" == *"ld-linux-x86-64.so"* || "$out" == *"No such file or directory"* || "$out" == *"required file not found"* ]]; then
      die "prebuilt binary cannot execute on this dynamic loader ($out). No files were changed. On NixOS enable programs.nix-ld, or build from source on musl/non-standard Linux."
    else
      die "staged binary smoke test failed (exit $rc: $out). No files were changed."
    fi
  fi
  local first_line="${out%%$'\n'*}"
  if [[ "$first_line" != omatainer\ * ]]; then
    die "staged binary failed version check (expected 'omatainer <version>', got '$first_line'). No files were changed."
  fi
  INSTALLED_VERSION="$first_line"
}

install_binary() {
  local src="$BINARY_SRC"
  local dst="$BIN/omatainer"
  if [[ -L "$dst" ]]; then
    die "refusing to overwrite symlinked binary target: $dst"
  fi
  if [[ "$DRY_RUN" -eq 1 ]]; then
    echo "dry-run: would atomically install $dst from $src"
    return 0
  fi
  validate_regular_input "$src" "omatainer binary"
  if [[ -e "$dst" ]]; then
    WAS_UPGRADE=1
  fi
  mkdir -p "$BIN"
  local tmp
  tmp="$(mktemp "$BIN/.omatainer.tmp.XXXXXX")"
  register_temp "$tmp"
  cp -P -- "$src" "$tmp"
  [[ ! -L "$tmp" && -f "$tmp" && -s "$tmp" ]] || die "staged binary verification failed: $tmp"
  chmod 0755 "$tmp"
  if [[ ! -s "$tmp" || ! -x "$tmp" ]]; then
    rm -f -- "$tmp"
    die "staged binary verification failed: $tmp"
  fi
  smoke_test_staged_binary "$tmp"
  record_file_target "$dst"
  mv -f -- "$tmp" "$dst"
}

install_desktop_and_icon() {
  local desktop_src="$ROOT/contrib/org.omarchy.omatainer.desktop"
  local icon_src="$ROOT/contrib/org.omarchy.omatainer.svg"
  local desktop_dst="$APP/org.omarchy.omatainer.desktop"
  local icon_dst="$ICON_DIR/org.omarchy.omatainer.svg"
  local exec_val
  exec_val="$(escape_desktop_exec "$BIN/omatainer")"

  validate_regular_input "$desktop_src" "desktop entry template"
  validate_regular_input "$icon_src" "application icon"
  if [[ -L "$desktop_dst" ]]; then
    die "refusing to overwrite symlinked desktop file: $desktop_dst"
  fi
  if [[ "$DRY_RUN" -eq 1 ]]; then
    echo "dry-run: would install $desktop_dst with Exec=$exec_val"
    echo "dry-run: would install $icon_dst"
    echo "dry-run: would ensure config dir $CONFIG_DIR"
    return 0
  fi

  mkdir -p "$APP" "$ICON_DIR" "$CONFIG_DIR"
  record_file_target "$desktop_dst"
  local tmp_desktop
  tmp_desktop="$(mktemp "$APP/.omatainer.desktop.tmp.XXXXXX")"
  register_temp "$tmp_desktop"
  local line
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" == Exec=* ]]; then
      printf 'Exec=%s\n' "$exec_val"
    else
      printf '%s\n' "$line"
    fi
  done < "$desktop_src" > "$tmp_desktop"
  chmod 0644 "$tmp_desktop"
  mv -f -- "$tmp_desktop" "$desktop_dst"

  atomic_install_file "$icon_src" "$icon_dst" 0644
}

install_plugin() {
  if [[ -L "$PLUGIN" ]]; then
    die "refusing to overwrite symlinked plugin directory: $PLUGIN"
  fi
  if [[ "$DRY_RUN" -eq 1 ]]; then
    echo "dry-run: would stage, validate, and swap Quickshell plugin at $PLUGIN"
    return 0
  fi

  local plugin_parent
  plugin_parent="$(dirname "$PLUGIN")"
  mkdir -p "$plugin_parent"
  local staged
  staged="$(mktemp -d "$plugin_parent/.omatainer.tmp.XXXXXX")"
  register_temp "$staged"

  # Copy all regular non-symlink files from plugin/ dynamically (plugin validate forbids symlinks).
  local f
  for f in "$ROOT/plugin"/*; do
    [[ -e "$f" || -L "$f" ]] || continue
    validate_regular_input "$f" "plugin file"
    cp -P -- "$f" "$staged/$(basename "$f")"
  done

  if command -v omarchy >/dev/null 2>&1; then
    if ! omarchy plugin validate "$staged"; then
      rm -rf -- "$staged"
      die "omarchy plugin validate failed for staged plugin"
    fi
  else
    warn "omarchy CLI not found; skipping plugin validation"
  fi

  if [[ -d "$PLUGIN" ]]; then
    # Dot-prefixed backup so Quickshell PluginRegistry.qml ignores it during swap.
    PLUGIN_BAK="$(mktemp -d "$plugin_parent/.omatainer.bak.XXXXXX")"
    rmdir "$PLUGIN_BAK"
    record_dir_swap "$PLUGIN" "$PLUGIN_BAK"
    mv -- "$PLUGIN" "$PLUGIN_BAK"
    if ! mv -- "$staged" "$PLUGIN"; then
      mv -- "$PLUGIN_BAK" "$PLUGIN" || true
      rm -rf -- "$staged" || true
      PLUGIN_BAK=""
      die "failed to swap Quickshell plugin directory"
    fi
  else
    record_dir_new "$PLUGIN"
    mv -- "$staged" "$PLUGIN"
  fi
}

patch_omarchy_configs() {
  local patcher="$ROOT/scripts/patch-omarchy-configs.py"
  validate_regular_input "$patcher" "config patcher"
  local -a dry_flag=()
  if [[ "$DRY_RUN" -eq 1 ]]; then
    dry_flag=(--dry-run)
  fi

  local hypr_conf="$XDG_CONFIG_HOME/hypr/hyprland.lua"
  local bindings_conf="$XDG_CONFIG_HOME/hypr/bindings.lua"
  local shell_conf="$XDG_CONFIG_HOME/omarchy/shell.json"
  local menu_conf="$XDG_CONFIG_HOME/omarchy/extensions/omarchy-menu.jsonc"

  if [[ -d "$XDG_CONFIG_HOME/hypr" ]] && { [[ -f "$hypr_conf" || -f "$bindings_conf" || -d "$HYPR_APPS" ]]; }; then
    if hyprland_reachable; then
      HYPR_BASELINE_ERRORS="$(capture_hypr_errors || true)"
    fi
    info "installing Hyprland window rules"
    atomic_install_file "$ROOT/contrib/omatainer.lua" "$HYPR_APPS/omatainer.lua" 0644
    HYPR_MODIFIED=1

    if [[ -f "$hypr_conf" ]]; then
      record_file_target "$hypr_conf"
      python3 -I -B "$patcher" "${dry_flag[@]}" hyprland "$hypr_conf"
    else
      warn "$hypr_conf not found; skipping hyprland.lua require patch"
    fi

    if [[ -f "$bindings_conf" ]]; then
      record_file_target "$bindings_conf"
      python3 -I -B "$patcher" "${dry_flag[@]}" bindings "$bindings_conf"
      BINDINGS_PATCHED=1
    else
      warn "$bindings_conf not found; skipping bindings.lua patch"
    fi
  else
    warn "$XDG_CONFIG_HOME/hypr Omarchy Lua config not found; skipping Hyprland integration"
  fi

  if [[ -f "$shell_conf" ]]; then
    record_file_target "$shell_conf"
    python3 -I -B "$patcher" "${dry_flag[@]}" shell "$shell_conf"
  else
    warn "$shell_conf not found; skipping Quickshell bar layout patch"
  fi

  if [[ -f "$menu_conf" ]]; then
    record_file_target "$menu_conf"
    python3 -I -B "$patcher" "${dry_flag[@]}" menu "$menu_conf"
  else
    warn "$menu_conf not found; skipping omarchy-menu.jsonc patch"
  fi
}

install_theme_hook() {
  local hook="$HOOK_DIR/omatainer-reload"
  if [[ -L "$hook" ]]; then
    die "refusing to overwrite symlinked theme hook: $hook"
  fi
  if [[ "$DRY_RUN" -eq 1 ]]; then
    echo "dry-run: would install theme reload hook $hook"
    return 0
  fi
  mkdir -p "$HOOK_DIR"
  record_file_target "$hook"
  local tmp
  tmp="$(mktemp "$HOOK_DIR/.omatainer-reload.tmp.XXXXXX")"
  register_temp "$tmp"
  cat > "$tmp" <<'HOOK'
#!/usr/bin/env bash
# Trigger immediate Omarchy theme/font reload on a running omatainer instance.
"${HOME:?}/.local/bin/omatainer" ctl reload-theme >/dev/null 2>&1 || true
HOOK
  chmod 0755 "$tmp"
  mv -f -- "$tmp" "$hook"
}

validate_hyprland() {
  if [[ "$DRY_RUN" -eq 1 || "$HYPR_MODIFIED" -eq 0 ]]; then
    return 0
  fi
  if ! hyprland_reachable; then
    warn "Hyprland session not reachable; skipping hyprctl reload validation"
    return 0
  fi

  info "validating Hyprland configuration"
  local reload_log="$TX_DIR/hyprctl-reload.out"
  local reload_rc=0
  hyprctl reload >"$reload_log" 2>&1 &
  CHILD_PID=$!
  wait "$CHILD_PID" || reload_rc=$?
  CHILD_PID=""
  if [[ "$reload_rc" -ne 0 ]]; then
    local reload_out=""
    reload_out="$(cat "$reload_log" 2>/dev/null || true)"
    die "hyprctl reload failed: $reload_out"
  fi

  local after_errors=""
  if ! after_errors="$(capture_hypr_errors)"; then
    die "hyprctl configerrors failed: $after_errors"
  fi

  if [[ -n "$after_errors" ]]; then
    local line new_errors=""
    while IFS= read -r line; do
      [[ -n "$line" ]] || continue
      if ! grep -Fxq -- "$line" <<< "$HYPR_BASELINE_ERRORS"; then
        new_errors+="${line}"$'\n'
      fi
    done <<< "$after_errors"
    if [[ -n "$new_errors" ]]; then
      die "Hyprland reported new configuration errors after install:
$new_errors"
    fi
  fi
}

restart_stale_follower() {
  [[ "$DRY_RUN" -eq 0 ]] || return 0
  local expected_bin proc_dir pid
  expected_bin="$BIN/omatainer"
  for proc_dir in /proc/[0-9]*; do
    [[ -O "$proc_dir" && -r "$proc_dir/cmdline" ]] || continue
    pid="${proc_dir#/proc/}"
    local -a argv=()
    local arg
    while IFS= read -r -d '' arg; do
      argv+=("$arg")
    done < "$proc_dir/cmdline" 2>/dev/null || continue
    if [[ "${#argv[@]}" -eq 3 && "${argv[0]}" == "$expected_bin" && "${argv[1]}" == "ctl" && "${argv[2]}" == "follow" ]]; then
      kill -TERM "$pid" 2>/dev/null || true
    fi
  done
}

print_summary() {
  if [[ "$DRY_RUN" -eq 1 ]]; then
    info "dry-run complete (no files changed)"
    return 0
  fi

  local label="${INSTALLED_VERSION:-omatainer}"
  if [[ "$WAS_UPGRADE" -eq 1 ]]; then
    info "done: upgraded ${label} (${INSTALL_MODE})"
  else
    info "done: installed ${label} (${INSTALL_MODE})"
  fi

  echo "    App launcher:  Open \"Omatainer\" from your desktop application menu"
  if [[ ":$PATH:" == *":$BIN:"* ]]; then
    echo "    Terminal:      omatainer"
  else
    echo "    Terminal:      $BIN/omatainer"
  fi

  if [[ "$BIN_ONLY" -eq 0 && "$BINDINGS_PATCHED" -eq 1 ]]; then
    echo "    Hotkeys:       SUPER+O (launch/focus), SUPER+SHIFT+SPACE (play/stop)"
  fi

  if [[ "$WAS_UPGRADE" -eq 1 ]]; then
    echo "    Upgrade note:  Restart any open Omatainer window to switch to ${label}."
  fi
  echo "    First sound:   Press SPACE inside Omatainer to play the built-in sketch (press ? or F1 for shortcuts)."

  if [[ ":$PATH:" != *":$BIN:"* ]]; then
    warn "$BIN is not in your PATH. Run $BIN/omatainer directly, or add it with: export PATH=\"\$HOME/.local/bin:\$PATH\" (fish: fish_add_path ~/.local/bin)"
  fi
}

main() {
  parse_args "$@"
  reject_root
  resolve_home
  XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
  XDG_DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
  BIN="$HOME/.local/bin"
  APP="$XDG_DATA_HOME/applications"
  ICON_DIR="$XDG_DATA_HOME/icons/hicolor/scalable/apps"
  CONFIG_DIR="$XDG_CONFIG_HOME/omatainer"
  PLUGIN="$XDG_CONFIG_HOME/omarchy/plugins/omatainer"
  HYPR_APPS="$XDG_CONFIG_HOME/hypr/apps"
  HOOK_DIR="$XDG_CONFIG_HOME/omarchy/hooks/theme-set.d"

  resolve_binary_source
  check_prereqs
  init_transaction
  build_binary

  info "installing binary, desktop entry, and icon"
  install_binary
  install_desktop_and_icon

  if [[ "$BIN_ONLY" -eq 0 ]]; then
    if detect_omarchy; then
      INSTALL_MODE="Omarchy"
      info "installing Quickshell plugin"
      install_plugin
      patch_omarchy_configs
      install_theme_hook
      validate_hyprland
    else
      INSTALL_MODE="standalone Linux"
      info "Omarchy not detected; installed standalone Linux binary, desktop launcher, and icon"
    fi
  else
    INSTALL_MODE="standalone Linux"
  fi

  if [[ "$DRY_RUN" -eq 0 ]]; then
    command -v update-desktop-database >/dev/null 2>&1 && update-desktop-database "$APP" >/dev/null 2>&1 || true
    command -v gtk-update-icon-cache >/dev/null 2>&1 && gtk-update-icon-cache -f "$XDG_DATA_HOME/icons/hicolor" >/dev/null 2>&1 || true
    COMMITTED=1
    restart_stale_follower
  fi

  print_summary
}

main "$@"
