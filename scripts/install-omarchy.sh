#!/usr/bin/env bash
# Install omatainer transactionally on Omarchy (full desktop integration)
# or standalone Linux (--bin-only).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN_ONLY=0
SKIP_BUILD=0
DRY_RUN=0
COMMITTED=0
ROLLBACK_DONE=0
HYPR_MODIFIED=0
BINDINGS_PATCHED=0
TX_DIR=""
MANIFEST=""
BACKUP_SEQ=0
PLUGIN_BAK=""
HYPR_BASELINE_ERRORS=""
STAGING_TEMPS=()

usage() {
  cat <<'EOF'
Usage: scripts/install-omarchy.sh [OPTIONS]

Install omatainer on Omarchy (binary, desktop entry, icon, Quickshell plugin,
Hyprland rules/keybinds, theme hook) or standalone Linux (--bin-only).

Options:
  --bin-only    Install only binary, .desktop entry, icon, and config dir
                (no Omarchy plugin, Hyprland rules, or python3 required)
  --skip-build  Install existing target/release/omatainer without running cargo
  --dry-run     Print planned actions without modifying any files
  -h, --help    Show this help message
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
  export HOME
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --bin-only)
        BIN_ONLY=1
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
}

check_prereqs() {
  if [[ "$SKIP_BUILD" -eq 0 ]]; then
    command -v cargo >/dev/null 2>&1 || die "cargo not found (install Rust via https://rustup.rs or your distro package manager)"
    command -v cc >/dev/null 2>&1 || die "C compiler 'cc' not found (Arch/Omarchy: sudo pacman -S base-devel | Debian/Ubuntu: sudo apt install build-essential | Fedora: sudo dnf install gcc)"
    command -v pkg-config >/dev/null 2>&1 || die "pkg-config not found (Arch/Omarchy: sudo pacman -S pkgconf | Debian/Ubuntu: sudo apt install pkg-config | Fedora: sudo dnf install pkgconf-pkg-config)"
    if ! pkg-config --exists alsa; then
      die "ALSA development headers not found (Arch/Omarchy: sudo pacman -S alsa-lib | Debian/Ubuntu: sudo apt install libasound2-dev | Fedora: sudo dnf install alsa-lib-devel)"
    fi
  else
    [[ -f "$ROOT/target/release/omatainer" ]] || die "--skip-build requested but $ROOT/target/release/omatainer does not exist"
  fi

  if [[ "$BIN_ONLY" -eq 0 ]]; then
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
    cp -p "$real_target" "$bak"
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
  if [[ "$ROLLBACK_DONE" -eq 1 || "$DRY_RUN" -eq 1 || -z "$MANIFEST" || ! -f "$MANIFEST" ]]; then
    return 0
  fi
  ROLLBACK_DONE=1
  warn "installation failed or interrupted; rolling back changes"

  local -a lines=()
  local line
  while IFS= read -r line; do
    lines+=("$line")
  done < "$MANIFEST"

  local i kind target bak tmp_restore
  for ((i = ${#lines[@]} - 1; i >= 0; i--)); do
    IFS=$'\t' read -r kind target bak <<< "${lines[$i]}"
    case "$kind" in
      EXIST)
        if [[ -f "$bak" ]]; then
          tmp_restore="$(mktemp "$(dirname "$target")/.omatainer.restore.XXXXXX" 2>/dev/null || true)"
          if [[ -n "$tmp_restore" ]]; then
            cp -p "$bak" "$tmp_restore" && mv -f "$tmp_restore" "$target" || rm -f "$tmp_restore"
          fi
        fi
        ;;
      NEW)
        rm -f "$target" || true
        ;;
      DIR_EXIST)
        if [[ -d "$bak" ]]; then
          rm -rf "$target" || true
          mv "$bak" "$target" || true
        fi
        ;;
      DIR_NEW)
        rm -rf "$target" || true
        ;;
    esac
  done

  if [[ "$HYPR_MODIFIED" -eq 1 ]] && hyprland_reachable; then
    hyprctl reload >/dev/null 2>&1 || true
  fi
}

