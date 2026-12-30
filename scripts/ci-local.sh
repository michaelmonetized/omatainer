#!/usr/bin/env bash
# Local CI verification suite for Omatainer (michaelmonetized/omatainer).
# Headless, OOM-safe (5 GB RAM / zram), R2 fail-closed (zero GitHub Actions).
#
# Recommended invocation (handles /tmp/fleet-ci-heavy.lock, RAM/swap guard,
# cgroup v2 ceiling, and logging):
#   ~/Projects/fleet-ci/run-ci.sh --no-pull ~/Projects/omatainer
#
# Standalone invocation should serialize heavy Rust builds externally (do NOT
# self-lock inside this script, or run-ci.sh would deadlock):
#   flock -o -w 600 /tmp/fleet-ci-heavy.lock nice -n 10 bash scripts/ci-local.sh
# Scrub any inherited exported shell functions (BASH_FUNC_*) and hostile shell
# options BEFORE enabling strict mode or invoking builtins/binaries so callers
# cannot shadow set, unset, builtin, command, compgen, read, true, :, shopt,
# export, exec, env, find, bash, git, python3, cargo, or gitleaks — even under
# simultaneous shadowing, TMOUT, hostile SHELLOPTS/BASHOPTS, or POSIXLY_CORRECT
# smuggling.
POSIXLY_CORRECT=1
unset -f -- unset builtin command compgen read set true : shopt export exec 2>/dev/null || :
set +o posix +o errexit +o nounset +o pipefail +o allexport +o noclobber +o noglob +o keyword +o xtrace +o verbose +o monitor +o errtrace +o functrace +o physical +o histexpand
builtin export -n -- SHELLOPTS BASHOPTS 2>/dev/null || builtin true
builtin unset -v -- POSIXLY_CORRECT TMOUT BASH_COMPAT PS4 GLOBIGNORE FUNCNEST EXECIGNORE
builtin shopt -u inherit_errexit nocasematch nocaseglob nullglob failglob dotglob extglob globstar localvar_inherit localvar_unset lastpipe xpg_echo expand_aliases execfail extdebug cdable_vars assoc_expand_once array_expand_once varredir_close bash_source_fullpath compat31 compat32 compat40 compat41 compat42 compat43 compat44 2>/dev/null || builtin true
# Bash 5.3 closes the descriptor named by BASH_XTRACEFD when unset; preserve
# any open standard FDs (0/1/2) via plain `exec` (never `builtin exec`, which
# does not persist {var} redirections) and leave closed FDs closed.
if [[ -n "${BASH_XTRACEFD+x}" ]]; then
  _fleet_ci_fd0="" _fleet_ci_fd1="" _fleet_ci_fd2=""
  if { builtin true 9<&0; } 2>/dev/null; then exec {_fleet_ci_fd0}<&0; fi
  if { builtin true 9>&1; } 2>/dev/null; then exec {_fleet_ci_fd1}>&1; fi
  if { builtin true 9>&2; }; then exec {_fleet_ci_fd2}>&2; fi
  builtin unset -v -- BASH_XTRACEFD
  if [[ -n "$_fleet_ci_fd0" ]]; then exec 0<&"$_fleet_ci_fd0" {_fleet_ci_fd0}<&-; fi
  if [[ -n "$_fleet_ci_fd1" ]]; then exec 1>&"$_fleet_ci_fd1" {_fleet_ci_fd1}>&-; fi
  if [[ -n "$_fleet_ci_fd2" ]]; then exec 2>&"$_fleet_ci_fd2" {_fleet_ci_fd2}>&-; fi
  builtin unset -v -- _fleet_ci_fd0 _fleet_ci_fd1 _fleet_ci_fd2
fi
while IFS= builtin read -r _fleet_ci_fn; do
  if [[ -n "$_fleet_ci_fn" ]]; then
    builtin unset -f -- "$_fleet_ci_fn"
  fi
done < <(builtin compgen -A function || builtin true)
builtin wait "$!" 2>/dev/null || builtin true
builtin unset -v -- _fleet_ci_fn
IFS=$' \t\n'
builtin set -euo pipefail
_fleet_ci_env_bin=""
if [[ -f /usr/bin/env && -x /usr/bin/env ]]; then
  _fleet_ci_env_bin="/usr/bin/env"
elif [[ -f /bin/env && -x /bin/env ]]; then
  _fleet_ci_env_bin="/bin/env"
else
  _fleet_ci_env_bin="$(builtin type -P -- env 2>/dev/null || builtin true)"
  if [[ -z "$_fleet_ci_env_bin" || "$_fleet_ci_env_bin" != /* || ! -f "$_fleet_ci_env_bin" || ! -x "$_fleet_ci_env_bin" ]]; then
    builtin printf 'ERROR [ci-local]: required env binary not found for residual BASH_FUNC_* check\n' >&2
    builtin exit 1
  fi
fi
while IFS= builtin read -r -d '' _fleet_ci_env || [[ -n "$_fleet_ci_env" ]]; do
  if [[ "${_fleet_ci_env%%=*}" == BASH_FUNC_* ]]; then
    builtin printf 'ERROR [ci-local]: refusing residual BASH_FUNC_* environment variable: %s\n' "${_fleet_ci_env%%=*}" >&2
    builtin exit 1
  fi
done < <("$_fleet_ci_env_bin" -0)
builtin wait "$!"
builtin unset -v -- _fleet_ci_env _fleet_ci_env_bin _fleet_ci_fn

builtin unset -v -- CDPATH BASH_ENV ENV GLOBIGNORE FUNCNEST EXECIGNORE BASH_COMPAT \
  TAR_OPTIONS UNZIP UNZIPOPT GZIP BZIP BZIP2 XZ_OPT XZ_DEFAULTS \
  DISPLAY WAYLAND_DISPLAY DBUS_SESSION_BUS_ADDRESS \
  HYPRLAND_INSTANCE_SIGNATURE SWAYSOCK XDG_CURRENT_DESKTOP \
  TMP TEMP CI_TMPDIR CI_WORK TEST_TMPDIR \
  _fleet_ci_fd0 _fleet_ci_fd1 _fleet_ci_fd2

# Dynamically scrub ambient GIT_*, GITLEAKS_*, PYTHON*, OMATAINER_*, and
# non-allowlisted CARGO*/RUST* overrides so builds, tests, and secret scans
# never inherit host state or invalidate warm target/ caches.
for _ci_var in "${!GIT_@}" "${!GITLEAKS_@}" "${!PYTHON@}" "${!OMATAINER_@}"; do
  builtin unset -v -- "$_ci_var"
done
for _ci_var in "${!CARGO@}" "${!RUST@}"; do
  case "$_ci_var" in
    CARGO_HOME|CARGO_TARGET_DIR|CARGO_BUILD_JOBS|CARGO_INCREMENTAL|CARGO_TERM_COLOR|\
    RUSTUP_HOME|RUSTUP_TOOLCHAIN|RUST_BACKTRACE|RUST_LOG|RUST_TEST_THREADS) ;;
    *) builtin unset -v -- "$_ci_var" ;;
  esac
done
builtin unset -v -- _ci_var

export PYTHONDONTWRITEBYTECODE=1

