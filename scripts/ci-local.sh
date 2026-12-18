#!/usr/bin/env bash
# Local CI verification suite for Omatainer (michaelmonetized/omatainer).
# Headless, OOM-safe (5 GB RAM / zram), fail-closed (zero GitHub Actions).
#
# Recommended invocation (handles /tmp/fleet-ci-heavy.lock, RAM/swap guard,
# cgroup v2 ceiling, and logging):
#   ~/Projects/fleet-ci/run-ci.sh --no-pull ~/Projects/omatainer
#
# Standalone invocation should serialize heavy Rust builds externally (do NOT
# self-lock inside this script, or run-ci.sh would deadlock):
#   flock -o -w 600 /tmp/fleet-ci-heavy.lock nice -n 10 bash scripts/ci-local.sh
set -euo pipefail

unset CDPATH GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR \
  GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_PREFIX \
  DISPLAY WAYLAND_DISPLAY DBUS_SESSION_BUS_ADDRESS \
  HYPRLAND_INSTANCE_SIGNATURE SWAYSOCK \
  PYTHONPATH PYTHONSTARTUP PYTHONUSERBASE

# Scrub any ambient OMATAINER_* overrides so tests never inherit host runtime
# sockets, version pins, or stale desktop session state.
for _oma_var in "${!OMATAINER_@}"; do
  unset "$_oma_var"
done
unset _oma_var

export PYTHONDONTWRITEBYTECODE=1

usage() {
  cat <<'USAGE'
Usage: scripts/ci-local.sh [options]

Run Omatainer's headless, OOM-safe, fail-closed local CI verification suite:
  1. Shell syntax checks (bash -n) on install.sh and scripts/*.sh
  2. Python syntax checks (py_compile) on scripts/*.py (isolated pycache)
  3. Release integrity & policy hygiene (scripts/check-release-integrity.py)
  4. cargo fmt --all -- --check
  5. cargo clippy --locked --all-targets -- -D warnings
  6. cargo test --locked (compile on disk-backed TMPDIR; run with SUN_LEN-safe TMPDIR)
  7. cargo build --locked
  8. Sandboxed installer & release-helper test suite (scripts/test-install.sh)
  9. Fail-closed gitleaks override check + secret scan (HEAD history, staged, working tree)

Options:
  --frozen        Pass --frozen (--locked --offline) to Cargo
  -h, --help      Show this help and exit

Environment overrides (pass through fleet-ci/run-ci.sh):
  FLEET_CI_REPO_DIR         Override target repository root (non-symlink)
  FLEET_CI_CARGO_OFFLINE=1  Equivalent to --frozen
  CARGO_BUILD_JOBS          Parallel Cargo jobs (default: 2 if >=2560MB avail, else 1)
  RUST_TEST_THREADS         Parallel test threads (default: 2)
USAGE
}

die() {
  printf 'ERROR [ci-local]: %s\n' "$*" >&2
  exit 1
}

die_usage() {
  printf 'ERROR [ci-local]: %s\n' "$*" >&2
  exit 2
}

require_pos_int() {
  local name="$1" val="$2"
  [[ "$val" =~ ^[1-9][0-9]*$ ]] || die "$name must be a positive integer (got '$val')"
}

bootstrap_path() {
  local new_path="" entry
  local -a preferred=(
    "$HOME/.local/bin"
    "$HOME/.vite-plus/bin"
    "$HOME/.bun/bin"
    "$HOME/.cargo/bin"
    "$HOME/.local/share/pnpm"
    "$HOME/.local/share/mise/shims"
  )
  for entry in "${preferred[@]}"; do
    if [[ -d "$entry" ]]; then
      case ":${new_path}:" in
        *":$entry:"*) ;;
        *) new_path="${new_path:+$new_path:}$entry" ;;
      esac
    fi
  done
  local -a old_entries=()
  IFS=':' read -r -a old_entries <<< "${PATH:-}"
  for entry in "${old_entries[@]}"; do
    [[ -n "$entry" ]] || continue
    case ":${new_path}:" in
      *":$entry:"*) ;;
      *) new_path="${new_path:+$new_path:}$entry" ;;
    esac
  done
  export PATH="$new_path"
}

mem_field_mb() {
  local key="$1"
  if [[ -r /proc/meminfo ]]; then
    awk -v k="${key}:" '$1 == k { printf "%d\n", int($2 / 1024); found=1; exit } END { if (!found) print 0 }' /proc/meminfo
  else
    printf '0\n'
  fi
}

CARGO_OFFLINE=0
case "${FLEET_CI_CARGO_OFFLINE:-0}" in
  0) CARGO_OFFLINE=0 ;;
  1) CARGO_OFFLINE=1 ;;
  *) die "FLEET_CI_CARGO_OFFLINE must be 0 or 1 (got '${FLEET_CI_CARGO_OFFLINE}')" ;;
esac

while (( $# > 0 )); do
  case "$1" in
    --frozen) CARGO_OFFLINE=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die_usage "Unknown option: $1 (use --help for usage)" ;;
  esac
done

[[ -n "${HOME:-}" && -d "$HOME" ]] || die "HOME must be an existing directory"
CANON_HOME="$(realpath -e -- "$HOME")"

bootstrap_path

SCRIPT_SOURCE="${BASH_SOURCE[0]}"
[[ -f "$SCRIPT_SOURCE" && ! -L "$SCRIPT_SOURCE" ]] || die "Refusing missing or symlinked script path: $SCRIPT_SOURCE"
SCRIPT_PARENT="$(dirname -- "$SCRIPT_SOURCE")"
[[ -d "$SCRIPT_PARENT" && ! -L "$SCRIPT_PARENT" ]] || die "Refusing symlinked script directory: $SCRIPT_PARENT"
SCRIPT_DIR="$(CDPATH= cd -- "$SCRIPT_PARENT" && pwd -P)"

if [[ -n "${FLEET_CI_REPO_DIR:-}" ]]; then
  repo_arg="$FLEET_CI_REPO_DIR"
  while [[ "$repo_arg" != "/" && "$repo_arg" == */ ]]; do
    repo_arg="${repo_arg%/}"
  done
  [[ -d "$repo_arg" && ! -L "$repo_arg" ]] \
    || die "FLEET_CI_REPO_DIR must be an existing non-symlink directory: $FLEET_CI_REPO_DIR"
  REPO_DIR="$(realpath -e -- "$repo_arg")"