cleanup_tx() {
  if [[ "$COMMITTED" -eq 0 ]]; then
    rollback
  elif [[ -n "$PLUGIN_BAK" && -d "$PLUGIN_BAK" ]]; then
    rm -rf "$PLUGIN_BAK" || true
  fi
  local t
  for t in "${STAGING_TEMPS[@]:-}"; do
    [[ -n "$t" ]] || continue
    rm -rf "$t" 2>/dev/null || true
  done
  if [[ -n "$TX_DIR" && -d "$TX_DIR" ]]; then
    rm -rf "$TX_DIR" || true
  fi
}

on_signal() {
  local code="$1"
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
  cp "$src" "$tmp"
  chmod "$mode" "$tmp"
  mv -f "$tmp" "$dst"
}

build_binary() {
  if [[ "$SKIP_BUILD" -eq 1 ]]; then
    info "skipping cargo build (--skip-build)"
    return 0
  fi
  if [[ "$DRY_RUN" -eq 1 ]]; then
    echo "dry-run: would run cargo build --release --manifest-path $ROOT/Cargo.toml"
    return 0
  fi
  info "building omatainer (release)"
  cargo build --release --manifest-path "$ROOT/Cargo.toml"
}

install_binary() {
  local src="$ROOT/target/release/omatainer"
  local dst="$BIN/omatainer"
  if [[ -L "$dst" ]]; then
    die "refusing to overwrite symlinked binary target: $dst"
  fi
  if [[ "$DRY_RUN" -eq 1 ]]; then
    echo "dry-run: would atomically install $dst"
    return 0
  fi
  [[ -f "$src" ]] || die "built binary not found at $src"
  mkdir -p "$BIN"
  record_file_target "$dst"
  local tmp
  tmp="$(mktemp "$BIN/.omatainer.tmp.XXXXXX")"
  register_temp "$tmp"
  cp "$src" "$tmp"
  chmod 0755 "$tmp"
  if [[ ! -s "$tmp" || ! -x "$tmp" ]]; then
    rm -f "$tmp"
    die "staged binary verification failed: $tmp"
  fi
  mv -f "$tmp" "$dst"
}