usage() {
  cat <<'USAGE'
Usage: scripts/ci-local.sh [options]

Run Omatainer's headless, OOM-safe, R2 fail-closed local CI verification suite:
  0. Fail-fast gitleaks override preflight & git repo inspection
  1. Shell syntax checks (bash -n) on install.sh and scripts/*.sh
  2. Python syntax checks (py_compile) on scripts/*.py (isolated pycache)
  3. Release integrity & policy hygiene (scripts/check-release-integrity.py)
  4. cargo fmt --all -- --check
  5. cargo clippy --locked --all-targets (-- -D warnings by default / under --strict)
  6. cargo test --locked (compile on disk-backed TMPDIR; run with SUN_LEN-safe TMPDIR)
  7. cargo build --locked
  8. Sandboxed installer & release-helper test suite (scripts/test-install.sh)
  9. Offline release script unit tests (scripts/test-release-scripts.py)
 10. Offline R2 CI regression suite (scripts/test-ci-local.sh)
 11. Post-build gitleaks override check + secret scan (staged, HEAD, unpushed, working tree / non-git)

Options:
  --strict           Enforce strict mode (forbids --skip-gitleaks / FLEET_CI_SKIP_GITLEAKS=1
                     and forces `-D warnings` on cargo clippy)
  --skip-gitleaks    Skip gitleaks override checks and secret scan (forbidden under
                     --strict / FLEET_CI_STRICT=1 / FLEET_CI_REQUIRE_GITLEAKS=1)
  --frozen           Pass --frozen (--locked --offline) to Cargo
  -h, --help         Show this help and exit

Environment overrides (pass through fleet-ci/run-ci.sh):
  FLEET_CI_REPO_DIR              Override target repository root (non-symlink)
  FLEET_CI_STRICT=1              Equivalent to --strict (0|1)
  FLEET_CI_SKIP_GITLEAKS=1       Equivalent to --skip-gitleaks (0|1; forbidden in strict mode)
  FLEET_CI_REQUIRE_GITLEAKS=1    Forbid skipping gitleaks even outside --strict (0|1)
  FLEET_CI_CLIPPY_DENY_WARNINGS  Pass `-D warnings` to clippy (0|1; default: 1; forced 1 under --strict)
  FLEET_CI_CARGO_OFFLINE=1       Equivalent to --frozen (0|1)
  FLEET_CI_TEMP_CLONE=1          Disable Cargo incremental compilation on disposable clones (0|1)
  CARGO_BUILD_JOBS               Parallel Cargo jobs (default: 2 if >=2560MB avail, else 1)
  RUST_TEST_THREADS              Parallel test threads (default: 2)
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

warn() {
  printf 'WARN [ci-local]: %s\n' "$*" >&2
}

parse_bool_env() {
  local name="$1" raw="${2:-}" default_val="$3" out_var="$4"
  case "$raw" in
    "") printf -v "$out_var" '%s' "$default_val" ;;
    0) printf -v "$out_var" '%s' "0" ;;
    1) printf -v "$out_var" '%s' "1" ;;
    *) die "$name must be 0 or 1 (got '$raw')" ;;
  esac
}

require_pos_int() {
  local name="$1" val="$2"
  [[ "$val" =~ ^[1-9][0-9]*$ ]] || die "$name must be a positive integer (got '$val')"
}

normalize_safe_home() {
  local out_var="$1" h="${HOME:-}"
  while [[ "$h" == *"//"* ]]; do
    h="${h//\/\//\/}"
  done
  while [[ "$h" != "/" && "$h" == */ ]]; do
    h="${h%/}"
  done
  if [[ -n "$h" \
    && "$h" == /* \
    && "$h" != "/" \
    && "$h" != *:* \
    && "$h" != *$'\n'* \
    && "$h" != *$'\r'* \
    && "${h}/" != *"/./"* \
    && "${h}/" != *"/../"* \
    && ! -L "$h" \
    && -d "$h" ]]; then
    printf -v "$out_var" '%s' "$h"
    return 0
  fi
  return 1
}

bootstrap_path() {
  local new_path="" entry entry_norm rest home_clean=""
  local caller_valid=0
  local -a preferred=()
  local -a deferred_shims=()
  local -a home_deferred_shims=()
  if normalize_safe_home home_clean; then
    preferred=(
      "$home_clean/.local/bin"
      "$home_clean/.bun/bin"
      "$home_clean/.cargo/bin"
      "$home_clean/.local/share/pnpm"
    )
    for entry in \
      "$home_clean/.vite-plus/bin" \
      "$home_clean/.local/share/mise/shims" \
      "$home_clean/.asdf/shims"; do
      if [[ -d "$entry" ]]; then
        home_deferred_shims+=("$entry")
      fi
    done
  fi
  for entry in "${preferred[@]+"${preferred[@]}"}"; do
    if [[ -d "$entry" ]]; then
      case ":${new_path}:" in
        *":$entry:"*) ;;
        *) new_path="${new_path:+$new_path:}$entry" ;;
      esac
    fi
  done
  rest="${PATH:-}"
  if [[ -n "$rest" ]]; then
    rest="${rest}:"
    while [[ -n "$rest" ]]; do
      entry="${rest%%:*}"
      rest="${rest#*:}"
      # Drop empty, relative/CWD, CR/LF, root, or '/.'/'/..' entries so tools
      # never resolve from CWD or tainted PATH segments.
      [[ -n "$entry" && "$entry" == /* && "$entry" != *$'\n'* && "$entry" != *$'\r'* ]] || continue
      entry_norm="$entry"
      while [[ "$entry_norm" == *"//"* ]]; do
        entry_norm="${entry_norm//\/\//\/}"
      done
      while [[ "$entry_norm" != "/" && "$entry_norm" == */ ]]; do
        entry_norm="${entry_norm%/}"
      done
      [[ "$entry_norm" != "/" \
        && "${entry_norm}/" != *"/./"* \
        && "${entry_norm}/" != *"/../"* ]] || continue
      caller_valid=1
      case "$entry_norm" in
        */mise/shims|*/.asdf/shims|*/asdf/shims|*/.vite-plus/bin)
          deferred_shims+=("$entry_norm")
          continue
          ;;
      esac
      case ":${new_path}:" in
        *":$entry_norm:"*) ;;
        *) new_path="${new_path:+$new_path:}$entry_norm" ;;
      esac
    done
  fi
  # Only fall back to /usr/bin:/bin when caller supplied zero valid absolute PATH
  # entries, preserving explicit allowlist PATHs while preventing PATH="" (CWD)
  # or missing core tools (e.g. cat in --help). Append before deferred shims.
  if (( caller_valid == 0 )); then
    for entry in /usr/bin /bin; do
      case ":${new_path}:" in
        *":$entry:"*) ;;
        *) new_path="${new_path:+$new_path:}$entry" ;;
      esac
    done
  fi
  for entry in "${deferred_shims[@]+"${deferred_shims[@]}"}" "${home_deferred_shims[@]+"${home_deferred_shims[@]}"}"; do
    case ":${new_path}:" in
      *":$entry:"*) ;;
      *) new_path="${new_path:+$new_path:}$entry" ;;
    esac
  done
  export PATH="$new_path"
}

# Resolve an executable regular file (or symlink to one) on PATH.
# Pairing `type -P` with `== /* && -f && -x` rejects relative paths,
# non-executable files, directories, and FIFOs.
resolve_exec() {
  local name="$1" p
  p="$(type -P -- "$name" 2>/dev/null || true)"
  if [[ -n "$p" && "$p" == /* && -f "$p" && -x "$p" ]]; then
    printf '%s' "$p"
    return 0
  fi
  return 1
}

resolve_python3() {
  local rest="${PATH:-}" d d_norm cand resolved readlink_bin=""
  if readlink_bin="$(resolve_exec readlink)"; then
    :
  elif [[ -f /usr/bin/readlink && -x /usr/bin/readlink ]]; then
    readlink_bin="/usr/bin/readlink"
  elif [[ -f /bin/readlink && -x /bin/readlink ]]; then
    readlink_bin="/bin/readlink"
  fi
  [[ -n "$rest" ]] || die "Required non-shim tool not found on PATH: python3"
  rest="${rest}:"
  while [[ -n "$rest" ]]; do
    d="${rest%%:*}"
    rest="${rest#*:}"
    [[ -n "$d" && "$d" == /* && "$d" != *$'\n'* && "$d" != *$'\r'* ]] || continue
    d_norm="$d"
    while [[ "$d_norm" == *"//"* ]]; do
      d_norm="${d_norm//\/\//\/}"
    done
    while [[ "$d_norm" != "/" && "$d_norm" == */ ]]; do
      d_norm="${d_norm%/}"
    done
    [[ "$d_norm" != "/" \
      && "${d_norm}/" != *"/./"* \
      && "${d_norm}/" != *"/../"* ]] || continue
    case "$d_norm" in
      */mise/shims|*/.asdf/shims|*/asdf/shims|*/.vite-plus/bin) continue ;;
    esac
    cand="$d_norm/python3"
    [[ -f "$cand" && -x "$cand" ]] || continue
    if [[ -n "$readlink_bin" ]]; then
      resolved="$("$readlink_bin" -f -- "$cand" 2>/dev/null || true)"
      [[ -n "$resolved" && -f "$resolved" && -x "$resolved" ]] || continue
      case "$resolved" in
        */mise/shims/*|*/.asdf/shims/*|*/asdf/shims/*|*/.vite-plus/bin/*) continue ;;
      esac
      case "${resolved##*/}" in
        mise|asdf|vp) continue ;;
      esac
    else
      [[ ! -L "$cand" ]] || continue
    fi
    PYTHON3_BIN="$cand"
    return 0
  done
  die "Required non-shim tool not found on PATH: python3"
}