else
  REPO_DIR="$(realpath -e -- "$SCRIPT_DIR/..")"
fi

cd -- "$REPO_DIR"
[[ -f Cargo.toml && ! -L Cargo.toml ]] || die "Cargo.toml missing or symlink in $REPO_DIR"

# Fail-fast required tools (all native build, installer test, and secret-scan tools fail closed)
for tool in bash cargo git python3 cc pkg-config gitleaks sha256sum tar gzip; do
  command -v "$tool" >/dev/null 2>&1 || die "Required tool not found on PATH: $tool"
done
cargo fmt --version >/dev/null 2>&1 || die "rustfmt component not available (cargo fmt --version failed)"
cargo clippy --version >/dev/null 2>&1 || die "clippy component not available (cargo clippy --version failed)"

# Disk-backed TMPDIR strictly inside canonical $HOME (avoid RAM-backed /tmp tmpfs
# for builds and staging).

CI_TMPDIR=""
CI_WORK=""
TEST_TMPDIR=""
CLEANUP_DONE=0
cleanup() {
  local rc=$?
  if (( CLEANUP_DONE == 1 )); then
    return "$rc"
  fi
  CLEANUP_DONE=1
  set +e
  if [[ -n "${TEST_TMPDIR:-}" && -d "$TEST_TMPDIR" ]]; then
    rm -rf -- "$TEST_TMPDIR"
  fi
  if [[ -n "${CI_WORK:-}" && -d "$CI_WORK" ]]; then
    rm -rf -- "$CI_WORK"
  fi
  if [[ -n "${CI_TMPDIR:-}" && -d "$CI_TMPDIR" ]]; then
    rm -rf -- "$CI_TMPDIR"
  fi
  return "$rc"
}
on_signal() {
  local sig_rc="$1"
  trap - INT TERM HUP
  cleanup
  exit "$sig_rc"
}
trap cleanup EXIT
trap 'on_signal 130' INT
trap 'on_signal 143' TERM
trap 'on_signal 129' HUP