install_desktop_and_icon() {
  local desktop_dst="$APP/org.omarchy.omatainer.desktop"
  local icon_dst="$ICON_DIR/org.omarchy.omatainer.svg"
  local exec_val
  exec_val="$(escape_desktop_exec "$BIN/omatainer")"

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
  done < "$ROOT/contrib/org.omarchy.omatainer.desktop" > "$tmp_desktop"
  chmod 0644 "$tmp_desktop"
  mv -f "$tmp_desktop" "$desktop_dst"

  atomic_install_file "$ROOT/contrib/org.omarchy.omatainer.svg" "$icon_dst" 0644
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

  # Copy all files from plugin/ dynamically (plugin validate forbids symlinks).
  local f
  for f in "$ROOT/plugin"/*; do
    [[ -f "$f" ]] || continue
    cp -f "$f" "$staged/$(basename "$f")"
  done

  if command -v omarchy >/dev/null 2>&1; then
    if ! omarchy plugin validate "$staged"; then
      rm -rf "$staged"
      die "omarchy plugin validate failed for staged plugin"
    fi
  else
    warn "omarchy CLI not found; skipping plugin validation"
  fi

  if [[ -d "$PLUGIN" ]]; then
    # Dot-prefixed backup so Quickshell PluginRegistry.qml ignores it during swap.
    PLUGIN_BAK="$(mktemp -d "$plugin_parent/.omatainer.bak.XXXXXX")"
    rmdir "$PLUGIN_BAK"
    mv "$PLUGIN" "$PLUGIN_BAK"
    if ! mv "$staged" "$PLUGIN"; then
      mv "$PLUGIN_BAK" "$PLUGIN" || true
      rm -rf "$staged" || true
      PLUGIN_BAK=""
      die "failed to swap Quickshell plugin directory"
    fi
    record_dir_swap "$PLUGIN" "$PLUGIN_BAK"
  else
    mv "$staged" "$PLUGIN"
    record_dir_new "$PLUGIN"
  fi
}

patch_omarchy_configs() {
  local patcher="$ROOT/scripts/patch-omarchy-configs.py"
  local -a dry_flag=()
  if [[ "$DRY_RUN" -eq 1 ]]; then
    dry_flag=(--dry-run)
  fi

  local hypr_conf="$XDG_CONFIG_HOME/hypr/hyprland.lua"
  local bindings_conf="$XDG_CONFIG_HOME/hypr/bindings.lua"
  local shell_conf="$XDG_CONFIG_HOME/omarchy/shell.json"
  local menu_conf="$XDG_CONFIG_HOME/omarchy/extensions/omarchy-menu.jsonc"

  if [[ -d "$XDG_CONFIG_HOME/hypr" ]]; then
    if hyprland_reachable; then
      HYPR_BASELINE_ERRORS="$(capture_hypr_errors || true)"
    fi
    info "installing Hyprland window rules"
    atomic_install_file "$ROOT/contrib/omatainer.lua" "$HYPR_APPS/omatainer.lua" 0644
    HYPR_MODIFIED=1

    if [[ -f "$hypr_conf" ]]; then
      record_file_target "$hypr_conf"
      python3 "$patcher" "${dry_flag[@]}" hyprland "$hypr_conf"
    else
      warn "$hypr_conf not found; skipping hyprland.lua require patch"
    fi

    if [[ -f "$bindings_conf" ]]; then
      record_file_target "$bindings_conf"
      python3 "$patcher" "${dry_flag[@]}" bindings "$bindings_conf"
      BINDINGS_PATCHED=1
    else
      warn "$bindings_conf not found; skipping bindings.lua patch"
    fi
  else
    warn "$XDG_CONFIG_HOME/hypr not found; skipping Hyprland integration"
  fi

  if [[ -f "$shell_conf" ]]; then
    record_file_target "$shell_conf"
    python3 "$patcher" "${dry_flag[@]}" shell "$shell_conf"
  else
    warn "$shell_conf not found; skipping Quickshell bar layout patch"
  fi

  if [[ -f "$menu_conf" ]]; then
    record_file_target "$menu_conf"
    python3 "$patcher" "${dry_flag[@]}" menu "$menu_conf"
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
  mv -f "$tmp" "$hook"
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
  local reload_out
  if ! reload_out="$(hyprctl reload 2>&1)"; then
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
      if ! printf '%s\n' "$HYPR_BASELINE_ERRORS" | grep -Fxq -- "$line"; then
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
  local my_uid expected_bin proc_dir pid owner
  my_uid="$(id -u)"
  expected_bin="$BIN/omatainer"
  for proc_dir in /proc/[0-9]*; do
    [[ -r "$proc_dir/cmdline" ]] || continue
    pid="${proc_dir#/proc/}"
    owner="$(stat -c %u "$proc_dir" 2>/dev/null || true)"
    [[ "$owner" == "$my_uid" ]] || continue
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
  info "done"
  if [[ ":$PATH:" != *":$BIN:"* ]]; then
    warn "$BIN is not in your PATH. Add it to your shell profile or run:"
    echo "    $BIN/omatainer"
  else
    echo "    omatainer            # launch"
  fi
  if [[ "$BIN_ONLY" -eq 0 && "$BINDINGS_PATCHED" -eq 1 ]]; then
    echo "    SUPER+O              # launch or focus (Hyprland)"
    echo "    SUPER+SHIFT+SPACE    # play/stop from anywhere"
  fi
}

main() {
  parse_args "$@"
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

  check_prereqs
  init_transaction
  build_binary

  info "installing binary, desktop entry, and icon"
  install_binary
  install_desktop_and_icon

  if [[ "$BIN_ONLY" -eq 0 ]]; then
    if [[ -d "$XDG_CONFIG_HOME/omarchy" || -d "$XDG_CONFIG_HOME/hypr" ]] || command -v omarchy >/dev/null 2>&1; then
      info "installing Quickshell plugin"
      install_plugin
      patch_omarchy_configs
      install_theme_hook
      validate_hyprland
    else
      warn "Omarchy/Hyprland directories not detected; installed standalone binary + desktop entry"
    fi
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