resolve_gitleaks() {
  local p p_norm resolved readlink_bin=""
  p="$(resolve_exec gitleaks)" || return 1
  p_norm="$p"
  while [[ "$p_norm" == *"//"* ]]; do
    p_norm="${p_norm//\/\//\/}"
  done
  case "$p_norm" in
    */mise/shims/*|*/.asdf/shims/*|*/asdf/shims/*|*/.vite-plus/bin/*) return 1 ;;
  esac
  if readlink_bin="$(resolve_exec readlink)"; then
    :
  elif [[ -f /usr/bin/readlink && -x /usr/bin/readlink ]]; then
    readlink_bin="/usr/bin/readlink"
  elif [[ -f /bin/readlink && -x /bin/readlink ]]; then
    readlink_bin="/bin/readlink"
  fi
  if [[ -n "$readlink_bin" ]]; then
    resolved="$("$readlink_bin" -f -- "$p" 2>/dev/null || true)"
    [[ -n "$resolved" && -f "$resolved" && -x "$resolved" ]] || return 1
    case "$resolved" in
      */mise/shims/*|*/.asdf/shims/*|*/asdf/shims/*|*/.vite-plus/bin/*) return 1 ;;
    esac
    case "${resolved##*/}" in
      mise|asdf|vp) return 1 ;;
    esac
  else
    [[ ! -L "$p" ]] || return 1
  fi
  printf '%s' "$p"
  return 0
}

byte_len() {
  (LC_ALL=C; printf '%d\n' "${#1}")
}

mem_field_mb() {
  local key="$1" k="" v="" _rest=""
  if [[ -r /proc/meminfo ]]; then
    while read -r k v _rest; do
      if [[ "$k" == "${key}:" && "$v" =~ ^[0-9]+$ ]]; then
        printf '%d\n' "$((10#$v / 1024))"
        return 0
      fi
    done < /proc/meminfo
  fi
  printf '0\n'
}

# Sanitize PATH (drop relative/CWD/CR/LF entries, defer shims, guard colon/CR/LF/
# dot/'//'/symlink HOME) before invoking any external binary such as cat (in usage).
bootstrap_path

# Parse CLI args before validating ambient env vars so --help always exits 0.
CLI_STRICT=0
CLI_SKIP_GITLEAKS=0
CLI_FROZEN=0
while (( $# > 0 )); do
  case "$1" in
    --strict) CLI_STRICT=1; shift ;;
    --skip-gitleaks) CLI_SKIP_GITLEAKS=1; shift ;;
    --frozen) CLI_FROZEN=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die_usage "Unknown option: $1 (use --help for usage)" ;;
  esac
done

env_strict=0
env_skip_gitleaks=0
env_require_gitleaks=0
env_cargo_offline=0
env_temp_clone=0
env_clippy_deny_warnings=1

parse_bool_env "FLEET_CI_STRICT" "${FLEET_CI_STRICT:-}" 0 env_strict
parse_bool_env "FLEET_CI_SKIP_GITLEAKS" "${FLEET_CI_SKIP_GITLEAKS:-}" 0 env_skip_gitleaks
parse_bool_env "FLEET_CI_REQUIRE_GITLEAKS" "${FLEET_CI_REQUIRE_GITLEAKS:-}" 0 env_require_gitleaks
parse_bool_env "FLEET_CI_CARGO_OFFLINE" "${FLEET_CI_CARGO_OFFLINE:-}" 0 env_cargo_offline
parse_bool_env "FLEET_CI_TEMP_CLONE" "${FLEET_CI_TEMP_CLONE:-}" 0 env_temp_clone
parse_bool_env "FLEET_CI_CLIPPY_DENY_WARNINGS" "${FLEET_CI_CLIPPY_DENY_WARNINGS:-}" 1 env_clippy_deny_warnings

STRICT=0
SKIP_GITLEAKS=0
REQUIRE_GITLEAKS=0
CARGO_OFFLINE=0
CLIPPY_DENY_WARNINGS="$env_clippy_deny_warnings"

if (( CLI_STRICT == 1 || env_strict == 1 )); then STRICT=1; fi
if (( CLI_SKIP_GITLEAKS == 1 || env_skip_gitleaks == 1 )); then SKIP_GITLEAKS=1; fi
if (( STRICT == 1 || env_require_gitleaks == 1 )); then REQUIRE_GITLEAKS=1; fi
if (( CLI_FROZEN == 1 || env_cargo_offline == 1 )); then CARGO_OFFLINE=1; fi
if (( STRICT == 1 )); then CLIPPY_DENY_WARNINGS=1; fi

if (( SKIP_GITLEAKS == 1 && (STRICT == 1 || REQUIRE_GITLEAKS == 1) )); then
  die "Refusing --skip-gitleaks / FLEET_CI_SKIP_GITLEAKS=1 when strict mode (--strict / FLEET_CI_STRICT=1) or FLEET_CI_REQUIRE_GITLEAKS=1 is active"
fi

# Validate integer resource overrides early before creating temporary directories.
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