use_caller_tmp=0
if [[ -n "${TMPDIR:-}" ]]; then
  tmp_arg="$TMPDIR"
  while [[ "$tmp_arg" != "/" && "$tmp_arg" == */ ]]; do
    tmp_arg="${tmp_arg%/}"
  done
  if [[ -d "$tmp_arg" && ! -L "$tmp_arg" ]]; then
    canon_tmp="$(realpath -e -- "$tmp_arg")"
    if [[ "$canon_tmp" == "$CANON_HOME/"* ]]; then
      export TMPDIR="$canon_tmp"
      use_caller_tmp=1
    fi
  fi
fi
if (( use_caller_tmp == 0 )); then
  [[ ! -L "$CANON_HOME/.cache" ]] || die "Refusing symlink cache directory: $CANON_HOME/.cache"
  mkdir -p "$CANON_HOME/.cache"
  old_umask="$(umask)"
  umask 077
  CI_TMPDIR="$(mktemp -d "$CANON_HOME/.cache/omatainer-ci.XXXXXX")"
  umask "$old_umask"
  export TMPDIR="$CI_TMPDIR"
fi
export TMP="$TMPDIR"
export TEMP="$TMPDIR"

old_umask="$(umask)"
umask 077
CI_WORK="$(mktemp -d "$TMPDIR/omatainer-work.XXXXXX")"
mkdir -p -m 700 -- \
  "$CI_WORK/tmp" \
  "$CI_WORK/wt-scan" \
  "$CI_WORK/pycache" \
  "$CI_WORK/xdg/cache" \
  "$CI_WORK/xdg/state" \
  "$CI_WORK/xdg/config" \
  "$CI_WORK/xdg/data" \
  "$CI_WORK/xdg/runtime"
EMPTY_IGNORE="$CI_WORK/empty.gitleaksignore"
: > "$EMPTY_IGNORE"

# Keep Unix-domain socket paths in src/ipc.rs unit tests well under Linux's
# 108-byte SUN_LEN limit (~67 bytes appended after TMPDIR). Prefer a short
# disk-backed dir under $CANON_HOME/.cache when <=32 bytes; otherwise fall back
# to a private 0700 dir under /tmp (17 bytes) that is removed on exit.
canon_home_bytes="$(LC_ALL=C printf '%s' "$CANON_HOME" | wc -c)"
if (( canon_home_bytes + 17 <= 32 )) && [[ ! -L "$CANON_HOME/.cache" ]]; then
  mkdir -p "$CANON_HOME/.cache"
  TEST_TMPDIR="$(mktemp -d "$CANON_HOME/.cache/ot.XXXXXX")"
else
  TEST_TMPDIR="$(mktemp -d /tmp/oma-t.XXXXXX)"
fi
umask "$old_umask"

# Isolate XDG directories so CI never mutates host ~/.config, ~/.local,
# ~/.cache/omatainer, or live /run/user/$UID sockets.
export XDG_CACHE_HOME="$CI_WORK/xdg/cache"
export XDG_STATE_HOME="$CI_WORK/xdg/state"
export XDG_CONFIG_HOME="$CI_WORK/xdg/config"
export XDG_DATA_HOME="$CI_WORK/xdg/data"
export XDG_RUNTIME_DIR="$CI_WORK/xdg/runtime"