# Unified cleanup traps initialized before creating any temporary directories.
CI_TMPDIR=""
CI_WORK=""
TEST_TMPDIR=""
CLEANUP_DONE=0
safe_rm_dir() {
  local d="$1"
  if [[ -n "$d" && "$d" == /* && "$d" != "/" && ! -L "$d" && -d "$d" ]]; then
    find "$d" -type d ! -perm -u+rwx -exec chmod u+rwx -- {} + 2>/dev/null || true
    rm -rf -- "$d"
  fi
}
cleanup() {
  local rc=$?
  trap '' INT TERM HUP
  set +e
  if (( CLEANUP_DONE == 1 )); then
    return "$rc"
  fi
  CLEANUP_DONE=1
  safe_rm_dir "${TEST_TMPDIR:-}"
  safe_rm_dir "${CI_WORK:-}"
  safe_rm_dir "${CI_TMPDIR:-}"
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

PYTHON3_BIN=""
ENV_BIN=""
GIT_BIN=""
GITLEAKS_BIN=""
BASH_BIN=""
CARGO_BIN=""

resolve_python3

if [[ -f /usr/bin/env && -x /usr/bin/env ]]; then
  ENV_BIN="/usr/bin/env"
elif [[ -f /bin/env && -x /bin/env ]]; then
  ENV_BIN="/bin/env"
elif ENV_BIN="$(resolve_exec env)"; then
  :
else
  die "Required tool not found on PATH: env"
fi

# Validate directory paths via Python (trailing-slash, newline, and ancestor-symlink safe).
# mode=tmpdir: absolute, non-'/', no '.'/'..', zero symlink components anywhere, existing dir.
# mode=absdir: absolute, non-'/', no '.'/'..', non-symlink existing dir, canonical != '/'.
# mode=dir:    non-empty, non-'/', target non-symlink existing dir, canonical != '/'.
validate_dir_py() {
  local mode="$1" raw="$2" label="$3"
  "$PYTHON3_BIN" -I -B - "$mode" "$raw" "$label" <<'PY'
import os
import stat
import sys

mode, raw, label = sys.argv[1], sys.argv[2], sys.argv[3]
if not raw:
    sys.stderr.write(f"ERROR [ci-local]: {label} is empty\n")
    sys.exit(1)
if "\n" in raw or "\r" in raw:
    sys.stderr.write(f"ERROR [ci-local]: refusing newline in {label}\n")
    sys.exit(1)

trimmed = raw.rstrip("/") or "/"
if trimmed == "/":
    sys.stderr.write(f"ERROR [ci-local]: refusing root directory as {label}\n")
    sys.exit(1)

if mode == "tmpdir":
    if not os.path.isabs(trimmed):
        sys.stderr.write(f"ERROR [ci-local]: {label} must be an absolute path: {raw}\n")
        sys.exit(1)
    parts = [p for p in trimmed.split("/") if p]
    if "." in parts:
        sys.stderr.write(f"ERROR [ci-local]: refusing '.' component in {label}: {raw}\n")
        sys.exit(1)
    if ".." in parts:
        sys.stderr.write(f"ERROR [ci-local]: refusing '..' component in {label}: {raw}\n")
        sys.exit(1)
    cur = ""
    st = None
    for part in parts:
        cur = f"{cur}/{part}"
        try:
            st = os.lstat(cur)
        except OSError as exc:
            sys.stderr.write(f"ERROR [ci-local]: {label} path inaccessible ({cur}): {exc}\n")
            sys.exit(1)
        if stat.S_ISLNK(st.st_mode):
            sys.stderr.write(f"ERROR [ci-local]: refusing symlinked {label} or symlink component: {raw} ({cur})\n")
            sys.exit(1)
    if st is None or not stat.S_ISDIR(st.st_mode):
        sys.stderr.write(f"ERROR [ci-local]: {label} is not a directory: {raw}\n")
        sys.exit(1)
    canon = os.path.realpath(trimmed, strict=True)
    norm = os.path.normpath(trimmed)
    if "\n" in canon or "\r" in canon:
        sys.stderr.write(f"ERROR [ci-local]: refusing newline in canonical {label}\n")
        sys.exit(1)
    if canon != norm or canon == "/":
        sys.stderr.write(f"ERROR [ci-local]: refusing {label} resolving through symlink or root: {raw} -> {canon}\n")
        sys.exit(1)
    if not os.access(canon, os.R_OK | os.W_OK | os.X_OK):
        sys.stderr.write(f"ERROR [ci-local]: {label} is not readable/writable/searchable: {raw}\n")
        sys.exit(1)
    sys.stdout.write(canon)
elif mode in ("absdir", "dir"):
    if mode == "absdir":
        if not os.path.isabs(trimmed):
            sys.stderr.write(f"ERROR [ci-local]: {label} must be an absolute path: {raw}\n")
            sys.exit(1)
        parts = [p for p in trimmed.split("/") if p]
        if "." in parts:
            sys.stderr.write(f"ERROR [ci-local]: refusing '.' component in {label}: {raw}\n")
            sys.exit(1)
        if ".." in parts:
            sys.stderr.write(f"ERROR [ci-local]: refusing '..' component in {label}: {raw}\n")
            sys.exit(1)
    try:
        st = os.lstat(trimmed)
    except OSError as exc:
        sys.stderr.write(f"ERROR [ci-local]: {label} does not exist: {raw} ({exc})\n")
        sys.exit(1)
    if stat.S_ISLNK(st.st_mode):
        sys.stderr.write(f"ERROR [ci-local]: refusing symlink {label}: {raw}\n")
        sys.exit(1)
    if not stat.S_ISDIR(st.st_mode):
        sys.stderr.write(f"ERROR [ci-local]: {label} is not a directory: {raw}\n")
        sys.exit(1)
    canon = os.path.realpath(trimmed, strict=True)
    if "\n" in canon or "\r" in canon:
        sys.stderr.write(f"ERROR [ci-local]: refusing newline in canonical {label}\n")
        sys.exit(1)
    if canon == "/":
        sys.stderr.write(f"ERROR [ci-local]: refusing root directory as {label}\n")
        sys.exit(1)
    sys.stdout.write(canon)
else:
    sys.stderr.write(f"ERROR [ci-local]: unknown validation mode: {mode}\n")
    sys.exit(1)
PY
}

# Validate startup directories in a single Python invocation (preserving exact
# check order and fail-closed symlink/newline/'.'/'..'/'/' semantics).
SCRIPT_SOURCE="${BASH_SOURCE[0]}"
validate_startup_dirs() {
  "$PYTHON3_BIN" -I -B - "${HOME:-}" "$SCRIPT_SOURCE" "${FLEET_CI_REPO_DIR:-}" "${_OMATAINER_CI_ACTIVE_REPO:-}" "${TMPDIR:-}" <<'PY'
import os
import stat
import sys

home_raw, script_source, fleet_repo_raw, active_repo, tmpdir_raw = sys.argv[1:6]


def fail(msg: str) -> None:
    sys.stderr.write(f"ERROR [ci-local]: {msg}\n")
    sys.exit(1)


def validate(mode: str, raw: str, label: str) -> str:
    if not raw:
        fail(f"{label} is empty")
    if "\n" in raw or "\r" in raw:
        fail(f"refusing newline in {label}")

    trimmed = raw.rstrip("/") or "/"
    if trimmed == "/":
        fail(f"refusing root directory as {label}")

    if mode == "tmpdir":
        if not os.path.isabs(trimmed):
            fail(f"{label} must be an absolute path: {raw}")
        parts = [p for p in trimmed.split("/") if p]
        if "." in parts:
            fail(f"refusing '.' component in {label}: {raw}")
        if ".." in parts:
            fail(f"refusing '..' component in {label}: {raw}")
        cur = ""
        st = None
        for part in parts:
            cur = f"{cur}/{part}"
            try:
                st = os.lstat(cur)
            except OSError as exc:
                fail(f"{label} path inaccessible ({cur}): {exc}")
            if stat.S_ISLNK(st.st_mode):
                fail(f"refusing symlinked {label} or symlink component: {raw} ({cur})")
        if st is None or not stat.S_ISDIR(st.st_mode):
            fail(f"{label} is not a directory: {raw}")
        canon = os.path.realpath(trimmed, strict=True)
        norm = os.path.normpath(trimmed)
        if "\n" in canon or "\r" in canon:
            fail(f"refusing newline in canonical {label}")
        if canon != norm or canon == "/":
            fail(f"refusing {label} resolving through symlink or root: {raw} -> {canon}")
        if not os.access(canon, os.R_OK | os.W_OK | os.X_OK):
            fail(f"{label} is not readable/writable/searchable: {raw}")
        return canon

    if mode == "absdir":
        if not os.path.isabs(trimmed):
            fail(f"{label} must be an absolute path: {raw}")
        parts = [p for p in trimmed.split("/") if p]
        if "." in parts:
            fail(f"refusing '.' component in {label}: {raw}")
        if ".." in parts:
            fail(f"refusing '..' component in {label}: {raw}")

    try:
        st = os.lstat(trimmed)
    except OSError as exc:
        fail(f"{label} does not exist: {raw} ({exc})")
    if stat.S_ISLNK(st.st_mode):
        fail(f"refusing symlink {label}: {raw}")
    if not stat.S_ISDIR(st.st_mode):
        fail(f"{label} is not a directory: {raw}")
    canon = os.path.realpath(trimmed, strict=True)
    if "\n" in canon or "\r" in canon:
        fail(f"refusing newline in canonical {label}")
    if canon == "/":
        fail(f"refusing root directory as {label}")
    return canon


canon_home = validate("absdir", home_raw, "HOME")
try:
    st_src = os.lstat(script_source)
except OSError:
    fail(f"Refusing missing or symlinked script path: {script_source}")
if stat.S_ISLNK(st_src.st_mode) or not stat.S_ISREG(st_src.st_mode):
    fail(f"Refusing missing or symlinked script path: {script_source}")

script_parent = os.path.dirname(script_source) or "."
script_dir = validate("dir", script_parent, "script directory")
script_repo_dir = validate("dir", os.path.join(script_dir, ".."), "script repository directory")
repo_dir = validate("dir", fleet_repo_raw, "FLEET_CI_REPO_DIR") if fleet_repo_raw else script_repo_dir

if active_repo and active_repo == repo_dir:
    fail(f"Refusing nested recursive invocation on {repo_dir}")

tmp_canon = validate("tmpdir", tmpdir_raw, "TMPDIR") if tmpdir_raw else ""
if tmp_canon and (tmp_canon == repo_dir or tmp_canon.startswith(repo_dir + "/")):
    fail(f"Refusing TMPDIR inside repository directory: {tmp_canon} (repo: {repo_dir})")

sys.stdout.write(f"{canon_home}\0{script_dir}\0{script_repo_dir}\0{repo_dir}\0{tmp_canon}\0")
PY
}

_ci_startup_vals=()
exec {_ci_startup_fd}< <(validate_startup_dirs)
_ci_startup_pid=$!
while IFS= read -r -d '' _ci_item || [[ -n "$_ci_item" ]]; do
  _ci_startup_vals+=("$_ci_item")
done <&"$_ci_startup_fd"
exec {_ci_startup_fd}<&-
_ci_startup_rc=0
wait "$_ci_startup_pid" || _ci_startup_rc=$?
if (( _ci_startup_rc != 0 )); then
  exit "$_ci_startup_rc"
fi
if (( ${#_ci_startup_vals[@]} != 5 )); then
  exit 1
fi
CANON_HOME="${_ci_startup_vals[0]}"
SCRIPT_DIR="${_ci_startup_vals[1]}"
SCRIPT_REPO_DIR="${_ci_startup_vals[2]}"
REPO_DIR="${_ci_startup_vals[3]}"
tmp_canon="${_ci_startup_vals[4]}"
builtin unset -v -- _ci_startup_vals _ci_item _ci_startup_fd _ci_startup_pid _ci_startup_rc

export _OMATAINER_CI_ACTIVE_REPO="$REPO_DIR"

# Adopt caller TMPDIR directly (without deleting it on exit) only when it is
# disk-backed inside canonical $HOME; otherwise upgrade cleanly to a private
# 0700 dir under $CANON_HOME/.cache to stay off RAM-backed /tmp tmpfs.
use_caller_tmp=0
if [[ -n "$tmp_canon" ]]; then
  tmp_fs=""
  stat_bin=""
  if stat_bin="$(resolve_exec stat)"; then
    tmp_fs="$(LC_ALL=C "$stat_bin" -f -c '%T' -- "$tmp_canon" 2>/dev/null || true)"
  fi
  if [[ -n "$tmp_fs" && "$tmp_canon" == "$CANON_HOME/"* && "$tmp_fs" != "tmpfs" && "$tmp_fs" != "ramfs" ]]; then
    export TMPDIR="$tmp_canon"
    use_caller_tmp=1
  fi
fi
if (( use_caller_tmp == 0 )); then
  cache_dir="$CANON_HOME/.cache"
  if [[ "$cache_dir" == "$REPO_DIR" || "$cache_dir" == "$REPO_DIR/"* ]]; then
    die "Refusing cache directory inside repository directory: $cache_dir"
  fi
  [[ ! -L "$cache_dir" ]] || die "Refusing symlinked cache directory: $cache_dir"
  if [[ -e "$cache_dir" && ! -d "$cache_dir" ]]; then
    die "Cache path exists and is not a directory: $cache_dir"
  fi
  mkdir -p -- "$cache_dir"
  cache_canon="$(validate_dir_py tmpdir "$cache_dir" "cache directory")"
  if [[ "$cache_canon" == "$REPO_DIR" || "$cache_canon" == "$REPO_DIR/"* ]]; then
    die "Refusing cache directory inside repository directory: $cache_canon"
  fi
  old_umask="$(umask)"
  umask 077
  CI_TMPDIR="$(mktemp -d -- "$cache_canon/omatainer-ci.XXXXXX")"
  umask "$old_umask"
  [[ -d "$CI_TMPDIR" && ! -L "$CI_TMPDIR" ]] || die "Failed to create private temporary directory"
  export TMPDIR="$CI_TMPDIR"
fi
if [[ "$TMPDIR" == "$REPO_DIR" || "$TMPDIR" == "$REPO_DIR/"* ]]; then
  die "Refusing TMPDIR inside repository directory: $TMPDIR (repo: $REPO_DIR)"
fi
export TMP="$TMPDIR"
export TEMP="$TMPDIR"

old_umask="$(umask)"
umask 077
CI_WORK="$(mktemp -d -- "$TMPDIR/omatainer-work.XXXXXX")"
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
chmod 600 -- "$EMPTY_IGNORE"
umask "$old_umask"

# Isolate XDG directories so CI never mutates host ~/.config, ~/.local,
# ~/.cache/omatainer, or live /run/user/$UID sockets.
export XDG_CACHE_HOME="$CI_WORK/xdg/cache"
export XDG_STATE_HOME="$CI_WORK/xdg/state"
export XDG_CONFIG_HOME="$CI_WORK/xdg/config"
export XDG_DATA_HOME="$CI_WORK/xdg/data"
export XDG_RUNTIME_DIR="$CI_WORK/xdg/runtime"

cd -- "$REPO_DIR"
[[ -f Cargo.toml && ! -L Cargo.toml ]] || die "Cargo.toml missing or symlink in $REPO_DIR"
[[ -d scripts && ! -L scripts ]] || die "scripts directory missing or symlink in $REPO_DIR"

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

IN_GIT_REPO=0
detect_git_repo() {
  IN_GIT_REPO=0
  GIT_BIN=""
  if [[ -e "$REPO_DIR/.git" || -L "$REPO_DIR/.git" ]]; then
    [[ ! -L "$REPO_DIR/.git" ]] || die "Refusing symlinked .git in repository root: $REPO_DIR/.git"
    [[ -d "$REPO_DIR/.git" || -f "$REPO_DIR/.git" ]] || die "Refusing non-regular/non-directory .git in repository root: $REPO_DIR/.git"
    GIT_BIN="$(resolve_exec git)" || die "Repository contains .git but git is not found on PATH"
    local git_top canon_top
    git_top="$("$GIT_BIN" rev-parse --show-toplevel)" || die "Failed to inspect git repository at $REPO_DIR"
    if [[ "$git_top" == "$REPO_DIR" && ! -L "$git_top" && -d "$git_top" ]]; then
      canon_top="$REPO_DIR"
    else
      canon_top="$(validate_dir_py dir "$git_top" "git toplevel")"
    fi
    [[ "$canon_top" == "$REPO_DIR" ]] || die "git toplevel ($canon_top) does not match repository root ($REPO_DIR)"
    IN_GIT_REPO=1
  fi
}

check_no_gitleaks_overrides() {
  local p
  for p in .gitleaks.toml .gitleaksignore; do
    if [[ -e "$p" || -L "$p" ]]; then
      die "Refusing unexpected gitleaks override file in repository root: $p"
    fi
  done

  local nested_file="$CI_WORK/gitleaks-overrides.nul"
  find . \
    \( -type d \( -name '.git' -o -path './target' -o -path './dist' \) -prune \) \
    -o \( -name '.gitleaks.toml' -o -name '.gitleaksignore' \) -print0 > "$nested_file"
  if [[ -s "$nested_file" ]]; then
    printf 'ERROR [ci-local]: Unexpected gitleaks override file in repository:\n' >&2
    tr '\0' '\n' < "$nested_file" >&2
    return 1
  fi

  # Also reject any git-tracked override file, even if located under a pruned directory.
  local git_bin=""
  if [[ -e "$REPO_DIR/.git" && ! -L "$REPO_DIR/.git" && ( -d "$REPO_DIR/.git" || -f "$REPO_DIR/.git" ) ]] \
    && git_bin="$(resolve_exec git)"; then
    local git_top canon_top
    if git_top="$("$git_bin" rev-parse --show-toplevel 2>/dev/null)"; then
      if [[ "$git_top" == "$REPO_DIR" && ! -L "$git_top" && -d "$git_top" ]]; then
        canon_top="$REPO_DIR"
      else
        canon_top="$(validate_dir_py dir "$git_top" "git toplevel" 2>/dev/null || true)"
      fi
      if [[ "$canon_top" == "$REPO_DIR" ]]; then
        local tracked_file="$CI_WORK/tracked-files.nul"
        "$git_bin" ls-files -z > "$tracked_file" \
          || die "git ls-files -z failed during gitleaks override check"
        local -a tracked_bad=()
        local rel=""
        while IFS= read -r -d '' rel || [[ -n "$rel" ]]; do
          case "/$rel/" in
            */.gitleaks.toml/*|*/.gitleaksignore/*) tracked_bad+=("$rel") ;;
          esac
        done < "$tracked_file"
        if (( ${#tracked_bad[@]} > 0 )); then
          printf 'ERROR [ci-local]: Unexpected tracked gitleaks override file in git index:\n' >&2
          printf '  %s\n' "${tracked_bad[@]}" >&2
          return 1
        fi
      fi
    fi
  fi

  printf 'No gitleaks override files found.\n'
}

# Stage working-tree or non-git files into $CI_WORK/wt-scan using strict dual-dir_fd
# + O_NOFOLLOW traversal on BOTH source and destination, rejecting '..' traversal,
# absolute paths, symlink escapes, non-regular files, and inode swaps.
copy_for_scan_batch() {
  local mode="$1"
  local tracked_list="$2"
  local untracked_list="$3"
  "$PYTHON3_BIN" -I -B - "$mode" "$REPO_DIR" "$CI_WORK/wt-scan" "$tracked_list" "$untracked_list" <<'PY'
import os
import shutil
import stat
import sys

if not (hasattr(os, "O_NOFOLLOW") and hasattr(os, "O_DIRECTORY") and hasattr(os, "O_NONBLOCK")):
    sys.stderr.write("ERROR [ci-local]: os.O_NOFOLLOW/O_DIRECTORY/O_NONBLOCK are required for safe secret-scan staging\n")
    sys.exit(1)

mode, repo_dir, scan_dir, tracked_path, untracked_path = sys.argv[1:6]
repo_prefix = repo_dir + os.sep

heavy_top_dirs = {"target", "dist"}
heavy_nested_dirs = {".git"}
override_names = {".gitleaks.toml", ".gitleaksignore"}


def read_nul_paths(path):
    if not path:
        return []
    with open(path, "rb") as f:
        raw = f.read()
    out = []
    for item in raw.split(b"\0"):
        if not item:
            continue
        rel = os.fsdecode(item)
        if rel.startswith("./"):
            rel = rel[2:]
        if not rel:
            sys.stderr.write("ERROR [ci-local]: refusing empty relative path during secret scan\n")
            sys.exit(1)
        out.append(rel)
    return out


def is_heavy_untracked(parts):
    if len(parts) > 1 and parts[0] in heavy_top_dirs:
        return True
    return any(p in heavy_nested_dirs for p in parts[:-1])


dir_flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | getattr(os, "O_CLOEXEC", 0)
leaf_flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | getattr(os, "O_CLOEXEC", 0)
dst_flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | getattr(os, "O_CLOEXEC", 0)


def stage_one(root_fd, scan_root_fd, rel):
    if not rel or rel.startswith("/") or rel == ".":
        sys.stderr.write(f"ERROR [ci-local]: refusing unsafe relative path during secret scan: {rel}\n")
        sys.exit(1)
    parts = rel.split("/")
    if any(p in ("", ".", "..") for p in parts):
        sys.stderr.write(f"ERROR [ci-local]: refusing unsafe path component during secret scan: {rel}\n")
        sys.exit(1)
    if any(p in override_names for p in parts):
        sys.stderr.write(f"ERROR [ci-local]: refusing gitleaks override file during secret scan: {rel}\n")
        sys.exit(1)

    cur_fd = root_fd
    dst_cur_fd = scan_root_fd
    leaf_fd = -1
    dst_fd = -1
    try:
        for comp in parts[:-1]:
            try:
                next_fd = os.open(comp, dir_flags, dir_fd=cur_fd)
            except OSError as exc:
                sys.stderr.write(
                    f"ERROR [ci-local]: refusing unsafe or symlinked directory component '{comp}' in {rel}: {exc}\n"
                )
                sys.exit(1)
            if cur_fd != root_fd:
                os.close(cur_fd)
            cur_fd = next_fd

        try:
            leaf_fd = os.open(parts[-1], leaf_flags, dir_fd=cur_fd)
        except OSError as exc:
            sys.stderr.write(
                f"ERROR [ci-local]: refusing symlink or unreadable file during secret scan: {rel} ({exc})\n"
            )
            sys.exit(1)

        st_fd = os.fstat(leaf_fd)
        if not stat.S_ISREG(st_fd.st_mode):
            sys.stderr.write(f"ERROR [ci-local]: refusing non-regular file during secret scan: {rel}\n")
            sys.exit(1)

        full = os.path.join(repo_dir, *parts)
        try:
            canon = os.path.realpath(full, strict=True)
            st_canon = os.lstat(canon)
        except OSError as exc:
            sys.stderr.write(
                f"ERROR [ci-local]: failed to canonicalize file during secret scan: {rel} ({exc})\n"
            )
            sys.exit(1)
        if canon != os.path.normpath(full) or not canon.startswith(repo_prefix):
            sys.stderr.write(
                f"ERROR [ci-local]: refusing file resolving outside repo or via symlink: {rel} -> {canon}\n"
            )
            sys.exit(1)
        if (st_fd.st_dev, st_fd.st_ino) != (st_canon.st_dev, st_canon.st_ino):
            sys.stderr.write(
                f"ERROR [ci-local]: refusing file whose inode changed during secret scan: {rel}\n"
            )
            sys.exit(1)

        for comp in parts[:-1]:
            try:
                os.mkdir(comp, 0o700, dir_fd=dst_cur_fd)
            except FileExistsError:
                pass
            next_dst_fd = os.open(comp, dir_flags, dir_fd=dst_cur_fd)
            if dst_cur_fd != scan_root_fd:
                os.close(dst_cur_fd)
            dst_cur_fd = next_dst_fd

        dst_fd = os.open(parts[-1], dst_flags, 0o600, dir_fd=dst_cur_fd)
        with os.fdopen(leaf_fd, "rb", closefd=True) as src:
            leaf_fd = -1
            with os.fdopen(dst_fd, "wb", closefd=True) as dst:
                dst_fd = -1
                shutil.copyfileobj(src, dst, length=1024 * 1024)
        return True
    finally:
        if dst_fd >= 0:
            os.close(dst_fd)
        if leaf_fd >= 0:
            os.close(leaf_fd)
        if dst_cur_fd != scan_root_fd:
            os.close(dst_cur_fd)
        if cur_fd != root_fd:
            os.close(cur_fd)


root_fd = os.open(repo_dir, dir_flags)
scan_root_fd = os.open(scan_dir, dir_flags)
try:
    seen = set()
    copied = 0

    for rel in read_nul_paths(tracked_path):
        if rel in seen:
            continue
        seen.add(rel)
        parts = rel.split("/")
        if ".git" in parts[:-1]:
            continue
        if stage_one(root_fd, scan_root_fd, rel):
            copied += 1

    for rel in read_nul_paths(untracked_path):
        if rel in seen:
            continue
        seen.add(rel)
        parts = rel.split("/")
        if is_heavy_untracked(parts):
            continue
        if stage_one(root_fd, scan_root_fd, rel):
            copied += 1
finally:
    os.close(scan_root_fd)
    os.close(root_fd)

sys.stdout.write(str(copied))
PY
}

run_gitleaks_git() {
  "$ENV_BIN" -u GITLEAKS_CONFIG -u GITLEAKS_CONFIG_TOML \
    TMPDIR="$CI_WORK/tmp" TMP="$CI_WORK/tmp" TEMP="$CI_WORK/tmp" \
    "$GITLEAKS_BIN" git --no-banner --no-color --redact --ignore-gitleaks-allow \
    --gitleaks-ignore-path "$EMPTY_IGNORE" "$@"
}

run_gitleaks_dir() {
  "$ENV_BIN" -u GITLEAKS_CONFIG -u GITLEAKS_CONFIG_TOML \
    TMPDIR="$CI_WORK/tmp" TMP="$CI_WORK/tmp" TEMP="$CI_WORK/tmp" \
    "$GITLEAKS_BIN" dir --max-archive-depth 2 --no-banner --no-color --redact \
    --ignore-gitleaks-allow --gitleaks-ignore-path "$EMPTY_IGNORE" "$@"
}

run_gitleaks_scan() {
  detect_git_repo
  safe_rm_dir "$CI_WORK/wt-scan"
  mkdir -p -m 700 -- "$CI_WORK/wt-scan"

  local scans_run=0
  local copied=0
  if (( IN_GIT_REPO == 1 )); then
    local staged_rc=0
    "$GIT_BIN" diff --cached --quiet -- || staged_rc=$?
    if (( staged_rc == 1 )); then
      printf 'Scanning staged changes with gitleaks...\n'
      run_gitleaks_git --staged
      scans_run=$((scans_run + 1))
    elif (( staged_rc > 1 )); then
      die "git diff --cached --quiet failed with exit code $staged_rc"
    fi

    if "$GIT_BIN" rev-parse --verify HEAD >/dev/null 2>&1; then
      local remotes
      remotes="$("$GIT_BIN" remote)" || die "git remote failed during gitleaks scan"
      if [[ -n "$remotes" ]]; then
        printf 'Scanning HEAD commit with gitleaks...\n'
        run_gitleaks_git --log-opts="-n 1"
        scans_run=$((scans_run + 1))

        local unpushed
        unpushed="$("$GIT_BIN" rev-list HEAD --not --remotes)" || die "git rev-list HEAD --not --remotes failed"
        if [[ -n "$unpushed" ]]; then
          printf 'Scanning unpushed commits (HEAD --not --remotes) with gitleaks...\n'
          run_gitleaks_git --log-opts="HEAD --not --remotes"
          scans_run=$((scans_run + 1))
        fi
      else
        printf 'Scanning local commit history (no git remotes configured) with gitleaks...\n'
        run_gitleaks_git --log-opts="HEAD"
        scans_run=$((scans_run + 1))
      fi
    fi

    # Note: git ls-files --exclude-standard skips local gitignored files
    # (e.g., local .env*) in git mode; force-tracked/staged files are scanned
    # above/below, and non-git mode scans all files present in the tree.
    local wt_tracked="$CI_WORK/wt-tracked.nul"
    local wt_untracked="$CI_WORK/wt-untracked.nul"
    "$GIT_BIN" diff --no-renames -z --name-only --diff-filter=d > "$wt_tracked"
    "$GIT_BIN" ls-files -z --others --exclude-standard > "$wt_untracked"
    # git ls-files silently omits FIFOs/sockets/devices; append any special files
    # outside pruned dirs so copy_for_scan_batch rejects them fail-closed.
    find . \
      \( -type d \( -name '.git' -o -path './target' -o -path './dist' \) -prune \) \
      -o \( ! -type d ! -type f ! -type l \) -print0 >> "$wt_untracked"

    copied="$(copy_for_scan_batch git "$wt_tracked" "$wt_untracked")"
    if (( copied > 0 )); then
      printf 'Scanning %d unstaged/untracked working-tree file(s) with gitleaks dir...\n' "$copied"
      run_gitleaks_dir -- "$CI_WORK/wt-scan"
      scans_run=$((scans_run + 1))
    fi

    (( scans_run > 0 )) || die "No commits, staged changes, or working-tree files were scanned by gitleaks in $REPO_DIR"
  else
    local nongit_files="$CI_WORK/nongit-files.nul"
    find . \
      \( -type d \( -name '.git' -o -path './target' -o -path './dist' \) -prune \) \
      -o \( ! -type d \) -print0 > "$nongit_files"

    copied="$(copy_for_scan_batch nongit "" "$nongit_files")"
    (( copied > 0 )) || die "No files found to scan in non-git directory $REPO_DIR"
    printf 'Scanning %d non-git file(s) with gitleaks dir...\n' "$copied"
    run_gitleaks_dir -- "$CI_WORK/wt-scan"
  fi
}

# Fail-fast gitleaks preflight BEFORE build-tool checks and heavy Cargo stages
# (override check first so rogue .gitleaks.toml/.gitleaksignore fails even if
# gitleaks is absent from PATH).
if (( SKIP_GITLEAKS == 0 )); then
  run_stage "gitleaks override preflight" check_no_gitleaks_overrides
  GITLEAKS_BIN="$(resolve_gitleaks)" \
    || die "gitleaks is required on PATH (pass --skip-gitleaks or FLEET_CI_SKIP_GITLEAKS=1 outside strict mode to bypass)"
  detect_git_repo
else
  warn "Skipping gitleaks secret scan (--skip-gitleaks / FLEET_CI_SKIP_GITLEAKS=1)"
fi

BASH_BIN="$(resolve_exec bash)" || die "Required tool not found on PATH: bash"
CARGO_BIN="$(resolve_exec cargo)" || die "Required tool not found on PATH: cargo"
for tool in cc pkg-config sha256sum tar gzip; do
  resolve_exec "$tool" >/dev/null || die "Required tool not found on PATH: $tool"
done
"$CARGO_BIN" fmt --version >/dev/null 2>&1 || die "rustfmt component not available (cargo fmt --version failed)"
"$CARGO_BIN" clippy --version >/dev/null 2>&1 || die "clippy component not available (cargo clippy --version failed)"

# Keep Unix-domain socket paths in src/ipc.rs unit tests well under Linux's
# 108-byte SUN_LEN limit (~67 bytes appended after TMPDIR). Prefer a short
# disk-backed dir under $CANON_HOME/.cache when <=32 bytes; otherwise use a
# validated private 0700 dir under /tmp (17 bytes) removed on exit.
old_umask="$(umask)"
umask 077
canon_home_bytes="$(byte_len "$CANON_HOME")"
if (( canon_home_bytes + 17 <= 32 )); then
  test_parent="$CANON_HOME/.cache"
  if [[ "$test_parent" == "$REPO_DIR" || "$test_parent" == "$REPO_DIR/"* ]]; then
    die "Refusing TEST_TMPDIR parent inside repository directory: $test_parent"
  fi
  [[ ! -L "$test_parent" ]] || die "Refusing symlinked cache directory for TEST_TMPDIR: $test_parent"
  if [[ -e "$test_parent" && ! -d "$test_parent" ]]; then
    die "Cache path exists and is not a directory: $test_parent"
  fi
  mkdir -p -- "$test_parent"
  test_parent_canon="$(validate_dir_py tmpdir "$test_parent" "TEST_TMPDIR parent")"
  if [[ "$test_parent_canon" == "$REPO_DIR" || "$test_parent_canon" == "$REPO_DIR/"* ]]; then
    die "Refusing TEST_TMPDIR parent inside repository directory: $test_parent_canon"
  fi
  TEST_TMPDIR="$(mktemp -d -- "$test_parent_canon/ot.XXXXXX")"
else
  test_parent_canon="$(validate_dir_py tmpdir "/tmp" "system /tmp")"
  if [[ "$test_parent_canon" == "$REPO_DIR" || "$test_parent_canon" == "$REPO_DIR/"* ]]; then
    die "Refusing TEST_TMPDIR parent inside repository directory: $test_parent_canon"
  fi
  TEST_TMPDIR="$(mktemp -d -- "$test_parent_canon/oma-t.XXXXXX")"
fi
umask "$old_umask"

# 5 GB RAM / zram-safe Cargo defaults. Never inject custom RUSTFLAGS so existing
# warm target/ caches stay valid.
export CARGO_TERM_COLOR="${CARGO_TERM_COLOR:-never}"

if (( env_temp_clone == 1 )) && [[ -z "${CARGO_INCREMENTAL:-}" ]]; then
  export CARGO_INCREMENTAL=0
fi

declare -a cargo_lock_args=(--locked)
if (( CARGO_OFFLINE == 1 )); then
  cargo_lock_args=(--frozen)
fi

declare -a clippy_tail=()
if (( CLIPPY_DENY_WARNINGS == 1 )); then
  clippy_tail=(-- -D warnings)
fi

printf '[ci-local] repo=%s cargo=%s jobs=%s test_threads=%s lock=%s strict=%d gitleaks=%d clippy_deny=%d tmpdir=%s test_tmpdir=%s mem_avail=%sMB swap_free=%sMB\n' \
  "$REPO_DIR" "$("$CARGO_BIN" --version)" "$CARGO_BUILD_JOBS" "$RUST_TEST_THREADS" \
  "${cargo_lock_args[*]}" "$STRICT" "$((1 - SKIP_GITLEAKS))" "$CLIPPY_DENY_WARNINGS" \
  "$TMPDIR" "$TEST_TMPDIR" "$(mem_field_mb MemAvailable)" "$(mem_field_mb SwapFree)"

# Stage 1: Shell syntax checks on install.sh and all scripts/*.sh
check_shell_syntax() {
  local -a required_sh=(
    install.sh
    scripts/ci-local.sh
    scripts/install-omarchy.sh
    scripts/package-release.sh
    scripts/release-local.sh
    scripts/test-ci-local.sh
    scripts/test-install.sh
  )
  local -A checked=()
  local s
  for s in "${required_sh[@]}"; do
    [[ -f "$s" && ! -L "$s" ]] || die "Missing or symlinked shell script: $s"
    printf 'bash -n -- %s\n' "$s"
    "$BASH_BIN" -n -- "$s"
    checked["$s"]=1
  done
  shopt -s nullglob
  for s in scripts/*.sh; do
    [[ -z "${checked["$s"]:-}" ]] || continue
    [[ -f "$s" && ! -L "$s" ]] || die "Refusing non-regular or symlinked shell script: $s"
    printf 'bash -n -- %s\n' "$s"
    "$BASH_BIN" -n -- "$s"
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
    scripts/test-release-scripts.py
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
    [[ -z "${seen["$f"]:-}" ]] || continue
    [[ -f "$f" && ! -L "$f" ]] || die "Refusing non-regular or symlinked python script: $f"
    py_files+=("$f")
  done
  shopt -u nullglob
  (( ${#py_files[@]} > 0 )) || die "No python scripts found under scripts/"
  printf '%s -I -B -X pycache_prefix=%s -m py_compile -- %s\n' "$PYTHON3_BIN" "$CI_WORK/pycache" "${py_files[*]}"
  "$PYTHON3_BIN" -I -B -X pycache_prefix="$CI_WORK/pycache" -m py_compile -- "${py_files[@]}"
}
run_stage "python syntax check (scripts/*.py)" check_python_syntax

# Stage 3: Release integrity, plugin manifest, docs links, and policy hygiene
run_stage "release integrity check (scripts/check-release-integrity.py)" \
  "$PYTHON3_BIN" -I -B -- scripts/check-release-integrity.py --root "$REPO_DIR"

# Stage 4: Formatting check
run_stage "cargo fmt --all -- --check" "$CARGO_BIN" fmt --all -- --check

# Stage 5: Clippy across all targets
run_stage "cargo clippy (${cargo_lock_args[*]} --all-targets ${clippy_tail[*]:-})" \
  "$CARGO_BIN" clippy "${cargo_lock_args[@]}" --all-targets ${clippy_tail[@]+"${clippy_tail[@]}"}

# Stage 6: Compile tests on disk-backed TMPDIR, then execute with SUN_LEN-safe TEST_TMPDIR
run_stage "cargo test compile (${cargo_lock_args[*]} --no-run)" \
  "$CARGO_BIN" test "${cargo_lock_args[@]}" --no-run

run_stage "cargo test (${cargo_lock_args[*]} -- --test-threads=$RUST_TEST_THREADS)" \
  "$ENV_BIN" TMPDIR="$TEST_TMPDIR" TMP="$TEST_TMPDIR" TEMP="$TEST_TMPDIR" \
    "$CARGO_BIN" test "${cargo_lock_args[@]}" -- --test-threads="$RUST_TEST_THREADS"

# Stage 7: Debug binary build
run_stage "cargo build (${cargo_lock_args[*]})" \
  "$CARGO_BIN" build "${cargo_lock_args[@]}"

# Stage 8: Sandboxed installer & release-helper verification suite
run_install_tests() {
  [[ -f scripts/test-install.sh && ! -L scripts/test-install.sh ]] \
    || die "scripts/test-install.sh missing or symlink"
  TMPDIR="$CI_WORK/tmp" TMP="$CI_WORK/tmp" TEMP="$CI_WORK/tmp" \
    "$BASH_BIN" -- scripts/test-install.sh
}
run_stage "scripts/test-install.sh" run_install_tests

# Stage 9: Offline release script unit tests
run_release_script_tests() {
  [[ -f scripts/test-release-scripts.py && ! -L scripts/test-release-scripts.py ]] \
    || die "scripts/test-release-scripts.py missing or symlink"
  TMPDIR="$CI_WORK/tmp" TMP="$CI_WORK/tmp" TEMP="$CI_WORK/tmp" \
    "$PYTHON3_BIN" -I -B -- scripts/test-release-scripts.py
}
run_stage "scripts/test-release-scripts.py" run_release_script_tests

# Stage 10: Offline R2 CI regression suite
run_ci_local_tests() {
  [[ -f scripts/test-ci-local.sh && ! -L scripts/test-ci-local.sh ]] \
    || die "scripts/test-ci-local.sh missing or symlink"
  TMPDIR="$CI_WORK/tmp" TMP="$CI_WORK/tmp" TEMP="$CI_WORK/tmp" \
    "$BASH_BIN" -- scripts/test-ci-local.sh
}
if (( SKIP_GITLEAKS == 1 )) && ! resolve_gitleaks >/dev/null; then
  warn "Skipping scripts/test-ci-local.sh (--skip-gitleaks active and gitleaks is not on PATH)"
else
  run_stage "scripts/test-ci-local.sh" run_ci_local_tests
fi

# Stage 11: Post-build fail-closed gitleaks override check + secret scan
if (( SKIP_GITLEAKS == 0 )); then
  run_stage "gitleaks override check" check_no_gitleaks_overrides
  run_stage "gitleaks secret scan" run_gitleaks_scan
fi

printf '\n[ci-local] ALL STAGES PASSED (%d stages; mem_avail=%sMB swap_free=%sMB)\n' \
  "$stages_run" "$(mem_field_mb MemAvailable)" "$(mem_field_mb SwapFree)"