# 5 GB RAM / zram-safe Cargo defaults. Never inject custom RUSTFLAGS so existing
# warm target/ caches stay valid.
export CARGO_TERM_COLOR="${CARGO_TERM_COLOR:-never}"
export RUST_TEST_THREADS="${RUST_TEST_THREADS:-2}"
require_pos_int "RUST_TEST_THREADS" "$RUST_TEST_THREADS"

if [[ -n "${CARGO_BUILD_JOBS:-}" ]]; then
  require_pos_int "CARGO_BUILD_JOBS" "$CARGO_BUILD_JOBS"
else
  avail_mb="$(mem_field_mb MemAvailable)"
  if [[ "$avail_mb" =~ ^[0-9]+$ ]] && (( avail_mb >= 2560 )); then
    CARGO_BUILD_JOBS=2
  else
    CARGO_BUILD_JOBS=1
  fi
fi
export CARGO_BUILD_JOBS

if [[ "${FLEET_CI_TEMP_CLONE:-0}" == "1" && -z "${CARGO_INCREMENTAL:-}" ]]; then
  export CARGO_INCREMENTAL=0
fi

declare -a cargo_lock_args=(--locked)
if (( CARGO_OFFLINE == 1 )); then
  cargo_lock_args=(--frozen)
fi

stages_run=0
run_stage() {
  local label="$1"
  shift
  local start_s="$SECONDS"
  printf '\n=== [ci-local] %s ===\n' "$label"
  "$@"
  local elapsed=$((SECONDS - start_s))
  stages_run=$((stages_run + 1))
  printf -- '--- [ci-local] %s OK (%ds) ---\n' "$label" "$elapsed"
}

printf '[ci-local] repo=%s cargo=%s jobs=%s test_threads=%s lock=%s tmpdir=%s test_tmpdir=%s mem_avail=%sMB swap_free=%sMB\n' \
  "$REPO_DIR" "$(cargo --version)" "$CARGO_BUILD_JOBS" "$RUST_TEST_THREADS" \
  "${cargo_lock_args[*]}" "$TMPDIR" "$TEST_TMPDIR" \
  "$(mem_field_mb MemAvailable)" "$(mem_field_mb SwapFree)"

# Stage 1: Shell syntax checks on install.sh and all scripts/*.sh
check_shell_syntax() {
  local -a required_sh=(
    install.sh
    scripts/ci-local.sh
    scripts/install-omarchy.sh
    scripts/package-release.sh
    scripts/release-local.sh
    scripts/test-install.sh
  )
  local -A checked=()
  local s
  for s in "${required_sh[@]}"; do
    [[ -f "$s" && ! -L "$s" ]] || die "Missing or symlinked shell script: $s"
    printf 'bash -n -- %s\n' "$s"
    bash -n -- "$s"
    checked["$s"]=1
  done
  shopt -s nullglob
  for s in scripts/*.sh; do
    [[ -z "${checked[$s]:-}" ]] || continue
    [[ -f "$s" && ! -L "$s" ]] || die "Refusing non-regular or symlinked shell script: $s"
    printf 'bash -n -- %s\n' "$s"
    bash -n -- "$s"
  done
  shopt -u nullglob
}
run_stage "shell syntax check (install.sh, scripts/*.sh)" check_shell_syntax

# Stage 2: Python syntax checks on scripts/*.py (isolated pycache; never pollutes repo)
check_python_syntax() {
  local -a required_py=(
    scripts/check-release-integrity.py
    scripts/generate-third-party-licenses.py
    scripts/patch-omarchy-configs.py
    scripts/render-release-notes.py
  )
  local -A seen=()
  local -a py_files=()
  local f
  for f in "${required_py[@]}"; do
    [[ -f "$f" && ! -L "$f" ]] || die "Missing or symlinked python script: $f"
    py_files+=("$f")
    seen["$f"]=1
  done
  shopt -s nullglob
  for f in scripts/*.py; do
    [[ -z "${seen[$f]:-}" ]] || continue
    [[ -f "$f" && ! -L "$f" ]] || die "Refusing non-regular or symlinked python script: $f"
    py_files+=("$f")
  done
  shopt -u nullglob
  (( ${#py_files[@]} > 0 )) || die "No python scripts found under scripts/"
  printf 'python3 -B -m py_compile -- %s\n' "${py_files[*]}"
  PYTHONPYCACHEPREFIX="$CI_WORK/pycache" python3 -B -m py_compile -- "${py_files[@]}"
}
run_stage "python syntax check (scripts/*.py)" check_python_syntax

# Stage 3: Release integrity, plugin manifest, docs links, and policy hygiene
run_stage "release integrity check (scripts/check-release-integrity.py)" \
  python3 -I -B scripts/check-release-integrity.py --root "$REPO_DIR"

# Stage 4: Formatting check
run_stage "cargo fmt --all -- --check" cargo fmt --all -- --check

# Stage 5: Strict Clippy across all targets
run_stage "cargo clippy (${cargo_lock_args[*]} --all-targets -- -D warnings)" \
  cargo clippy "${cargo_lock_args[@]}" --all-targets -- -D warnings

# Stage 6: Compile tests on disk-backed TMPDIR, then execute with SUN_LEN-safe TEST_TMPDIR
run_stage "cargo test compile (${cargo_lock_args[*]} --no-run)" \
  cargo test "${cargo_lock_args[@]}" --no-run

run_stage "cargo test (${cargo_lock_args[*]} -- --test-threads=$RUST_TEST_THREADS)" \
  env TMPDIR="$TEST_TMPDIR" TMP="$TEST_TMPDIR" TEMP="$TEST_TMPDIR" \
    cargo test "${cargo_lock_args[@]}" -- --test-threads="$RUST_TEST_THREADS"

# Stage 7: Debug binary build
run_stage "cargo build (${cargo_lock_args[*]})" \
  cargo build "${cargo_lock_args[@]}"

# Stage 8: Sandboxed installer & release-helper verification suite
run_install_tests() {
  [[ -f scripts/test-install.sh && ! -L scripts/test-install.sh ]] \
    || die "scripts/test-install.sh missing or symlink"
  TMPDIR="$CI_WORK/tmp" TMP="$CI_WORK/tmp" TEMP="$CI_WORK/tmp" \
    bash -- scripts/test-install.sh
}
run_stage "scripts/test-install.sh" run_install_tests

# Stage 9: Fail-closed gitleaks override check + secret scan (never walks target/ or dist/)
check_no_gitleaks_overrides() {
  local p
  for p in .gitleaks.toml .gitleaksignore; do
    if [[ -e "$p" || -L "$p" ]]; then
      die "Refusing unexpected gitleaks override file in repository root: $p"
    fi
  done
  local nested
  nested="$(find . \( -path './.git' -o -path './target' -o -path './dist' \) -prune \
    -o \( -name '.gitleaks.toml' -o -name '.gitleaksignore' \) -print)"
  if [[ -n "$nested" ]]; then
    printf 'Unexpected gitleaks override file in repository:\n%s\n' "$nested" >&2
    return 1
  fi
  printf 'No gitleaks override files found.\n'
}
run_stage "gitleaks override check" check_no_gitleaks_overrides

copy_for_scan() {
  local rel="$1"
  [[ -f "$rel" && ! -L "$rel" ]] || return 1
  local canon
  canon="$(realpath -e -- "$rel")" || die "Failed to canonicalize file during secret scan: $rel"
  [[ "$canon" == "$REPO_DIR/"* ]] || die "Refusing file resolving outside repo during secret scan: $rel -> $canon"
  local parent
  parent="$(dirname -- "$rel")"
  mkdir -p -- "$CI_WORK/wt-scan/$parent" || die "Failed to create scan directory for: $rel"
  cp -P -- "./$rel" "$CI_WORK/wt-scan/$rel" || die "Failed to stage file for secret scan: $rel"
  return 0
}

run_gitleaks_scan() {
  local in_git=0 git_top canon_top
  git_top="$(git rev-parse --show-toplevel 2>/dev/null || true)"
  if [[ -n "$git_top" && -d "$git_top" ]]; then
    canon_top="$(realpath -e -- "$git_top")"
    if [[ "$canon_top" == "$REPO_DIR" ]]; then
      in_git=1
    fi
  fi

  if (( in_git == 1 )); then
    if git rev-parse --verify HEAD >/dev/null 2>&1; then
      printf 'Scanning HEAD commit history with gitleaks...\n'
      env -u GITLEAKS_CONFIG -u GITLEAKS_CONFIG_TOML TMPDIR="$CI_WORK/tmp" \
        gitleaks git --no-banner --no-color --redact --ignore-gitleaks-allow \
        --gitleaks-ignore-path "$EMPTY_IGNORE" --log-opts="HEAD"
    fi

    local staged_rc=0
    git diff --cached --quiet -- || staged_rc=$?
    if (( staged_rc == 1 )); then
      printf 'Scanning staged changes with gitleaks...\n'
      env -u GITLEAKS_CONFIG -u GITLEAKS_CONFIG_TOML TMPDIR="$CI_WORK/tmp" \
        gitleaks git --staged --no-banner --no-color --redact --ignore-gitleaks-allow \
        --gitleaks-ignore-path "$EMPTY_IGNORE"
    elif (( staged_rc > 1 )); then
      die "git diff --cached --quiet failed with exit code $staged_rc"
    fi

    local wt_files="$CI_WORK/wt-files.nul"
    : > "$wt_files"
    git diff -z --name-only --diff-filter=ACMRT >> "$wt_files"
    git ls-files -z --others --exclude-standard >> "$wt_files"

    local -A seen=()
    local copied=0 rel
    while IFS= read -r -d '' rel; do
      [[ -n "$rel" && -z "${seen[$rel]:-}" ]] || continue
      seen["$rel"]=1
      if copy_for_scan "$rel"; then
        copied=$((copied + 1))
      fi
    done < "$wt_files"

    if (( copied > 0 )); then
      printf 'Scanning %d unstaged/untracked working-tree file(s) with gitleaks dir...\n' "$copied"
      env -u GITLEAKS_CONFIG -u GITLEAKS_CONFIG_TOML TMPDIR="$CI_WORK/tmp" \
        gitleaks dir --max-archive-depth 2 --no-banner --no-color --redact \
        --ignore-gitleaks-allow --gitleaks-ignore-path "$EMPTY_IGNORE" \
        -- "$CI_WORK/wt-scan"
    fi
  else
    local nongit_files="$CI_WORK/nongit-files.nul"
    find . \( -path './.git' -o -path './target' -o -path './dist' \) -prune \
      -o -type f -print0 > "$nongit_files"

    local copied=0 rel
    while IFS= read -r -d '' rel; do
      rel="${rel#./}"
      [[ -n "$rel" ]] || continue
      if copy_for_scan "$rel"; then
        copied=$((copied + 1))
      fi
    done < "$nongit_files"
    (( copied > 0 )) || die "No files found to scan in non-git directory $REPO_DIR"
    printf 'Scanning %d non-git file(s) with gitleaks dir...\n' "$copied"
    env -u GITLEAKS_CONFIG -u GITLEAKS_CONFIG_TOML TMPDIR="$CI_WORK/tmp" \
      gitleaks dir --max-archive-depth 2 --no-banner --no-color --redact \
      --ignore-gitleaks-allow --gitleaks-ignore-path "$EMPTY_IGNORE" \
      -- "$CI_WORK/wt-scan"
  fi
}
run_stage "gitleaks secret scan" run_gitleaks_scan

printf '\n[ci-local] ALL STAGES PASSED (%d stages; mem_avail=%sMB swap_free=%sMB)\n' \
  "$stages_run" "$(mem_field_mb MemAvailable)" "$(mem_field_mb SwapFree)"
