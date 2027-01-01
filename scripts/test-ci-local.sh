#!/usr/bin/env bash
# Offline regression test suite for scripts/ci-local.sh (R2 fail-closed parity).
# Runs completely isolated on synthetic temp fixtures with stubbed Cargo and
# real bash/python3/git/gitleaks; never mutates the repository or host HOME.
# Scrub any inherited exported shell functions (BASH_FUNC_*) and hostile shell
# options BEFORE enabling strict mode or invoking builtins/binaries.
POSIXLY_CORRECT=1
unset -f -- unset builtin command compgen read set true : shopt export exec break 2>/dev/null || :
set +o posix +o errexit +o nounset +o pipefail +o allexport +o noclobber +o noglob +o keyword +o xtrace +o verbose +o monitor +o errtrace +o functrace +o physical +o histexpand
builtin export -n -- SHELLOPTS BASHOPTS 2>/dev/null || builtin true
builtin unset -v -- POSIXLY_CORRECT TMOUT BASH_COMPAT PS4 GLOBIGNORE FUNCNEST EXECIGNORE _fleet_ci_fd0 _fleet_ci_fd1 _fleet_ci_fd2 _fleet_ci_fd2_closed _fleet_ci_fn _fleet_ci_env _fleet_ci_env_bin
builtin shopt -u inherit_errexit nocasematch nocaseglob nullglob failglob dotglob extglob globstar localvar_inherit localvar_unset lastpipe xpg_echo expand_aliases execfail extdebug cdable_vars assoc_expand_once array_expand_once varredir_close bash_source_fullpath compat31 compat32 compat40 compat41 compat42 compat43 compat44 2>/dev/null || builtin true
# Track whether FD 2 started closed (or Bash 5.3 opened the script file O_RDONLY
# onto a closed FD 2) so BASH_XTRACEFD restore and procsub teardown never leave
# an O_RDONLY script or pipe descriptor attached to FD 2.
_fleet_ci_fd2_closed=0
if ! { builtin true 9>&2; }; then
  _fleet_ci_fd2_closed=1
elif [[ -r /proc/self/fdinfo/2 ]]; then
  while IFS=$' \t' builtin read -r _fleet_ci_fn _fleet_ci_env _fleet_ci_env_bin; do
    if [[ "$_fleet_ci_fn" == "flags:" ]]; then
      case "$_fleet_ci_env" in
        ''|*[!0-7]*) ;;
        *) if (( (8#"$_fleet_ci_env" & 3) == 0 )); then _fleet_ci_fd2_closed=1; fi ;;
      esac
      builtin break
    fi
  done < /proc/self/fdinfo/2
  builtin unset -v -- _fleet_ci_fn _fleet_ci_env _fleet_ci_env_bin
fi
# Bash 5.3 closes the descriptor named by BASH_XTRACEFD when unset; preserve
# any open standard FDs (0/1/2) via plain `exec` and leave closed FDs closed.
if [[ -n "${BASH_XTRACEFD+x}" ]]; then
  _fleet_ci_fd0="" _fleet_ci_fd1="" _fleet_ci_fd2=""
  if { builtin true 9<&0; } 2>/dev/null; then exec {_fleet_ci_fd0}<&0; fi
  if { builtin true 9>&1; } 2>/dev/null; then exec {_fleet_ci_fd1}>&1; fi
  if (( _fleet_ci_fd2_closed == 0 )) && { builtin true 9>&2; }; then exec {_fleet_ci_fd2}>&2; fi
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
builtin export -n -- IFS 2>/dev/null || builtin true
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
    builtin printf 'ERROR [test-ci-local]: required env binary not found for residual BASH_FUNC_* check\n' >&2 || builtin true
    builtin exit 1
  fi
fi
while IFS= builtin read -r -d '' _fleet_ci_env || [[ -n "$_fleet_ci_env" ]]; do
  if [[ "${_fleet_ci_env%%=*}" == BASH_FUNC_* ]]; then
    builtin printf 'ERROR [test-ci-local]: refusing residual BASH_FUNC_* environment variable: %s\n' "${_fleet_ci_env%%=*}" >&2 || builtin true
    builtin exit 1
  fi
done < <("$_fleet_ci_env_bin" -0)
builtin wait "$!"
if (( _fleet_ci_fd2_closed == 1 )); then
  exec 2>&-
fi
builtin unset -v -- _fleet_ci_env _fleet_ci_env_bin _fleet_ci_fn _fleet_ci_fd2_closed

# Capture optional worker count before scrubbing ambient variables (preserving
# TMPDIR for SCRATCH_PARENT and _OMATAINER_CI_ACTIVE_REPO for recursion checks).
builtin unset -v -- _REQ_TEST_JOBS
_REQ_TEST_JOBS="${CI_TEST_JOBS:-}"

builtin unset -v -- CDPATH BASH_ENV ENV GLOBIGNORE FUNCNEST EXECIGNORE BASH_COMPAT \
  TAR_OPTIONS UNZIP UNZIPOPT GZIP BZIP BZIP2 XZ_OPT XZ_DEFAULTS \
  DISPLAY WAYLAND_DISPLAY DBUS_SESSION_BUS_ADDRESS \
  HYPRLAND_INSTANCE_SIGNATURE SWAYSOCK \
  XDG_CURRENT_DESKTOP XDG_SESSION_TYPE DESKTOP_SESSION \
  TMP TEMP CI_TEST_JOBS TEST_ROOT CLEANUP_DONE FIND_BIN READLINK_BIN MKTEMP_BIN \
  REAL_BASH REAL_PYTHON3 REAL_GIT REAL_GITLEAKS REAL_PRINTF REAL_CAT \
  REAL_MKFIFO REAL_RM REAL_SLEEP REAL_STAT REAL_READLINK BASE_STUB_BIN \
  SCRATCH_PARENT PASS_COUNT FAIL_COUNT \
  tmp_clean home_clean cand cand_fs home_real old_umask \
  SCRIPT_SOURCE INVOKED_SCRIPT SCRIPT_PARENT INVOKED_PARENT SCRIPT_DIR INVOKED_DIR \
  ROOT CI_LOCAL LAST_RC LAST_OUT ANY_FAILED \
  _mk_dir _mk_rc _mk_canon \
  _fleet_ci_fd0 _fleet_ci_fd1 _fleet_ci_fd2 _fleet_ci_fd2_closed \
  _fleet_ci_fn _fleet_ci_env _fleet_ci_env_bin
for _t_var in \
  "${!FLEET_CI_@}" "${!OMATAINER_@}" "${!GIT_@}" "${!GITLEAKS_@}" \
  "${!PYTHON@}" "${!CARGO@}" "${!RUST@}" "${!CLIPPY_@}"; do
  builtin unset -v -- "$_t_var"
done
builtin unset -v -- _t_var
export PYTHONDONTWRITEBYTECODE=1

_check_non_symlink_parent() {
  local p="$1" label="$2"
  [[ -n "$p" && "$p" != *$'\n'* && "$p" != *$'\r'* ]] || {
    printf 'FAIL: invalid %s: %s\n' "$label" "$p" >&2 || true
    exit 1
  }
  while [[ "$p" == *"//"* ]]; do
    p="${p//\/\//\/}"
  done
  while [[ "$p" != "/" && "$p" == */ ]]; do
    p="${p%/}"
  done
  [[ "$p" != "/" ]] || {
    printf 'FAIL: refusing root %s\n' "$label" >&2 || true
    exit 1
  }
  if [[ "$p" == /* ]]; then
    [[ "${p}/" != *"/./"* ]] || {
      printf 'FAIL: refusing dot component in %s: %s\n' "$label" "$p" >&2 || true
      exit 1
    }
    [[ "${p}/" != *"/../"* ]] || {
      printf "FAIL: refusing '..' component in %s: %s\n" "$label" "$p" >&2 || true
      exit 1
    }
  elif [[ "$p" != "." ]]; then
    local _chk="${p#./}"
    [[ "/${_chk}/" != *"/./"* ]] || {
      printf 'FAIL: refusing dot component in %s: %s\n' "$label" "$p" >&2 || true
      exit 1
    }
    local _rest="$_chk"
    while [[ "$_rest" == "../"* ]]; do
      _rest="${_rest#../}"
    done
    if [[ "$_rest" != ".." && "/${_rest}/" == *"/../"* ]]; then
      printf "FAIL: refusing '..' component in %s: %s\n" "$label" "$p" >&2 || true
      exit 1
    fi
  fi
  [[ -d "$p" && ! -L "$p" ]] || {
    printf 'FAIL: missing or symlinked %s: %s\n' "$label" "$p" >&2 || true
    exit 1
  }
}

SCRIPT_SOURCE="${BASH_SOURCE[0]:-}"
[[ -n "$SCRIPT_SOURCE" \
  && "$SCRIPT_SOURCE" != *$'\n'* \
  && "$SCRIPT_SOURCE" != *$'\r'* \
  && "$SCRIPT_SOURCE" != */ \
  && -f "$SCRIPT_SOURCE" \
  && ! -L "$SCRIPT_SOURCE" ]] || {
  printf 'FAIL: missing or symlinked test script: %s\n' "$SCRIPT_SOURCE" >&2 || true
  exit 1
}
INVOKED_SCRIPT="${0:-}"
[[ -n "$INVOKED_SCRIPT" \
  && "$INVOKED_SCRIPT" != *$'\n'* \
  && "$INVOKED_SCRIPT" != *$'\r'* \
  && "$INVOKED_SCRIPT" != */ \
  && -f "$INVOKED_SCRIPT" \
  && ! -L "$INVOKED_SCRIPT" ]] || {
  printf 'FAIL: missing or symlinked invoked test script: %s\n' "$INVOKED_SCRIPT" >&2 || true
  exit 1
}
if [[ "$SCRIPT_SOURCE" == */* ]]; then
  SCRIPT_PARENT="${SCRIPT_SOURCE%/*}"
  SCRIPT_PARENT="${SCRIPT_PARENT:-/}"
else
  SCRIPT_PARENT="."
fi
if [[ "$INVOKED_SCRIPT" == */* ]]; then
  INVOKED_PARENT="${INVOKED_SCRIPT%/*}"
  INVOKED_PARENT="${INVOKED_PARENT:-/}"
else
  INVOKED_PARENT="."
fi
_check_non_symlink_parent "$SCRIPT_PARENT" "test script directory"
_check_non_symlink_parent "$INVOKED_PARENT" "invoked test script directory"
SCRIPT_DIR="$(CDPATH='' cd -- "$SCRIPT_PARENT" && pwd -P)"
INVOKED_DIR="$(CDPATH='' cd -- "$INVOKED_PARENT" && pwd -P)"
[[ "$INVOKED_DIR" == "$SCRIPT_DIR" ]] || {
  printf 'FAIL: invoked test script directory (%s) does not match script directory (%s)\n' "$INVOKED_DIR" "$SCRIPT_DIR" >&2 || true
  exit 1
}
ROOT="$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd -P)"
CI_LOCAL="$ROOT/scripts/ci-local.sh"

if [[ -n "$_REQ_TEST_JOBS" && ! "$_REQ_TEST_JOBS" =~ ^[1-9][0-9]*$ ]]; then
  printf "FAIL: CI_TEST_JOBS must be a positive integer (got '%s')\n" "$_REQ_TEST_JOBS" >&2 || true
  exit 1
fi

if [[ "${_OMATAINER_CI_TEST_ACTIVE:-0}" == "1" ]]; then
  printf 'FAIL: Refusing nested recursive invocation of scripts/test-ci-local.sh\n' >&2 || true
  exit 1
fi
export _OMATAINER_CI_TEST_ACTIVE=1

PASS_COUNT=0
FAIL_COUNT=0
TEST_ROOT=""
CLEANUP_DONE=0
FIND_BIN=""
READLINK_BIN=""
declare -a ACTIVE_PIDS=()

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

safe_rm_dir() {
  local d="$1"
  if [[ -n "$d" && "$d" == /* && "$d" != "/" && ! -L "$d" && -d "$d" ]]; then
    "${FIND_BIN:-/usr/bin/find}" "$d" -type d ! -perm -u+rwx -exec chmod u+rwx -- {} + 2>/dev/null || true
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
  local pid=""
  for pid in "${ACTIVE_PIDS[@]}"; do
    [[ -n "$pid" ]] || continue
    _kill_tree "$pid"
    kill -TERM "$pid" 2>/dev/null || true
  done
  for pid in "${ACTIVE_PIDS[@]}"; do
    [[ -n "$pid" ]] || continue
    wait "$pid" 2>/dev/null || true
  done
  ACTIVE_PIDS=()
  safe_rm_dir "${TEST_ROOT:-}"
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

pass() {
  PASS_COUNT=$((PASS_COUNT + 1))
  printf 'PASS: %s\n' "$1"
}

fail() {
  FAIL_COUNT=$((FAIL_COUNT + 1))
  printf 'FAIL: %s\n' "$1" >&2 || true
  exit 1
}

_init_test_readlink() {
  READLINK_BIN=""
  if [[ -f /usr/bin/readlink && -x /usr/bin/readlink ]]; then
    READLINK_BIN="/usr/bin/readlink"
    return 0
  elif [[ -f /bin/readlink && -x /bin/readlink ]]; then
    READLINK_BIN="/bin/readlink"
    return 0
  fi
  local rest="${PATH:-}" d d_norm cand
  [[ -n "$rest" ]] || return 0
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
    [[ "$d_norm" != "/" && "${d_norm}/" != *"/./"* && "${d_norm}/" != *"/../"* ]] || continue
    case "$d_norm" in
      */mise/shims|*/.asdf/shims|*/asdf/shims|*/.vite-plus/bin) continue ;;
    esac
    cand="$d_norm/readlink"
    if [[ -f "$cand" && -x "$cand" && ! -L "$cand" ]]; then
      READLINK_BIN="$cand"
      return 0
    fi
  done
  return 0
}
_init_test_readlink

# Resolve required real host binaries once before constructing isolated PATHs,
# skipping version-manager shims (e.g. mise/asdf/vp) that fail inside sandboxed HOMEs.
resolve_bin() {
  local name="$1"
  local resolved="" dir="" dir_norm="" cand="" home_clean="${HOME:-}"
  local -a search_dirs=()
  IFS=':' read -r -a search_dirs <<< "${PATH:-}"
  search_dirs+=("/usr/local/bin" "/usr/bin" "/bin")
  while [[ "$home_clean" == *"//"* ]]; do
    home_clean="${home_clean//\/\//\/}"
  done
  while [[ "$home_clean" != "/" && "$home_clean" == */ ]]; do
    home_clean="${home_clean%/}"
  done
  if [[ -n "$home_clean" \
    && "$home_clean" == /* \
    && "$home_clean" != "/" \
    && "$home_clean" != *:* \
    && "$home_clean" != *$'\n'* \
    && "$home_clean" != *$'\r'* \
    && "${home_clean}/" != *"/./"* \
    && "${home_clean}/" != *"/../"* \
    && ! -L "$home_clean" \
    && -d "$home_clean" ]]; then
    search_dirs+=("$home_clean/.local/bin")
  fi
  for dir in "${search_dirs[@]}"; do
    [[ -n "$dir" && "$dir" == /* && "$dir" != *$'\n'* && "$dir" != *$'\r'* ]] || continue
    dir_norm="$dir"
    while [[ "$dir_norm" == *"//"* ]]; do
      dir_norm="${dir_norm//\/\//\/}"
    done
    while [[ "$dir_norm" != "/" && "$dir_norm" == */ ]]; do
      dir_norm="${dir_norm%/}"
    done
    [[ "$dir_norm" != "/" && "${dir_norm}/" != *"/./"* && "${dir_norm}/" != *"/../"* ]] || continue
    case "$dir_norm" in
      */mise/shims|*/.asdf/shims|*/asdf/shims|*/.vite-plus/bin) continue ;;
    esac
    cand="$dir_norm/$name"
    [[ -f "$cand" && -x "$cand" ]] || continue
    if [[ -n "$READLINK_BIN" ]]; then
      resolved="$("$READLINK_BIN" -f -- "$cand" 2>/dev/null || true)"
      [[ -n "$resolved" && "$resolved" == /* && "$resolved" != *$'\n'* && "$resolved" != *$'\r'* && -f "$resolved" && -x "$resolved" ]] || continue
      case "$resolved" in
        */mise/shims/*|*/.asdf/shims/*|*/asdf/shims/*|*/.vite-plus/bin/*) continue ;;
      esac
      case "${resolved##*/}" in
        mise|asdf|vp|shim) continue ;;
      esac
      printf '%s\n' "$resolved"
      return 0
    elif [[ ! -L "$cand" ]]; then
      printf '%s\n' "$cand"
      return 0
    fi
  done
  fail "required non-shim host binary not found on PATH: $name"
}

FIND_BIN="$(resolve_bin find)"
MKTEMP_BIN="$(resolve_bin mktemp)"
REAL_BASH="$(resolve_bin bash)"
REAL_PYTHON3="$(resolve_bin python3)"
REAL_GIT="$(resolve_bin git)"
REAL_GITLEAKS="$(resolve_bin gitleaks)"
REAL_PRINTF="$(resolve_bin printf)"
REAL_CAT="$(resolve_bin cat)"
REAL_MKFIFO="$(resolve_bin mkfifo)"
REAL_RM="$(resolve_bin rm)"
REAL_SLEEP="$(resolve_bin sleep)"
REAL_STAT="$(resolve_bin stat)"
REAL_READLINK="$(resolve_bin readlink)"

# Pick a disk-backed scratch parent disjoint from $ROOT (never /tmp tmpfs).
SCRATCH_PARENT=""
if [[ -n "${TMPDIR:-}" ]]; then
  tmp_clean="$TMPDIR"
  while [[ "$tmp_clean" == *"//"* ]]; do
    tmp_clean="${tmp_clean//\/\//\/}"
  done
  while [[ "$tmp_clean" != "/" && "$tmp_clean" == */ ]]; do
    tmp_clean="${tmp_clean%/}"
  done
  if [[ "$tmp_clean" == /* \
    && "$tmp_clean" != "/" \
    && "$tmp_clean" != *$'\n'* \
    && "$tmp_clean" != *$'\r'* \
    && "${tmp_clean}/" != *"/./"* \
    && "${tmp_clean}/" != *"/../"* \
    && -d "$tmp_clean" \
    && ! -L "$tmp_clean" ]]; then
    cand="$("$REAL_READLINK" -f -- "$tmp_clean" 2>/dev/null || true)"
    cand_fs="$(LC_ALL=C "$REAL_STAT" -f -c '%T' -- "$cand" 2>/dev/null || true)"
    if [[ -n "$cand" \
      && "$cand" == "$tmp_clean" \
      && "$cand" != "/" \
      && "$cand" != "$ROOT" \
      && "$cand" != "$ROOT/"* \
      && -w "$cand" \
      && -n "$cand_fs" \
      && "$cand_fs" != "tmpfs" \
      && "$cand_fs" != "ramfs" ]]; then
      SCRATCH_PARENT="$cand"
    fi
  fi
fi
if [[ -z "$SCRATCH_PARENT" ]]; then
  home_clean="${HOME:-}"
  while [[ "$home_clean" == *"//"* ]]; do
    home_clean="${home_clean//\/\//\/}"
  done
  while [[ "$home_clean" != "/" && "$home_clean" == */ ]]; do
    home_clean="${home_clean%/}"
  done
  [[ -n "$home_clean" \
    && "$home_clean" == /* \
    && "$home_clean" != "/" \
    && "$home_clean" != *$'\n'* \
    && "$home_clean" != *$'\r'* \
    && "${home_clean}/" != *"/./"* \
    && "${home_clean}/" != *"/../"* \
    && -d "$home_clean" \
    && ! -L "$home_clean" ]] || fail "HOME must be a non-symlink directory"
  home_real="$("$REAL_READLINK" -f -- "$home_clean" 2>/dev/null || true)"
  [[ -n "$home_real" && "$home_real" == "$home_clean" && "$home_real" != "/" ]] \
    || fail "HOME must resolve cleanly without symlinks: $home_clean"
  [[ ! -L "$home_real/.cache" ]] || fail "HOME/.cache must not be a symlink: $home_real/.cache"
  if [[ -e "$home_real/.cache" && ! -d "$home_real/.cache" ]]; then
    fail "HOME/.cache exists and is not a directory: $home_real/.cache"
  fi
  mkdir -p -- "$home_real/.cache"
  SCRATCH_PARENT="$home_real/.cache"
fi

old_umask="$(umask)"
umask 077
_mk_rc=0
_mk_dir="$("$MKTEMP_BIN" -d -- "$SCRATCH_PARENT/omatainer-ci-test.XXXXXX")" || _mk_rc=$?
umask "$old_umask"
if (( _mk_rc != 0 )) \
  || [[ -z "$_mk_dir" \
  || "$_mk_dir" == *$'\n'* \
  || "$_mk_dir" == *$'\r'* \
  || "$_mk_dir" != "$SCRATCH_PARENT/omatainer-ci-test."?* \
  || "${_mk_dir#"$SCRATCH_PARENT/"}" == */* \
  || "$_mk_dir" == "/" \
  || ! -d "$_mk_dir" \
  || -L "$_mk_dir" \
  || ! -r "$_mk_dir" \
  || ! -w "$_mk_dir" \
  || ! -x "$_mk_dir" ]]; then
  fail "Failed to create private test scratch directory"
fi
_mk_canon="$("$REAL_READLINK" -f -- "$_mk_dir" 2>/dev/null || true)"
[[ -n "$_mk_canon" && "$_mk_canon" == "$_mk_dir" ]] \
  || fail "Failed to validate private test scratch directory: $_mk_dir"
if [[ "$_mk_dir" == "$ROOT" || "$_mk_dir" == "$ROOT/"* || "$ROOT" == "$_mk_dir/"* ]]; then
  fail "Refusing test scratch directory overlapping repository root: $_mk_dir (root: $ROOT)"
fi
TEST_ROOT="$_mk_dir"
builtin unset -v -- _mk_dir _mk_rc _mk_canon

# Assemble synthetic secret & allow-tag dynamically at runtime so this test
# script contains zero literal secret patterns.
SYNTH_PREFIX="gh"
SYNTH_PREFIX="${SYNTH_PREFIX}p_"
SYNTH_TOKEN="${SYNTH_PREFIX}9kLm2NpQr8StUv3WxYz7AbCd4EfGh6IjKl5Q"
SYNTH_LINE="const token = \"${SYNTH_TOKEN}\";"
ALLOW_TAG="gitleaks"
ALLOW_TAG="${ALLOW_TAG}:allow"
SYNTH_ALLOW_LINE="const token = \"${SYNTH_TOKEN}\"; // ${ALLOW_TAG}"

# Build the shared allowlisted core-tool symlink template once.
BASE_STUB_BIN="$TEST_ROOT/_base_bin"
mkdir -p -- "$BASE_STUB_BIN"
ln -sf "$REAL_PYTHON3" "$BASE_STUB_BIN/python3"
_init_core_bins() {
  local tool resolved
  for tool in \
    bash sh cc pkg-config sha256sum tar gzip find mktemp mkdir rm cp mv chmod \
    dirname basename env awk grep sed tr cat uname sort tail head ls stat wc readlink sleep; do
    if resolved="$(resolve_bin "$tool" 2>/dev/null || true)" && [[ -n "$resolved" && ! -e "$BASE_STUB_BIN/$tool" ]]; then
      ln -sf "$resolved" "$BASE_STUB_BIN/$tool"
    fi
  done
}
_init_core_bins

# Create an allowlisted bin directory with stub cargo and real core tools.
make_stub_bin() {
  local bin_dir="$1"
  local inc_gitleaks="${2:-1}"
  local inc_git="${3:-1}"
  local cargo_log="${4:-}"
  mkdir -p -- "$bin_dir"
  cp -a -- "$BASE_STUB_BIN"/. "$bin_dir/"

  cat > "$bin_dir/cargo" <<EOF
#!${REAL_BASH}
set -euo pipefail
if [[ -n "${cargo_log}" ]]; then
  printf '%s\n' "\$*" >> "${cargo_log}"
fi
case "\${1:-}" in
  --version) echo "cargo 1.90.0-stub" ;;
  fmt)
    if [[ "\${2:-}" == "--version" ]]; then
      echo "rustfmt 1.90.0-stub"
    fi
    exit 0
    ;;
  clippy)
    if [[ "\${2:-}" == "--version" ]]; then
      echo "clippy 0.1.90-stub"
    fi
    exit 0
    ;;
  *) exit 0 ;;
esac
EOF
  chmod 0755 "$bin_dir/cargo"

  if [[ "$inc_gitleaks" == "1" ]]; then
    ln -sf "$REAL_GITLEAKS" "$bin_dir/gitleaks"
  fi
  if [[ "$inc_git" == "1" ]]; then
    ln -sf "$REAL_GIT" "$bin_dir/git"
  fi
}

populate_stub_repo() {
  local repo_dir="$1"
  mkdir -p -- "$repo_dir/scripts" "$repo_dir/src"
  cat > "$repo_dir/Cargo.toml" <<'EOF'
[package]
name = "omatainer-stub"
version = "0.1.0"
edition = "2021"
EOF
  printf 'fn main() {}\n' > "$repo_dir/src/main.rs"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$repo_dir/install.sh"
  chmod 0755 "$repo_dir/install.sh"

  local sh_name
  for sh_name in \
    ci-local.sh install-omarchy.sh package-release.sh release-local.sh \
    test-ci-local.sh test-install.sh; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "$repo_dir/scripts/$sh_name"
    chmod 0755 "$repo_dir/scripts/$sh_name"
  done

  local py_name
  for py_name in \
    check-release-integrity.py generate-third-party-licenses.py \
    patch-omarchy-configs.py render-release-notes.py test-release-scripts.py; do
    printf '#!/usr/bin/env python3\nimport sys\nsys.exit(0)\n' > "$repo_dir/scripts/$py_name"
    chmod 0755 "$repo_dir/scripts/$py_name"
  done
}

git_clean() {
  local repo_dir="$1"
  shift
  env -i \
    PATH="/usr/bin:/bin" \
    HOME="$repo_dir" \
    GIT_AUTHOR_NAME="Michael C. Hurley" \
    GIT_AUTHOR_EMAIL="test@example.com" \
    GIT_COMMITTER_NAME="Michael C. Hurley" \
    GIT_COMMITTER_EMAIL="test@example.com" \
    "$REAL_GIT" -C "$repo_dir" "$@"
}

init_git_fixture() {
  local repo_dir="$1"
  git_clean "$repo_dir" init -q -b main
  git_clean "$repo_dir" config user.name "Michael C. Hurley"
  git_clean "$repo_dir" config user.email "test@example.com"
  git_clean "$repo_dir" add -A
  git_clean "$repo_dir" commit -q -m "Initial fixture"
}

# Run scripts/ci-local.sh inside a clean env (no host HOME/PATH leakage).
# Sets LAST_RC and LAST_OUT.
LAST_RC=0
LAST_OUT=""
run_ci() {
  local home_dir="$1"
  local bin_dir="$2"
  local repo_dir="$3"
  shift 3
  local -a extra_env=()
  local -a cli_args=()
  local in_args=0
  local has_active_override=0
  local item
  for item in "$@"; do
    if (( in_args == 0 )) && [[ "$item" == "--" ]]; then
      in_args=1
      continue
    fi
    if (( in_args == 0 )); then
      extra_env+=("$item")
      if [[ "$item" == _OMATAINER_CI_ACTIVE_REPO=* ]]; then
        has_active_override=1
      fi
    else
      cli_args+=("$item")
    fi
  done

  local -a full_env=(
    "HOME=$home_dir"
    "PATH=$bin_dir"
    "LANG=C.UTF-8"
    "LC_ALL=C.UTF-8"
    "FLEET_CI_REPO_DIR=$repo_dir"
  )
  if (( has_active_override == 0 )); then
    full_env+=("_OMATAINER_CI_ACTIVE_REPO=${_OMATAINER_CI_ACTIVE_REPO:-$ROOT}")
  fi
  if (( ${#extra_env[@]} > 0 )); then
    full_env+=("${extra_env[@]}")
  fi

  LAST_RC=0
  LAST_OUT="$(env -i "${full_env[@]}" "$REAL_BASH" -- "$CI_LOCAL" "${cli_args[@]}" 2>&1)" || LAST_RC=$?
}

assert_rc() {
  local expected="$1"
  local label="$2"
  if [[ "$LAST_RC" -ne "$expected" ]]; then
    printf -- '--- output (%s) ---\n%s\n---\n' "$label" "$LAST_OUT" >&2 || true
    fail "$label: expected exit code $expected, got $LAST_RC"
  fi
}

assert_match() {
  local pattern="$1"
  local label="$2"
  if ! grep -Eq -- "$pattern" <<< "$LAST_OUT"; then
    printf -- '--- output (%s) ---\n%s\n---\n' "$label" "$LAST_OUT" >&2 || true
    fail "$label: output did not match /$pattern/"
  fi
}

make_fixture_case() {
  local name="$1"
  local inc_gl="${2:-1}"
  local inc_git="${3:-1}"
  local do_git="${4:-1}"
  local cargo_log="${5:-}"
  FX_DIR="$TEST_ROOT/$name"
  FX_HOME="$FX_DIR/home"
  FX_TMP="$FX_HOME/tmp"
  FX_BIN="$FX_DIR/bin"
  FX_REPO="$FX_DIR/repo"
  mkdir -p -- "$FX_TMP"
  make_stub_bin "$FX_BIN" "$inc_gl" "$inc_git" "$cargo_log"
  populate_stub_repo "$FX_REPO"
  if [[ "$do_git" == "1" ]]; then
    init_git_fixture "$FX_REPO"
  fi
}

# 1. CLI flags, strict 0|1 boolean validation, positive-int validation, strict vs skip conflict
group_1() {
make_fixture_case "cli-env" 1 1 1

run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" "FLEET_CI_STRICT=true" -- --help
assert_rc 0 "--help exits 0 with invalid FLEET_CI_STRICT"
assert_match "Usage: scripts/ci-local\\.sh" "--help shows usage"

run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" -- --bogus-flag
assert_rc 2 "unknown CLI flag exits 2"

for kv in \
  "FLEET_CI_STRICT=true" \
  "FLEET_CI_SKIP_GITLEAKS=yes" \
  "FLEET_CI_REQUIRE_GITLEAKS=on" \
  "FLEET_CI_CARGO_OFFLINE=2" \
  "FLEET_CI_TEMP_CLONE=true" \
  "FLEET_CI_CLIPPY_DENY_WARNINGS=nope"; do
  run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" "$kv" --
  assert_rc 1 "invalid bool $kv fails closed"
  assert_match "must be 0 or 1" "invalid bool $kv message"
done

for kv in "CARGO_BUILD_JOBS=0" "CARGO_BUILD_JOBS=abc" "RUST_TEST_THREADS=0" "RUST_TEST_THREADS=-1"; do
  run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" "$kv" --
  assert_rc 1 "invalid int $kv fails closed"
  assert_match "must be a positive integer" "invalid int $kv message"
done

# All 7 strict / require-gitleaks vs skip-gitleaks combos
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" -- --strict --skip-gitleaks
assert_rc 1 "--strict + --skip-gitleaks refused"
assert_match "Refusing --skip-gitleaks" "conflict msg 1"

run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" -- --skip-gitleaks --strict
assert_rc 1 "--skip-gitleaks + --strict refused"
assert_match "Refusing --skip-gitleaks" "conflict msg 2"

run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" "FLEET_CI_SKIP_GITLEAKS=1" -- --strict
assert_rc 1 "--strict + FLEET_CI_SKIP_GITLEAKS=1 refused"
assert_match "Refusing --skip-gitleaks" "conflict msg 3"

run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" "FLEET_CI_STRICT=1" -- --skip-gitleaks
assert_rc 1 "FLEET_CI_STRICT=1 + --skip-gitleaks refused"
assert_match "Refusing --skip-gitleaks" "conflict msg 4"

run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" "FLEET_CI_STRICT=1" "FLEET_CI_SKIP_GITLEAKS=1" --
assert_rc 1 "FLEET_CI_STRICT=1 + FLEET_CI_SKIP_GITLEAKS=1 refused"
assert_match "Refusing --skip-gitleaks" "conflict msg 5"

run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" "FLEET_CI_REQUIRE_GITLEAKS=1" -- --skip-gitleaks
assert_rc 1 "FLEET_CI_REQUIRE_GITLEAKS=1 + --skip-gitleaks refused"
assert_match "Refusing --skip-gitleaks" "conflict msg 6"

run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" "FLEET_CI_REQUIRE_GITLEAKS=1" "FLEET_CI_SKIP_GITLEAKS=1" --
assert_rc 1 "FLEET_CI_REQUIRE_GITLEAKS=1 + FLEET_CI_SKIP_GITLEAKS=1 refused"
assert_match "Refusing --skip-gitleaks" "conflict msg 7"
pass "CLI options, strict 0|1 & pos-int validation, and all 7 strict/skip conflict combos"
}

# 2. Missing gitleaks fail-closed, non-strict skip, override preflight order (root/broken/nested/tracked-target)
group_2() {
make_fixture_case "no-gitleaks" 0 1 1

run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" --
assert_rc 1 "missing gitleaks fails closed by default"
assert_match "gitleaks is required on PATH" "missing gitleaks message"

# Non-strict --skip-gitleaks without gitleaks must ALSO skip Stage 10 (even if test-ci-local.sh fails without gitleaks)
printf '#!/usr/bin/env bash\necho "should not run without gitleaks" >&2\nexit 1\n' > "$FX_REPO/scripts/test-ci-local.sh"
chmod 0755 "$FX_REPO/scripts/test-ci-local.sh"
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" -- --skip-gitleaks
assert_rc 0 "non-strict --skip-gitleaks passes without gitleaks (skips Stage 10 too)"
assert_match "Skipping gitleaks secret scan" "skip warning"
assert_match "Skipping scripts/test-ci-local\\.sh" "skip stage 10 warning"
[[ -d "$FX_TMP" ]] || fail "caller TMPDIR ($FX_TMP) must survive ci-local.sh exit"

run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" "FLEET_CI_SKIP_GITLEAKS=1" --
assert_rc 0 "non-strict FLEET_CI_SKIP_GITLEAKS=1 passes without gitleaks"
printf '#!/usr/bin/env bash\nexit 0\n' > "$FX_REPO/scripts/test-ci-local.sh"
chmod 0755 "$FX_REPO/scripts/test-ci-local.sh"

# Root .gitleaksignore must fail BEFORE missing-gitleaks check
printf 'fake:fp:1\n' > "$FX_REPO/.gitleaksignore"
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" --
rm -f -- "$FX_REPO/.gitleaksignore"
assert_rc 1 "root .gitleaksignore fails before missing gitleaks"
assert_match "unexpected gitleaks override file" "root override msg"

# Broken symlink .gitleaks.toml in root
ln -s "$FX_DIR/does-not-exist.toml" "$FX_REPO/.gitleaks.toml"
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" --
rm -f -- "$FX_REPO/.gitleaks.toml"
assert_rc 1 "broken symlink .gitleaks.toml rejected"
assert_match "unexpected gitleaks override file" "broken symlink override msg"

# Nested .gitleaksignore
mkdir -p -- "$FX_REPO/nested_cfg"
printf 'fake:fp:1\n' > "$FX_REPO/nested_cfg/.gitleaksignore"
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" --
rm -rf -- "$FX_REPO/nested_cfg"
assert_rc 1 "nested .gitleaksignore rejected"
assert_match "Unexpected gitleaks override file" "nested override msg"

# Tracked .gitleaksignore inside pruned target/ caught via git ls-files -z
mkdir -p -- "$FX_REPO/target"
printf 'fake:fp:1\n' > "$FX_REPO/target/.gitleaksignore"
git_clean "$FX_REPO" add -f target/.gitleaksignore
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" --
assert_rc 1 "tracked target/.gitleaksignore caught via git ls-files"
assert_match "Unexpected tracked gitleaks override file" "tracked pruned override msg"

# Staged-then-deleted .gitleaksignore (in git index only, absent from worktree) still caught
rm -f -- "$FX_REPO/target/.gitleaksignore"
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" --
git_clean "$FX_REPO" rm -q -f --cached target/.gitleaksignore
assert_rc 1 "staged-only deleted .gitleaksignore caught via git ls-files"
assert_match "Unexpected tracked gitleaks override file" "staged-only override msg"

# Failing git ls-files -z MUST fail closed (never silently pass override check)
FAIL_GIT_BIN="$FX_DIR/fail-git-bin"
mkdir -p -- "$FAIL_GIT_BIN"
cp -a -- "$FX_BIN"/. "$FAIL_GIT_BIN/"
rm -f -- "$FAIL_GIT_BIN/git"
cat > "$FAIL_GIT_BIN/git" <<EOF
#!/usr/bin/env bash
if [[ "\${1:-}" == "ls-files" ]]; then
  echo "fatal: simulated corrupted git index" >&2
  exit 128
fi
exec "$REAL_GIT" "\$@"
EOF
chmod 0755 "$FAIL_GIT_BIN/git"
run_ci "$FX_HOME" "$FAIL_GIT_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" --
assert_rc 1 "failing git ls-files -z fails closed in override check"
assert_match "git ls-files -z failed during gitleaks override check" "failing git ls-files msg"
pass "missing gitleaks fail-closed, non-strict skip, and override preflight (root/broken/nested/tracked/staged-only/ls-files-error)"
}

# 3. Missing git with .git present fails closed; non-git dir nested in parent git stays non-git
group_3() {
make_fixture_case "no-git" 1 0 1
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" --
assert_rc 1 "missing git with .git fails closed"
assert_match "Repository contains \\.git but git is not found on PATH" "missing git message"

# Non-git repo nested inside a parent git repo must stay in non-git mode (never climb parent .git)
make_fixture_case "nested-nongit" 1 1 0
PARENT_GIT="$FX_DIR/parent-git"
mkdir -p -- "$PARENT_GIT"
printf 'parent\n' > "$PARENT_GIT/readme.txt"
init_git_fixture "$PARENT_GIT"
NESTED_REPO="$PARENT_GIT/child-nongit"
populate_stub_repo "$NESTED_REPO"
run_ci "$FX_HOME" "$FX_BIN" "$NESTED_REPO" "TMPDIR=$FX_TMP" --
assert_rc 0 "nested non-git dir inside parent git stays in non-git mode"
assert_match "non-git file\\(s\\) with gitleaks dir" "non-git scan executed"
pass "missing-git fail-closed and nested non-git isolation (no parent .git climb)"
}

# 4. Clippy deny-warnings & --frozen / FLEET_CI_CARGO_OFFLINE=1 flag propagation
group_4() {
CARGO_LOG="$TEST_ROOT/cargo-args.log"
make_fixture_case "cargo-flags" 1 1 1 "$CARGO_LOG"

: > "$CARGO_LOG"
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" --
assert_rc 0 "default run passes"
grep -Fq "clippy --locked --all-targets -- -D warnings" "$CARGO_LOG" || fail "default clippy missing -D warnings"

: > "$CARGO_LOG"
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" "FLEET_CI_CLIPPY_DENY_WARNINGS=0" --
assert_rc 0 "non-strict FLEET_CI_CLIPPY_DENY_WARNINGS=0 passes"
if grep -Fq -- "-D warnings" "$CARGO_LOG"; then
  fail "non-strict FLEET_CI_CLIPPY_DENY_WARNINGS=0 should omit -D warnings"
fi

: > "$CARGO_LOG"
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" "FLEET_CI_CLIPPY_DENY_WARNINGS=0" -- --strict
assert_rc 0 "--strict forces -D warnings even when FLEET_CI_CLIPPY_DENY_WARNINGS=0"
grep -Fq "clippy --locked --all-targets -- -D warnings" "$CARGO_LOG" || fail "--strict did not force -D warnings"

: > "$CARGO_LOG"
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" -- --frozen
assert_rc 0 "--frozen passes"
grep -Fq "build --frozen" "$CARGO_LOG" || fail "--frozen not passed to cargo build"

: > "$CARGO_LOG"
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" "FLEET_CI_CARGO_OFFLINE=1" --
assert_rc 0 "FLEET_CI_CARGO_OFFLINE=1 passes"
grep -Fq "build --frozen" "$CARGO_LOG" || fail "FLEET_CI_CARGO_OFFLINE=1 did not pass --frozen"
pass "clippy deny-warnings and --frozen / FLEET_CI_CARGO_OFFLINE=1 propagation"
}

# 5. Dynamic env scrubbing (non-vacuous GIT_DIR/GIT_WORK_TREE/GITLEAKS_CONFIG*/PYTHON*/BASH_ENV/OMATAINER_*)
group_5() {
make_fixture_case "env-scrub" 1 1 1
# Inject env-check assertion inside fixture's stub test-install.sh
cat > "$FX_REPO/scripts/test-install.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
for v in OMATAINER_RUNTIME_DIR OMATAINER_VERSION DISPLAY WAYLAND_DISPLAY \
  PYTHONPATH PYTHONSTARTUP BASH_ENV ENV CDPATH \
  GIT_DIR GIT_WORK_TREE GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT GIT_CONFIG_KEY_0 \
  GITLEAKS_CONFIG GITLEAKS_CONFIG_TOML; do
  if [[ -n "${!v+x}" ]]; then
    printf 'LEAKED ENV VAR: %s=%s\n' "$v" "${!v}" >&2
    exit 1
  fi
done
exit 0
EOF
chmod 0755 "$FX_REPO/scripts/test-install.sh"
git_clean "$FX_REPO" add scripts/test-install.sh
git_clean "$FX_REPO" commit -q -m "add env scrub assertion"

# Create a clean decoy git repo and a dirty decoy git repo + allow-all gitleaks config
CLEAN_DECOY="$FX_DIR/clean-decoy"
DIRTY_DECOY="$FX_DIR/dirty-decoy"
populate_stub_repo "$CLEAN_DECOY"
init_git_fixture "$CLEAN_DECOY"
populate_stub_repo "$DIRTY_DECOY"
printf '%s\n' "$SYNTH_LINE" > "$DIRTY_DECOY/src/decoy_leak.rs"
init_git_fixture "$DIRTY_DECOY"

POISON_GL="$FX_DIR/allow-all.toml"
cat > "$POISON_GL" <<'EOF'
title = "poison allow all"
[allowlist]
regexes = [".*"]
EOF
POISON_BASH="$FX_DIR/poison.sh"
cat > "$POISON_BASH" <<EOF
if [[ "\${_OMATAINER_CI_ACTIVE_REPO:-}" == "$FX_REPO" ]]; then
  exit 99
fi
EOF
POISON_PY="$FX_DIR/poison.py"
cat > "$POISON_PY" <<'EOF'
raise SystemExit(98)
EOF

# Clean repo with GIT_DIR/GIT_WORK_TREE pointing at DIRTY decoy + poisoned env vars MUST PASS
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" \
  "TMPDIR=$FX_TMP" \
  "OMATAINER_RUNTIME_DIR=/bad/sock" \
  "OMATAINER_VERSION=9.9.9" \
  "DISPLAY=:99" \
  "WAYLAND_DISPLAY=wayland-9" \
  "PYTHONPATH=/bad/py" \
  "PYTHONSTARTUP=$POISON_PY" \
  "BASH_ENV=$POISON_BASH" \
  "ENV=$POISON_BASH" \
  "CDPATH=/tmp" \
  "GIT_DIR=$DIRTY_DECOY/.git" \
  "GIT_WORK_TREE=$DIRTY_DECOY" \
  "GIT_CONFIG_PARAMETERS='core.autocrlf=true'" \
  "GIT_CONFIG_COUNT=1" \
  "GIT_CONFIG_KEY_0=core.editor" \
  "GITLEAKS_CONFIG=$POISON_GL" \
  "GITLEAKS_CONFIG_TOML=$POISON_GL" \
  --
assert_rc 0 "clean repo with poisoned env and dirty GIT_DIR decoy passes"

# Dirty repo (untracked secret) with GIT_DIR pointing at CLEAN decoy + allow-all GITLEAKS_CONFIG MUST FAIL
printf '%s\n' "$SYNTH_LINE" > "$FX_REPO/src/untracked_secret.rs"
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" \
  "TMPDIR=$FX_TMP" \
  "GIT_DIR=$CLEAN_DECOY/.git" \
  "GIT_WORK_TREE=$CLEAN_DECOY" \
  "GITLEAKS_CONFIG=$POISON_GL" \
  "GITLEAKS_CONFIG_TOML=$POISON_GL" \
  --
rm -f -- "$FX_REPO/src/untracked_secret.rs"
assert_rc 1 "dirty repo with clean GIT_DIR decoy and allow-all GITLEAKS_CONFIG still fails"
pass "non-vacuous dynamic env scrubbing (GIT_*, GITLEAKS_*, PYTHON*, BASH_ENV, ENV, OMATAINER_*)"
}

# 6. TMPDIR, HOME/.cache, scripts/, and .git symlink/path hardening
group_6() {
make_fixture_case "path-hardening" 1 1 1

# Relative TMPDIR
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=relative/tmp" --
assert_rc 1 "relative TMPDIR rejected"
assert_match "must be an absolute path" "relative TMPDIR msg"

# Root TMPDIR
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=/" --
assert_rc 1 "root TMPDIR rejected"
assert_match "refusing root directory as TMPDIR" "root TMPDIR msg"

# '..' in TMPDIR
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP/../tmp" --
assert_rc 1 "'..' in TMPDIR rejected"
assert_match "refusing '\\.\\.' component in TMPDIR" "dotdot TMPDIR msg"

# Newline in TMPDIR
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=${FX_TMP}"$'\n'"bad" --
assert_rc 1 "newline in TMPDIR rejected"
assert_match "refusing newline in TMPDIR" "newline TMPDIR msg"

# Direct symlink TMPDIR & trailing-slash symlink TMPDIR
ln -s "$FX_TMP" "$FX_HOME/tmp-link"
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_HOME/tmp-link" --
assert_rc 1 "direct symlink TMPDIR rejected"
assert_match "refusing symlinked TMPDIR" "direct symlink TMPDIR msg"

run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_HOME/tmp-link/" --
assert_rc 1 "trailing-slash symlink TMPDIR rejected"
assert_match "refusing symlinked TMPDIR" "trailing-slash symlink TMPDIR msg"

# Ancestor symlink TMPDIR
mkdir -p -- "$FX_TMP/sub"
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_HOME/tmp-link/sub" --
assert_rc 1 "ancestor symlink TMPDIR rejected"
assert_match "refusing symlinked TMPDIR or symlink component" "ancestor symlink TMPDIR msg"

# TMPDIR inside REPO_DIR
mkdir -p -- "$FX_REPO/in-repo-tmp"
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_REPO/in-repo-tmp" --
rm -rf -- "$FX_REPO/in-repo-tmp"
assert_rc 1 "TMPDIR inside REPO_DIR rejected"
assert_match "Refusing TMPDIR inside repository directory" "in-repo TMPDIR msg"

# Valid non-symlink TMPDIR outside HOME upgrades cleanly to $HOME/.cache
EXT_TMP="$FX_DIR/ext-tmp"
mkdir -p -- "$EXT_TMP"
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$EXT_TMP" --
assert_rc 0 "valid external non-symlink TMPDIR upgrades cleanly to HOME/.cache"
assert_match "tmpdir=${FX_HOME}/\\.cache/omatainer-ci\\." "upgraded TMPDIR under HOME/.cache"

# Symlinked HOME/.cache fails closed when TMPDIR unset
rm -rf -- "$FX_HOME/.cache"
ln -s "$EXT_TMP" "$FX_HOME/.cache"
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" --
rm -f -- "$FX_HOME/.cache"
assert_rc 1 "symlinked HOME/.cache rejected when TMPDIR unset"
assert_match "Refusing symlinked cache directory" "symlink cache msg"

# Symlinked .git rejected
mv "$FX_REPO/.git" "$FX_DIR/real-git"
ln -s "$FX_DIR/real-git" "$FX_REPO/.git"
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" --
rm -f -- "$FX_REPO/.git"
mv "$FX_DIR/real-git" "$FX_REPO/.git"
assert_rc 1 "symlinked .git rejected"
assert_match "Refusing symlinked \\.git" "symlink .git msg"

# Symlinked scripts/ directory rejected
mv "$FX_REPO/scripts" "$FX_DIR/real-scripts"
ln -s "$FX_DIR/real-scripts" "$FX_REPO/scripts"
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" --
rm -f -- "$FX_REPO/scripts"
mv "$FX_DIR/real-scripts" "$FX_REPO/scripts"
assert_rc 1 "symlinked scripts/ directory rejected"
assert_match "scripts directory missing or symlink" "symlink scripts msg"

# Missing HOME rejected by batched validate_startup_dirs
run_ci "$FX_DIR/missing-home" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" --
assert_rc 1 "missing HOME rejected by validate_startup_dirs"
assert_match "HOME does not exist" "missing HOME msg"

# Symlinked ci-local.sh script path rejected by validate_startup_dirs
SYM_SCRIPT="$FX_DIR/ci-local-link.sh"
ln -s "$CI_LOCAL" "$SYM_SCRIPT"
LAST_RC=0
LAST_OUT="$(env -i \
  "HOME=$FX_HOME" \
  "PATH=$FX_BIN" \
  "LANG=C.UTF-8" \
  "LC_ALL=C.UTF-8" \
  "TMPDIR=$FX_TMP" \
  "FLEET_CI_REPO_DIR=$FX_REPO" \
  "_OMATAINER_CI_ACTIVE_REPO=${_OMATAINER_CI_ACTIVE_REPO:-$ROOT}" \
  "$REAL_BASH" -- "$SYM_SCRIPT" 2>&1)" || LAST_RC=$?
rm -f -- "$SYM_SCRIPT"
assert_rc 1 "symlinked ci-local.sh script path rejected"
assert_match "Refusing missing or symlinked script path" "symlinked script msg"

# Unwritable external TMPDIR rejected by validate_startup_dirs (non-vacuous: outside HOME)
RO_TMP="$FX_DIR/ro-tmp"
mkdir -p -m 500 -- "$RO_TMP"
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$RO_TMP" --
chmod 0700 -- "$RO_TMP"
rm -rf -- "$RO_TMP"
assert_rc 1 "unwritable external TMPDIR rejected"
assert_match "not readable/writable/searchable" "unwritable TMPDIR msg"

# Unwritable HOME/.cache rejected when TMPDIR unset
rm -rf -- "$FX_HOME/.cache"
mkdir -p -m 500 -- "$FX_HOME/.cache"
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" --
chmod 0700 -- "$FX_HOME/.cache"
rm -rf -- "$FX_HOME/.cache"
assert_rc 1 "unwritable HOME/.cache rejected when TMPDIR unset"
assert_match "not readable/writable/searchable" "unwritable cache msg"

# Colon in HOME must NOT inject relative CWD ./.local/bin into PATH via bootstrap_path
COLON_HOME="$FX_DIR/h:."
COLON_TMP="$COLON_HOME/tmp"
COLON_CWD="$FX_DIR/colon-cwd"
COLON_MARKER="$FX_DIR/colon-decoy.ran"
mkdir -p -- "$COLON_HOME/.local/bin" "$COLON_TMP" "$COLON_CWD/.local/bin"
cat > "$COLON_CWD/.local/bin/python3" <<EOF
#!/usr/bin/env bash
: > "$COLON_MARKER"
exit 97
EOF
chmod 0755 "$COLON_CWD/.local/bin/python3"
LAST_RC=0
LAST_OUT="$(cd -- "$COLON_CWD" && env -i \
  "HOME=$COLON_HOME" \
  "PATH=$FX_BIN" \
  "LANG=C.UTF-8" \
  "LC_ALL=C.UTF-8" \
  "TMPDIR=$COLON_TMP" \
  "FLEET_CI_REPO_DIR=$FX_REPO" \
  "_OMATAINER_CI_ACTIVE_REPO=${_OMATAINER_CI_ACTIVE_REPO:-$ROOT}" \
  "$REAL_BASH" -- "$CI_LOCAL" 2>&1)" || LAST_RC=$?
assert_rc 0 "colon in HOME skips HOME PATH bootstrap without executing CWD decoy"
[[ ! -e "$COLON_MARKER" ]] || fail "colon-HOME injected CWD ./.local/bin/python3 into PATH!"
pass "TMPDIR, HOME/.cache, colon-HOME, .git, scripts/, and startup-dir symlink/path hardening"
}

# 7. R2 gitleaks scanning: staged, unpushed HEAD~1 (with clean HEAD + remote), no-remote HEAD,
#    unstaged tracked (with gitleaks:allow), unstaged deletion, untracked + non-root src/target & src/dist
group_7() {
make_fixture_case "gitleaks-git" 1 1 1

# Clean git repo (no remotes) passes
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" --
assert_rc 0 "clean git repo without remotes passes"

# Staged secret caught
printf '%s\n' "$SYNTH_LINE" > "$FX_REPO/src/staged.rs"
git_clean "$FX_REPO" add src/staged.rs
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" --
git_clean "$FX_REPO" reset -q HEAD src/staged.rs
rm -f -- "$FX_REPO/src/staged.rs"
assert_rc 1 "staged secret caught by gitleaks --staged"
assert_match "Scanning staged changes" "staged scan ran"

# Unstaged tracked modification with inline gitleaks allow comment caught
printf '%s\n' "$SYNTH_ALLOW_LINE" >> "$FX_REPO/src/main.rs"
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" --
git_clean "$FX_REPO" checkout -q -- src/main.rs
assert_rc 1 "unstaged tracked secret with inline allow comment caught"

# Unstaged deletion of tracked file passes cleanly (--diff-filter=d)
printf 'temp\n' > "$FX_REPO/src/deleteme.rs"
git_clean "$FX_REPO" add src/deleteme.rs
git_clean "$FX_REPO" commit -q -m "add deleteme"
rm -f -- "$FX_REPO/src/deleteme.rs"
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" --
git_clean "$FX_REPO" checkout -q -- src/deleteme.rs
assert_rc 0 "unstaged deletion of tracked file passes cleanly"

# Non-root src/target and src/dist MUST NOT be pruned in git untracked mode
mkdir -p -- "$FX_REPO/src/target" "$FX_REPO/src/dist"
printf '%s\n' "$SYNTH_LINE" > "$FX_REPO/src/target/leak.rs"
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" --
rm -rf -- "$FX_REPO/src/target"
assert_rc 1 "untracked secret under src/target/ is scanned (not pruned)"

printf '%s\n' "$SYNTH_LINE" > "$FX_REPO/src/dist/leak.rs"
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" --
rm -rf -- "$FX_REPO/src/dist"
assert_rc 1 "untracked secret under src/dist/ is scanned (not pruned)"

# Unpushed commit secret in HEAD~1 with clean HEAD and configured remote caught via HEAD --not --remotes
BARE_REMOTE="$FX_DIR/origin.git"
git_clean "$FX_DIR" init -q --bare "$BARE_REMOTE"
git_clean "$FX_REPO" remote add origin "$BARE_REMOTE"
git_clean "$FX_REPO" push -q -u origin main
printf '%s\n' "$SYNTH_LINE" > "$FX_REPO/src/unpushed_parent.rs"
git_clean "$FX_REPO" add src/unpushed_parent.rs
git_clean "$FX_REPO" commit -q -m "unpushed commit with secret"
rm -f -- "$FX_REPO/src/unpushed_parent.rs"
git_clean "$FX_REPO" add -A
git_clean "$FX_REPO" commit -q -m "clean HEAD removing secret"
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" --
assert_rc 1 "unpushed HEAD~1 secret caught even when HEAD is clean"
assert_match "Scanning unpushed commits \\(HEAD --not --remotes\\)" "unpushed scan ran"

# Local commit history secret when NO git remotes configured caught via --log-opts=HEAD
git_clean "$FX_REPO" remote remove origin
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" --
assert_rc 1 "historical secret caught via HEAD scan when no remotes configured"
assert_match "Scanning local commit history \\(no git remotes configured\\)" "no-remote HEAD scan ran"

# Unborn empty git repo with .gitignore='*' hits scans_run == 0 fail-closed
make_fixture_case "unborn-git" 1 1 0
git_clean "$FX_REPO" init -q -b main
printf '*\n' > "$FX_REPO/.gitignore"
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" --
assert_rc 1 "unborn empty git repo with '*' .gitignore fails closed (scans_run == 0)"
assert_match "No commits, staged changes, or working-tree files were scanned" "scans_run == 0 msg"
pass "R2 git gitleaks scans (staged, unpushed HEAD~1, no-remote HEAD, unstaged allow-bypass, deletion, src/target+dist, scans_run==0)"
}

# 8. Non-git mode scans (clean, secret, non-root src/target & src/dist, copied == 0)
group_8() {
make_fixture_case "gitleaks-nongit" 1 1 0
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" --
assert_rc 0 "clean non-git directory passes"
assert_match "non-git file\\(s\\) with gitleaks dir" "non-git scan ran"

mkdir -p -- "$FX_REPO/src/target"
printf '%s\n' "$SYNTH_LINE" > "$FX_REPO/src/target/leak.rs"
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" --
rm -rf -- "$FX_REPO/src/target"
assert_rc 1 "non-git mode catches secret under src/target/ (not pruned)"

# Non-git copied == 0 fail-closed: stub test-ci-local.sh clears files right before post-build scan
make_fixture_case "nongit-empty" 1 1 0
cat > "$FX_REPO/scripts/test-ci-local.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
find . -mindepth 1 -maxdepth 1 ! -name 'target' ! -name 'dist' -exec rm -rf -- {} +
exit 0
EOF
chmod 0755 "$FX_REPO/scripts/test-ci-local.sh"
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" --
assert_rc 1 "non-git mode fails closed when 0 files remain to scan"
assert_match "No files found to scan in non-git directory" "non-git copied==0 msg"
pass "non-git gitleaks scans (clean, src/target secret, copied==0 fail-closed)"
}

# 9. O_NOFOLLOW symlink escape & FIFO non-regular rejection (git AND non-git modes)
group_9() {
EXT_DIR="$TEST_ROOT/external-escape"
mkdir -p -- "$EXT_DIR"
printf 'outside secret\n' > "$EXT_DIR/outside.txt"

make_fixture_case "nofollow-git" 1 1 1

# Untracked symlink leaf pointing outside repo
ln -s "$EXT_DIR/outside.txt" "$FX_REPO/src/escape.txt"
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" --
rm -f -- "$FX_REPO/src/escape.txt"
assert_rc 1 "git mode rejects untracked external symlink"
assert_match "refusing symlink or unreadable file" "git symlink leaf msg"

# Untracked broken symlink
ln -s "$EXT_DIR/missing.txt" "$FX_REPO/src/broken.txt"
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" --
rm -f -- "$FX_REPO/src/broken.txt"
assert_rc 1 "git mode rejects broken symlink"

# Symlinked ancestor dir in git mode (exercise parts[:-1] O_DIRECTORY|O_NOFOLLOW traversal)
mkdir -p -- "$FX_REPO/sub"
printf 'tracked\n' > "$FX_REPO/sub/tracked.txt"
git_clean "$FX_REPO" add sub/tracked.txt
git_clean "$FX_REPO" commit -q -m "add sub/tracked.txt"
rm -rf -- "$FX_REPO/sub"
ln -s "$EXT_DIR" "$FX_REPO/sub"
printf 'modified outside\n' > "$EXT_DIR/tracked.txt"
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" --
rm -f -- "$FX_REPO/sub" "$EXT_DIR/tracked.txt"
git_clean "$FX_REPO" checkout -q -- sub/tracked.txt
assert_rc 1 "git mode rejects symlinked ancestor directory"
assert_match "refusing (symlink or unreadable file|unsafe or symlinked directory component)" "git ancestor dir symlink msg"

# FIFO in git mode (must fail closed without hanging via O_NONBLOCK)
mkfifo "$FX_REPO/src/pipe.fifo"
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" --
rm -f -- "$FX_REPO/src/pipe.fifo"
assert_rc 1 "git mode rejects FIFO non-regular file"
assert_match "refusing non-regular file" "git FIFO msg"

make_fixture_case "nofollow-nongit" 1 1 0

ln -s "$EXT_DIR/outside.txt" "$FX_REPO/src/escape.txt"
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" --
rm -f -- "$FX_REPO/src/escape.txt"
assert_rc 1 "non-git mode rejects external symlink"
assert_match "refusing symlink or unreadable file" "nongit symlink leaf msg"

ln -s "$EXT_DIR" "$FX_REPO/src/linkdir"
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" --
rm -f -- "$FX_REPO/src/linkdir"
assert_rc 1 "non-git mode rejects symlinked ancestor directory"

ln -s "$EXT_DIR/missing.txt" "$FX_REPO/src/broken.txt"
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" --
rm -f -- "$FX_REPO/src/broken.txt"
assert_rc 1 "non-git mode rejects broken symlink"

mkfifo "$FX_REPO/src/pipe.fifo"
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" --
rm -f -- "$FX_REPO/src/pipe.fifo"
assert_rc 1 "non-git mode rejects FIFO non-regular file"
assert_match "refusing non-regular file" "nongit FIFO msg"
pass "O_NOFOLLOW symlink escape, broken symlink, symlinked ancestor dir, and FIFO rejection (git & non-git)"
}

# 10. Recursion guard (_OMATAINER_CI_ACTIVE_REPO)
group_10() {
make_fixture_case "recursion-guard" 1 1 1
run_ci "$FX_HOME" "$FX_BIN" "$FX_REPO" "TMPDIR=$FX_TMP" "_OMATAINER_CI_ACTIVE_REPO=$FX_REPO" --
assert_rc 1 "same-repo recursion guard fails closed"
assert_match "Refusing nested recursive invocation" "recursion guard msg"
pass "same-repo recursion guard"
}

# Launch a target command inside an adversarial environment via Python so arbitrary
# BASH_FUNC_<name>%% keys (including leading '-', colons, globs) never pollute this runner.
# Usage: run_hostile <mode:full|full_closed_stdin|smuggle_one|smuggle_empty|posix_valid> <cwd> <hijack_log> [KEY=VAL ...] -- <cmd> [args...]
run_hostile() {
  local mode="$1" cwd="$2" hlog="$3"
  shift 3
  rm -f -- "$hlog"
  LAST_RC=0
  LAST_OUT="$("$REAL_PYTHON3" -I -B - "$mode" "$cwd" "$hlog" "$REAL_PRINTF" "$@" <<'PY' 2>&1
import os
import subprocess
import sys

mode, cwd, hijack_log, printf_bin = sys.argv[1:5]
rest = sys.argv[5:]
if "--" not in rest:
    sys.stderr.write("run_hostile internal error: missing '--'\n")
    sys.exit(2)
sep = rest.index("--")
extra_kvs = rest[:sep]
cmd = rest[sep + 1 :]


def sh_single_quote(s):
    return "'" + s.replace("'", "'\"'\"'") + "'"


def make_func_body(name):
    q_name = sh_single_quote(name)
    q_log = sh_single_quote(hijack_log)
    q_pf = sh_single_quote(printf_bin)
    return (
        f"() {{ {q_pf} 'HIJACK_%s\\n' {q_name} >> {q_log}; "
        f"{q_pf} 'HIJACK_%s\\n' {q_name} >&2; return 0; }}"
    )


env = {
    "LANG": "C.UTF-8",
    "LC_ALL": "C.UTF-8",
}

close_stdin = False
if mode in ("full", "full_closed_stdin"):
    shadow_names = [
        "set", "unset", "builtin", "command", "compgen", "read", "true", ":",
        "shopt", "export", "exec", "break", "printf", "exit", "wait", "env",
        "cd", "umask", "mkdir", "rm", "chmod",
        "find", "mktemp", "stat", "readlink", "dirname", "awk", "tr", "wc",
        "git", "python3", "gitleaks", "cargo", "bash", "sha256sum", "tar", "gzip", "cc", "pkg-config",
        "-f", "--", "-e", "-v", "a:b", "a*b",
    ]
    for name in shadow_names:
        env[f"BASH_FUNC_{name}%%"] = make_func_body(name)
    if mode == "full_closed_stdin":
        env["SHELLOPTS"] = "errexit:allexport:noclobber:noglob:keyword"
        close_stdin = True
    else:
        env["SHELLOPTS"] = "allexport:noclobber:noglob:keyword"
    env["BASHOPTS"] = "nocasematch:localvar_inherit"
    env["TMOUT"] = "1"
    env["IFS"] = "a:e:"
    env["GLOBIGNORE"] = "*"
    env["FUNCNEST"] = "2"
    env["BASH_COMPAT"] = "4.2"
    env["BASH_XTRACEFD"] = "2"
    env["PS4"] = "HOSTILE_PS4+"
    env["TAR_OPTIONS"] = "--checkpoint=1 --checkpoint-action=exec=false"
    env["_fleet_ci_fd2_closed"] = "1"
    env["_fleet_ci_fn"] = "bad_fn"
    env["_fleet_ci_env"] = "bad_env"
    env["_fleet_ci_env_bin"] = "/bad/env"
    env["_mk_dir"] = "/bad/mkdir"
    env["_mk_rc"] = "9"
    env["_mk_canon"] = "/bad/mkcanon"
    env["_py_rc"] = "9"
    env["tool"] = "evil"
elif mode == "smuggle_one":
    env["POSIXLY_CORRECT"] = "1"
    env["BASH_FUNC_my-cmd%%"] = make_func_body("my-cmd")
elif mode == "smuggle_empty":
    env["POSIXLY_CORRECT"] = ""
    env["BASH_FUNC_my-cmd%%"] = make_func_body("my-cmd")
elif mode == "posix_valid":
    env["POSIXLY_CORRECT"] = "1"
    for name in (
        "builtin", "command", "compgen", "read", "true", "shopt",
        "printf", "wait", "env", "cd", "umask", "mkdir", "rm", "chmod",
        "find", "mktemp", "stat", "readlink", "dirname", "awk", "tr", "wc",
        "git", "python3", "gitleaks", "cargo", "bash", "sha256sum", "tar", "gzip", "cc",
    ):
        env[f"BASH_FUNC_{name}%%"] = make_func_body(name)
else:
    sys.stderr.write(f"run_hostile internal error: unknown mode {mode!r}\n")
    sys.exit(2)

for kv in extra_kvs:
    k, v = kv.split("=", 1)
    env[k] = v

def _close_fd0():
    try:
        os.close(0)
    except OSError:
        pass


proc = subprocess.run(cmd, cwd=cwd, env=env, preexec_fn=_close_fd0 if close_stdin else None)
sys.exit(proc.returncode)
PY
  )" || LAST_RC=$?
}

assert_no_hijack() {
  local label="$1" hlog="$2"
  if [[ -s "$hlog" ]]; then
    fail "$label: hostile BASH_FUNC_* executed! hijack_log=$(cat -- "$hlog")"
  fi
}

assert_no_scratch_leaks() {
  local label="$1" expect_banner="$2" fx_tmp="$3" fx_home="$4" out_file="${5:-}"
  if [[ -n "$fx_tmp" ]]; then
    [[ -d "$fx_tmp" ]] || fail "$label: caller TMPDIR ($fx_tmp) missing after exit"
    if [[ -n "$(ls -A "$fx_tmp")" ]]; then
      fail "$label: leaked scratch entries in caller TMPDIR ($fx_tmp): $(ls -A "$fx_tmp")"
    fi
  fi
  if [[ -d "$fx_home/.cache" && -n "$(ls -A "$fx_home/.cache")" ]]; then
    fail "$label: leaked scratch entries in HOME/.cache ($fx_home/.cache): $(ls -A "$fx_home/.cache")"
  fi
  local out_text=""
  if [[ -n "$out_file" ]]; then
    [[ -f "$out_file" ]] || fail "$label: expected output file missing: $out_file"
    out_text="$(cat -- "$out_file")"
  else
    out_text="$LAST_OUT"
  fi
  local td=""
  if [[ "$out_text" =~ test_tmpdir=([^[:space:]]+) ]]; then
    td="${BASH_REMATCH[1]}"
  fi
  if (( expect_banner == 1 )); then
    [[ -n "$td" ]] || fail "$label: expected test_tmpdir= in output banner"
    if [[ "$td" != /tmp/oma-t.* && "$td" != "$fx_home/.cache/ot."* ]]; then
      fail "$label: unexpected test_tmpdir path '$td'"
    fi
    if [[ -e "$td" || -L "$td" ]]; then
      fail "$label: leaked TEST_TMPDIR after exit: $td"
    fi
  else
    if [[ -n "$td" ]]; then
      fail "$label: unexpected test_tmpdir= ($td) on early fail-closed exit"
    fi
  fi
}

# 11. Adversarial pre-set BASH_FUNC_*, SHELLOPTS/BASHOPTS/TMOUT/IFS/GLOBIGNORE/FUNCNEST,
#     POSIXLY_CORRECT smuggling, child os.environ probes, and Stage 2 -I py_compile immunity
group_11() {
make_fixture_case "sec6-bash-func" 1 1 0

local hlog="$FX_DIR/hijack.log"
local probe_cwd="$FX_DIR/probe-cwd"
local active_repo="${_OMATAINER_CI_ACTIVE_REPO:-$ROOT}"
mkdir -p -m 700 -- "$probe_cwd"
# Harmless file matching `a*b` so unquoted globbing during function scrubbing fails visibly.
: > "$probe_cwd/a1b"

# 11.0 Positive launcher self-check: prove hostile shadows load cleanly (zero import errors)
# and hijack an unhardened bash shell while activating hostile SHELLOPTS/BASHOPTS/env vars.
run_hostile full "$probe_cwd" "$hlog" \
  "HOME=$FX_HOME" \
  "PATH=$FX_BIN" \
  -- "$REAL_BASH" -c '
    pf="$1"
    set -e
    unset -f gitleaks
    builtin true
    command true
    compgen -A function
    shopt -q nocasematch
    gitleaks_rc=0
    gitleaks || gitleaks_rc=$?
    git status
    python3 -V
    cargo --version
    readlink /tmp
    env
    "$pf" "GL_RC:%d\n" "$gitleaks_rc"
    "$pf" "OPTS:%s\n" "$-"
    "$pf" "TMOUT:%s\n" "$TMOUT"
    "$pf" "GLOBIGNORE:%s\n" "$GLOBIGNORE"
    "$pf" "FUNCNEST:%s\n" "$FUNCNEST"
    "$pf" "BASH_COMPAT:%s\n" "$BASH_COMPAT"
    "$pf" "BASH_XTRACEFD:%s\n" "$BASH_XTRACEFD"
    "$pf" "PS4:%s\n" "$PS4"
    "$pf" "TAR_OPTIONS:%s\n" "$TAR_OPTIONS"
    POSIXLY_CORRECT=1
    unset -f -- unset builtin command compgen shopt
    set +o posix +o keyword
    if builtin shopt -q nocasematch; then "$pf" "NOCASEMATCH:on\n"; fi
    if builtin shopt -q localvar_inherit; then "$pf" "LOCALVAR_INHERIT:on\n"; fi
    "$pf" "FUNCS_START\n"
    builtin compgen -A function
    "$pf" "FUNCS_END\n"
  ' _ "$REAL_PRINTF"
assert_rc 0 "11.0 positive control probe succeeds"
if grep -Fq "error importing function definition" <<< "$LAST_OUT"; then
  fail "11.0 positive control had bash import errors: $LAST_OUT"
fi
[[ -s "$hlog" ]] || fail "11.0 positive control expected hijack_log to be populated"
local expected_hit
for expected_hit in \
  HIJACK_set HIJACK_unset HIJACK_builtin HIJACK_command HIJACK_compgen \
  HIJACK_shopt HIJACK_gitleaks HIJACK_git HIJACK_python3 HIJACK_cargo \
  HIJACK_readlink HIJACK_env; do
  grep -Fxq "$expected_hit" "$hlog" || fail "11.0 positive control missing $expected_hit in hijack_log"
done
grep -Fq "GL_RC:0" <<< "$LAST_OUT" || fail "11.0 positive control expected hijacked gitleaks rc=0"
grep -Fq "TMOUT:1" <<< "$LAST_OUT" || fail "11.0 positive control expected TMOUT=1"
grep -Fq "GLOBIGNORE:*" <<< "$LAST_OUT" || fail "11.0 positive control expected GLOBIGNORE=*"
grep -Fq "FUNCNEST:2" <<< "$LAST_OUT" || fail "11.0 positive control expected FUNCNEST=2"
grep -Fq "BASH_COMPAT:4.2" <<< "$LAST_OUT" || fail "11.0 positive control expected BASH_COMPAT=4.2"
grep -Fq "BASH_XTRACEFD:2" <<< "$LAST_OUT" || fail "11.0 positive control expected BASH_XTRACEFD=2"
grep -Fq "PS4:HOSTILE_PS4+" <<< "$LAST_OUT" || fail "11.0 positive control expected PS4=HOSTILE_PS4+"
grep -Fq "TAR_OPTIONS:--checkpoint=1 --checkpoint-action=exec=false" <<< "$LAST_OUT" || fail "11.0 positive control expected TAR_OPTIONS"
grep -Fq "NOCASEMATCH:on" <<< "$LAST_OUT" || fail "11.0 positive control expected nocasematch on"
grep -Fq "LOCALVAR_INHERIT:on" <<< "$LAST_OUT" || fail "11.0 positive control expected localvar_inherit on"
local opts_line flag_ch expected_fn
opts_line="$(grep -m1 '^OPTS:' <<< "$LAST_OUT" || true)"
for flag_ch in a C f k; do
  [[ "$opts_line" == *"$flag_ch"* ]] || fail "11.0 positive control missing shell opt '$flag_ch' in '$opts_line'"
done
for expected_fn in set read true : export -f -- -e -v a:b 'a*b'; do
  grep -Fxq -- "$expected_fn" <<< "$LAST_OUT" || fail "11.0 positive control missing imported function '$expected_fn'"
done

# Prepare clean fixture with a1b, extra globbed scripts, Stage 2 decoy py_compile.py,
# and bash + Python child environment/shell-state probes.
: > "$FX_REPO/a1b"
printf '#!/usr/bin/env bash\nexit 0\n' > "$FX_REPO/scripts/extra-glob.sh"
chmod 0755 "$FX_REPO/scripts/extra-glob.sh"
printf '#!/usr/bin/env python3\nimport sys\nsys.exit(0)\n' > "$FX_REPO/scripts/extra_glob.py"
chmod 0755 "$FX_REPO/scripts/extra_glob.py"
printf 'raise SystemExit(97)\n' > "$FX_REPO/py_compile.py"

cat > "$FX_REPO/scripts/test-install.sh" <<EOF
#!/usr/bin/env bash
set -euo pipefail
if [[ -n "\$(compgen -A function || true)" ]]; then
  printf 'BASH_CHILD_FUNC_LEAK:%s\n' "\$(compgen -A function | tr '\n' ',')" >&2
  exit 1
fi
for opt_ch in a C f k; do
  if [[ "\$-" == *"\$opt_ch"* ]]; then
    printf 'BASH_CHILD_OPT_LEAK:%s (%s)\n' "\$opt_ch" "\$-" >&2
    exit 1
  fi
done
if [[ "\$IFS" != \$' \t\n' ]]; then
  printf 'BASH_CHILD_IFS_LEAK\n' >&2
  exit 1
fi
if shopt -q nocasematch || shopt -q inherit_errexit || shopt -q localvar_inherit; then
  printf 'BASH_CHILD_SHOPT_LEAK\n' >&2
  exit 1
fi
"$REAL_PYTHON3" -I -B - <<'PY'
import os, sys
banned = {
    "POSIXLY_CORRECT", "TMOUT", "SHELLOPTS", "BASHOPTS", "IFS",
    "GLOBIGNORE", "FUNCNEST", "BASH_COMPAT", "BASH_XTRACEFD", "PS4",
    "TAR_OPTIONS", "GZIP", "CI_WORK", "EMPTY_IGNORE", "STRICT", "REPO_DIR",
    "_fleet_ci_fd2_closed", "_fleet_ci_fn", "_fleet_ci_env", "_fleet_ci_env_bin",
    "_mk_dir", "_mk_rc", "_mk_canon", "_py_rc", "tool",
}
bad = [k for k in os.environ if k.startswith("BASH_FUNC_") or k in banned]
if bad:
    sys.stderr.write("BASH_CHILD_ENV_LEAK:" + ",".join(sorted(bad)) + "\n")
    sys.exit(1)
PY
echo "SEC6_BASH_CHILD_PROBE_OK"
EOF
chmod 0755 "$FX_REPO/scripts/test-install.sh"

cat > "$FX_REPO/scripts/test-release-scripts.py" <<'PY'
#!/usr/bin/env python3
import os
import sys

banned = {
    "POSIXLY_CORRECT", "TMOUT", "SHELLOPTS", "BASHOPTS", "IFS",
    "GLOBIGNORE", "FUNCNEST", "BASH_COMPAT", "BASH_XTRACEFD", "PS4",
    "TAR_OPTIONS", "GZIP", "CI_WORK", "EMPTY_IGNORE", "STRICT", "REPO_DIR",
    "_fleet_ci_fd2_closed", "_fleet_ci_fn", "_fleet_ci_env", "_fleet_ci_env_bin",
    "_mk_dir", "_mk_rc", "_mk_canon", "_py_rc", "tool",
}
bad = [k for k in os.environ if k.startswith("BASH_FUNC_") or k in banned]
if bad:
    sys.stderr.write("PY_CHILD_ENV_LEAK:" + ",".join(sorted(bad)) + "\n")
    sys.exit(1)
print("SEC6_PY_CHILD_PROBE_OK")
PY
chmod 0755 "$FX_REPO/scripts/test-release-scripts.py"
init_git_fixture "$FX_REPO"

# 11.1 Clean fixture under full hostile bundle + child probes + Stage 1/2 globbing + decoy py_compile.py
run_hostile full "$FX_REPO" "$hlog" \
  "HOME=$FX_HOME" \
  "PATH=$FX_BIN" \
  "TMPDIR=$FX_TMP" \
  "FLEET_CI_REPO_DIR=$FX_REPO" \
  "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
  -- "$REAL_BASH" -- "$CI_LOCAL"
assert_rc 0 "11.1 clean fixture under full hostile BASH_FUNC_*/SHELLOPTS/BASHOPTS/TMOUT passes"
assert_no_hijack "11.1 clean fixture" "$hlog"
assert_match "gitleaks secret scan OK" "11.1 gitleaks ran"
assert_match "ALL STAGES PASSED" "11.1 all stages passed"
assert_match "SEC6_BASH_CHILD_PROBE_OK" "11.1 bash child probe executed"
assert_match "SEC6_PY_CHILD_PROBE_OK" "11.1 python child probe executed"
assert_match "bash -n -- scripts/extra-glob\\.sh" "11.1 Stage 1 globbed extra .sh under GLOBIGNORE/noglob"
assert_match "scripts/extra_glob\\.py" "11.1 Stage 2 globbed extra .py under GLOBIGNORE/noglob"
[[ ! -e "$FX_REPO/scripts/__pycache__" ]] || fail "11.1 Stage 2 polluted scripts/__pycache__"
[[ ! -e "$FX_REPO/__pycache__" ]] || fail "11.1 Stage 2 polluted repo __pycache__"
assert_no_scratch_leaks "11.1 clean fixture" 1 "$FX_TMP" "$FX_HOME"

# 11.2a Non-vacuous dirty untracked fixture under full hostile bundle (gitleaks + env shadowed to 0)
printf '%s\n' "$SYNTH_LINE" > "$FX_REPO/src/untracked_leak.rs"
run_hostile full "$FX_REPO" "$hlog" \
  "HOME=$FX_HOME" \
  "PATH=$FX_BIN" \
  "TMPDIR=$FX_TMP" \
  "FLEET_CI_REPO_DIR=$FX_REPO" \
  "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
  -- "$REAL_BASH" -- "$CI_LOCAL"
rm -f -- "$FX_REPO/src/untracked_leak.rs"
assert_rc 1 "11.2a dirty untracked fixture fails closed under BASH_FUNC_gitleaks/env"
assert_no_hijack "11.2a dirty untracked" "$hlog"
assert_match "Scanning [0-9]+ unstaged/untracked working-tree file\\(s\\) with gitleaks dir" "11.2a gitleaks dir ran"
assert_match "leaks found" "11.2a leaks found reported"
assert_no_scratch_leaks "11.2a dirty untracked" 1 "$FX_TMP" "$FX_HOME"

# 11.2b Non-vacuous dirty committed fixture (isolated repo dir) under full hostile bundle
local dirty_repo="$FX_DIR/dirty-repo"
populate_stub_repo "$dirty_repo"
: > "$dirty_repo/a1b"
printf '%s\n' "$SYNTH_LINE" > "$dirty_repo/src/committed_leak.rs"
init_git_fixture "$dirty_repo"
run_hostile full "$dirty_repo" "$hlog" \
  "HOME=$FX_HOME" \
  "PATH=$FX_BIN" \
  "TMPDIR=$FX_TMP" \
  "FLEET_CI_REPO_DIR=$dirty_repo" \
  "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
  -- "$REAL_BASH" -- "$CI_LOCAL"
assert_rc 1 "11.2b dirty committed fixture fails closed under BASH_FUNC_gitleaks/env"
assert_no_hijack "11.2b dirty committed" "$hlog"
assert_match "Scanning local commit history" "11.2b gitleaks git ran"
assert_match "leaks found" "11.2b leaks found reported"
assert_no_scratch_leaks "11.2b dirty committed" 1 "$FX_TMP" "$FX_HOME"

# 11.3 POSIXLY_CORRECT smuggling (both '1' and '' + non-identifier BASH_FUNC_my-cmd%%) fails closed via env -0
local smuggle_mode
for smuggle_mode in smuggle_one smuggle_empty; do
  run_hostile "$smuggle_mode" "$FX_REPO" "$hlog" \
    "HOME=$FX_HOME" \
    "PATH=$FX_BIN" \
    "TMPDIR=$FX_TMP" \
    "FLEET_CI_REPO_DIR=$FX_REPO" \
    "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
    -- "$REAL_BASH" -- "$CI_LOCAL"
  assert_rc 1 "11.3 $smuggle_mode fails closed on residual BASH_FUNC_my-cmd%%"
  assert_no_hijack "11.3 $smuggle_mode" "$hlog"
  assert_match "refusing residual BASH_FUNC_\\* environment variable: BASH_FUNC_my-cmd%%" "11.3 $smuggle_mode error msg"
  if grep -Fq "SEC6_BASH_CHILD_PROBE_OK" <<< "$LAST_OUT" || grep -Fq "SEC6_PY_CHILD_PROBE_OK" <<< "$LAST_OUT"; then
    fail "11.3 $smuggle_mode executed child stages past startup scrub!"
  fi
  assert_no_scratch_leaks "11.3 $smuggle_mode" 0 "$FX_TMP" "$FX_HOME"
done

# 11.4 Valid POSIXLY_CORRECT=1 + non-special valid POSIX identifier shadows passes cleanly
run_hostile posix_valid "$FX_REPO" "$hlog" \
  "HOME=$FX_HOME" \
  "PATH=$FX_BIN" \
  "TMPDIR=$FX_TMP" \
  "FLEET_CI_REPO_DIR=$FX_REPO" \
  "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
  -- "$REAL_BASH" -- "$CI_LOCAL"
assert_rc 0 "11.4 posix_valid passes cleanly"
assert_no_hijack "11.4 posix_valid" "$hlog"
assert_match "gitleaks secret scan OK" "11.4 gitleaks ran"
assert_match "ALL STAGES PASSED" "11.4 all stages passed"
assert_match "SEC6_BASH_CHILD_PROBE_OK" "11.4 bash child probe executed"
assert_match "SEC6_PY_CHILD_PROBE_OK" "11.4 python child probe executed"
assert_no_scratch_leaks "11.4 posix_valid" 1 "$FX_TMP" "$FX_HOME"

# 11.5 Non-vacuous BASHOPTS=nocasematch CLI flag guard (--SKIP-GITLEAKS must NOT match --skip-gitleaks)
# plus strict/resource override preservation under full hostile bundle
run_hostile full "$FX_REPO" "$hlog" \
  "HOME=$FX_HOME" \
  "PATH=$FX_BIN" \
  "TMPDIR=$FX_TMP" \
  "FLEET_CI_REPO_DIR=$FX_REPO" \
  "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
  -- "$REAL_BASH" -- "$CI_LOCAL" --SKIP-GITLEAKS
assert_rc 2 "11.5a --SKIP-GITLEAKS rejected (nocasematch neutralized)"
assert_no_hijack "11.5a --SKIP-GITLEAKS" "$hlog"
assert_match "Unknown option: --SKIP-GITLEAKS" "11.5a unknown option msg"
assert_no_scratch_leaks "11.5a --SKIP-GITLEAKS" 0 "$FX_TMP" "$FX_HOME"

run_hostile full "$FX_REPO" "$hlog" \
  "HOME=$FX_HOME" \
  "PATH=$FX_BIN" \
  "TMPDIR=$FX_TMP" \
  "FLEET_CI_REPO_DIR=$FX_REPO" \
  "FLEET_CI_STRICT=1" \
  "CARGO_BUILD_JOBS=2" \
  "RUST_TEST_THREADS=2" \
  "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
  -- "$REAL_BASH" -- "$CI_LOCAL"
assert_rc 0 "11.5b FLEET_CI_STRICT/CARGO_BUILD_JOBS/RUST_TEST_THREADS preserved under full hostile bundle"
assert_no_hijack "11.5b strict + resource overrides" "$hlog"
assert_match "jobs=2 test_threads=2 .* strict=1 gitleaks=1 clippy_deny=1" "11.5b banner reflects overrides"
assert_match "gitleaks secret scan OK" "11.5b gitleaks ran"
assert_match "ALL STAGES PASSED" "11.5b all stages passed"
assert_no_scratch_leaks "11.5b strict + resource overrides" 1 "$FX_TMP" "$FX_HOME"

# 11.5c Closed stdin (FD 0 closed) + inherited SHELLOPTS=errexit + BASH_XTRACEFD=2 under full hostile bundle
run_hostile full_closed_stdin "$FX_REPO" "$hlog" \
  "HOME=$FX_HOME" \
  "PATH=$FX_BIN" \
  "TMPDIR=$FX_TMP" \
  "FLEET_CI_REPO_DIR=$FX_REPO" \
  "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
  -- "$REAL_BASH" -- "$CI_LOCAL"
assert_rc 0 "11.5c closed stdin + SHELLOPTS=errexit + BASH_XTRACEFD=2 passes cleanly"
assert_no_hijack "11.5c closed stdin" "$hlog"
assert_match "gitleaks secret scan OK" "11.5c gitleaks ran"
assert_match "ALL STAGES PASSED" "11.5c all stages passed"
assert_no_scratch_leaks "11.5c closed stdin" 1 "$FX_TMP" "$FX_HOME"

pass "adversarial pre-set BASH_FUNC_*, SHELLOPTS/BASHOPTS/TMOUT/IFS/GLOBIGNORE/FUNCNEST, POSIXLY_CORRECT smuggling, child env probes, and Stage 2 -I immunity"
}

# Timeout-guarded isolated runner with closed-FD preexec, separate stdout/stderr files,
# and session-group SIGKILL on timeout so hung FIFO grandchildren never leak.
# Usage: run_adv <close_fds:none|0|1|2> <timeout_s> <cwd> <out_file> <err_file> [KEY=VAL ...] -- <cmd> [args...]
run_adv() {
  local close_fds="$1" timeout_s="$2" cwd="$3" out_f="$4" err_f="$5"
  shift 5
  LAST_RC=0
  "$REAL_PYTHON3" -I -B - "$close_fds" "$timeout_s" "$cwd" "$out_f" "$err_f" "$@" <<'PY' || LAST_RC=$?
import os
import signal
import subprocess
import sys

close_spec, timeout_s, cwd, out_f, err_f = sys.argv[1], float(sys.argv[2]), sys.argv[3], sys.argv[4], sys.argv[5]
rest = sys.argv[6:]
if "--" not in rest:
    sys.stderr.write("run_adv internal error: missing '--'\n")
    sys.exit(2)
sep = rest.index("--")
env = {}
for kv in rest[:sep]:
    k, v = kv.split("=", 1)
    env[k] = v
cmd = rest[sep + 1 :]

fds_to_close = []
if close_spec != "none":
    for tok in close_spec.split(","):
        if tok:
            fds_to_close.append(int(tok))

def _preexec():
    for fd in fds_to_close:
        try:
            os.close(fd)
        except OSError:
            pass

with open(out_f, "wb") as fout, open(err_f, "wb") as ferr:
    proc = subprocess.Popen(
        cmd,
        cwd=cwd,
        env=env,
        stdout=fout,
        stderr=ferr,
        close_fds=True,
        start_new_session=True,
        preexec_fn=_preexec if fds_to_close else None,
    )
    try:
        rc = proc.wait(timeout=timeout_s)
        sys.exit(rc)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except OSError:
            try:
                proc.kill()
            except OSError:
                pass
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            pass
        ferr.write(f"\nRUN_ADV_TIMEOUT_AFTER_{timeout_s}S\n".encode("ascii"))
        sys.exit(124)
PY
}

# Timeout-guarded broken-stderr-pipe (EPIPE + SIGPIPE=SIG_IGN) runner so Bash `>&2 || true`
# survives EPIPE while unhardened Python `sys.stderr.write` / `warnings.warn` exits 120.
# Usage: run_adv_epipe <timeout_s> <cwd> <out_file> [KEY=VAL ...] -- <cmd> [args...]
run_adv_epipe() {
  local timeout_s="$1" cwd="$2" out_f="$3"
  shift 3
  LAST_RC=0
  "$REAL_PYTHON3" -I -B - "$timeout_s" "$cwd" "$out_f" "$@" <<'PY' || LAST_RC=$?
import os
import signal
import subprocess
import sys

timeout_s, cwd, out_f = float(sys.argv[1]), sys.argv[2], sys.argv[3]
rest = sys.argv[4:]
if "--" not in rest:
    sys.stderr.write("run_adv_epipe internal error: missing '--'\n")
    sys.exit(2)
sep = rest.index("--")
env = {}
for kv in rest[:sep]:
    k, v = kv.split("=", 1)
    env[k] = v
cmd = rest[sep + 1 :]

r_fd, w_fd = os.pipe()
os.close(r_fd)


def _preexec():
    signal.signal(signal.SIGPIPE, signal.SIG_IGN)


try:
    with open(out_f, "wb") as fout:
        proc = subprocess.Popen(
            cmd,
            cwd=cwd,
            env=env,
            stdin=subprocess.DEVNULL,
            stdout=fout,
            stderr=w_fd,
            close_fds=True,
            start_new_session=True,
            preexec_fn=_preexec,
        )
        os.close(w_fd)
        w_fd = -1
        try:
            rc = proc.wait(timeout=timeout_s)
            sys.exit(128 - rc if rc < 0 else rc)
        except subprocess.TimeoutExpired:
            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except OSError:
                try:
                    proc.kill()
                except OSError:
                    pass
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                pass
            sys.exit(124)
finally:
    if w_fd >= 0:
        os.close(w_fd)
PY
}

# Split-stdout/stderr, timeout-guarded adversarial BASH_FUNC_* runner with closed-FD support.
# Usage: run_hostile_split <mode:full|full_closed_stdin|smuggle_one> <close_fds:none|0|1|2> <timeout_s> <cwd> <hlog> <out_f> <err_f> [KEY=VAL ...] -- <cmd> [args...]
run_hostile_split() {
  local mode="$1" close_fds="$2" timeout_s="$3" cwd="$4" hlog="$5" out_f="$6" err_f="$7"
  shift 7
  rm -f -- "$hlog"
  LAST_RC=0
  "$REAL_PYTHON3" -I -B - "$mode" "$close_fds" "$timeout_s" "$cwd" "$hlog" "$out_f" "$err_f" "$REAL_PRINTF" "$@" <<'PY' || LAST_RC=$?
import os
import signal
import subprocess
import sys

mode, close_spec, timeout_s, cwd, hijack_log, out_f, err_f, printf_bin = (
    sys.argv[1], sys.argv[2], float(sys.argv[3]), sys.argv[4],
    sys.argv[5], sys.argv[6], sys.argv[7], sys.argv[8],
)
rest = sys.argv[9:]
if "--" not in rest:
    sys.stderr.write("run_hostile_split internal error: missing '--'\n")
    sys.exit(2)
sep = rest.index("--")
extra_kvs = rest[:sep]
cmd = rest[sep + 1 :]


def sh_single_quote(s):
    return "'" + s.replace("'", "'\"'\"'") + "'"


def make_func_body(name):
    q_name = sh_single_quote(name)
    q_log = sh_single_quote(hijack_log)
    q_pf = sh_single_quote(printf_bin)
    return (
        f"() {{ {q_pf} 'HIJACK_%s\\n' {q_name} >> {q_log}; "
        f"{q_pf} 'HIJACK_%s\\n' {q_name} >&2; return 0; }}"
    )


env = {
    "LANG": "C.UTF-8",
    "LC_ALL": "C.UTF-8",
}

fds_to_close = []
if close_spec != "none":
    for tok in close_spec.split(","):
        if tok:
            fds_to_close.append(int(tok))

if mode in ("full", "full_closed_stdin"):
    shadow_names = [
        "set", "unset", "builtin", "command", "compgen", "read", "true", ":",
        "shopt", "export", "exec", "break", "printf", "exit", "wait", "env",
        "cd", "umask", "mkdir", "rm", "chmod",
        "find", "mktemp", "stat", "readlink", "dirname", "awk", "tr", "wc",
        "git", "python3", "gitleaks", "cargo", "bash", "sha256sum", "tar", "gzip", "cc", "pkg-config",
        "-f", "--", "-e", "-v", "a:b", "a*b",
    ]
    for name in shadow_names:
        env[f"BASH_FUNC_{name}%%"] = make_func_body(name)
    if mode == "full_closed_stdin":
        env["SHELLOPTS"] = "errexit:nounset:pipefail:allexport:noclobber:noglob:keyword"
        if 0 not in fds_to_close:
            fds_to_close.append(0)
    else:
        env["SHELLOPTS"] = "errexit:nounset:pipefail:allexport:noclobber:noglob:keyword"
    env["BASHOPTS"] = "nocasematch:localvar_inherit:varredir_close:bash_source_fullpath"
    env["TMOUT"] = "1"
    env["IFS"] = "a:e:"
    env["GLOBIGNORE"] = "*"
    env["FUNCNEST"] = "2"
    env["EXECIGNORE"] = "*"
    env["BASH_COMPAT"] = "4.2"
    env["BASH_XTRACEFD"] = "2"
    env["PS4"] = "HOSTILE_PS4+"
    env["TAR_OPTIONS"] = "--checkpoint=1 --checkpoint-action=exec=false"
    env["_fleet_ci_fd2_closed"] = "1"
    env["_fleet_ci_fn"] = "bad_fn"
    env["_fleet_ci_env"] = "bad_env"
    env["_fleet_ci_env_bin"] = "/bad/env"
    env["_mk_dir"] = "/bad/mkdir"
    env["_mk_rc"] = "9"
    env["_mk_canon"] = "/bad/mkcanon"
    env["_py_rc"] = "9"
    env["tool"] = "evil"
elif mode == "smuggle_one":
    env["POSIXLY_CORRECT"] = "1"
    env["BASH_FUNC_my-cmd%%"] = make_func_body("my-cmd")
else:
    sys.stderr.write(f"run_hostile_split internal error: unknown mode {mode!r}\n")
    sys.exit(2)

for kv in extra_kvs:
    k, v = kv.split("=", 1)
    env[k] = v


def _preexec():
    for fd in fds_to_close:
        try:
            os.close(fd)
        except OSError:
            pass


with open(out_f, "wb") as fout, open(err_f, "wb") as ferr:
    proc = subprocess.Popen(
        cmd,
        cwd=cwd,
        env=env,
        stdout=fout,
        stderr=ferr,
        close_fds=True,
        start_new_session=True,
        preexec_fn=_preexec if fds_to_close else None,
    )
    try:
        rc = proc.wait(timeout=timeout_s)
        sys.exit(rc)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except OSError:
            try:
                proc.kill()
            except OSError:
                pass
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            pass
        ferr.write(f"\nRUN_HOSTILE_TIMEOUT_AFTER_{timeout_s}S\n".encode("ascii"))
        sys.exit(124)
PY
}

make_decoy_dir() {
  local dir="$1" hits_file="$2" tag="$3"
  shift 3
  mkdir -p -m 700 -- "$dir"
  local t
  for t in "$@"; do
    cat > "$dir/$t" <<EOF
#!${REAL_BASH}
${REAL_PRINTF} '%s:%s\n' "${tag}" "${t}" >> "${hits_file}"
exit 98
EOF
    chmod 0755 "$dir/$t"
  done
}

# 12. Pre-FD-save varredir_close & bash_source_fullpath hardening, structural invariants,
#     and destructive 2>&- + BASH_XTRACEFD=1|2 and 1>&- + BASH_XTRACEFD=2|1 tests
group_12() {
make_fixture_case "sec12-fd-shopt" 1 1 0

local out_f="$FX_DIR/g12.out"
local err_f="$FX_DIR/g12.err"
local hlog="$FX_DIR/g12.hijack"
local active_repo="${_OMATAINER_CI_ACTIVE_REPO:-$ROOT}"

# 12.0 Structural invariant check on BOTH scripts/ci-local.sh and scripts/test-ci-local.sh
"$REAL_PYTHON3" -I -B - "$CI_LOCAL" "$ROOT/scripts/test-ci-local.sh" <<'PY' \
  || fail "12.0 structural invariant check failed"
import sys

ci_path, test_path = sys.argv[1], sys.argv[2]
txt = open(ci_path, encoding="utf-8").read()

unset_line = next((ln for ln in txt.splitlines() if ln.startswith("unset -f -- ")), "")
for tok in (" : ", " exec "):
    if tok not in unset_line + " ":
        sys.stderr.write(f"12.0 {ci_path}: missing {tok.strip()!r} in unset -f line: {unset_line}\n")
        sys.exit(1)

set_line = next((ln for ln in txt.splitlines() if ln.startswith("set +o posix ")), "")
for opt in ("+o errexit", "+o nounset", "+o pipefail"):
    if opt not in set_line:
        sys.stderr.write(f"12.0 {ci_path}: missing {opt} in set +o line\n")
        sys.exit(1)

shopt_idx = txt.find("builtin shopt -u ")
xtrace_idx = txt.find('if [[ -n "${BASH_XTRACEFD+x}" ]]')
if shopt_idx < 0 or xtrace_idx < 0 or shopt_idx >= xtrace_idx:
    sys.stderr.write(f"12.0 {ci_path}: builtin shopt -u must strictly precede BASH_XTRACEFD block\n")
    sys.exit(1)

shopt_line = txt[shopt_idx : txt.find("\n", shopt_idx)]
for opt in (
    "cdable_vars", "assoc_expand_once", "array_expand_once",
    "varredir_close", "bash_source_fullpath",
    "compat31", "compat32", "compat40", "compat41", "compat42", "compat43", "compat44",
):
    if opt not in shopt_line:
        sys.stderr.write(f"12.0 {ci_path}: missing {opt} in pre-FD-save shopt -u\n")
        sys.exit(1)

fd2_probe = next((ln for ln in txt.splitlines() if "9>&2" in ln), "")
if not fd2_probe or "2>/dev/null" in fd2_probe:
    sys.stderr.write(f"12.0 {ci_path}: 9>&2 probe missing or has 2>/dev/null: {fd2_probe}\n")
    sys.exit(1)

compgen_idx = txt.find("done < <(builtin compgen -A function || builtin true)")
if compgen_idx < 0:
    sys.stderr.write(f"12.0 {ci_path}: missing compgen -A function loop\n")
    sys.exit(1)
after_compgen = txt[compgen_idx : compgen_idx + 200]
if 'builtin wait "$!"' not in after_compgen:
    sys.stderr.write(f"12.0 {ci_path}: missing builtin wait \"$!\" after compgen -A function\n")
    sys.exit(1)

if 'while IFS= builtin read -r -d \'\' _fleet_ci_env || [[ -n "$_fleet_ci_env" ]]; do' not in txt:
    sys.stderr.write(f"12.0 {ci_path}: missing || [[ -n \"$_fleet_ci_env\" ]] on env -0 read loop\n")
    sys.exit(1)

for path in (ci_path, test_path):
    ptxt = open(path, encoding="utf-8").read()
    cl_idx = ptxt.find("cleanup() {")
    if cl_idx < 0:
        sys.stderr.write(f"12.0 {path}: missing cleanup()\n")
        sys.exit(1)
    cl_body = ptxt[cl_idx : cl_idx + 400]
    t_idx = cl_body.find("trap '' INT TERM HUP")
    e_idx = cl_body.find("set +e")
    if_idx = cl_body.find("if (( CLEANUP_DONE == 1 ))")
    if t_idx < 0 or e_idx < 0 or if_idx < 0 or not (t_idx < if_idx and e_idx < if_idx):
        sys.stderr.write(f"12.0 {path}: trap '' INT TERM HUP and set +e must strictly precede if (( CLEANUP_DONE == 1 ))\n")
        sys.exit(1)
PY

# 12.1 Positive controls on Bash >= 5.3: varredir_close + bash_source_fullpath activate,
#      and bare unset BASH_XTRACEFD drops FD 1 under 2>&- and FD 2 under 1>&-.
if (( BASH_VERSINFO[0] > 5 || (BASH_VERSINFO[0] == 5 && BASH_VERSINFO[1] >= 3) )); then
  run_adv none 10 "$FX_DIR" "$out_f" "$err_f" \
    "PATH=/usr/bin:/bin" \
    "BASHOPTS=varredir_close:bash_source_fullpath" \
    -- "$REAL_BASH" -c '
      shopt -q varredir_close && echo "VR_ON"
      shopt -q bash_source_fullpath && echo "BSF_ON"
    '
  (( LAST_RC == 0 )) || fail "12.1 positive control shopt probe failed (rc=$LAST_RC)"
  grep -Fq "VR_ON" "$out_f" || fail "12.1 expected varredir_close ON in unhardened Bash 5.3"
  grep -Fq "BSF_ON" "$out_f" || fail "12.1 expected bash_source_fullpath ON in unhardened Bash 5.3"

  run_adv 2 10 "$FX_DIR" "$out_f" "$err_f" \
    "PATH=/usr/bin:/bin" "BASH_XTRACEFD=1" \
    -- "$REAL_BASH" -c 'builtin unset -v -- BASH_XTRACEFD; echo "LOST_STDOUT"'
  (( LAST_RC != 0 )) || fail "12.1 expected bare unset BASH_XTRACEFD=1 with 2>&- to fail on Bash ${BASH_VERSION}"
  [[ ! -s "$out_f" ]] || fail "12.1 expected empty stdout after bare unset BASH_XTRACEFD=1 with 2>&-"

  run_adv 1 10 "$FX_DIR" "$out_f" "$err_f" \
    "PATH=/usr/bin:/bin" "BASH_XTRACEFD=2" \
    -- "$REAL_BASH" -c 'builtin unset -v -- BASH_XTRACEFD; echo "LOST_STDERR" >&2'
  (( LAST_RC != 0 )) || fail "12.1 expected bare unset BASH_XTRACEFD=2 with 1>&- to fail on Bash ${BASH_VERSION}"
  [[ ! -s "$err_f" ]] || fail "12.1 expected empty stderr after bare unset BASH_XTRACEFD=2 with 1>&-"
fi

# Add child probe checking varredir_close & bash_source_fullpath are OFF
cat > "$FX_REPO/scripts/test-install.sh" <<EOF
#!${REAL_BASH}
set -euo pipefail
if shopt -q varredir_close || shopt -q bash_source_fullpath; then
  echo "SHOPT_LEAK" >&2
  exit 1
fi
echo "G12_SHOPT_PROBE_OK"
EOF
chmod 0755 "$FX_REPO/scripts/test-install.sh"
init_git_fixture "$FX_REPO"

# 12.2 Split stdout/stderr clean full runs under varredir_close + bash_source_fullpath + full hostile bundle
local case_spec h_mode xfd
for case_spec in "full_closed_stdin|2" "full|1"; do
  IFS='|' read -r h_mode xfd <<< "$case_spec"
  run_hostile_split "$h_mode" none 30 "$FX_REPO" "$hlog" "$out_f" "$err_f" \
    "HOME=$FX_HOME" \
    "PATH=$FX_BIN" \
    "TMPDIR=$FX_TMP" \
    "FLEET_CI_REPO_DIR=$FX_REPO" \
    "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
    "BASH_XTRACEFD=$xfd" \
    -- "$REAL_BASH" -- "$CI_LOCAL"
  (( LAST_RC == 0 )) || fail "12.2 ($h_mode, xfd=$xfd) failed (rc=$LAST_RC) out=$(cat -- "$out_f") err=$(cat -- "$err_f")"
  assert_no_hijack "12.2 ($h_mode, xfd=$xfd)" "$hlog"
  grep -Fq "G12_SHOPT_PROBE_OK" "$out_f" || fail "12.2 ($h_mode, xfd=$xfd) missing child shopt probe"
  grep -Fq "ALL STAGES PASSED" "$out_f" || fail "12.2 ($h_mode, xfd=$xfd) missing ALL STAGES PASSED on stdout"
  grep -Fq "no leaks found" "$err_f" || fail "12.2 ($h_mode, xfd=$xfd) missing gitleaks stderr on stderr"
  assert_no_scratch_leaks "12.2 ($h_mode, xfd=$xfd)" 1 "$FX_TMP" "$FX_HOME" "$out_f"
done

# 12.3 Destructive 2>&- (closed FD 2) + BASH_XTRACEFD=1|2 + varredir_close:bash_source_fullpath + SHELLOPTS=errexit:nounset:pipefail
local cat_probe_bin="$FX_DIR/cat-fd2-bin"
local cat_probe_ran="$FX_DIR/cat-fd2.ran"
mkdir -p -m 700 -- "$cat_probe_bin"
cat > "$cat_probe_bin/cat" <<EOF
#!${REAL_BASH}
set -euo pipefail
"${REAL_PYTHON3}" -I -B -c '
import fcntl, os, sys
try:
    os.write(2, b"x")
    sys.exit(92)
except OSError:
    pass
for fd in range(3, 1024):
    try:
        fcntl.fcntl(fd, fcntl.F_GETFD)
        sys.exit(93)
    except OSError:
        pass
'
: > "${cat_probe_ran}"
exec "${REAL_CAT}" "\$@"
EOF
chmod 0755 "$cat_probe_bin/cat"

for xfd in 1 2; do
  rm -f -- "$cat_probe_ran"
  run_adv 2 15 "$FX_DIR" "$out_f" "$err_f" \
    "HOME=$FX_HOME" \
    "PATH=$cat_probe_bin:/usr/bin:/bin" \
    "SHELLOPTS=errexit:nounset:pipefail:allexport:noclobber:noglob" \
    "BASHOPTS=varredir_close:bash_source_fullpath" \
    "BASH_XTRACEFD=$xfd" \
    -- "$REAL_BASH" -- "$CI_LOCAL" --help
  (( LAST_RC == 0 )) || fail "12.3 --help (2>&-, xfd=$xfd) failed (rc=$LAST_RC) out=$(cat -- "$out_f")"
  [[ -f "$cat_probe_ran" ]] || fail "12.3 --help (2>&-, xfd=$xfd) cat FD-2 probe did not run"
  grep -Fq "Usage: scripts/ci-local.sh" "$out_f" || fail "12.3 --help (2>&-, xfd=$xfd) missing Usage on stdout"
done

# Full CI run under 2>&- + BASH_XTRACEFD=1 with python3 wrapper verifying FD 2 stays unwritable and FDs 3..1023 clean
local py_probe_bin="$FX_DIR/py-fd2-bin"
local py_probe_ran="$FX_DIR/py-fd2.ran"
mkdir -p -m 700 -- "$py_probe_bin"
cp -a -- "$FX_BIN"/. "$py_probe_bin/"
rm -f -- "$py_probe_bin/python3"
cat > "$py_probe_bin/python3" <<EOF
#!${REAL_BASH}
set -euo pipefail
"${REAL_PYTHON3}" -I -B -c '
import fcntl, os, sys
try:
    os.write(2, b"x")
    sys.exit(92)
except OSError:
    pass
for fd in range(3, 1024):
    try:
        fcntl.fcntl(fd, fcntl.F_GETFD)
        sys.exit(93)
    except OSError:
        pass
'
: > "${py_probe_ran}"
exec "${REAL_PYTHON3}" "\$@"
EOF
chmod 0755 "$py_probe_bin/python3"
rm -f -- "$py_probe_ran"
run_adv 2 30 "$FX_REPO" "$out_f" "$err_f" \
  "HOME=$FX_HOME" \
  "PATH=$py_probe_bin" \
  "TMPDIR=$FX_TMP" \
  "FLEET_CI_REPO_DIR=$FX_REPO" \
  "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
  "SHELLOPTS=errexit:nounset:pipefail:allexport:noclobber:noglob" \
  "BASHOPTS=varredir_close:bash_source_fullpath" \
  "BASH_XTRACEFD=1" \
  -- "$REAL_BASH" -- "$CI_LOCAL"
(( LAST_RC == 0 )) || fail "12.3 full run (2>&-, xfd=1) failed (rc=$LAST_RC) out=$(cat -- "$out_f")"
[[ -f "$py_probe_ran" ]] || fail "12.3 full run (2>&-, xfd=1) python3 FD-2 probe did not run"
grep -Fq "ALL STAGES PASSED" "$out_f" || fail "12.3 full run (2>&-, xfd=1) missing ALL STAGES PASSED"
assert_no_scratch_leaks "12.3 full run (2>&-, xfd=1)" 1 "$FX_TMP" "$FX_HOME" "$out_f"

# 12.4 Destructive 1>&- (closed FD 1) + BASH_XTRACEFD=2|1: stderr diagnostics survive cleanly
for xfd in 2 1; do
  run_adv 1 15 "$FX_REPO" "$out_f" "$err_f" \
    "HOME=$FX_HOME" \
    "PATH=$FX_BIN" \
    "TMPDIR=$FX_TMP" \
    "FLEET_CI_REPO_DIR=$FX_REPO" \
    "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
    "SHELLOPTS=errexit:nounset:pipefail:allexport:noclobber:noglob" \
    "BASHOPTS=varredir_close:bash_source_fullpath" \
    "BASH_XTRACEFD=$xfd" \
    -- "$REAL_BASH" -- "$CI_LOCAL" --strict --skip-gitleaks
  (( LAST_RC == 1 )) || fail "12.4 --strict --skip-gitleaks (1>&-, xfd=$xfd) expected rc=1, got $LAST_RC"
  grep -Fq "ERROR [ci-local]: Refusing --skip-gitleaks" "$err_f" \
    || fail "12.4 (1>&-, xfd=$xfd) lost stderr diagnostic: $(cat -- "$err_f")"
  if [[ "$xfd" == "2" ]] && grep -Eiq 'bad file descriptor|ambiguous redirect|invalid file descriptor' "$err_f"; then
    fail "12.4 (1>&-, xfd=2) emitted FD error noise: $(cat -- "$err_f")"
  fi

  run_hostile_split smuggle_one 1 15 "$FX_REPO" "$hlog" "$out_f" "$err_f" \
    "HOME=$FX_HOME" \
    "PATH=$FX_BIN" \
    "TMPDIR=$FX_TMP" \
    "FLEET_CI_REPO_DIR=$FX_REPO" \
    "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
    "BASH_XTRACEFD=$xfd" \
    -- "$REAL_BASH" -- "$CI_LOCAL"
  (( LAST_RC == 1 )) || fail "12.4 smuggle_one (1>&-, xfd=$xfd) expected rc=1, got $LAST_RC"
  assert_no_hijack "12.4 smuggle_one (1>&-, xfd=$xfd)" "$hlog"
  grep -Fq "ERROR [ci-local]: refusing residual BASH_FUNC_* environment variable: BASH_FUNC_my-cmd%%" "$err_f" \
    || fail "12.4 smuggle_one (1>&-, xfd=$xfd) lost stderr diagnostic: $(cat -- "$err_f")"
  if [[ "$xfd" == "2" ]] && grep -Eiq 'bad file descriptor|ambiguous redirect|invalid file descriptor' "$err_f"; then
    fail "12.4 smuggle_one (1>&-, xfd=2) emitted FD error noise: $(cat -- "$err_f")"
  fi
done
pass "pre-FD-save varredir_close & bash_source_fullpath hardening, structural invariants, and destructive 2>&- / 1>&- + BASH_XTRACEFD=1|2"
}

# 13. '//'-collapse caller shims & home_deferred_shims deferral, hostile/unset/trailing-slash HOME,
#     and hoisted bootstrap_path empty/relative PATH fallback to /usr/bin:/bin
group_13() {
make_fixture_case "sec13-path-home" 1 1 0

local out_f="$FX_DIR/g13.out"
local err_f="$FX_DIR/g13.err"
local active_repo="${_OMATAINER_CI_ACTIVE_REPO:-$ROOT}"
local path_dump="$FX_DIR/child-path.txt"

cat > "$FX_REPO/scripts/test-install.sh" <<EOF
#!${REAL_BASH}
set -euo pipefail
${REAL_PRINTF} '%s\n' "\$PATH" > "${path_dump}"
exit 0
EOF
chmod 0755 "$FX_REPO/scripts/test-install.sh"
init_git_fixture "$FX_REPO"

# 13.1 Caller PATH duplicate-slash shims deferred AFTER $FX_BIN with zero '//' segments remaining
local shim_hits="$FX_DIR/shim.hits"
local fake_mise="$FX_DIR/fake/mise/shims"
local fake_dotasdf="$FX_DIR/fake/.asdf/shims"
local fake_asdf="$FX_DIR/fake/asdf/shims"
local fake_vp="$FX_DIR/fake/.vite-plus/bin"
make_decoy_dir "$fake_mise" "$shim_hits" "CALLER_MISE" python3 git gitleaks cargo bash
make_decoy_dir "$fake_dotasdf" "$shim_hits" "CALLER_DOTASDF" python3 git gitleaks cargo bash
make_decoy_dir "$fake_asdf" "$shim_hits" "CALLER_ASDF" python3 git gitleaks cargo bash
make_decoy_dir "$fake_vp" "$shim_hits" "CALLER_VP" python3 git gitleaks cargo bash

local caller_shim_prefix="$FX_DIR/fake/mise//shims///:$FX_DIR/fake/.asdf//shims///:$FX_DIR/fake/asdf//shims:$FX_DIR/fake/.vite-plus//bin//"
rm -f -- "$shim_hits" "$path_dump"
run_adv none 30 "$FX_REPO" "$out_f" "$err_f" \
  "HOME=$FX_HOME" \
  "PATH=${caller_shim_prefix}:${FX_BIN}" \
  "TMPDIR=$FX_TMP" \
  "FLEET_CI_REPO_DIR=$FX_REPO" \
  "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
  -- "$REAL_BASH" -- "$CI_LOCAL"
(( LAST_RC == 0 )) || fail "13.1 caller mise//shims deferral failed (rc=$LAST_RC) out=$(cat -- "$out_f") err=$(cat -- "$err_f")"
[[ ! -s "$shim_hits" ]] || fail "13.1 caller shim decoy executed: $(cat -- "$shim_hits")"
[[ -s "$path_dump" ]] || fail "13.1 child PATH dump missing"
"$REAL_PYTHON3" -I -B - "$path_dump" "$FX_BIN" "$fake_mise" "$fake_dotasdf" "$fake_asdf" "$fake_vp" <<'PY' \
  || fail "13.1 child PATH ordering or '//'-collapse assertion failed"
import sys
path_val = open(sys.argv[1], encoding="utf-8").read().strip()
parts = path_val.split(":")
if any("//" in p for p in parts):
    sys.stderr.write(f"13.1 uncollapsed '//' in PATH: {path_val}\n")
    sys.exit(1)
fx_idx = parts.index(sys.argv[2])
for shim in sys.argv[3:]:
    if shim not in parts or parts.index(shim) <= fx_idx:
        sys.stderr.write(f"13.1 shim {shim} not deferred after {sys.argv[2]} in {path_val}\n")
        sys.exit(1)
PY
assert_no_scratch_leaks "13.1 caller shims" 1 "$FX_TMP" "$FX_HOME" "$out_f"

# 13.2 home_deferred_shims: valid HOME containing decoys in .vite-plus/bin, .local/share/mise/shims, .asdf/shims
local shim_home="$FX_DIR/shim-home"
local shim_home_tmp="$shim_home/tmp"
mkdir -p -m 700 -- "$shim_home_tmp"
make_decoy_dir "$shim_home/.vite-plus/bin" "$shim_hits" "HOME_VP" python3 git gitleaks cargo bash
make_decoy_dir "$shim_home/.local/share/mise/shims" "$shim_hits" "HOME_MISE" python3 git gitleaks cargo bash
make_decoy_dir "$shim_home/.asdf/shims" "$shim_hits" "HOME_ASDF" python3 git gitleaks cargo bash
rm -f -- "$shim_hits" "$path_dump"
run_adv none 30 "$FX_REPO" "$out_f" "$err_f" \
  "HOME=$shim_home" \
  "PATH=$FX_BIN" \
  "TMPDIR=$shim_home_tmp" \
  "FLEET_CI_REPO_DIR=$FX_REPO" \
  "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
  -- "$REAL_BASH" -- "$CI_LOCAL"
(( LAST_RC == 0 )) || fail "13.2 home_deferred_shims failed (rc=$LAST_RC) out=$(cat -- "$out_f") err=$(cat -- "$err_f")"
[[ ! -s "$shim_hits" ]] || fail "13.2 home_deferred_shims decoy executed: $(cat -- "$shim_hits")"
"$REAL_PYTHON3" -I -B - "$path_dump" "$FX_BIN" \
  "$shim_home/.vite-plus/bin" "$shim_home/.local/share/mise/shims" "$shim_home/.asdf/shims" <<'PY' \
  || fail "13.2 home_deferred_shims PATH ordering failed"
import sys
parts = open(sys.argv[1], encoding="utf-8").read().strip().split(":")
fx_idx = parts.index(sys.argv[2])
for shim in sys.argv[3:]:
    if shim not in parts or parts.index(shim) <= fx_idx:
        sys.stderr.write(f"13.2 home shim {shim} not deferred after {sys.argv[2]} in {parts}\n")
        sys.exit(1)
PY
assert_no_scratch_leaks "13.2 home_deferred_shims" 1 "$shim_home_tmp" "$shim_home" "$out_f"

# 13.3 Shim-only PATH fails closed at resolve_python3 (proving pure-Bash mem_field_mb doesn't crash on missing awk)
local no_py_bin="$FX_DIR/no-py-bin"
mkdir -p -m 700 -- "$no_py_bin"
cp -a -- "$FX_BIN"/. "$no_py_bin/"
rm -f -- "$no_py_bin/python3"
local shim_only_path
for shim_only_path in "$FX_DIR/fake/mise//shims" "$FX_DIR/fake/mise//shims:$no_py_bin"; do
  rm -f -- "$shim_hits"
  run_adv none 15 "$FX_REPO" "$out_f" "$err_f" \
    "HOME=$FX_HOME" \
    "PATH=$shim_only_path" \
    "TMPDIR=$FX_TMP" \
    "FLEET_CI_REPO_DIR=$FX_REPO" \
    "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
    -- "$REAL_BASH" -- "$CI_LOCAL"
  (( LAST_RC == 1 )) || fail "13.3 shim-only ($shim_only_path) expected rc=1, got $LAST_RC err=$(cat -- "$err_f")"
  [[ ! -s "$shim_hits" ]] || fail "13.3 shim-only executed decoy: $(cat -- "$shim_hits")"
  grep -Fq "Required non-shim tool not found on PATH: python3" "$err_f" \
    || fail "13.3 shim-only unexpected stderr: $(cat -- "$err_f")"
done

# 13.4 Hostile HOME decoys (all 15 variants including sym/. bypass) & unset HOME on --help,
#      plus valid trailing-slash HOME/ (TMPDIR unset), COLON_HOME, and invalid HOME fail-closed on full CI
local home_hits="$FX_DIR/home-decoy.hits"
local bad_home_dir="$FX_DIR/hostile-home-target"
local bad_home_sub="$bad_home_dir/sub"
local bad_home_sym="$FX_DIR/hostile-home-sym"
local bad_home_file="$FX_DIR/hostile-home-file"
local bad_colon_dir="$FX_DIR/hostile-colon-direct"
local bad_colon_home="${bad_colon_dir}:tail"
mkdir -p -m 700 -- "$bad_home_sub" "$bad_colon_dir" "$bad_colon_home/tmp"
ln -s "$bad_home_dir" "$bad_home_sym"
: > "$bad_home_file"
make_decoy_dir "$bad_home_dir/.local/bin" "$home_hits" "BAD_HOME" python3 git gitleaks cargo cat
make_decoy_dir "$bad_colon_dir" "$home_hits" "BAD_COLON_DIRECT" python3 git gitleaks cargo cat
make_decoy_dir "$bad_colon_home/.local/bin" "$home_hits" "BAD_COLON_LOCAL" python3 git gitleaks cargo cat

local -a hostile_home_cases=(
  ".|$bad_home_dir"
  "..|$bad_home_sub"
  "$bad_home_dir/.|$FX_DIR"
  "$bad_home_dir//./|$FX_DIR"
  "$bad_home_sub/..|$FX_DIR"
  "$bad_home_sub//../|$FX_DIR"
  "$bad_home_sym|$FX_DIR"
  "$bad_home_sym/|$FX_DIR"
  "$bad_home_sym/.|$FX_DIR"
  "$FX_DIR//hostile-home-sym|$FX_DIR"
  "//|$FX_DIR"
  "$bad_home_file|$FX_DIR"
  "$bad_colon_home|$FX_DIR"
  "${bad_home_dir}"$'\r'"|$FX_DIR"
  "${bad_home_dir}"$'\n'"|$FX_DIR"
)

rm -f -- "$home_hits"
# Unset HOME --help exits 0 cleanly
run_adv none 10 "$FX_DIR" "$out_f" "$err_f" \
  "PATH=/usr/bin:/bin" \
  -- "$REAL_BASH" -- "$CI_LOCAL" --help
(( LAST_RC == 0 )) || fail "13.4 unset-HOME --help failed (rc=$LAST_RC) err=$(cat -- "$err_f")"
grep -Fq "Usage: scripts/ci-local.sh" "$out_f" || fail "13.4 unset-HOME --help missing Usage"

local h_spec bad_home run_cwd
for h_spec in "${hostile_home_cases[@]}"; do
  bad_home="${h_spec%%|*}"
  run_cwd="${h_spec#*|}"
  run_adv none 10 "$run_cwd" "$out_f" "$err_f" \
    "HOME=$bad_home" \
    "PATH=/usr/bin:/bin" \
    -- "$REAL_BASH" -- "$CI_LOCAL" --help
  (( LAST_RC == 0 )) || fail "13.4 hostile HOME --help failed (rc=$LAST_RC) err=$(cat -- "$err_f")"
  grep -Fq "Usage: scripts/ci-local.sh" "$out_f" || fail "13.4 hostile HOME --help missing Usage"
  [[ ! -s "$home_hits" ]] || fail "13.4 hostile HOME --help executed decoy: $(cat -- "$home_hits")"
done

# Valid trailing-slash HOME/ with TMPDIR UNSET passes cleanly with spotless .cache
local valid_home="$FX_DIR/valid-slash-home"
mkdir -p -m 700 -- "$valid_home"
run_adv none 30 "$FX_REPO" "$out_f" "$err_f" \
  "HOME=${valid_home}/" \
  "PATH=$FX_BIN" \
  "FLEET_CI_REPO_DIR=$FX_REPO" \
  "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
  -- "$REAL_BASH" -- "$CI_LOCAL"
(( LAST_RC == 0 )) || fail "13.4 trailing-slash HOME/ (TMPDIR unset) failed (rc=$LAST_RC) err=$(cat -- "$err_f")"
assert_no_scratch_leaks "13.4 trailing-slash HOME/" 1 "" "$valid_home" "$out_f"

# COLON_HOME (real dir) with valid TMPDIR passes cleanly with zero decoy execution
run_adv none 30 "$FX_REPO" "$out_f" "$err_f" \
  "HOME=$bad_colon_home" \
  "PATH=$FX_BIN" \
  "TMPDIR=$bad_colon_home/tmp" \
  "FLEET_CI_REPO_DIR=$FX_REPO" \
  "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
  -- "$REAL_BASH" -- "$CI_LOCAL"
(( LAST_RC == 0 )) || fail "13.4 COLON_HOME full run failed (rc=$LAST_RC) err=$(cat -- "$err_f")"
[[ ! -s "$home_hits" ]] || fail "13.4 COLON_HOME full run executed decoy: $(cat -- "$home_hits")"
assert_no_scratch_leaks "13.4 COLON_HOME" 1 "$bad_colon_home/tmp" "$bad_colon_home" "$out_f"

# Invalid HOME variants (including unset, empty, and sym/.) fail closed on full CI with zero decoy execution
run_adv none 15 "$FX_REPO" "$out_f" "$err_f" \
  "PATH=$FX_BIN" \
  "FLEET_CI_REPO_DIR=$FX_REPO" \
  "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
  -- "$REAL_BASH" -- "$CI_LOCAL"
(( LAST_RC == 1 )) || fail "13.4 unset HOME full run expected rc=1, got $LAST_RC"

for h_spec in \
  "|$FX_DIR" \
  ".|$bad_home_dir" \
  "..|$bad_home_sub" \
  "$bad_home_dir/.|$FX_DIR" \
  "$bad_home_dir//./|$FX_DIR" \
  "$bad_home_sub/..|$FX_DIR" \
  "$bad_home_sym|$FX_DIR" \
  "$bad_home_sym/|$FX_DIR" \
  "$bad_home_sym/.|$FX_DIR" \
  "//|$FX_DIR" \
  "$bad_home_file|$FX_DIR" \
  "${bad_home_dir}"$'\r'"|$FX_DIR" \
  "${bad_home_dir}"$'\n'"|$FX_DIR"; do
  bad_home="${h_spec%%|*}"
  run_cwd="${h_spec#*|}"
  run_adv none 15 "$run_cwd" "$out_f" "$err_f" \
    "HOME=$bad_home" \
    "PATH=$FX_BIN" \
    "FLEET_CI_REPO_DIR=$FX_REPO" \
    "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
    -- "$REAL_BASH" -- "$CI_LOCAL"
  (( LAST_RC == 1 )) || fail "13.4 invalid HOME full run expected rc=1, got $LAST_RC out=$(cat -- "$out_f") err=$(cat -- "$err_f")"
  [[ ! -s "$home_hits" ]] || fail "13.4 invalid HOME full run executed decoy: $(cat -- "$home_hits")"
done
[[ ! -e "$bad_home_dir/.cache" ]] || fail "13.4 symlinked HOME created .cache through symlink!"

# 13.5 Hoisted bootstrap_path() empty/relative/leading-colon PATH fallback to /usr/bin:/bin
local rel_cwd="$FX_DIR/rel-path-cwd"
local rel_hits="$FX_DIR/rel-path.hits"
make_decoy_dir "$rel_cwd" "$rel_hits" "CWD_DECOY" cat
make_decoy_dir "$rel_cwd/relative_bin" "$rel_hits" "REL_DECOY" cat
rm -f -- "$rel_hits"

local bad_path
for bad_path in "" ".:..:relative_bin" ".:..:relative_bin:/usr/bin:/bin" ":/usr/bin:/bin"; do
  run_adv none 10 "$rel_cwd" "$out_f" "$err_f" \
    "HOME=$FX_HOME" \
    "PATH=$bad_path" \
    -- "$REAL_BASH" -- "$CI_LOCAL" --help
  (( LAST_RC == 0 )) || fail "13.5 --help (PATH='$bad_path') failed (rc=$LAST_RC) err=$(cat -- "$err_f")"
  grep -Fq "Usage: scripts/ci-local.sh" "$out_f" || fail "13.5 --help (PATH='$bad_path') missing Usage"
  [[ ! -s "$rel_hits" ]] || fail "13.5 (PATH='$bad_path') executed CWD/relative decoy: $(cat -- "$rel_hits")"
done
pass "'//'-collapse caller/HOME shim deferral, hostile/unset/trailing-slash HOME guards, and empty/relative PATH fallback"
}

# 14. Timeout-guarded non-executable, FIFO (mkfifo), and mise-symlink python3, gitleaks, git & cargo decoy rejection
group_14() {
make_fixture_case "sec14-decoys" 1 1 1

local out_f="$FX_DIR/g14.out"
local err_f="$FX_DIR/g14.err"
local active_repo="${_OMATAINER_CI_ACTIVE_REPO:-$ROOT}"

local no_py_bin="$FX_DIR/no-py-bin"
local no_gl_bin="$FX_DIR/no-gl-bin"
local no_git_bin="$FX_DIR/no-git-bin"
local no_cargo_bin="$FX_DIR/no-cargo-bin"
mkdir -p -m 700 -- "$no_py_bin" "$no_gl_bin" "$no_git_bin" "$no_cargo_bin"
cp -a -- "$FX_BIN"/. "$no_py_bin/" && rm -f -- "$no_py_bin/python3"
cp -a -- "$FX_BIN"/. "$no_gl_bin/" && rm -f -- "$no_gl_bin/gitleaks"
cp -a -- "$FX_BIN"/. "$no_git_bin/" && rm -f -- "$no_git_bin/git"
cp -a -- "$FX_BIN"/. "$no_cargo_bin/" && rm -f -- "$no_cargo_bin/cargo"

local fake_mise_real="$FX_DIR/fake-mise-real"
local mise_hits="$FX_DIR/mise-link.hits"
mkdir -p -m 700 -- "$fake_mise_real"
cat > "$fake_mise_real/mise" <<EOF
#!${REAL_BASH}
${REAL_PRINTF} 'MISE_LINK_HIT:%s\n' "\$0" >> "${mise_hits}"
exit 98
EOF
chmod 0755 "$fake_mise_real/mise"

# 14.1 python3 decoys: non-executable, FIFO, and mise-symlink
local py_nonexec="$FX_DIR/py-nonexec"
local py_fifo="$FX_DIR/py-fifo"
local py_mise="$FX_DIR/py-mise"
mkdir -p -m 700 -- "$py_nonexec" "$py_fifo" "$py_mise"
printf '#!%s\nexit 97\n' "$REAL_BASH" > "$py_nonexec/python3"
chmod 0644 "$py_nonexec/python3"
mkfifo -m 0755 "$py_fifo/python3"
ln -s "$fake_mise_real/mise" "$py_mise/python3"
rm -f -- "$mise_hits"

local d_spec d_lbl d_dir
for d_spec in "nonexec|$py_nonexec" "fifo|$py_fifo" "mise_symlink|$py_mise"; do
  IFS='|' read -r d_lbl d_dir <<< "$d_spec"
  run_adv none 15 "$FX_REPO" "$out_f" "$err_f" \
    "HOME=$FX_HOME" \
    "PATH=$d_dir:$no_py_bin" \
    "TMPDIR=$FX_TMP" \
    "FLEET_CI_REPO_DIR=$FX_REPO" \
    "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
    -- "$REAL_BASH" -- "$CI_LOCAL"
  (( LAST_RC == 1 )) || fail "14.1 python3 $d_lbl expected rc=1, got $LAST_RC err=$(cat -- "$err_f")"
  grep -Fq "Required non-shim tool not found on PATH: python3" "$err_f" \
    || fail "14.1 python3 $d_lbl unexpected stderr: $(cat -- "$err_f")"
  [[ ! -s "$mise_hits" ]] || fail "14.1 mise-symlink python3 decoy executed!"
done

# 14.2 python3 precedence skip (leading FIFO + nonexec + mise-symlink BEFORE real $FX_BIN) with TMPDIR UNSET
#      so validate_startup_dirs, validate_dir_py (cache + TEST_TMPDIR), Stages 2/3/9, and copy_for_scan_batch all execute
run_adv none 30 "$FX_REPO" "$out_f" "$err_f" \
  "HOME=$FX_HOME" \
  "PATH=$py_fifo:$py_nonexec:$py_mise:$FX_BIN" \
  "FLEET_CI_REPO_DIR=$FX_REPO" \
  "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
  -- "$REAL_BASH" -- "$CI_LOCAL"
(( LAST_RC == 0 )) || fail "14.2 python3 decoy-skip failed (rc=$LAST_RC) out=$(cat -- "$out_f") err=$(cat -- "$err_f")"
grep -Fq "ALL STAGES PASSED" "$out_f" || fail "14.2 python3 decoy-skip missing ALL STAGES PASSED"
[[ ! -s "$mise_hits" ]] || fail "14.2 mise-symlink python3 decoy executed during skip!"
assert_no_scratch_leaks "14.2 python3 decoy-skip" 1 "" "$FX_HOME" "$out_f"

# 14.3 gitleaks decoys: decoy-only fail closed (rc=1); leading FIFO/mise-symlink before real skipped (rc=0)
local gl_nonexec="$FX_DIR/gl-nonexec"
local gl_fifo="$FX_DIR/gl-fifo"
local gl_mise="$FX_DIR/gl-mise"
local gl_shim="$FX_DIR/gl-shim/mise/shims"
mkdir -p -m 700 -- "$gl_nonexec" "$gl_fifo" "$gl_mise" "$gl_shim"
printf '#!%s\nexit 0\n' "$REAL_BASH" > "$gl_nonexec/gitleaks"
chmod 0644 "$gl_nonexec/gitleaks"
"$REAL_MKFIFO" -m 0755 "$gl_fifo/gitleaks"
ln -s "$fake_mise_real/mise" "$gl_mise/gitleaks"
ln -s "$REAL_GITLEAKS" "$gl_shim/gitleaks"

local g_spec g_lbl g_path
for g_spec in \
  "nonexec|$gl_nonexec:$no_gl_bin" \
  "fifo_only|$gl_fifo:$no_gl_bin" \
  "mise_symlink_only|$gl_mise:$no_gl_bin" \
  "shim_dir_only|$gl_shim:$no_gl_bin"; do
  IFS='|' read -r g_lbl g_path <<< "$g_spec"
  run_adv none 15 "$FX_REPO" "$out_f" "$err_f" \
    "HOME=$FX_HOME" \
    "PATH=$g_path" \
    "TMPDIR=$FX_TMP" \
    "FLEET_CI_REPO_DIR=$FX_REPO" \
    "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
    -- "$REAL_BASH" -- "$CI_LOCAL"
  (( LAST_RC != 124 )) || fail "14.3 gitleaks $g_lbl hung (rc=124)!"
  (( LAST_RC == 1 )) || fail "14.3 gitleaks $g_lbl expected rc=1, got $LAST_RC err=$(cat -- "$err_f")"
  grep -Fq "gitleaks is required on PATH" "$err_f" \
    || fail "14.3 gitleaks $g_lbl unexpected stderr: $(cat -- "$err_f")"
  [[ ! -s "$mise_hits" ]] || fail "14.3 gitleaks $g_lbl executed mise decoy!"
  assert_no_scratch_leaks "14.3 gitleaks $g_lbl" 0 "$FX_TMP" "$FX_HOME" "$out_f"
done

for g_spec in \
  "fifo_before_real|$gl_fifo:$FX_BIN" \
  "mise_symlink_before_real|$gl_mise:$FX_BIN"; do
  IFS='|' read -r g_lbl g_path <<< "$g_spec"
  run_adv none 25 "$FX_REPO" "$out_f" "$err_f" \
    "HOME=$FX_HOME" \
    "PATH=$g_path" \
    "TMPDIR=$FX_TMP" \
    "FLEET_CI_REPO_DIR=$FX_REPO" \
    "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
    -- "$REAL_BASH" -- "$CI_LOCAL"
  (( LAST_RC != 124 )) || fail "14.3 gitleaks $g_lbl hung (rc=124)!"
  (( LAST_RC == 0 )) || fail "14.3 gitleaks $g_lbl expected rc=0 (skip leading decoy), got $LAST_RC err=$(cat -- "$err_f")"
  [[ ! -s "$mise_hits" ]] || fail "14.3 gitleaks $g_lbl executed mise decoy!"
  grep -Fq "ALL STAGES PASSED" "$out_f" || fail "14.3 gitleaks $g_lbl missing ALL STAGES PASSED"
  grep -Fq "no leaks found" "$err_f" || fail "14.3 gitleaks $g_lbl missing gitleaks stderr"
  assert_no_scratch_leaks "14.3 gitleaks $g_lbl" 1 "$FX_TMP" "$FX_HOME" "$out_f"
done

# Non-strict --skip-gitleaks with mise-symlink gitleaks also skips Stage 10 cleanly
printf '#!%s\necho "Stage 10 should be skipped" >&2\nexit 1\n' "$REAL_BASH" > "$FX_REPO/scripts/test-ci-local.sh"
chmod 0755 "$FX_REPO/scripts/test-ci-local.sh"
run_adv none 20 "$FX_REPO" "$out_f" "$err_f" \
  "HOME=$FX_HOME" \
  "PATH=$gl_mise:$no_gl_bin" \
  "TMPDIR=$FX_TMP" \
  "FLEET_CI_REPO_DIR=$FX_REPO" \
  "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
  -- "$REAL_BASH" -- "$CI_LOCAL" --skip-gitleaks
printf '#!%s\nexit 0\n' "$REAL_BASH" > "$FX_REPO/scripts/test-ci-local.sh"
chmod 0755 "$FX_REPO/scripts/test-ci-local.sh"
(( LAST_RC == 0 )) || fail "14.3 --skip-gitleaks with mise-symlink gitleaks failed (rc=$LAST_RC) err=$(cat -- "$err_f")"
grep -Fq "Skipping scripts/test-ci-local.sh" "$err_f" \
  || fail "14.3 --skip-gitleaks with mise-symlink gitleaks did not skip Stage 10"
[[ ! -s "$mise_hits" ]] || fail "14.3 --skip-gitleaks executed mise decoy!"
assert_no_scratch_leaks "14.3 skip-gitleaks mise" 1 "$FX_TMP" "$FX_HOME" "$out_f"

# 14.4 git & cargo FIFO and mise-symlink decoys (decoy-only fails closed; leading decoy before real skipped)
local git_fifo="$FX_DIR/git-fifo"
local git_mise="$FX_DIR/git-mise"
local cargo_fifo="$FX_DIR/cargo-fifo"
local cargo_mise="$FX_DIR/cargo-mise"
mkdir -p -m 700 -- "$git_fifo" "$git_mise" "$cargo_fifo" "$cargo_mise"
"$REAL_MKFIFO" -m 0755 "$git_fifo/git"
ln -s "$fake_mise_real/mise" "$git_mise/git"
"$REAL_MKFIFO" -m 0755 "$cargo_fifo/cargo"
ln -s "$fake_mise_real/mise" "$cargo_mise/cargo"

for g_spec in "git_fifo_only|$git_fifo:$no_git_bin|git is not found" \
              "git_mise_only|$git_mise:$no_git_bin|git is not found" \
              "cargo_fifo_only|$cargo_fifo:$no_cargo_bin|Required tool not found on PATH: cargo" \
              "cargo_mise_only|$cargo_mise:$no_cargo_bin|Required tool not found on PATH: cargo"; do
  IFS='|' read -r g_lbl g_path g_msg <<< "$g_spec"
  run_adv none 15 "$FX_REPO" "$out_f" "$err_f" \
    "HOME=$FX_HOME" \
    "PATH=$g_path" \
    "TMPDIR=$FX_TMP" \
    "FLEET_CI_REPO_DIR=$FX_REPO" \
    "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
    -- "$REAL_BASH" -- "$CI_LOCAL"
  (( LAST_RC != 124 )) || fail "14.4 $g_lbl hung (rc=124)!"
  (( LAST_RC == 1 )) || fail "14.4 $g_lbl expected rc=1, got $LAST_RC err=$(cat -- "$err_f")"
  [[ ! -s "$mise_hits" ]] || fail "14.4 $g_lbl executed mise decoy!"
  grep -Fq "$g_msg" "$err_f" || fail "14.4 $g_lbl unexpected stderr: $(cat -- "$err_f")"
  assert_no_scratch_leaks "14.4 $g_lbl" 0 "$FX_TMP" "$FX_HOME" "$out_f"
done

for g_spec in "git_fifo_before_real|$git_fifo:$FX_BIN" \
              "git_mise_before_real|$git_mise:$FX_BIN" \
              "cargo_fifo_before_real|$cargo_fifo:$FX_BIN" \
              "cargo_mise_before_real|$cargo_mise:$FX_BIN"; do
  IFS='|' read -r g_lbl g_path <<< "$g_spec"
  run_adv none 25 "$FX_REPO" "$out_f" "$err_f" \
    "HOME=$FX_HOME" \
    "PATH=$g_path" \
    "TMPDIR=$FX_TMP" \
    "FLEET_CI_REPO_DIR=$FX_REPO" \
    "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
    -- "$REAL_BASH" -- "$CI_LOCAL"
  (( LAST_RC != 124 )) || fail "14.4 $g_lbl hung (rc=124)!"
  (( LAST_RC == 0 )) || fail "14.4 $g_lbl expected rc=0 (skip leading decoy), got $LAST_RC err=$(cat -- "$err_f")"
  [[ ! -s "$mise_hits" ]] || fail "14.4 $g_lbl executed mise decoy!"
  grep -Fq "ALL STAGES PASSED" "$out_f" || fail "14.4 $g_lbl missing ALL STAGES PASSED"
  grep -Fq "no leaks found" "$err_f" || fail "14.4 $g_lbl missing gitleaks stderr"
  assert_no_scratch_leaks "14.4 $g_lbl" 1 "$FX_TMP" "$FX_HOME" "$out_f"
done
pass "timeout-guarded non-executable, FIFO, and mise-symlink python3, gitleaks, git & cargo decoy rejection"
}

# 15. EXECIGNORE/BASH_COMPAT/_fleet_ci_fd0..2/archive/Rust-Cargo scrubbing (BASH_XTRACEFD unset),
#     /usr/bin/env fallback, and zero-race double-signal (SIGTERM+SIGINT) cleanup hygiene
group_15() {
make_fixture_case "sec15-env-sig" 1 1 0

local out_f="$FX_DIR/g15.out"
local err_f="$FX_DIR/g15.err"
local hlog="$FX_DIR/g15.hijack"
local active_repo="${_OMATAINER_CI_ACTIVE_REPO:-$ROOT}"

cat > "$FX_REPO/scripts/test-install.sh" <<EOF
#!${REAL_BASH}
set -euo pipefail
[[ "\$IFS" == \$' \t\n' ]] || { echo "G15_BAD_SHELL_IFS" >&2; exit 1; }
"${REAL_PYTHON3}" -I -B - <<'PY'
import os, sys
banned = {
    "IFS", "EXECIGNORE", "BASH_COMPAT",
    "_fleet_ci_fd0", "_fleet_ci_fd1", "_fleet_ci_fd2", "_fleet_ci_fd2_closed",
    "_fleet_ci_fn", "_fleet_ci_env", "_fleet_ci_env_bin",
    "_mk_dir", "_mk_rc", "_mk_canon", "_py_rc", "tool",
    "TAR_OPTIONS", "UNZIP", "UNZIPOPT", "GZIP", "BZIP", "BZIP2", "XZ_OPT", "XZ_DEFAULTS",
    "XDG_CURRENT_DESKTOP", "CARGO", "RUSTFLAGS", "CARGO_ENCODED_RUSTFLAGS",
    "RUSTDOCFLAGS", "RUSTC", "RUSTC_WRAPPER", "RUSTC_WORKSPACE_WRAPPER",
    "CARGO_HTTP_PROXY", "CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_LINKER",
    "CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_RUNNER",
}
leaked = sorted(k for k in banned if k in os.environ)
if leaked:
    sys.stderr.write("G15_BASH_ENV_LEAK:" + ",".join(leaked) + "\n")
    sys.exit(1)
if os.environ.get("CARGO_BUILD_JOBS") != "2" or os.environ.get("RUST_TEST_THREADS") != "2":
    sys.stderr.write("G15_CARGO_ALLOWLIST_LOST\n")
    sys.exit(1)
if os.environ.get("TMP") == "/bad/tmp" or os.environ.get("TEMP") == "/bad/temp":
    sys.stderr.write("G15_TMP_LEAK\n")
    sys.exit(1)
print("G15_BASH_PROBE_OK")
PY
EOF
chmod 0755 "$FX_REPO/scripts/test-install.sh"

cat > "$FX_REPO/scripts/test-release-scripts.py" <<'PY'
#!/usr/bin/env python3
import os
import sys

banned = {
    "IFS", "EXECIGNORE", "BASH_COMPAT",
    "_fleet_ci_fd0", "_fleet_ci_fd1", "_fleet_ci_fd2", "_fleet_ci_fd2_closed",
    "_fleet_ci_fn", "_fleet_ci_env", "_fleet_ci_env_bin",
    "_mk_dir", "_mk_rc", "_mk_canon", "_py_rc", "tool",
    "TAR_OPTIONS", "UNZIP", "UNZIPOPT", "GZIP", "BZIP", "BZIP2", "XZ_OPT", "XZ_DEFAULTS",
    "XDG_CURRENT_DESKTOP", "CARGO", "RUSTFLAGS", "CARGO_ENCODED_RUSTFLAGS",
    "RUSTDOCFLAGS", "RUSTC", "RUSTC_WRAPPER", "RUSTC_WORKSPACE_WRAPPER",
    "CARGO_HTTP_PROXY", "CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_LINKER",
    "CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_RUNNER",
}
leaked = sorted(k for k in banned if k in os.environ)
if leaked:
    sys.stderr.write("G15_PY_ENV_LEAK:" + ",".join(leaked) + "\n")
    sys.exit(1)
if os.environ.get("CARGO_BUILD_JOBS") != "2" or os.environ.get("RUST_TEST_THREADS") != "2":
    sys.stderr.write("G15_PY_ALLOWLIST_LOST\n")
    sys.exit(1)
print("G15_PY_PROBE_OK")
PY
chmod 0755 "$FX_REPO/scripts/test-release-scripts.py"
init_git_fixture "$FX_REPO"

# 15.1 Dynamic + static scrubbing with BASH_XTRACEFD UNSET (preserving CARGO_BUILD_JOBS & RUST_TEST_THREADS)
run_adv none 30 "$FX_REPO" "$out_f" "$err_f" \
  "HOME=$FX_HOME" \
  "PATH=$FX_BIN" \
  "TMPDIR=$FX_TMP" \
  "TMP=/bad/tmp" \
  "TEMP=/bad/temp" \
  "FLEET_CI_REPO_DIR=$FX_REPO" \
  "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
  "IFS=a:e:" \
  "EXECIGNORE=*" \
  "BASH_COMPAT=4.2" \
  "_fleet_ci_fd0=99" \
  "_fleet_ci_fd1=99" \
  "_fleet_ci_fd2=99" \
  "_fleet_ci_fd2_closed=1" \
  "_fleet_ci_fn=bad_fn" \
  "_fleet_ci_env=bad_env" \
  "_fleet_ci_env_bin=/bad/env" \
  "_mk_dir=/bad/mkdir" \
  "_mk_rc=9" \
  "_mk_canon=/bad/mkcanon" \
  "_py_rc=9" \
  "tool=evil" \
  "TAR_OPTIONS=--checkpoint=1 --checkpoint-action=exec=false" \
  "UNZIP=-invalid-hostile" \
  "UNZIPOPT=-invalid-hostile" \
  "GZIP=--invalid-hostile" \
  "BZIP=--invalid-hostile" \
  "BZIP2=--invalid-hostile" \
  "XZ_OPT=--invalid-hostile" \
  "XZ_DEFAULTS=--invalid-hostile" \
  "XDG_CURRENT_DESKTOP=Hyprland" \
  "CARGO=/nonexistent/cargo" \
  "RUSTFLAGS=-C linker=/nonexistent/ld" \
  "CARGO_ENCODED_RUSTFLAGS=-C\x1flinker=/nonexistent" \
  "RUSTDOCFLAGS=--invalid" \
  "RUSTC=/nonexistent/rustc" \
  "RUSTC_WRAPPER=/nonexistent/wrapper" \
  "RUSTC_WORKSPACE_WRAPPER=/nonexistent/ws-wrapper" \
  "CARGO_HTTP_PROXY=http://127.0.0.1:1" \
  "CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_LINKER=/nonexistent/ld" \
  "CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_RUNNER=/nonexistent/runner" \
  "CARGO_BUILD_JOBS=2" \
  "RUST_TEST_THREADS=2" \
  -- "$REAL_BASH" -- "$CI_LOCAL"
(( LAST_RC == 0 )) || fail "15.1 env scrub (BASH_XTRACEFD unset) failed (rc=$LAST_RC) out=$(cat -- "$out_f") err=$(cat -- "$err_f")"
grep -Fq "G15_BASH_PROBE_OK" "$out_f" || fail "15.1 missing bash child probe"
grep -Fq "G15_PY_PROBE_OK" "$out_f" || fail "15.1 missing python child probe"
assert_no_scratch_leaks "15.1 env scrub" 1 "$FX_TMP" "$FX_HOME" "$out_f"

# 15.2 /usr/bin/env fallback when PATH lacks env AND beats poisoned silent env decoy under smuggle_one
local no_env_bin="$FX_DIR/no-env-bin"
local fake_env_bin="$FX_DIR/fake-env-bin"
mkdir -p -m 700 -- "$no_env_bin" "$fake_env_bin"
cp -a -- "$FX_BIN"/. "$no_env_bin/"
rm -f -- "$no_env_bin/env"
cp -a -- "$no_env_bin"/. "$fake_env_bin/"
printf '#!%s\nexit 0\n' "$REAL_BASH" > "$fake_env_bin/env"
chmod 0755 "$fake_env_bin/env"

run_adv none 30 "$FX_REPO" "$out_f" "$err_f" \
  "HOME=$FX_HOME" \
  "PATH=$no_env_bin" \
  "TMPDIR=$FX_TMP" \
  "FLEET_CI_REPO_DIR=$FX_REPO" \
  "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
  "CARGO_BUILD_JOBS=2" \
  "RUST_TEST_THREADS=2" \
  -- "$REAL_BASH" -- "$CI_LOCAL"
(( LAST_RC == 0 )) || fail "15.2 full run with PATH lacking env failed (rc=$LAST_RC) err=$(cat -- "$err_f")"
assert_no_scratch_leaks "15.2 no-env PATH" 1 "$FX_TMP" "$FX_HOME" "$out_f"

local env_path
for env_path in "$no_env_bin" "$fake_env_bin"; do
  run_hostile_split smuggle_one none 15 "$FX_REPO" "$hlog" "$out_f" "$err_f" \
    "HOME=$FX_HOME" \
    "PATH=$env_path" \
    "TMPDIR=$FX_TMP" \
    "FLEET_CI_REPO_DIR=$FX_REPO" \
    "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
    -- "$REAL_BASH" -- "$CI_LOCAL"
  (( LAST_RC == 1 )) || fail "15.2 smuggle_one (PATH=$env_path) expected rc=1, got $LAST_RC"
  assert_no_hijack "15.2 smuggle_one ($env_path)" "$hlog"
  grep -Fq "refusing residual BASH_FUNC_* environment variable: BASH_FUNC_my-cmd%%" "$err_f" \
    || fail "15.2 smuggle_one ($env_path) unexpected stderr: $(cat -- "$err_f")"
done

# 15.3 Zero-race double-signal (SIGTERM + 20ms + SIGINT) cleanup() verification
local sig_home="$FX_DIR/sig-home"
local sig_repo="$FX_DIR/sig-repo"
local sig_ready="$FX_DIR/sig.ready"
local sig_out="$FX_DIR/sig.out"
local sig_err="$FX_DIR/sig.err"
mkdir -p -m 700 -- "$sig_home"
populate_stub_repo "$sig_repo"
cat > "$sig_repo/scripts/test-install.sh" <<EOF
#!${REAL_BASH}
set -euo pipefail
mkdir -p -m 500 -- "\$TMPDIR/ro-sub"
${REAL_PRINTF} '%s\n' "\$TMPDIR" > "${sig_ready}.tmp"
mv -- "${sig_ready}.tmp" "${sig_ready}"
sleep 30
EOF
chmod 0755 "$sig_repo/scripts/test-install.sh"
init_git_fixture "$sig_repo"
rm -f -- "$sig_ready" "${sig_ready}.tmp"

"$REAL_PYTHON3" -I -B - \
  "$REAL_BASH" "$CI_LOCAL" "$sig_home" "$FX_BIN" "$sig_repo" \
  "$active_repo" "$sig_ready" "$sig_out" "$sig_err" <<'PY' \
  || fail "15.3 double-signal cleanup() test failed"
import os
import re
import signal
import subprocess
import sys
import time

(
    bash_bin, ci_local, sig_home, fx_bin, sig_repo,
    active_repo, ready_path, out_path, err_path,
) = sys.argv[1:10]

env = {
    "HOME": sig_home,
    "PATH": fx_bin,
    "LANG": "C.UTF-8",
    "LC_ALL": "C.UTF-8",
    "FLEET_CI_REPO_DIR": sig_repo,
    "_OMATAINER_CI_ACTIVE_REPO": active_repo,
}

with open(out_path, "wb") as fout, open(err_path, "wb") as ferr:
    proc = subprocess.Popen(
        [bash_bin, "--", ci_local],
        cwd=sig_repo,
        env=env,
        stdout=fout,
        stderr=ferr,
        close_fds=True,
        start_new_session=True,
    )
    deadline = time.monotonic() + 20.0
    while time.monotonic() < deadline:
        if os.path.exists(ready_path):
            break
        if proc.poll() is not None:
            sys.stderr.write(f"15.3 ci-local exited early before Stage 8 ready (rc={proc.returncode})\n")
            sys.exit(1)
        time.sleep(0.05)

    if not os.path.exists(ready_path):
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except OSError:
            pass
        proc.wait(timeout=5)
        sys.stderr.write("15.3 timed out waiting for Stage 8 ready sentinel\n")
        sys.exit(1)

    work_tmp = open(ready_path, encoding="utf-8").read().strip()
    ci_work = os.path.dirname(work_tmp)
    cache_dir = os.path.join(sig_home, ".cache")
    cache_entries = [os.path.join(cache_dir, e) for e in os.listdir(cache_dir)] if os.path.isdir(cache_dir) else []
    ci_tmpdirs = [p for p in cache_entries if os.path.basename(p).startswith("omatainer-ci.")]

    fout.flush()
    out_text = open(out_path, encoding="utf-8", errors="replace").read()
    m = re.search(r"test_tmpdir=(\S+)", out_text)
    test_tmpdir = m.group(1) if m else ""

    if not ci_tmpdirs or not os.path.isdir(ci_work) or not test_tmpdir or not os.path.isdir(test_tmpdir):
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except OSError:
            pass
        proc.wait(timeout=5)
        sys.stderr.write(
            f"15.3 expected all 3 temp dirs alive pre-signal: ci_tmpdirs={ci_tmpdirs} ci_work={ci_work} test_tmpdir={test_tmpdir}\n"
        )
        sys.exit(1)

    # Double-signal storm: SIGTERM then 20ms later SIGINT to the process group
    try:
        os.killpg(proc.pid, signal.SIGTERM)
    except OSError:
        pass
    time.sleep(0.02)
    try:
        os.killpg(proc.pid, signal.SIGINT)
    except OSError:
        pass

    try:
        rc = proc.wait(timeout=15)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except OSError:
            pass
        proc.wait(timeout=5)
        sys.stderr.write("15.3 timed out waiting for ci-local to exit after SIGTERM+SIGINT\n")
        sys.exit(1)

if rc not in (143, 130):
    sys.stderr.write(f"15.3 expected on_signal exit 143 or 130, got {rc}\n")
    sys.exit(1)

for p in ci_tmpdirs + [ci_work, test_tmpdir]:
    if os.path.lexists(p):
        sys.stderr.write(f"15.3 leaked temp dir after SIGTERM+SIGINT cleanup: {p}\n")
        sys.exit(1)

if os.path.isdir(cache_dir) and os.listdir(cache_dir):
    sys.stderr.write(f"15.3 leaked entries in sig_home/.cache: {os.listdir(cache_dir)}\n")
    sys.exit(1)
PY
pass "EXECIGNORE/BASH_COMPAT/_fleet_ci_fd0..2/archive/Rust-Cargo scrubbing, /usr/bin/env fallback, and double-signal cleanup hygiene"
}

# 16. ae172bd1 structural audit, Bash 5.3 closed/O_RDONLY FD-2 (2>&-), BASH_FUNC_break%%,
#     true EBADF + failed /proc/self/fd/2 readlink, exit-code preservation (no CPython 120),
#     and 1>&- stderr survival across scripts/ci-local.sh and scripts/test-ci-local.sh
group_16() {
make_fixture_case "sec16-fd2-audit" 1 1 0

local out_f="$FX_DIR/g16.out"
local err_f="$FX_DIR/g16.err"
local active_repo="${_OMATAINER_CI_ACTIVE_REPO:-$ROOT}"
local test_script="$ROOT/scripts/test-ci-local.sh"
local missing_home="$FX_DIR/nonexistent-home"
local empty_home="$FX_DIR/empty-home"
mkdir -p -m 700 -- "$empty_home"

# 16.0 Structural invariant audit over BOTH scripts/ci-local.sh and scripts/test-ci-local.sh
"$REAL_PYTHON3" -I -B - "$CI_LOCAL" "$test_script" <<'PY' \
  || fail "16.0 structural invariant audit failed"
import re
import sys


def extract_func_body(lines, func_name):
    start = None
    pat = re.compile(rf"^\s*{re.escape(func_name)}\s*\(\)\s*\{{\s*$")
    for idx, line in enumerate(lines):
        if pat.match(line):
            start = idx
            break
    if start is None:
        return None
    depth = 0
    body = []
    for line in lines[start:]:
        body.append(line)
        stripped = re.sub(r"(^|\s)#.*$", "", line)
        depth += stripped.count("{") - stripped.count("}")
        if depth == 0 and len(body) > 1:
            return "\n".join(body)
    return None


for path in sys.argv[1:]:
    text = open(path, "r", encoding="utf-8").read()
    lines = text.splitlines()
    is_ci = path.endswith("/ci-local.sh")

    unset_line = next((l for l in lines if l.startswith("unset -f -- ")), "")
    for tok in (" : ", " exec ", " break "):
        assert tok in unset_line + " ", f"{path}: missing {tok.strip()!r} in pre-set unset -f: {unset_line}"

    set_line = next((l for l in lines if l.startswith("set +o posix ")), "")
    for opt in ("+o errexit", "+o nounset", "+o pipefail"):
        assert opt in set_line, f"{path}: missing {opt} in set +o line"

    shopt_idx = next((i for i, l in enumerate(lines) if "builtin shopt -u " in l), -1)
    fd2_idx = next((i for i, l in enumerate(lines) if "_fleet_ci_fd2_closed=0" in l), -1)
    fdinfo_idx = next((i for i, l in enumerate(lines) if "/proc/self/fdinfo/2" in l), -1)
    xtrace_idx = next((i for i, l in enumerate(lines) if 'if [[ -n "${BASH_XTRACEFD+x}" ]]; then' in l), -1)
    compgen_idx = next((i for i, l in enumerate(lines) if "done < <(builtin compgen -A function || builtin true)" in l), -1)
    export_ifs_idx = next((i for i, l in enumerate(lines) if "builtin export -n -- IFS" in l), -1)
    reset_ifs_idx = next((i for i, l in enumerate(lines) if l.strip() == "IFS=$' \\t\\n'"), -1)
    set_strict_idx = next((i for i, l in enumerate(lines) if l.strip() == "builtin set -euo pipefail"), -1)
    env_loop_idx = next((i for i, l in enumerate(lines) if 'done < <("$_fleet_ci_env_bin" -0)' in l), -1)
    exec_close_idx = next((i for i, l in enumerate(lines) if l.strip() == "exec 2>&-"), -1)
    assert 0 <= shopt_idx < fd2_idx < fdinfo_idx < xtrace_idx < compgen_idx < export_ifs_idx < reset_ifs_idx < set_strict_idx < env_loop_idx < exec_close_idx, (
        f"{path}: invalid startup order (shopt={shopt_idx}, fd2={fd2_idx}, fdinfo={fdinfo_idx}, "
        f"xtrace={xtrace_idx}, compgen={compgen_idx}, export_ifs={export_ifs_idx}, "
        f"reset_ifs={reset_ifs_idx}, set_strict={set_strict_idx}, env_loop={env_loop_idx}, exec_close={exec_close_idx})"
    )
    assert "varredir_close" in lines[shopt_idx] and "bash_source_fullpath" in lines[shopt_idx], (
        f"{path}: pre-FD-save shopt -u missing varredir_close or bash_source_fullpath"
    )
    fdinfo_block = "\n".join(lines[fd2_idx:xtrace_idx])
    assert "builtin break" in fdinfo_block, f"{path}: /proc/self/fdinfo/2 loop must use builtin break"
    assert not re.search(r"(?<!builtin )(?<!# )\bbreak\b", "\n".join(l.split("#", 1)[0] for l in lines[fd2_idx:xtrace_idx])), (
        f"{path}: bare break found inside /proc/self/fdinfo/2 block"
    )
    after_env = "\n".join(lines[env_loop_idx : env_loop_idx + 4])
    assert 'builtin wait "$!"' in after_env, f"{path}: missing fail-closed builtin wait after env -0"
    assert 'INVOKED_SCRIPT="${0:-}"' in text, f"{path}: missing INVOKED_SCRIPT=\"${{0:-}}\" guard"

    # Zero unguarded >&2 diagnostics (full file on ci-local.sh; header/helpers pre-make_stub_bin on test-ci-local.sh)
    scan_end = len(lines) if is_ci else next(
        (i for i, l in enumerate(lines) if l.startswith("make_stub_bin() {")),
        len(lines),
    )
    for idx, line in enumerate(lines[:scan_end], start=1):
        stripped = line.lstrip()
        if stripped.startswith("#") or ">&2" not in line:
            continue
        if re.search(r"\b9>&2\b|\{_fleet_ci_fd2\}>&2|2>&1|2>&-", line):
            continue
        assert re.search(r"\|\|\s*(builtin\s+)?true\b", line), (
            f"{path}:{idx}: unguarded >&2 diagnostic: {line.strip()}"
        )

    safe_rm_body = extract_func_body(lines, "safe_rm_dir")
    assert safe_rm_body is not None and '"${FIND_BIN:-/usr/bin/find}"' in safe_rm_body, (
        f"{path}: safe_rm_dir() missing FIND_BIN fallback"
    )

    if is_ci:
        # Zero post-startup top-level procsubs after exec 2>&-
        for idx, line in enumerate(lines[exec_close_idx + 1 :], start=exec_close_idx + 2):
            code = line.split("#", 1)[0]
            assert "< <(" not in code and "> >(" not in code, (
                f"{path}:{idx}: forbidden post-startup process substitution: {line}"
            )
        # Zero unmasked `trap - ... INT|TERM|HUP` anywhere in ci-local.sh
        for idx, line in enumerate(lines, start=1):
            code = line.split("#", 1)[0]
            assert not re.search(r"\btrap\s+-\s+.*\b(INT|TERM|HUP)\b", code), (
                f"{path}:{idx}: forbidden signal unmasking trap -: {line}"
            )
        # GIT_BIN /*/* guard in BOTH detect_git_repo() and run_gitleaks_git()
        for fn_name in ("detect_git_repo", "run_gitleaks_git"):
            fn_body = extract_func_body(lines, fn_name)
            assert fn_body is not None and '[[ -n "$GIT_BIN" && "$GIT_BIN" == /*/* ]]' in fn_body, (
                f"{path}: {fn_name}() missing GIT_BIN /*/* guard"
            )
        # Bidirectional _mk_dir repo-overlap + _mk_canon + _mk_rc + all 4 '?*' non-empty suffixes
        bidir_hits = re.findall(r'\|\| "\$REPO_DIR" == "\$_mk_dir/"\*', text)
        assert len(bidir_hits) == 3, f"{path}: expected 3 bidirectional _mk_dir overlap checks, found {len(bidir_hits)}"
        mk_canon_hits = re.findall(r'_mk_canon="\$\(validate_dir_py tmpdir "\$_mk_dir"', text)
        assert len(mk_canon_hits) == 3, f"{path}: expected 3 _mk_canon validate_dir_py checks, found {len(mk_canon_hits)}"
        assert text.count("_mk_rc=0") >= 4, f"{path}: expected >=4 _mk_rc=0 post-mktemp checks"
        for suffix_pat in (
            '"$cache_canon/omatainer-ci."?*',
            '"$BASE_TMPDIR/omatainer-work."?*',
            '"$test_parent_canon/ot."?*',
            '"$test_parent_canon/oma-t."?*',
        ):
            assert suffix_pat in text, f"{path}: missing non-empty suffix guard {suffix_pat}"
        # '..' symlink-traversal closure across validate_dir_py and bootstrap_paths_py
        assert text.count("seen_non_dotdot = False") == 2, (
            f"{path}: expected 2 seen_non_dotdot '..' traversal guards"
        )
        # Exact _py_rc propagation + copied integer regex guard on both git and non-git copy_for_scan_batch calls
        assert text.count('[[ "$copied" =~ ^[0-9]+$ ]]') == 2, (
            f"{path}: expected 2 copied integer regex guards in run_gitleaks_scan"
        )
        assert len(re.findall(r'copied="\$\(copy_for_scan_batch [^)]+\)" \|\| _py_rc=\$\?', text)) == 2, (
            f"{path}: expected 2 _py_rc-checked copy_for_scan_batch calls"
        )
        # All 3 inline <<'PY' blocks in ci-local.sh must use direct os.write(2, ...), zero sys.stderr, and warnings.showwarning hook
        py_blocks = list(re.finditer(r"<<'PY'[^\n]*\n(.*?)\nPY\b", text, re.S))
        assert len(py_blocks) == 3, f"{path}: expected exact 3 inline PY blocks, found {len(py_blocks)}"
        for b_idx, m in enumerate(py_blocks, start=1):
            body = m.group(1)
            assert "os.write(2, " in body, (
                f"{path}: PY block #{b_idx} missing direct os.write(2, ...)"
            )
            assert "sys.stderr" not in body, (
                f"{path}: PY block #{b_idx} references sys.stderr"
            )
            assert (
                "import warnings" in body
                and "warnings.showwarning = _showwarning" in body
                and "err_write(warnings.formatwarning(" in body
            ), f"{path}: PY block #{b_idx} missing 3fed0a7 warnings.showwarning direct-FD-2 hook"
        # BaseException-safe root_fd/scan_root_fd closure in copy_for_scan_batch (Block #3)
        b3 = py_blocks[2].group(1)
        for fd_needle in ("root_fd = -1", "scan_root_fd = -1", "if scan_root_fd >= 0:", "if root_fd >= 0:"):
            assert fd_needle in b3, f"{path}: copy_for_scan_batch missing BaseException FD guard: {fd_needle}"
    else:
        # test-ci-local.sh self-hardening: _check_non_symlink_parent '..' + ././ closure, recursion guard, hardened TEST_ROOT mktemp
        parent_fn = extract_func_body(lines, "_check_non_symlink_parent")
        assert parent_fn is not None, f"{path}: _check_non_symlink_parent() not found"
        for needle in ('"/${_chk}/" != *"/./"*', '"/../"*', "refusing '..' component"):
            assert needle in parent_fn, f"{path}: _check_non_symlink_parent missing: {needle}"
        head_section = "\n".join(lines[:scan_end])
        for needle in (
            "_OMATAINER_CI_TEST_ACTIVE",
            "_mk_rc=0",
            '!= "$SCRATCH_PARENT/omatainer-ci-test."?*',
            '! -r "$_mk_dir" \\',
            '! -w "$_mk_dir" \\',
            '! -x "$_mk_dir"',
            '_mk_canon="$("$REAL_READLINK" -f -- "$_mk_dir"',
            '|| "$ROOT" == "$_mk_dir/"*',
        ):
            assert needle in head_section, f"{path}: test-ci-local.sh self-hardening missing: {needle}"

    cleanup_body = extract_func_body(lines, "cleanup")
    assert cleanup_body is not None, f"{path}: cleanup() not found"
    i_trap = cleanup_body.find("trap '' INT TERM HUP")
    i_sete = cleanup_body.find("set +e")
    i_done = cleanup_body.find("CLEANUP_DONE=1")
    assert 0 <= i_trap < i_done and 0 <= i_sete < i_done, (
        f"{path}: cleanup() must mask signals & set +e strictly before CLEANUP_DONE=1"
    )
    assert not re.search(r"\btrap\s+-\s+.*\b(INT|TERM|HUP)\b", cleanup_body), (
        f"{path}: cleanup() must not unmask signals"
    )

    on_sig_body = extract_func_body(lines, "on_signal")
    assert on_sig_body is not None, f"{path}: on_signal() not found"
    assert "trap '' INT TERM HUP" in on_sig_body and "set +e" in on_sig_body, (
        f"{path}: on_signal() must mask INT TERM HUP and set +e"
    )
    assert not re.search(r"\btrap\s+-\s+.*\b(INT|TERM|HUP)\b", on_sig_body), (
        f"{path}: on_signal() must not unmask signals"
    )

    diag_fns = ("die", "die_usage", "warn") if is_ci else ("fail",)
    for fn in diag_fns:
        body = extract_func_body(lines, fn)
        assert body is not None, f"{path}: {fn}() not found"
        assert ">&2 || true" in body, f"{path}: {fn}() must guard >&2 with || true"
PY

# 16.1 Positive controls on Bash >= 5.3:
#      (a) unhardened script + procsub under 2>&- leaks /proc/self/fd/2 open
#      (b) unhardened bare `break` in /proc/self/fdinfo/2 loop is hijacked by BASH_FUNC_break%%
if (( BASH_VERSINFO[0] > 5 || (BASH_VERSINFO[0] == 5 && BASH_VERSINFO[1] >= 3) )); then
  local unhardened_fd2="$FX_DIR/unhardened-fd2.sh"
  cat > "$unhardened_fd2" <<EOF
#!${REAL_BASH}
while IFS= read -r _fn; do :; done < <(compgen -A function || true)
wait "\$!" 2>/dev/null || true
"${REAL_PYTHON3}" -I -B -c '
import fcntl, os
fcntl.fcntl(2, fcntl.F_GETFD)
print("FD2_LEAKED_AS:" + os.readlink("/proc/self/fd/2"))
'
EOF
  chmod 0755 -- "$unhardened_fd2"
  run_adv 2 10 "$FX_DIR" "$out_f" "$err_f" "PATH=/usr/bin:/bin" -- "$REAL_BASH" -- "$unhardened_fd2"
  (( LAST_RC == 0 )) || fail "16.1 unhardened 2>&- positive control expected FD 2 leak (rc=$LAST_RC)"
  grep -Fq "FD2_LEAKED_AS:" "$out_f" || fail "16.1 expected FD2_LEAKED_AS in positive control"
fi

local break_probe="$FX_DIR/unhardened-break.sh"
local break_hit="$FX_DIR/break-hijack.hit"
cat > "$break_probe" <<'EOF'
#!/usr/bin/env bash
POSIXLY_CORRECT=1
unset -f -- unset builtin command compgen read set true : shopt export exec 2>/dev/null || :
set +o posix +o errexit +o nounset +o pipefail
while IFS=$' \t' builtin read -r a b c; do
  if [[ "$a" == "flags:" ]]; then
    break
  fi
done < /proc/self/fdinfo/2
EOF
chmod 0755 -- "$break_probe"
rm -f -- "$break_hit"
run_adv none 10 "$FX_DIR" "$out_f" "$err_f" \
  "PATH=/usr/bin:/bin" \
  "BASH_FUNC_break%%=() { ${REAL_PRINTF} 'BREAK_HIJACKED\n' >> '${break_hit}'; }" \
  -- "$REAL_BASH" -- "$break_probe"
[[ -s "$break_hit" ]] || fail "16.1 positive control expected bare break to be hijacked by BASH_FUNC_break%%"

# Hardened scripts under BASH_FUNC_break%% with open FD-2 and closed FD-2 (2>&-): zero hijacks!
local break_close
for break_close in none 2; do
  rm -f -- "$break_hit"
  run_adv "$break_close" 15 "$FX_DIR" "$out_f" "$err_f" \
    "HOME=$empty_home" "PATH=$FX_BIN" \
    "BASH_FUNC_break%%=() { ${REAL_PRINTF} 'BREAK_HIJACKED\n' >> '${break_hit}'; }" \
    -- "$REAL_BASH" -- "$CI_LOCAL" --help
  (( LAST_RC == 0 )) || fail "16.1 hardened ci-local.sh --help (close=$break_close) expected rc=0, got $LAST_RC"
  [[ ! -s "$break_hit" ]] || fail "16.1 hardened ci-local.sh hijacked by BASH_FUNC_break%% (close=$break_close)"
  grep -Fq "Usage: scripts/ci-local.sh" "$out_f" || fail "16.1 ci-local.sh missing Usage (close=$break_close)"

  rm -f -- "$break_hit"
  run_adv "$break_close" 15 "$FX_DIR" "$out_f" "$err_f" \
    "HOME=$missing_home" "PATH=$FX_BIN" "_OMATAINER_CI_TEST_ACTIVE=1" \
    "BASH_FUNC_break%%=() { ${REAL_PRINTF} 'BREAK_HIJACKED\n' >> '${break_hit}'; }" \
    -- "$REAL_BASH" -- "$test_script"
  (( LAST_RC == 1 )) || fail "16.1 hardened test-ci-local.sh (close=$break_close) expected rc=1, got $LAST_RC"
  [[ ! -s "$break_hit" ]] || fail "16.1 hardened test-ci-local.sh hijacked by BASH_FUNC_break%% (close=$break_close)"
  if [[ "$break_close" == "none" ]]; then
    grep -Fq "Refusing nested recursive invocation of scripts/test-ci-local.sh" "$err_f" \
      || fail "16.1 test-ci-local.sh unexpected err: $(cat -- "$err_f")"
  fi
done

# 16.2 True EBADF + failed os.readlink('/proc/self/fd/2') + clean FDs 3..1023
#      verified in direct #!python3 probes (zero intermediate bash layer):
#      (a) --help direct #!python3 cat probe under 2>&- + BASH_XTRACEFD=1|2
#      (b) full run post-bootstrap_paths_py via direct #!python3 cargo stub +
#          scripts/test-release-scripts.py under 2>&- + SHELLOPTS=errexit +
#          BASHOPTS=varredir_close:bash_source_fullpath + BASH_XTRACEFD=1|2
local cat_py_bin="$FX_DIR/cat-py-fd2-bin"
local cat_py_ran="$FX_DIR/cat-py-fd2.ran"
mkdir -p -m 700 -- "$cat_py_bin"
cat > "$cat_py_bin/cat" <<EOF
#!${REAL_PYTHON3}
import fcntl, os, sys
try:
    fcntl.fcntl(2, fcntl.F_GETFD)
    sys.exit(92)
except OSError:
    pass
try:
    os.readlink("/proc/self/fd/2")
    sys.exit(94)
except OSError:
    pass
for fd in range(3, 1024):
    try:
        fcntl.fcntl(fd, fcntl.F_GETFD)
        sys.exit(93)
    except OSError:
        pass
with open("${cat_py_ran}", "wb"):
    pass
os.execv("${REAL_CAT}", ["${REAL_CAT}"] + sys.argv[1:])
EOF
chmod 0755 -- "$cat_py_bin/cat"

local xfd
for xfd in 1 2; do
  rm -f -- "$cat_py_ran"
  run_adv 2 15 "$FX_DIR" "$out_f" "$err_f" \
    "HOME=$empty_home" \
    "PATH=$cat_py_bin:/usr/bin:/bin" \
    "SHELLOPTS=errexit:nounset:pipefail:allexport:noclobber:noglob" \
    "BASHOPTS=varredir_close:bash_source_fullpath" \
    "BASH_XTRACEFD=$xfd" \
    -- "$REAL_BASH" -- "$CI_LOCAL" --help
  (( LAST_RC != 124 )) || fail "16.2 --help (2>&-, xfd=$xfd) hung!"
  (( LAST_RC == 0 )) || fail "16.2 --help (2>&-, xfd=$xfd) expected rc=0, got $LAST_RC out=$(cat -- "$out_f")"
  [[ -f "$cat_py_ran" ]] || fail "16.2 --help direct #!python3 FD-2 probe did not run (xfd=$xfd)"
  grep -Fq "Usage: scripts/ci-local.sh" "$out_f" || fail "16.2 --help missing Usage (xfd=$xfd)"
done

local cargo_py_bin="$FX_DIR/cargo-py-fd2-bin"
local cargo_py_ran="$FX_DIR/cargo-py-fd2.ran"
local rel_py_ran="$FX_DIR/rel-py-fd2.ran"
cp -a -- "$FX_BIN" "$cargo_py_bin"
rm -f -- "$cargo_py_bin/cargo"
cat > "$cargo_py_bin/cargo" <<EOF
#!${REAL_PYTHON3}
import fcntl, os, sys
a1 = sys.argv[1] if len(sys.argv) > 1 else ""
a2 = sys.argv[2] if len(sys.argv) > 2 else ""
# ci-local.sh intentionally passes >/dev/null 2>&1 only on fmt/clippy --version probes;
# every real cargo invocation (and cargo --version) must inherit truly closed FD 2.
if a2 != "--version":
    try:
        fcntl.fcntl(2, fcntl.F_GETFD)
        sys.exit(92)
    except OSError:
        pass
    try:
        os.readlink("/proc/self/fd/2")
        sys.exit(94)
    except OSError:
        pass
for fd in range(3, 1024):
    try:
        fcntl.fcntl(fd, fcntl.F_GETFD)
        sys.exit(93)
    except OSError:
        pass
if a1 == "build":
    with open("${cargo_py_ran}", "wb"):
        pass
if a1 == "--version":
    print("cargo 1.90.0-pyprobe")
elif a1 == "fmt" and a2 == "--version":
    print("rustfmt 1.90.0-pyprobe")
elif a1 == "clippy" and a2 == "--version":
    print("clippy 0.1.90-pyprobe")
sys.exit(0)
EOF
chmod 0755 -- "$cargo_py_bin/cargo"

cat > "$FX_REPO/scripts/test-release-scripts.py" <<EOF
#!/usr/bin/env python3
import fcntl, os, sys
if sys.stderr is not None:
    sys.exit(91)
try:
    fcntl.fcntl(2, fcntl.F_GETFD)
    sys.exit(92)
except OSError:
    pass
try:
    os.readlink("/proc/self/fd/2")
    sys.exit(94)
except OSError:
    pass
for fd in range(3, 1024):
    try:
        fcntl.fcntl(fd, fcntl.F_GETFD)
        sys.exit(93)
    except OSError:
        pass
with open("${rel_py_ran}", "wb"):
    pass
print("SEC16_FD2_EBADF_OK")
EOF
chmod 0755 -- "$FX_REPO/scripts/test-release-scripts.py"
init_git_fixture "$FX_REPO"

for xfd in 1 2; do
  rm -f -- "$cargo_py_ran" "$rel_py_ran"
  run_adv 2 30 "$FX_REPO" "$out_f" "$err_f" \
    "HOME=$FX_HOME" \
    "PATH=$cargo_py_bin" \
    "TMPDIR=$FX_TMP" \
    "FLEET_CI_REPO_DIR=$FX_REPO" \
    "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
    "SHELLOPTS=errexit:nounset:pipefail:allexport:noclobber:noglob" \
    "BASHOPTS=varredir_close:bash_source_fullpath" \
    "BASH_XTRACEFD=$xfd" \
    -- "$REAL_BASH" -- "$CI_LOCAL"
  (( LAST_RC != 124 )) || fail "16.2 full run (2>&-, xfd=$xfd) hung!"
  (( LAST_RC == 0 )) || fail "16.2 full run (2>&-, xfd=$xfd) expected rc=0, got $LAST_RC out=$(cat -- "$out_f")"
  [[ -f "$cargo_py_ran" ]] || fail "16.2 direct #!python3 cargo FD-2 probe did not run (xfd=$xfd)"
  [[ -f "$rel_py_ran" ]] || fail "16.2 Stage 9 python3 FD-2 probe did not run (xfd=$xfd)"
  grep -Fq "SEC16_FD2_EBADF_OK" "$out_f" || fail "16.2 missing SEC16_FD2_EBADF_OK (xfd=$xfd)"
  grep -Fq "ALL STAGES PASSED" "$out_f" || fail "16.2 missing ALL STAGES PASSED (xfd=$xfd)"
  assert_no_scratch_leaks "16.2 full run (2>&-, xfd=$xfd)" 1 "$FX_TMP" "$FX_HOME" "$out_f"
done

# 16.3 Closed FD 2 (2>&-) + SHELLOPTS=errexit exit-code preservation:
#      die_usage -> 2, die -> 1, failing bootstrap_paths_py -> 1 (NOT 120!),
#      warn (--skip-gitleaks) -> 0, smuggling -> 1 on ci-local.sh and test-ci-local.sh,
#      and fail() -> 1 on test-ci-local.sh (with missing-HOME anti-recursion fuse)
run_adv 2 15 "$FX_REPO" "$out_f" "$err_f" \
  "HOME=$empty_home" "PATH=$FX_BIN" "SHELLOPTS=errexit" \
  -- "$REAL_BASH" -- "$CI_LOCAL" --bogus-flag
(( LAST_RC == 2 )) || fail "16.3 2>&- --bogus-flag expected die_usage rc=2, got $LAST_RC"

run_adv 2 15 "$FX_REPO" "$out_f" "$err_f" \
  "HOME=$empty_home" "PATH=$FX_BIN" "SHELLOPTS=errexit" \
  -- "$REAL_BASH" -- "$CI_LOCAL" --strict --skip-gitleaks
(( LAST_RC == 1 )) || fail "16.3 2>&- --strict --skip-gitleaks expected die rc=1, got $LAST_RC"

run_adv 2 15 "$FX_REPO" "$out_f" "$err_f" \
  "HOME=/" "PATH=$FX_BIN" "TMPDIR=$FX_TMP" \
  "FLEET_CI_REPO_DIR=$FX_REPO" "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
  "SHELLOPTS=errexit" \
  -- "$REAL_BASH" -- "$CI_LOCAL"
(( LAST_RC == 1 )) || fail "16.3 2>&- failing bootstrap_paths_py expected rc=1 (not CPython 120!), got $LAST_RC"

run_adv 2 30 "$FX_REPO" "$out_f" "$err_f" \
  "HOME=$FX_HOME" "PATH=$FX_BIN" "TMPDIR=$FX_TMP" \
  "FLEET_CI_REPO_DIR=$FX_REPO" "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
  "SHELLOPTS=errexit" \
  -- "$REAL_BASH" -- "$CI_LOCAL" --skip-gitleaks
(( LAST_RC == 0 )) || fail "16.3 2>&- --skip-gitleaks warn() under SHELLOPTS=errexit expected rc=0, got $LAST_RC out=$(cat -- "$out_f")"
grep -Fq "ALL STAGES PASSED" "$out_f" || fail "16.3 2>&- --skip-gitleaks missing ALL STAGES PASSED"
assert_no_scratch_leaks "16.3 2>&- --skip-gitleaks" 1 "$FX_TMP" "$FX_HOME" "$out_f"

run_adv 2 15 "$FX_REPO" "$out_f" "$err_f" \
  "HOME=$empty_home" "PATH=$FX_BIN" "SHELLOPTS=errexit" \
  "POSIXLY_CORRECT=1" "BASH_FUNC_my-cmd%%=() { exit 0; }" \
  -- "$REAL_BASH" -- "$CI_LOCAL"
(( LAST_RC == 1 )) || fail "16.3 2>&- ci-local.sh smuggling expected rc=1, got $LAST_RC"

# Fork-bomb-safe self-probes of scripts/test-ci-local.sh (HOME=$missing_home fuse, TMPDIR unset)
run_adv 2 15 "$FX_DIR" "$out_f" "$err_f" \
  "HOME=$missing_home" "PATH=$FX_BIN" "SHELLOPTS=errexit" "_OMATAINER_CI_TEST_ACTIVE=1" \
  "POSIXLY_CORRECT=1" "BASH_FUNC_my-cmd%%=() { exit 0; }" \
  -- "$REAL_BASH" -- "$test_script"
(( LAST_RC != 124 )) || fail "16.3 2>&- test-ci-local.sh smuggling hung!"
(( LAST_RC == 1 )) || fail "16.3 2>&- test-ci-local.sh smuggling expected rc=1, got $LAST_RC"

# Keep _OMATAINER_CI_TEST_ACTIVE unset here so test-ci-local.sh genuinely reaches missing-HOME fail()
# (paired with an open-stderr positive control proving the exact failure path).
run_adv none 15 "$FX_DIR" "$out_f" "$err_f" \
  "HOME=$missing_home" "PATH=$FX_BIN" "SHELLOPTS=errexit" \
  -- "$REAL_BASH" -- "$test_script"
(( LAST_RC != 124 )) || fail "16.3 open-stderr test-ci-local.sh missing-HOME fail() hung!"
(( LAST_RC == 1 )) || fail "16.3 open-stderr test-ci-local.sh missing-HOME fail() expected rc=1, got $LAST_RC"
grep -Fq "FAIL: HOME must be a non-symlink directory" "$err_f" \
  || fail "16.3 open-stderr test-ci-local.sh missing-HOME unexpected err: $(cat -- "$err_f")"

run_adv 2 15 "$FX_DIR" "$out_f" "$err_f" \
  "HOME=$missing_home" "PATH=$FX_BIN" "SHELLOPTS=errexit" \
  -- "$REAL_BASH" -- "$test_script"
(( LAST_RC != 124 )) || fail "16.3 2>&- test-ci-local.sh missing-HOME fail() hung!"
(( LAST_RC == 1 )) || fail "16.3 2>&- test-ci-local.sh missing-HOME fail() expected rc=1, got $LAST_RC"

# 16.4 Closed stdout (1>&-) + BASH_XTRACEFD=1|2 + varredir_close:bash_source_fullpath + SHELLOPTS=errexit
#      stderr diagnostic survival on BOTH ci-local.sh and test-ci-local.sh
for xfd in 1 2; do
  run_adv 1 15 "$FX_REPO" "$out_f" "$err_f" \
    "HOME=$empty_home" "PATH=$FX_BIN" \
    "SHELLOPTS=errexit:allexport:noclobber:noglob" \
    "BASHOPTS=varredir_close:bash_source_fullpath" \
    "BASH_XTRACEFD=$xfd" \
    -- "$REAL_BASH" -- "$CI_LOCAL" --strict --skip-gitleaks
  (( LAST_RC == 1 )) || fail "16.4 1>&- ci-local.sh conflict (xfd=$xfd) expected rc=1, got $LAST_RC"
  grep -Fq "ERROR [ci-local]: Refusing --skip-gitleaks" "$err_f" \
    || fail "16.4 1>&- ci-local.sh conflict (xfd=$xfd) lost stderr: $(cat -- "$err_f")"

  run_adv 1 15 "$FX_DIR" "$out_f" "$err_f" \
    "HOME=$missing_home" "PATH=$FX_BIN" "_OMATAINER_CI_TEST_ACTIVE=1" \
    "SHELLOPTS=errexit:allexport:noclobber:noglob" \
    "BASHOPTS=varredir_close:bash_source_fullpath" \
    "BASH_XTRACEFD=$xfd" \
    "POSIXLY_CORRECT=1" "BASH_FUNC_my-cmd%%=() { exit 0; }" \
    -- "$REAL_BASH" -- "$test_script"
  (( LAST_RC != 124 )) || fail "16.4 1>&- test-ci-local.sh smuggling (xfd=$xfd) hung!"
  (( LAST_RC == 1 )) || fail "16.4 1>&- test-ci-local.sh smuggling (xfd=$xfd) expected rc=1, got $LAST_RC"
  grep -Fq "ERROR [test-ci-local]: refusing residual BASH_FUNC_* environment variable: BASH_FUNC_my-cmd%%" "$err_f" \
    || fail "16.4 1>&- test-ci-local.sh smuggling (xfd=$xfd) lost stderr: $(cat -- "$err_f")"
done

pass "3fed0a7 structural audit, BASH_FUNC_break%% closure, Bash 5.3 2>&- EBADF + exit-code preservation (no CPython 120), and 1>&- stderr survival"
}

# 17. Timeout-guarded pure-Bash resolve_nonshim / _init_readlink_bin / ${GIT_BIN%/*} PATH prepend
#     & /usr/bin/env fallback across all required tools (nonexec, dir, 0755 FIFO, mise/asdf/vp, shimdir)
group_17() {
make_fixture_case "sec17-resolve-nonshim" 1 1 1

local out_f="$FX_DIR/g17.out"
local err_f="$FX_DIR/g17.err"
local active_repo="${_OMATAINER_CI_ACTIVE_REPO:-$ROOT}"
local empty_home="$FX_DIR/empty-home"
local shim_real="$FX_DIR/fake-shim-real"
local shim_hits="$FX_DIR/shim-link.hits"
local env_silent="$FX_DIR/env-silent"
local env_hits="$FX_DIR/env-decoy.hits"
mkdir -p -m 700 -- "$empty_home" "$shim_real" "$env_silent"

local sname
for sname in mise asdf vp; do
  cat > "$shim_real/$sname" <<EOF
#!${REAL_BASH}
"${REAL_PRINTF}" 'SEC17_SHIM_HIT:%s:%s\n' "$sname" "\$0" >> "$shim_hits"
exit 98
EOF
  chmod 0755 -- "$shim_real/$sname"
done
rm -f -- "$shim_hits" "$env_hits"

make_17_decoy() {
  local dir="$1" tool="$2" kind="$3" real_src="${4:-}"
  rm -rf -- "$dir"
  mkdir -p -m 700 -- "$dir"
  local dst="$dir/$tool"
  case "$kind" in
    nonexec)
      printf '#!%s\nexit 97\n' "$REAL_BASH" > "$dst"
      chmod 0644 -- "$dst"
      ;;
    dir)
      mkdir -p -m 755 -- "$dst"
      ;;
    fifo)
      "$REAL_MKFIFO" -m 0755 "$dst"
      ;;
    mise|asdf|vp)
      ln -s "$shim_real/$kind" "$dst"
      ;;
    shimdir)
      ln -s "$real_src" "$dst"
      ;;
  esac
}

# 17.1 Decoy-only rejection across all 13 required tools (zero hangs, zero shim hits, zero scratch leaks)
local t_spec t_name t_err base_no_t real_t kind d_dir
for t_spec in \
  "python3|Required non-shim tool not found on PATH: python3" \
  "find|Required tool not found on PATH: find" \
  "mktemp|Required tool not found on PATH: mktemp" \
  "dirname|Required tool not found on PATH: dirname" \
  "bash|Required tool not found on PATH: bash" \
  "git|Repository contains .git but git is not found on PATH" \
  "gitleaks|gitleaks is required on PATH" \
  "cargo|Required tool not found on PATH: cargo" \
  "cc|Required tool not found on PATH: cc" \
  "pkg-config|Required tool not found on PATH: pkg-config" \
  "sha256sum|Required tool not found on PATH: sha256sum" \
  "tar|Required tool not found on PATH: tar" \
  "gzip|Required tool not found on PATH: gzip"; do
  IFS='|' read -r t_name t_err <<< "$t_spec"
  base_no_t="$FX_DIR/no-${t_name}-bin"
  rm -rf -- "$base_no_t"
  cp -a -- "$FX_BIN" "$base_no_t"
  rm -f -- "$base_no_t/$t_name"
  real_t="$("$REAL_READLINK" -f -- "$FX_BIN/$t_name")"

  for kind in nonexec dir fifo mise asdf vp shimdir; do
    if [[ "$kind" == "shimdir" ]]; then
      d_dir="$FX_DIR/only-${t_name}-shim/mise/shims"
    else
      d_dir="$FX_DIR/only-${t_name}-${kind}"
    fi
    make_17_decoy "$d_dir" "$t_name" "$kind" "$real_t"

    run_adv none 15 "$FX_REPO" "$out_f" "$err_f" \
      "HOME=$FX_HOME" \
      "PATH=$d_dir:$base_no_t" \
      "TMPDIR=$FX_TMP" \
      "FLEET_CI_REPO_DIR=$FX_REPO" \
      "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
      -- "$REAL_BASH" -- "$CI_LOCAL"
    (( LAST_RC != 124 )) || fail "17.1 $t_name ($kind) hung (rc=124)!"
    (( LAST_RC == 1 )) || fail "17.1 $t_name ($kind) expected rc=1, got $LAST_RC err=$(cat -- "$err_f")"
    [[ ! -s "$shim_hits" ]] || fail "17.1 $t_name ($kind) executed shim decoy: $(cat -- "$shim_hits")"
    grep -Fq "$t_err" "$err_f" || fail "17.1 $t_name ($kind) unexpected err: $(cat -- "$err_f")"
    assert_no_scratch_leaks "17.1 $t_name ($kind)" 0 "$FX_TMP" "$FX_HOME" "$out_f"
  done
done

# 17.2 Batched leading decoys in NON-SHIM-NAMED dirs placed AHEAD of real $FX_BIN
#      covering all 13 required tools + stat, readlink, env:
#      proves resolve_nonshim skip, STAT_BIN adopted-TMPDIR preservation, and
#      PATH="${GIT_BIN%/*}${PATH:+:$PATH}" prepend around `gitleaks git`
local lead_fifo="$FX_DIR/lead-fifo-nonshim"
local lead_nonexec="$FX_DIR/lead-nonexec-nonshim"
local lead_dir="$FX_DIR/lead-dir-nonshim"
local lead_mise="$FX_DIR/lead-mise-nonshim"
local lead_asdf="$FX_DIR/lead-asdf-nonshim"
local lead_vp="$FX_DIR/lead-vp-nonshim"
mkdir -p -m 700 -- "$lead_fifo" "$lead_nonexec" "$lead_dir" "$lead_mise" "$lead_asdf" "$lead_vp"
local lt
for lt in python3 gitleaks git find mktemp dirname bash stat readlink env cargo cc pkg-config sha256sum tar gzip; do
  "$REAL_MKFIFO" -m 0755 "$lead_fifo/$lt"
  printf '#!%s\nexit 97\n' "$REAL_BASH" > "$lead_nonexec/$lt"
  chmod 0644 -- "$lead_nonexec/$lt"
  mkdir -p -m 755 -- "$lead_dir/$lt"
  ln -s "$shim_real/mise" "$lead_mise/$lt"
  ln -s "$shim_real/asdf" "$lead_asdf/$lt"
  ln -s "$shim_real/vp" "$lead_vp/$lt"
done
local lead_prefix="${lead_fifo}:${lead_nonexec}:${lead_dir}:${lead_mise}:${lead_asdf}:${lead_vp}"

run_adv none 30 "$FX_REPO" "$out_f" "$err_f" \
  "HOME=$FX_HOME" \
  "PATH=${lead_prefix}:${FX_BIN}" \
  "TMPDIR=$FX_TMP" \
  "FLEET_CI_REPO_DIR=$FX_REPO" \
  "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
  -- "$REAL_BASH" -- "$CI_LOCAL"
(( LAST_RC != 124 )) || fail "17.2 clean batched leading decoys hung (rc=124)!"
(( LAST_RC == 0 )) || fail "17.2 clean batched leading decoys failed (rc=$LAST_RC) out=$(cat -- "$out_f") err=$(cat -- "$err_f")"
[[ ! -s "$shim_hits" ]] || fail "17.2 clean batched leading decoys hit shim: $(cat -- "$shim_hits")"
grep -Fq "ALL STAGES PASSED" "$out_f" || fail "17.2 missing ALL STAGES PASSED"
grep -Fq "no leaks found" "$err_f" || fail "17.2 missing gitleaks stderr"
grep -Fq "tmpdir=${FX_TMP}/omatainer-work." "$out_f" \
  || fail "17.2 expected adopted TMPDIR (proving STAT_BIN skipped leading stat decoys): $(cat -- "$out_f")"
[[ ! -e "$FX_HOME/.cache" ]] || fail "17.2 STAT_BIN failed to skip leading stat decoys and created HOME/.cache"
assert_no_scratch_leaks "17.2 clean batched leading decoys" 1 "$FX_TMP" "$FX_HOME" "$out_f"

# Dirty committed fixture under batched leading non-shim decoys proves gitleaks git invokes real GIT_BIN
local dirty_repo="$FX_DIR/dirty-repo"
populate_stub_repo "$dirty_repo"
printf '%s\n' "$SYNTH_LINE" > "$dirty_repo/src/committed_secret.rs"
init_git_fixture "$dirty_repo"

run_adv none 30 "$dirty_repo" "$out_f" "$err_f" \
  "HOME=$FX_HOME" \
  "PATH=${lead_prefix}:${FX_BIN}" \
  "TMPDIR=$FX_TMP" \
  "FLEET_CI_REPO_DIR=$dirty_repo" \
  "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
  -- "$REAL_BASH" -- "$CI_LOCAL"
(( LAST_RC != 124 )) || fail "17.2 dirty batched leading decoys hung (rc=124)!"
(( LAST_RC == 1 )) || fail "17.2 dirty batched leading decoys expected rc=1, got $LAST_RC"
[[ ! -s "$shim_hits" ]] || fail "17.2 dirty batched leading decoys hit shim: $(cat -- "$shim_hits")"
grep -Fq "leaks found" "$err_f" || fail "17.2 dirty batched leading decoys missing leaks found: $(cat -- "$err_f")"
assert_no_scratch_leaks "17.2 dirty batched leading decoys" 1 "$FX_TMP" "$FX_HOME" "$out_f"

# 17.3 /usr/bin/env fallback beats missing/nonexec/FIFO/dir/mise/silent-0 env decoys under smuggling
local no_env="$FX_DIR/no-env-bin"
cp -a -- "$FX_BIN" "$no_env"
rm -f -- "$no_env/env"
cat > "$env_silent/env" <<EOF
#!${REAL_BASH}
"${REAL_PRINTF}" 'SEC17_ENV_SILENT_HIT\n' >> "$env_hits"
exit 0
EOF
chmod 0755 -- "$env_silent/env"

local e_case e_lbl e_path
for e_case in \
  "no_env|$no_env" \
  "nonexec|$lead_nonexec:$no_env" \
  "fifo|$lead_fifo:$no_env" \
  "dir|$lead_dir:$no_env" \
  "mise|$lead_mise:$no_env" \
  "silent|$env_silent:$no_env"; do
  e_lbl="${e_case%%|*}"
  e_path="${e_case#*|}"
  run_adv none 15 "$FX_REPO" "$out_f" "$err_f" \
    "HOME=$empty_home" \
    "PATH=$e_path" \
    "POSIXLY_CORRECT=1" \
    "BASH_FUNC_my-cmd%%=() { exit 0; }" \
    -- "$REAL_BASH" -- "$CI_LOCAL" --help
  (( LAST_RC != 124 )) || fail "17.3 env=$e_lbl hung (rc=124)!"
  (( LAST_RC == 1 )) || fail "17.3 env=$e_lbl expected rc=1, got $LAST_RC"
  [[ ! -s "$env_hits" && ! -s "$shim_hits" ]] || fail "17.3 env=$e_lbl executed env/shim decoy!"
  grep -Fq "refusing residual BASH_FUNC_* environment variable: BASH_FUNC_my-cmd%%" "$err_f" \
    || fail "17.3 env=$e_lbl unexpected err: $(cat -- "$err_f")"
done

pass "timeout-guarded resolve_nonshim, STAT_BIN skip, \${GIT_BIN%/*} PATH prepend, and /usr/bin/env decoy rejection"
}

# 18. lstat('/sym/.') & /sym/./ symlink rejection, Bash 5.3 bash_source_fullpath $0 spoof guard,
#     CLIPPY_*/XDG_* scrub + CARGO*/RUST* allowlist, and internal-var caller-sentinel preservation
group_18() {
make_fixture_case "sec18-sym-sentinel" 1 1 1

local out_f="$FX_DIR/g18.out"
local err_f="$FX_DIR/g18.err"
local active_repo="${_OMATAINER_CI_ACTIVE_REPO:-$ROOT}"
local test_script="$ROOT/scripts/test-ci-local.sh"
local real_target="$FX_DIR/sym-target-real"
local sym_dir="$FX_DIR/sym-link"
local sym_repo="$FX_DIR/sym-repo"
local bsf_dir="$FX_DIR/bsf"
local missing_home="$FX_DIR/nonexistent-home"
mkdir -p -m 700 -- "$real_target" "$bsf_dir"
ln -s "$real_target" "$sym_dir"
ln -s "$FX_REPO" "$sym_repo"

# 18.1 lstat('/sym/.') & /sym/./ across TMPDIR, HOME (set & unset TMPDIR), and FLEET_CI_REPO_DIR
local bad_tmp bad_home bad_repo
for bad_tmp in "$sym_dir/." "$sym_dir/./"; do
  run_adv none 15 "$FX_REPO" "$out_f" "$err_f" \
    "HOME=$FX_HOME" "PATH=$FX_BIN" "TMPDIR=$bad_tmp" \
    "FLEET_CI_REPO_DIR=$FX_REPO" "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
    -- "$REAL_BASH" -- "$CI_LOCAL"
  (( LAST_RC == 1 )) || fail "18.1 TMPDIR='$bad_tmp' expected rc=1, got $LAST_RC"
  grep -Fq "refusing '.' component in TMPDIR" "$err_f" \
    || fail "18.1 TMPDIR='$bad_tmp' unexpected err: $(cat -- "$err_f")"
done

for bad_home in "$sym_dir/." "$sym_dir/./"; do
  run_adv none 15 "$FX_REPO" "$out_f" "$err_f" \
    "HOME=$bad_home" "PATH=$FX_BIN" \
    "FLEET_CI_REPO_DIR=$FX_REPO" "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
    -- "$REAL_BASH" -- "$CI_LOCAL"
  (( LAST_RC == 1 )) || fail "18.1 unset-TMPDIR HOME='$bad_home' expected rc=1, got $LAST_RC"
  grep -Fq "refusing '.' component in HOME" "$err_f" \
    || fail "18.1 unset-TMPDIR HOME='$bad_home' unexpected err: $(cat -- "$err_f")"

  run_adv none 15 "$FX_REPO" "$out_f" "$err_f" \
    "HOME=$bad_home" "PATH=$FX_BIN" "TMPDIR=$FX_TMP" \
    "FLEET_CI_REPO_DIR=$FX_REPO" "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
    -- "$REAL_BASH" -- "$CI_LOCAL"
  (( LAST_RC == 1 )) || fail "18.1 set-TMPDIR HOME='$bad_home' expected rc=1, got $LAST_RC"
  grep -Fq "refusing '.' component in HOME" "$err_f" \
    || fail "18.1 set-TMPDIR HOME='$bad_home' unexpected err: $(cat -- "$err_f")"
done

for bad_repo in "$sym_repo" "$sym_repo/." "$sym_repo/./" "./sym-repo/."; do
  run_adv none 15 "$FX_DIR" "$out_f" "$err_f" \
    "HOME=$FX_HOME" "PATH=$FX_BIN" "TMPDIR=$FX_TMP" \
    "FLEET_CI_REPO_DIR=$bad_repo" "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
    -- "$REAL_BASH" -- "$CI_LOCAL"
  (( LAST_RC == 1 )) || fail "18.1 FLEET_CI_REPO_DIR='$bad_repo' expected rc=1, got $LAST_RC"
  grep -Eq "refusing (symlink|'\.' component in) repository directory" "$err_f" \
    || fail "18.1 FLEET_CI_REPO_DIR='$bad_repo' unexpected err: $(cat -- "$err_f")"
done

# Trailing-slash recursion guard normalization (_OMATAINER_CI_ACTIVE_REPO="$FX_REPO/")
run_adv none 15 "$FX_REPO" "$out_f" "$err_f" \
  "HOME=$FX_HOME" "PATH=$FX_BIN" "TMPDIR=$FX_TMP" \
  "FLEET_CI_REPO_DIR=$FX_REPO" "_OMATAINER_CI_ACTIVE_REPO=${FX_REPO}/" \
  -- "$REAL_BASH" -- "$CI_LOCAL"
(( LAST_RC == 1 )) || fail "18.1 trailing-slash recursion guard expected rc=1, got $LAST_RC"
grep -Fq "Refusing nested recursive invocation" "$err_f" \
  || fail "18.1 trailing-slash recursion guard unexpected err: $(cat -- "$err_f")"

[[ -z "$(ls -A "$real_target")" ]] \
  || fail "18.1 symlink rejections mutated symlink target: $(ls -A "$real_target")"

# 18.2 Bash 5.3 BASHOPTS=bash_source_fullpath positive control + $0 guard on ci-local.sh AND test-ci-local.sh
if (( BASH_VERSINFO[0] > 5 || (BASH_VERSINFO[0] == 5 && BASH_VERSINFO[1] >= 3) )); then
  local bsf_probe="$bsf_dir/real-bsf-probe.sh"
  cat > "$bsf_probe" <<'EOF'
#!/usr/bin/env bash
printf 'BS=%s\nARG0=%s\n' "${BASH_SOURCE[0]}" "$0"
EOF
  chmod 0755 -- "$bsf_probe"
  ln -s "$bsf_probe" "$bsf_dir/sym-bsf-probe.sh"
  run_adv none 10 "$bsf_dir" "$out_f" "$err_f" \
    "PATH=/usr/bin:/bin" "BASHOPTS=bash_source_fullpath" \
    -- "$REAL_BASH" -- "$bsf_dir/sym-bsf-probe.sh"
  (( LAST_RC == 0 )) || fail "18.2 Bash 5.3 bash_source_fullpath positive control failed (rc=$LAST_RC)"
  grep -Fq "BS=$bsf_probe" "$out_f" || fail "18.2 expected BASH_SOURCE[0] pre-dereferenced"
  grep -Fq "ARG0=$bsf_dir/sym-bsf-probe.sh" "$out_f" || fail "18.2 expected \$0 un-dereferenced"
fi

ln -s "$CI_LOCAL" "$bsf_dir/sym-ci-local.sh"
ln -s "$test_script" "$bsf_dir/sym-test-ci-local.sh"
ln -s "$ROOT/scripts" "$bsf_dir/sym-scripts"
local bad_inv
for bad_inv in \
  "$bsf_dir/sym-ci-local.sh" \
  "$bsf_dir/sym-scripts/ci-local.sh" \
  "$bsf_dir/sym-scripts/./ci-local.sh" \
  "./sym-scripts/./ci-local.sh" \
  "././sym-scripts/ci-local.sh"; do
  run_adv none 15 "$bsf_dir" "$out_f" "$err_f" \
    "HOME=$FX_HOME" "PATH=$FX_BIN" "TMPDIR=$FX_TMP" \
    "FLEET_CI_REPO_DIR=$FX_REPO" "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
    "BASHOPTS=bash_source_fullpath" \
    -- "$REAL_BASH" -- "$bad_inv"
  (( LAST_RC == 1 )) || fail "18.2 ci-local.sh $bad_inv under bash_source_fullpath expected rc=1, got $LAST_RC"
  grep -Eiq "Refusing missing or symlinked|refusing symlink|refusing '\.' component" "$err_f" \
    || fail "18.2 ci-local.sh $bad_inv unexpected err: $(cat -- "$err_f")"
done

# Valid relative ./scripts/ci-local.sh under bash_source_fullpath passes cleanly
run_adv none 30 "$ROOT" "$out_f" "$err_f" \
  "HOME=$FX_HOME" "PATH=$FX_BIN" "TMPDIR=$FX_TMP" \
  "FLEET_CI_REPO_DIR=$FX_REPO" "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
  "BASHOPTS=bash_source_fullpath" \
  -- "$REAL_BASH" -- ./scripts/ci-local.sh
(( LAST_RC == 0 )) || fail "18.2 valid relative ./scripts/ci-local.sh under bash_source_fullpath failed (rc=$LAST_RC) err=$(cat -- "$err_f")"
grep -Fq "ALL STAGES PASSED" "$out_f" || fail "18.2 relative invocation missing ALL STAGES PASSED"
assert_no_scratch_leaks "18.2 relative bash_source_fullpath" 1 "$FX_TMP" "$FX_HOME" "$out_f"

# Fork-bomb-safe $0 symlink & symlink-parent spoof tests on scripts/test-ci-local.sh
for bad_inv in \
  "$bsf_dir/sym-test-ci-local.sh" \
  "$bsf_dir/sym-scripts/test-ci-local.sh" \
  "$bsf_dir/sym-scripts/./test-ci-local.sh" \
  "./sym-scripts/./test-ci-local.sh" \
  "././sym-scripts/test-ci-local.sh"; do
  run_adv none 15 "$bsf_dir" "$out_f" "$err_f" \
    "HOME=$missing_home" "PATH=$FX_BIN" "_OMATAINER_CI_TEST_ACTIVE=1" \
    "BASHOPTS=bash_source_fullpath" \
    -- "$REAL_BASH" -- "$bad_inv"
  (( LAST_RC != 124 )) || fail "18.2 test-ci-local.sh $bad_inv hung!"
  (( LAST_RC == 1 )) || fail "18.2 test-ci-local.sh $bad_inv expected rc=1, got $LAST_RC"
  grep -Eiq "missing or symlinked|refusing dot component" "$err_f" \
    || fail "18.2 test-ci-local.sh $bad_inv unexpected err: $(cat -- "$err_f")"
done

# Valid relative ./scripts/test-ci-local.sh under bash_source_fullpath passes _check_non_symlink_parent
# cleanly and hits the double-fused recursion guard (zero fork-bomb).
run_adv none 15 "$ROOT" "$out_f" "$err_f" \
  "HOME=$missing_home" "PATH=$FX_BIN" "_OMATAINER_CI_TEST_ACTIVE=1" \
  "BASHOPTS=bash_source_fullpath" \
  -- "$REAL_BASH" -- ./scripts/test-ci-local.sh
(( LAST_RC != 124 )) || fail "18.2 valid relative ./scripts/test-ci-local.sh hung!"
(( LAST_RC == 1 )) || fail "18.2 valid relative ./scripts/test-ci-local.sh expected recursion-guard rc=1, got $LAST_RC"
grep -Fq "Refusing nested recursive invocation of scripts/test-ci-local.sh" "$err_f" \
  || fail "18.2 valid relative ./scripts/test-ci-local.sh unexpected err: $(cat -- "$err_f")"

# 18.3 CLIPPY_*/XDG_* scrub + allowlisted CARGO*/RUST* preservation + internal-var caller-sentinel preservation
local sent_ci_tmp="$FX_DIR/sent-ci-tmp"
local sent_ci_work="$FX_DIR/sent-ci-work"
local sent_base_tmp="$FX_DIR/sent-base-tmp"
local sent_test_tmp="$FX_DIR/sent-test-tmp"
local cargo_probe_ran="$FX_DIR/sent-cargo.ran"
local stage8_probe_ran="$FX_DIR/sent-stage8.ran"
local stage9_probe_ran="$FX_DIR/sent-stage9.ran"
local sdir
for sdir in "$sent_ci_tmp" "$sent_ci_work" "$sent_base_tmp" "$sent_test_tmp"; do
  mkdir -p -m 700 -- "$sdir"
  printf 'keep\n' > "$sdir/keep.txt"
done

local probe_bin="$FX_DIR/probe-bin"
cp -a -- "$FX_BIN" "$probe_bin"
rm -f -- "$probe_bin/cargo"
cat > "$probe_bin/cargo" <<EOF
#!${REAL_BASH}
set -euo pipefail
"${REAL_PYTHON3}" -I -B - <<'PY'
import os, sys
forbidden = {
    "IFS", "CLIPPY_CONF_DIR", "CLIPPY_DISABLE_DOCS_LINKS",
    "XDG_SESSION_TYPE", "DESKTOP_SESSION",
    "CI_TMPDIR", "CI_WORK", "BASE_TMPDIR", "TEST_TMPDIR",
    "CLEANUP_DONE", "FIND_BIN", "_fleet_ci_fd2_closed",
    "_fleet_ci_fn", "_fleet_ci_env", "_fleet_ci_env_bin",
    "_mk_dir", "_mk_rc", "_mk_canon", "_py_rc", "tool",
    "IN_GIT_REPO", "STRICT",
}
leaked = sorted(k for k in forbidden if k in os.environ)
if leaked:
    sys.stderr.write("CARGO_PROBE_LEAK:" + ",".join(leaked) + "\n")
    sys.exit(1)
if os.environ.get("CARGO_BUILD_JOBS") != "2" or os.environ.get("RUST_TEST_THREADS") != "2" or os.environ.get("RUST_BACKTRACE") != "1":
    sys.stderr.write("CARGO_PROBE_ALLOWLIST_LOST\n")
    sys.exit(1)
PY
: > "${cargo_probe_ran}"
case "\${1:-}" in
  --version) echo "cargo 1.90.0-probe" ;;
  fmt) [[ "\${2:-}" == "--version" ]] && echo "rustfmt 1.90.0-probe"; exit 0 ;;
  clippy) [[ "\${2:-}" == "--version" ]] && echo "clippy 0.1.90-probe"; exit 0 ;;
  *) exit 0 ;;
esac
EOF
chmod 0755 -- "$probe_bin/cargo"

cat > "$FX_REPO/scripts/test-install.sh" <<EOF
#!${REAL_BASH}
set -euo pipefail
for v in CLIPPY_CONF_DIR CLIPPY_DISABLE_DOCS_LINKS XDG_SESSION_TYPE DESKTOP_SESSION \
  CI_TMPDIR CI_WORK BASE_TMPDIR TEST_TMPDIR CLEANUP_DONE FIND_BIN _fleet_ci_fd2_closed \
  _fleet_ci_fn _fleet_ci_env _fleet_ci_env_bin _mk_dir _mk_rc _mk_canon _py_rc tool IN_GIT_REPO STRICT; do
  if [[ -n "\${!v+x}" ]]; then
    printf 'STAGE8_LEAK:%s=%s\n' "\$v" "\${!v}" >&2
    exit 1
  fi
done
[[ "\$IFS" == \$' \t\n' ]] || { echo "STAGE8_BAD_IFS" >&2; exit 1; }
"${REAL_PYTHON3}" -I -B -c 'import os, sys; sys.exit(91 if "IFS" in os.environ else 0)'
[[ "\${CARGO_BUILD_JOBS:-}" == "2" && "\${RUST_TEST_THREADS:-}" == "2" && "\${RUST_BACKTRACE:-}" == "1" ]] || {
  echo "STAGE8_ALLOWLIST_LOST" >&2
  exit 1
}
: > "${stage8_probe_ran}"
EOF
chmod 0755 -- "$FX_REPO/scripts/test-install.sh"

cat > "$FX_REPO/scripts/test-release-scripts.py" <<EOF
#!/usr/bin/env python3
import os, sys
forbidden = {
    "IFS", "CLIPPY_CONF_DIR", "CLIPPY_DISABLE_DOCS_LINKS",
    "XDG_SESSION_TYPE", "DESKTOP_SESSION",
    "CI_TMPDIR", "CI_WORK", "BASE_TMPDIR", "TEST_TMPDIR",
    "CLEANUP_DONE", "FIND_BIN", "_fleet_ci_fd2_closed",
    "_fleet_ci_fn", "_fleet_ci_env", "_fleet_ci_env_bin",
    "_mk_dir", "_mk_rc", "_mk_canon", "_py_rc", "tool",
    "IN_GIT_REPO", "STRICT",
}
leaked = sorted(k for k in forbidden if k in os.environ)
if leaked:
    sys.stderr.write("STAGE9_LEAK:" + ",".join(leaked) + "\n")
    sys.exit(1)
if os.environ.get("CARGO_BUILD_JOBS") != "2" or os.environ.get("RUST_TEST_THREADS") != "2" or os.environ.get("RUST_BACKTRACE") != "1":
    sys.stderr.write("STAGE9_ALLOWLIST_LOST\n")
    sys.exit(1)
with open("${stage9_probe_ran}", "wb"):
    pass
print("SEC18_STAGE9_OK")
EOF
chmod 0755 -- "$FX_REPO/scripts/test-release-scripts.py"
git_clean "$FX_REPO" add -A
git_clean "$FX_REPO" commit -q -m "add sec18 internal-var & clippy probes"

# (a) --help with poisoned internal vars
run_adv none 15 "$FX_REPO" "$out_f" "$err_f" \
  "HOME=$FX_HOME" "PATH=$probe_bin" \
  "IFS=a:e:" \
  "CI_TMPDIR=$sent_ci_tmp" "CI_WORK=$sent_ci_work" "BASE_TMPDIR=$sent_base_tmp" "TEST_TMPDIR=$sent_test_tmp" \
  "CLEANUP_DONE=1" "FIND_BIN=/nonexistent/evil-find" "_fleet_ci_fd2_closed=1" \
  "_fleet_ci_fn=bad_fn" "_fleet_ci_env=bad_env" "_fleet_ci_env_bin=/bad/env" \
  "_mk_dir=$sent_ci_work" "_mk_rc=9" "_mk_canon=$sent_ci_work" "_py_rc=9" "tool=evil" \
  "IN_GIT_REPO=1" "STRICT=1" \
  -- "$REAL_BASH" -- "$CI_LOCAL" --help
(( LAST_RC == 0 )) || fail "18.3 --help with internal vars failed (rc=$LAST_RC)"

# (b) true post-trap failure (TMPDIR=/ fails inside bootstrap_paths_py AFTER trap cleanup EXIT is armed)
run_adv none 15 "$FX_REPO" "$out_f" "$err_f" \
  "HOME=$FX_HOME" "PATH=$probe_bin" "TMPDIR=/" \
  "FLEET_CI_REPO_DIR=$FX_REPO" "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
  "IFS=a:e:" \
  "CI_TMPDIR=$sent_ci_tmp" "CI_WORK=$sent_ci_work" "BASE_TMPDIR=$sent_base_tmp" "TEST_TMPDIR=$sent_test_tmp" \
  "CLEANUP_DONE=1" "FIND_BIN=/nonexistent/evil-find" "_fleet_ci_fd2_closed=1" \
  "_fleet_ci_fn=bad_fn" "_fleet_ci_env=bad_env" "_fleet_ci_env_bin=/bad/env" \
  "_mk_dir=$sent_ci_work" "_mk_rc=9" "_mk_canon=$sent_ci_work" "_py_rc=9" "tool=evil" \
  "IN_GIT_REPO=1" "STRICT=1" \
  -- "$REAL_BASH" -- "$CI_LOCAL"
(( LAST_RC == 1 )) || fail "18.3 post-trap fail (TMPDIR=/) expected rc=1, got $LAST_RC"
grep -Fq "refusing root directory as TMPDIR" "$err_f" \
  || fail "18.3 post-trap fail unexpected err: $(cat -- "$err_f")"

# (c) clean full run (must clean real dirs despite caller CLEANUP_DONE=1 & preserve caller STRICT=0 / sentinels)
rm -f -- "$cargo_probe_ran" "$stage8_probe_ran" "$stage9_probe_ran"
run_adv none 30 "$FX_REPO" "$out_f" "$err_f" \
  "HOME=$FX_HOME" "PATH=$probe_bin" "TMPDIR=$FX_TMP" \
  "FLEET_CI_REPO_DIR=$FX_REPO" "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
  "IFS=a:e:" \
  "CLIPPY_CONF_DIR=/bad/clippy" "CLIPPY_DISABLE_DOCS_LINKS=1" \
  "XDG_SESSION_TYPE=wayland" "DESKTOP_SESSION=hyprland" \
  "CARGO_BUILD_JOBS=2" "RUST_TEST_THREADS=2" "RUST_BACKTRACE=1" \
  "CI_TMPDIR=$sent_ci_tmp" "CI_WORK=$sent_ci_work" "BASE_TMPDIR=$sent_base_tmp" "TEST_TMPDIR=$sent_test_tmp" \
  "CLEANUP_DONE=1" "FIND_BIN=/nonexistent/evil-find" "_fleet_ci_fd2_closed=1" \
  "_fleet_ci_fn=bad_fn" "_fleet_ci_env=bad_env" "_fleet_ci_env_bin=/bad/env" \
  "_mk_dir=$sent_ci_work" "_mk_rc=9" "_mk_canon=$sent_ci_work" "_py_rc=9" "tool=evil" \
  "IN_GIT_REPO=1" "STRICT=1" \
  -- "$REAL_BASH" -- "$CI_LOCAL"
(( LAST_RC == 0 )) || fail "18.3 clean full run with internal/CLIPPY vars failed (rc=$LAST_RC) out=$(cat -- "$out_f") err=$(cat -- "$err_f")"
[[ -f "$cargo_probe_ran" ]] || fail "18.3 cargo probe did not run"
[[ -f "$stage8_probe_ran" ]] || fail "18.3 Stage 8 probe did not run"
[[ -f "$stage9_probe_ran" ]] || fail "18.3 Stage 9 probe did not run"
grep -Fq "SEC18_STAGE9_OK" "$out_f" || fail "18.3 missing SEC18_STAGE9_OK"
grep -Fq "strict=0" "$out_f" || fail "18.3 caller STRICT=1 leaked into script mode!"
grep -Fq "ALL STAGES PASSED" "$out_f" || fail "18.3 missing ALL STAGES PASSED"
assert_no_scratch_leaks "18.3 clean full run" 1 "$FX_TMP" "$FX_HOME" "$out_f"

for sdir in "$sent_ci_tmp" "$sent_ci_work" "$sent_base_tmp" "$sent_test_tmp"; do
  [[ -f "$sdir/keep.txt" ]] || fail "18.3 caller sentinel deleted or damaged: $sdir"
done

pass "lstat('/sym/.') closure, bash_source_fullpath \$0 guard, CLIPPY_*/XDG_* scrub, and internal-var caller-sentinel preservation"
}

# 19. Deterministic two-way handshake SIGTERM + SIGINT storm cleanup verification
#     (non-empty 0500 subdirs, wrapper rm handshake, unset TMPDIR / adopted TMPDIR / Stage 6 /tmp/oma-t.*)
group_19() {
make_fixture_case "sec19-sig-storm" 1 1 1

local sig_bin="$FX_DIR/sig-bin"
local in_cleanup="$FX_DIR/in-cleanup.ready"
local storm_done="$FX_DIR/storm-done.ready"
local stage_ready="$FX_DIR/stage.ready"
local test_tmp_record="$FX_DIR/test-tmpdir.path"
local out_f="$FX_DIR/g19.out"
local err_f="$FX_DIR/g19.err"
local active_repo="${_OMATAINER_CI_ACTIVE_REPO:-$ROOT}"

cp -a -- "$FX_BIN" "$sig_bin"
rm -f -- "$sig_bin/rm" "$sig_bin/cargo"

# Wrapper rm pauses inside cleanup() when removing omatainer-work.* or oma-t.* or ot.* temp dirs
cat > "$sig_bin/rm" <<EOF
#!${REAL_BASH}
set -euo pipefail
_pause=0
for _a in "\$@"; do
  case "\${_a##*/}" in
    omatainer-work.*|oma-t.*|ot.*) _pause=1 ;;
  esac
done
if (( _pause == 1 )) && [[ ! -f "${in_cleanup}" ]]; then
  : > "${in_cleanup}.tmp"
  mv -- "${in_cleanup}.tmp" "${in_cleanup}"
  _w=0
  while (( _w < 150 )) && [[ ! -f "${storm_done}" ]]; do
    "${REAL_SLEEP}" 0.02
    _w=\$((_w + 1))
  done
fi
exec "${REAL_RM}" "\$@"
EOF
chmod 0755 -- "$sig_bin/rm"

# Stage 6 cargo stub: when running `cargo test ...` (without --no-run), records $TMPDIR
# to sidecar file and plants a non-empty 0500 ro-test/pinned subdir inside TEST_TMPDIR!
cat > "$sig_bin/cargo" <<EOF
#!${REAL_BASH}
set -euo pipefail
case "\${1:-}" in
  --version) echo "cargo 1.90.0-sigstub" ;;
  fmt)
    [[ "\${2:-}" == "--version" ]] && echo "rustfmt 1.90.0-sigstub"
    exit 0
    ;;
  clippy)
    [[ "\${2:-}" == "--version" ]] && echo "clippy 0.1.90-sigstub"
    exit 0
    ;;
  test)
    _is_norun=0
    for _arg in "\$@"; do
      if [[ "\$_arg" == "--no-run" ]]; then _is_norun=1; fi
    done
    if (( _is_norun == 0 )) && [[ -n "\${TMPDIR:-}" && -d "\${TMPDIR}" ]]; then
      printf '%s\n' "\$TMPDIR" > "${test_tmp_record}.tmp"
      mv -- "${test_tmp_record}.tmp" "${test_tmp_record}"
      mkdir -p -m 700 -- "\$TMPDIR/ro-test"
      : > "\$TMPDIR/ro-test/pinned"
      chmod 0500 -- "\$TMPDIR/ro-test"
    fi
    exit 0
    ;;
  *) exit 0 ;;
esac
EOF
chmod 0755 -- "$sig_bin/cargo"

# Stage 8 stub plants a non-empty 0500 ro-sub/pinned subdir inside $TMPDIR ($CI_WORK/tmp),
# writes stage.ready atomically, and execs sleep 30 waiting for SIGTERM.
cat > "$FX_REPO/scripts/test-install.sh" <<EOF
#!${REAL_BASH}
set -euo pipefail
mkdir -p -m 700 -- "\$TMPDIR/ro-sub"
: > "\$TMPDIR/ro-sub/pinned"
chmod 0500 -- "\$TMPDIR/ro-sub"
printf '%s\n' "\$TMPDIR" > "${stage_ready}.tmp"
mv -- "${stage_ready}.tmp" "${stage_ready}"
exec "${REAL_SLEEP}" 30
EOF
chmod 0755 -- "$FX_REPO/scripts/test-install.sh"
git_clean "$FX_REPO" add scripts/test-install.sh
git_clean "$FX_REPO" commit -q -m "add sec19 two-way signal storm hook"

run_oma_sig_storm() {
  "$REAL_PYTHON3" -I -B - "$@" <<'PY'
import os
import re
import shutil
import signal
import subprocess
import sys
import time

(
    mode, stage_ready, in_cleanup_ready, storm_done_ready,
    test_tmp_record, cache_dir, adopted_tmp, out_path, err_path,
) = sys.argv[1:10]
sep = sys.argv.index("--")
env = {}
for kv in sys.argv[10:sep]:
    k, v = kv.split("=", 1)
    env[k] = v
cmd = sys.argv[sep + 1 :]

for f in (
    stage_ready, stage_ready + ".tmp",
    in_cleanup_ready, in_cleanup_ready + ".tmp",
    storm_done_ready, storm_done_ready + ".tmp",
    test_tmp_record, test_tmp_record + ".tmp",
):
    try:
        os.unlink(f)
    except FileNotFoundError:
        pass

proc = None
ro_extra = []
test_tmpdir_cleanup = None
try:
    with open(out_path, "wb") as fout, open(err_path, "wb") as ferr:
        proc = subprocess.Popen(
            cmd,
            env=env,
            stdin=subprocess.DEVNULL,
            stdout=fout,
            stderr=ferr,
            close_fds=True,
            start_new_session=True,
        )
        deadline = time.monotonic() + 25.0
        while time.monotonic() < deadline:
            if os.path.exists(stage_ready):
                break
            if proc.poll() is not None:
                fout.flush()
                ferr.flush()
                sys.stderr.write(
                    f"19({mode}) exited early (rc={proc.returncode})\n"
                    f"out={open(out_path, errors='replace').read()}\n"
                    f"err={open(err_path, errors='replace').read()}\n"
                )
                sys.exit(1)
            time.sleep(0.05)
        if not os.path.exists(stage_ready):
            sys.stderr.write(f"19({mode}) timed out waiting for stage_ready\n")
            sys.exit(1)

        work_tmp = open(stage_ready, encoding="utf-8").read().strip()
        ci_work = os.path.dirname(work_tmp)
        ro_extra.append(os.path.join(work_tmp, "ro-sub"))

        fout.flush()
        out_text = open(out_path, encoding="utf-8", errors="replace").read()
        m = re.search(r"test_tmpdir=(\S+)", out_text)
        banner_test_tmpdir = m.group(1) if m else ""
        rec_test_tmpdir = open(test_tmp_record, encoding="utf-8").read().strip() if os.path.exists(test_tmp_record) else ""
        assert banner_test_tmpdir and banner_test_tmpdir == rec_test_tmpdir, (
            f"19({mode}) TEST_TMPDIR mismatch: banner={banner_test_tmpdir!r} stage6={rec_test_tmpdir!r}"
        )
        test_tmpdir_cleanup = banner_test_tmpdir
        assert banner_test_tmpdir.startswith("/tmp/oma-t."), (
            f"19({mode}) expected /tmp/oma-t.* TEST_TMPDIR, got {banner_test_tmpdir}"
        )
        assert os.path.isdir(os.path.join(banner_test_tmpdir, "ro-test")), (
            f"19({mode}) expected Stage 6 cargo stub to plant ro-test inside {banner_test_tmpdir}"
        )
        ro_extra.append(os.path.join(banner_test_tmpdir, "ro-test"))

        ci_tmpdirs = []
        if mode == "unset_tmp":
            ci_tmpdirs = [
                os.path.join(cache_dir, e)
                for e in os.listdir(cache_dir)
                if e.startswith("omatainer-ci.")
            ]
            assert len(ci_tmpdirs) == 1, f"19(unset_tmp) expected 1 CI_TMPDIR, got {ci_tmpdirs}"
            ro_sib = os.path.join(ci_tmpdirs[0], "ro-sib")
            os.makedirs(ro_sib, mode=0o700, exist_ok=True)
            with open(os.path.join(ro_sib, "pinned"), "wb"):
                pass
            os.chmod(ro_sib, 0o500)
            ro_extra.append(ro_sib)
        elif mode in ("adopted_tmp", "long_adopted_tmp"):
            assert os.path.dirname(ci_work) == adopted_tmp, (
                f"19({mode}) expected CI_WORK inside adopted_tmp ({adopted_tmp}), got {ci_work}"
            )

        os.killpg(proc.pid, signal.SIGTERM)

        c_deadline = time.monotonic() + 12.0
        while time.monotonic() < c_deadline:
            if os.path.exists(in_cleanup_ready) or proc.poll() is not None:
                break
            time.sleep(0.01)
        assert os.path.exists(in_cleanup_ready), f"19({mode}) in-cleanup.ready never observed"

        # Deliver SIGINT storm while cleanup() is paused inside wrapper rm;
        # killpg MUST succeed (no ESRCH), proving cleanup() is alive and masked.
        for _ in range(2):
            os.killpg(proc.pid, signal.SIGINT)
            time.sleep(0.02)

        with open(storm_done_ready + ".tmp", "wb"):
            pass
        os.replace(storm_done_ready + ".tmp", storm_done_ready)

        rc = proc.wait(timeout=20)
        proc = None

    assert rc == 143, f"19({mode}) expected exit 143 under SIGTERM+SIGINT storm, got {rc}"
    assert not os.path.lexists(work_tmp), f"19({mode}) leaked work_tmp: {work_tmp}"
    assert not os.path.lexists(ci_work), f"19({mode}) leaked CI_WORK: {ci_work}"
    assert not os.path.lexists(banner_test_tmpdir), f"19({mode}) leaked TEST_TMPDIR: {banner_test_tmpdir}"
    for p in ci_tmpdirs:
        assert not os.path.lexists(p), f"19({mode}) leaked CI_TMPDIR: {p}"
    if mode == "unset_tmp":
        assert sorted(os.listdir(cache_dir)) == ["keep-sentinel"], (
            f"19(unset_tmp) cache drift: {os.listdir(cache_dir)}"
        )
    elif mode in ("adopted_tmp", "long_adopted_tmp"):
        assert sorted(os.listdir(adopted_tmp)) == ["output.fifo"], (
            f"19({mode}) caller adopted TMPDIR mutated/leaked: {os.listdir(adopted_tmp)}"
        )
        if os.path.isdir(cache_dir):
            leaked_ci = [e for e in os.listdir(cache_dir) if e.startswith("omatainer-ci.")]
            assert not leaked_ci, f"19({mode}) unexpected omatainer-ci.* in cache: {leaked_ci}"
finally:
    if proc is not None and proc.poll() is None:
        try:
            with open(storm_done_ready + ".tmp", "wb"):
                pass
            os.replace(storm_done_ready + ".tmp", storm_done_ready)
        except OSError:
            pass
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except OSError:
            pass
        try:
            proc.wait(timeout=3)
        except subprocess.TimeoutExpired:
            pass
    for d in ro_extra:
        if os.path.isdir(d):
            try:
                os.chmod(d, 0o700)
            except OSError:
                pass
    if not test_tmpdir_cleanup and os.path.exists(test_tmp_record):
        try:
            test_tmpdir_cleanup = open(test_tmp_record, encoding="utf-8").read().strip()
        except OSError:
            test_tmpdir_cleanup = None
    if test_tmpdir_cleanup and test_tmpdir_cleanup.startswith("/tmp/oma-t.") and os.path.isdir(test_tmpdir_cleanup):
        for root_p, dirs_p, _ in os.walk(test_tmpdir_cleanup):
            for dp in dirs_p:
                try:
                    os.chmod(os.path.join(root_p, dp), 0o700)
                except OSError:
                    pass
        shutil.rmtree(test_tmpdir_cleanup, ignore_errors=True)
PY
}

# Mode 1: unset TMPDIR (non-empty 0500 subdirs in CI_WORK, CI_TMPDIR, and /tmp/oma-t.* TEST_TMPDIR; keep-sentinel preserved)
local home_unset="$FX_DIR/home-unset"
mkdir -p -m 700 -- "$home_unset/.cache/keep-sentinel"
printf 'keep\n' > "$home_unset/.cache/keep-sentinel/ok.txt"
run_oma_sig_storm "unset_tmp" "$stage_ready" "$in_cleanup" "$storm_done" "$test_tmp_record" \
  "$home_unset/.cache" "" "$out_f" "$err_f" \
  "HOME=$home_unset" "PATH=$sig_bin" "FLEET_CI_REPO_DIR=$FX_REPO" "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
  -- "$REAL_BASH" -- "$CI_LOCAL" || fail "19 Mode 1 (unset_tmp) signal storm failed"

# Mode 2: in-HOME adopted TMPDIR (output.fifo sentinel preserved, non-vacuous BASE_TMPDIR adoption)
local home_adopted="$FX_DIR/home-adopted"
local adopted_tmp="$home_adopted/tmp"
mkdir -p -m 700 -- "$adopted_tmp"
printf 'keep-fifo\n' > "$adopted_tmp/output.fifo"
run_oma_sig_storm "adopted_tmp" "$stage_ready" "$in_cleanup" "$storm_done" "$test_tmp_record" \
  "$home_adopted/.cache" "$adopted_tmp" "$out_f" "$err_f" \
  "HOME=$home_adopted" "PATH=$sig_bin" "TMPDIR=$adopted_tmp" \
  "FLEET_CI_REPO_DIR=$FX_REPO" "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
  -- "$REAL_BASH" -- "$CI_LOCAL" || fail "19 Mode 2 (adopted_tmp) signal storm failed"

# Mode 3: long (>40-byte) in-HOME adopted TMPDIR exercising SUN_LEN /tmp/oma-t.* TEST_TMPDIR + 0500 subdirs
local home_long="$FX_DIR/home-long"
local long_adopted_tmp="$home_long/long-adopted-tmpdir-for-sun-len-ipc-socket-limit"
mkdir -p -m 700 -- "$long_adopted_tmp"
printf 'keep-fifo\n' > "$long_adopted_tmp/output.fifo"
run_oma_sig_storm "long_adopted_tmp" "$stage_ready" "$in_cleanup" "$storm_done" "$test_tmp_record" \
  "$home_long/.cache" "$long_adopted_tmp" "$out_f" "$err_f" \
  "HOME=$home_long" "PATH=$sig_bin" "TMPDIR=$long_adopted_tmp" \
  "FLEET_CI_REPO_DIR=$FX_REPO" "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
  -- "$REAL_BASH" -- "$CI_LOCAL" || fail "19 Mode 3 (long_adopted_tmp) signal storm failed"

pass "deterministic two-way handshake SIGTERM + SIGINT storm cleanup (unset TMPDIR, adopted TMPDIR, and /tmp/oma-t.* TEST_TMPDIR; rc=143, non-empty 0500 subdirs removed, sentinels preserved)"
}

# 20. fleet-ci 3fed0a7 parity: builtin export -n -- IFS + POSIXLY_CORRECT smuggling,
#     CPython 120 direct os.write(2, ...) under 2>&- (EBADF) & broken-pipe EPIPE across
#     all 3 inline Python blocks, and 3-block extracted warnings.showwarning direct-FD-2
group_20() {
make_fixture_case "sec20-ifs-cpython120" 1 1 1

local out_f="$FX_DIR/g20.out"
local err_f="$FX_DIR/g20.err"
local active_repo="${_OMATAINER_CI_ACTIVE_REPO:-$ROOT}"
local test_script="$ROOT/scripts/test-ci-local.sh"
local missing_home="$FX_DIR/nonexistent-home"

# 20.1 Positive control: without `export -n -- IFS`, resetting IFS leaves IFS exported in child os.environ
run_adv none 10 "$FX_DIR" "$out_f" "$err_f" \
  "PATH=/usr/bin:/bin" "IFS=a:e:" \
  -- "$REAL_BASH" -c "IFS=\$' \\t\\n'; \"${REAL_PYTHON3}\" -I -B -c 'import os, sys; print(\"EXPORTED:\" + repr(os.environ.get(\"IFS\"))); sys.exit(0 if \"IFS\" in os.environ else 1)'"
(( LAST_RC == 0 )) || fail "20.1 IFS export positive control failed (rc=$LAST_RC) err=$(cat -- "$err_f")"
grep -Fq "EXPORTED:" "$out_f" || fail "20.1 IFS positive control missing EXPORTED marker"

# Hardened ci-local.sh: caller-exported IFS="a:e:" is unexported in child processes while shell IFS is default
local ifs_bin="$FX_DIR/ifs-bin"
local ifs_probe_ran="$FX_DIR/ifs-probe.ran"
cp -a -- "$FX_BIN" "$ifs_bin"
rm -f -- "$ifs_bin/cargo"
cat > "$ifs_bin/cargo" <<EOF
#!${REAL_BASH}
set -euo pipefail
case "\${1:-}" in
  --version) echo "cargo 1.90.0-ifs" ;;
  fmt) [[ "\${2:-}" == "--version" ]] && echo "rustfmt 1.90.0-ifs"; exit 0 ;;
  clippy) [[ "\${2:-}" == "--version" ]] && echo "clippy 0.1.90-ifs"; exit 0 ;;
  test)
    [[ "\$IFS" == \$' \t\n' ]] || { echo "BAD_SHELL_IFS" >&2; exit 91; }
    "${REAL_PYTHON3}" -I -B -c 'import os, sys; sys.exit(92 if "IFS" in os.environ else 0)'
    : > "${ifs_probe_ran}"
    exit 0
    ;;
  *) exit 0 ;;
esac
EOF
chmod 0755 -- "$ifs_bin/cargo"
rm -f -- "$ifs_probe_ran"

run_adv none 30 "$FX_REPO" "$out_f" "$err_f" \
  "HOME=$FX_HOME" "PATH=$ifs_bin" "TMPDIR=$FX_TMP" \
  "FLEET_CI_REPO_DIR=$FX_REPO" "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
  "IFS=a:e:" \
  -- "$REAL_BASH" -- "$CI_LOCAL"
(( LAST_RC == 0 )) || fail "20.1 export -n -- IFS full run failed (rc=$LAST_RC) out=$(cat -- "$out_f") err=$(cat -- "$err_f")"
[[ -f "$ifs_probe_ran" ]] || fail "20.1 IFS child probe did not run"
grep -Fq "ALL STAGES PASSED" "$out_f" || fail "20.1 missing ALL STAGES PASSED"
assert_no_scratch_leaks "20.1 export -n -- IFS" 1 "$FX_TMP" "$FX_HOME" "$out_f"

# Combined POSIXLY_CORRECT (1 & "") + BASH_FUNC_my-cmd%% + exported IFS="a:e:" fails closed on BOTH scripts
local pc_val
for pc_val in "1" ""; do
  run_adv none 15 "$FX_REPO" "$out_f" "$err_f" \
    "HOME=$FX_HOME" "PATH=$ifs_bin" "TMPDIR=$FX_TMP" \
    "FLEET_CI_REPO_DIR=$FX_REPO" "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
    "IFS=a:e:" "POSIXLY_CORRECT=$pc_val" "BASH_FUNC_my-cmd%%=() { return 0; }" \
    -- "$REAL_BASH" -- "$CI_LOCAL"
  (( LAST_RC == 1 )) || fail "20.1 ci-local.sh POSIXLY_CORRECT='$pc_val' + IFS smuggle expected rc=1, got $LAST_RC"
  grep -Fq "ERROR [ci-local]: refusing residual BASH_FUNC_* environment variable: BASH_FUNC_my-cmd%%" "$err_f" \
    || fail "20.1 ci-local.sh smuggle unexpected err: $(cat -- "$err_f")"
  assert_no_scratch_leaks "20.1 ci-local.sh POSIXLY_CORRECT='$pc_val'+IFS" 0 "$FX_TMP" "$FX_HOME" "$out_f"

  run_adv none 15 "$FX_DIR" "$out_f" "$err_f" \
    "HOME=$missing_home" "PATH=$FX_BIN" "_OMATAINER_CI_TEST_ACTIVE=1" \
    "IFS=a:e:" "POSIXLY_CORRECT=$pc_val" "BASH_FUNC_my-cmd%%=() { return 0; }" \
    -- "$REAL_BASH" -- "$test_script"
  (( LAST_RC == 1 )) || fail "20.1 test-ci-local.sh POSIXLY_CORRECT='$pc_val' + IFS smuggle expected rc=1, got $LAST_RC"
  grep -Fq "ERROR [test-ci-local]: refusing residual BASH_FUNC_* environment variable: BASH_FUNC_my-cmd%%" "$err_f" \
    || fail "20.1 test-ci-local.sh smuggle unexpected err: $(cat -- "$err_f")"
done

# 20.2 CPython 120 positive controls (EPIPE sys.stderr, EPIPE warnings.warn, Bash 5.3 2>&- cmdsub)
run_adv_epipe 10 "$FX_DIR" "$out_f" "PATH=/usr/bin:/bin" \
  -- "$REAL_PYTHON3" -I -B -c 'import sys
try:
    sys.stderr.write("boom\n")
    sys.stderr.flush()
except OSError:
    pass
sys.exit(1)'
(( LAST_RC == 120 )) || fail "20.2 EPIPE sys.stderr.write positive control expected rc=120, got $LAST_RC"

run_adv_epipe 10 "$FX_DIR" "$out_f" "PATH=/usr/bin:/bin" \
  -- "$REAL_PYTHON3" -I -B -c 'import warnings; warnings.warn("boom-warn", UserWarning)'
(( LAST_RC == 120 )) || fail "20.2 EPIPE warnings.warn positive control expected rc=120, got $LAST_RC"

if (( BASH_VERSINFO[0] > 5 || (BASH_VERSINFO[0] == 5 && BASH_VERSINFO[1] >= 3) )); then
  local pc_cmdsub="$FX_DIR/pc-cmdsub-120.sh"
  cat > "$pc_cmdsub" <<EOF
#!${REAL_BASH}
exec 2>&-
x="\$("${REAL_PYTHON3}" -I -B -c 'import sys; sys.stderr.write("boom\n"); sys.exit(1)')"
EOF
  chmod 0755 -- "$pc_cmdsub"
  run_adv 2 10 "$FX_DIR" "$out_f" "$err_f" "PATH=/usr/bin:/bin" -- "$REAL_BASH" -- "$pc_cmdsub"
  (( LAST_RC == 120 )) || fail "20.2 Bash 5.3 2>&- cmdsub sys.stderr positive control expected rc=120, got $LAST_RC"
fi

# Silent verifying Python gitleaks stub for EPIPE tests (real Go gitleaks aborts/SIGPIPEs on broken stderr)
local epipe_bin="$FX_DIR/epipe-bin"
local epipe_gl_log="$FX_DIR/epipe-gl.log"
cp -a -- "$FX_BIN" "$epipe_bin"
rm -f -- "$epipe_bin/gitleaks"
cat > "$epipe_bin/gitleaks" <<EOF
#!${REAL_PYTHON3}
import sys
mode = sys.argv[1] if len(sys.argv) > 1 else ""
with open("${epipe_gl_log}", "a", encoding="utf-8") as f:
    f.write(mode + "\n")
sys.exit(0)
EOF
chmod 0755 -- "$epipe_bin/gitleaks"

# Positive clean EPIPE full runs (--skip-gitleaks AND silent verifying stub -> rc=0, zero leaks)
run_adv_epipe 30 "$FX_REPO" "$out_f" \
  "HOME=$FX_HOME" "PATH=$FX_BIN" "TMPDIR=$FX_TMP" \
  "FLEET_CI_REPO_DIR=$FX_REPO" "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
  -- "$REAL_BASH" -- "$CI_LOCAL" --skip-gitleaks
(( LAST_RC == 0 )) || fail "20.2 clean EPIPE --skip-gitleaks expected rc=0, got $LAST_RC out=$(cat -- "$out_f")"
grep -Fq "ALL STAGES PASSED" "$out_f" || fail "20.2 clean EPIPE --skip-gitleaks missing ALL STAGES PASSED"
assert_no_scratch_leaks "20.2 clean EPIPE --skip-gitleaks" 1 "$FX_TMP" "$FX_HOME" "$out_f"

rm -f -- "$epipe_gl_log"
run_adv_epipe 30 "$FX_REPO" "$out_f" \
  "HOME=$FX_HOME" "PATH=$epipe_bin" "TMPDIR=$FX_TMP" \
  "FLEET_CI_REPO_DIR=$FX_REPO" "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
  -- "$REAL_BASH" -- "$CI_LOCAL"
(( LAST_RC == 0 )) || fail "20.2 clean EPIPE silent-stub expected rc=0, got $LAST_RC out=$(cat -- "$out_f")"
grep -Fq "ALL STAGES PASSED" "$out_f" || fail "20.2 clean EPIPE silent-stub missing ALL STAGES PASSED"
grep -Fxq "git" "$epipe_gl_log" || fail "20.2 clean EPIPE silent-stub did not invoke gitleaks git"
assert_no_scratch_leaks "20.2 clean EPIPE silent-stub" 1 "$FX_TMP" "$FX_HOME" "$out_f"

# End-to-end 2>&- AND EPIPE error paths across ALL 3 inline Python blocks (exact rc=1, NEVER 120, NEVER 124)
local ro_cache_home="$FX_DIR/ro-cache-home"
mkdir -p -m 700 -- "$ro_cache_home/.cache"

local ng_fifo_repo="$FX_DIR/ng-fifo-repo"
populate_stub_repo "$ng_fifo_repo"
"$REAL_MKFIFO" -m 0600 "$ng_fifo_repo/src/epipe-ng.fifo"

local fd_mode
for fd_mode in fd2 epipe; do
  # Block 2: bootstrap_paths_py (HOME=/ and TMPDIR=/)
  local bad_kv
  for bad_kv in "HOME=/|TMPDIR=$FX_TMP" "HOME=$FX_HOME|TMPDIR=/"; do
    local kv_h="${bad_kv%%|*}"
    local kv_t="${bad_kv#*|}"
    if [[ "$fd_mode" == "fd2" ]]; then
      run_adv 2 15 "$FX_REPO" "$out_f" "$err_f" \
        "$kv_h" "$kv_t" "PATH=$FX_BIN" \
        "FLEET_CI_REPO_DIR=$FX_REPO" "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
        -- "$REAL_BASH" -- "$CI_LOCAL"
    else
      run_adv_epipe 15 "$FX_REPO" "$out_f" \
        "$kv_h" "$kv_t" "PATH=$FX_BIN" \
        "FLEET_CI_REPO_DIR=$FX_REPO" "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
        -- "$REAL_BASH" -- "$CI_LOCAL"
    fi
    (( LAST_RC == 1 )) || fail "20.2 Block 2 ($fd_mode, $bad_kv) expected rc=1 (not 120), got $LAST_RC"
    assert_no_scratch_leaks "20.2 Block 2 ($fd_mode, $bad_kv)" 0 "$FX_TMP" "$FX_HOME" "$out_f"
  done

  # Block 1: validate_dir_py (unwritable 0500 HOME/.cache with TMPDIR unset)
  chmod 0500 -- "$ro_cache_home/.cache"
  if [[ "$fd_mode" == "fd2" ]]; then
    run_adv 2 15 "$FX_REPO" "$out_f" "$err_f" \
      "HOME=$ro_cache_home" "PATH=$FX_BIN" \
      "FLEET_CI_REPO_DIR=$FX_REPO" "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
      -- "$REAL_BASH" -- "$CI_LOCAL"
  else
    run_adv_epipe 15 "$FX_REPO" "$out_f" \
      "HOME=$ro_cache_home" "PATH=$FX_BIN" \
      "FLEET_CI_REPO_DIR=$FX_REPO" "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
      -- "$REAL_BASH" -- "$CI_LOCAL"
  fi
  chmod 0700 -- "$ro_cache_home/.cache"
  (( LAST_RC == 1 )) || fail "20.2 Block 1 ($fd_mode, ro cache) expected rc=1 (not 120), got $LAST_RC"
  assert_no_scratch_leaks "20.2 Block 1 ($fd_mode, ro cache)" 0 "" "$ro_cache_home" "$out_f"

  # Block 3 (git mode): Stage 11 FIFO using silent verifying gitleaks stub on EPIPE so git scan reaches copy_for_scan_batch
  "$REAL_MKFIFO" -m 0600 "$FX_REPO/src/sec20-git.fifo"
  rm -f -- "$epipe_gl_log"
  if [[ "$fd_mode" == "fd2" ]]; then
    run_adv 2 30 "$FX_REPO" "$out_f" "$err_f" \
      "HOME=$FX_HOME" "PATH=$FX_BIN" "TMPDIR=$FX_TMP" \
      "FLEET_CI_REPO_DIR=$FX_REPO" "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
      -- "$REAL_BASH" -- "$CI_LOCAL"
  else
    run_adv_epipe 30 "$FX_REPO" "$out_f" \
      "HOME=$FX_HOME" "PATH=$epipe_bin" "TMPDIR=$FX_TMP" \
      "FLEET_CI_REPO_DIR=$FX_REPO" "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
      -- "$REAL_BASH" -- "$CI_LOCAL"
  fi
  rm -f -- "$FX_REPO/src/sec20-git.fifo"
  (( LAST_RC != 124 )) || fail "20.2 Block 3 git FIFO ($fd_mode) hung (rc=124)!"
  (( LAST_RC == 1 )) || fail "20.2 Block 3 git FIFO ($fd_mode) expected rc=1 (not 120), got $LAST_RC"
  grep -Fq "=== [ci-local] gitleaks secret scan ===" "$out_f" \
    || fail "20.2 Block 3 git FIFO ($fd_mode) did not reach Stage 11"
  if [[ "$fd_mode" == "epipe" ]]; then
    grep -Fxq "git" "$epipe_gl_log" || fail "20.2 Block 3 git FIFO (epipe) stub did not log git scan"
    if grep -Fxq "dir" "$epipe_gl_log"; then
      fail "20.2 Block 3 git FIFO (epipe) unexpectedly ran gitleaks dir despite FIFO!"
    fi
  fi
  assert_no_scratch_leaks "20.2 Block 3 git FIFO ($fd_mode)" 1 "$FX_TMP" "$FX_HOME" "$out_f"

  # Block 3 (non-git mode): copy_for_scan_batch nongit runs BEFORE gitleaks dir (works with REAL gitleaks even on EPIPE!)
  if [[ "$fd_mode" == "fd2" ]]; then
    run_adv 2 30 "$ng_fifo_repo" "$out_f" "$err_f" \
      "HOME=$FX_HOME" "PATH=$FX_BIN" "TMPDIR=$FX_TMP" \
      "FLEET_CI_REPO_DIR=$ng_fifo_repo" "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
      -- "$REAL_BASH" -- "$CI_LOCAL"
  else
    run_adv_epipe 30 "$ng_fifo_repo" "$out_f" \
      "HOME=$FX_HOME" "PATH=$FX_BIN" "TMPDIR=$FX_TMP" \
      "FLEET_CI_REPO_DIR=$ng_fifo_repo" "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
      -- "$REAL_BASH" -- "$CI_LOCAL"
  fi
  (( LAST_RC != 124 )) || fail "20.2 Block 3 non-git FIFO ($fd_mode) hung (rc=124)!"
  (( LAST_RC == 1 )) || fail "20.2 Block 3 non-git FIFO ($fd_mode) expected rc=1 (not 120), got $LAST_RC"
  grep -Fq "=== [ci-local] gitleaks secret scan ===" "$out_f" \
    || fail "20.2 Block 3 non-git FIFO ($fd_mode) did not reach Stage 11"
  assert_no_scratch_leaks "20.2 Block 3 non-git FIFO ($fd_mode)" 1 "$FX_TMP" "$FX_HOME" "$out_f"
done

# 20.3 3-block extracted warnings.showwarning direct-FD-2 verification (file=None under EPIPE/2>&-/open + file=StringIO)
local wb_dir="$FX_DIR/wb-warn"
local wb_repo="$wb_dir/repo"
local wb_home="$wb_dir/home"
local wb_tmp="$wb_home/tmp"
local wb_scan="$wb_dir/scan"
local wb_list="$wb_dir/files.nul"
mkdir -p -m 700 -- "$wb_dir" "$wb_tmp"
populate_stub_repo "$wb_repo"
init_git_fixture "$wb_repo"
printf 'Cargo.toml\0' > "$wb_list"

"$REAL_PYTHON3" -I -B - "$CI_LOCAL" "$wb_dir" <<'PY' || fail "20.3 failed to extract 3 inline PY blocks"
import os, re, sys

ci_path, out_dir = sys.argv[1], sys.argv[2]
text = open(ci_path, encoding="utf-8").read()
blocks = re.findall(r"<<'PY'[^\n]*\n(.*?)\nPY\b", text, re.S)
assert len(blocks) == 3, f"expected 3 PY blocks, got {len(blocks)}"
hook = "warnings.showwarning = _showwarning"
probe = (
    hook + "\n"
    "import io as _oma_io\n"
    "warnings.warn('oma-probe-default-warn', UserWarning)\n"
    "_oma_buf = _oma_io.StringIO()\n"
    "warnings.showwarning('oma-probe-explicit-warn', UserWarning, 'probe.py', 1, file=_oma_buf)\n"
    "assert 'oma-probe-explicit-warn' in _oma_buf.getvalue(), 'explicit file delegation failed'\n"
)
for idx, body in enumerate(blocks, start=1):
    assert body.count(hook) == 1, f"block #{idx} expected exactly 1 '{hook}' line"
    patched = body.replace(hook, probe, 1)
    with open(os.path.join(out_dir, f"block_{idx}.py"), "w", encoding="utf-8") as f:
        f.write(patched)
PY

local b_idx
for b_idx in 1 2 3; do
  local b_script="$wb_dir/block_${b_idx}.py"
  local b_mode
  for b_mode in epipe fd2 open; do
    rm -rf -- "$wb_scan" && mkdir -p -m 700 -- "$wb_scan"
    local -a b_args=()
    case "$b_idx" in
      1) b_args=("dir" "$wb_repo" "probe-dir") ;;
      2) b_args=("$wb_home" "$wb_repo/scripts" "$wb_repo/scripts" "$wb_repo" "" "$wb_tmp") ;;
      3) b_args=("nongit" "$wb_repo" "$wb_scan" "" "$wb_list") ;;
    esac
    if [[ "$b_mode" == "epipe" ]]; then
      run_adv_epipe 15 "$wb_repo" "$out_f" "PATH=/usr/bin:/bin" \
        -- "$REAL_PYTHON3" -I -B "$b_script" "${b_args[@]}"
      (( LAST_RC == 0 )) || fail "20.3 Block #$b_idx warnings.showwarning under EPIPE expected rc=0 (not 120), got $LAST_RC"
    elif [[ "$b_mode" == "fd2" ]]; then
      run_adv 2 15 "$wb_repo" "$out_f" "$err_f" "PATH=/usr/bin:/bin" \
        -- "$REAL_PYTHON3" -I -B "$b_script" "${b_args[@]}"
      (( LAST_RC == 0 )) || fail "20.3 Block #$b_idx warnings.showwarning under 2>&- expected rc=0 (not 120), got $LAST_RC"
    else
      run_adv none 15 "$wb_repo" "$out_f" "$err_f" "PATH=/usr/bin:/bin" \
        -- "$REAL_PYTHON3" -I -B "$b_script" "${b_args[@]}"
      (( LAST_RC == 0 )) || fail "20.3 Block #$b_idx warnings.showwarning under open FD-2 failed (rc=$LAST_RC) err=$(cat -- "$err_f")"
      grep -Fq "oma-probe-default-warn" "$err_f" \
        || fail "20.3 Block #$b_idx open FD-2 missing default warning on stderr: $(cat -- "$err_f")"
      if grep -Fq "oma-probe-explicit-warn" "$err_f"; then
        fail "20.3 Block #$b_idx leaked explicit-file warning onto FD 2: $(cat -- "$err_f")"
      fi
    fi
  done
done

pass "3fed0a7 export -n -- IFS + POSIXLY_CORRECT, CPython 120 2>&-/EPIPE across all 3 Python blocks, and 3-block extracted warnings.showwarning"
}

# Non-local /tmp tracker & cleanup for Group 21 (safe across subshell EXIT/INT/TERM/HUP).
declare -a _G21_TMP_PATHS=()
_cleanup_g21() {
  local p=""
  for p in "${_G21_TMP_PATHS[@]}"; do
    [[ -n "$p" ]] || continue
    if [[ -L "$p" ]]; then
      rm -f -- "$p" 2>/dev/null || true
    elif [[ -d "$p" ]]; then
      safe_rm_dir "$p"
    else
      rm -f -- "$p" 2>/dev/null || true
    fi
  done
  _G21_TMP_PATHS=()
}

# 21. fleet-ci 3fed0a7 parity: 3-site (4-branch) hostile mktemp _mk_dir/_mk_rc/_mk_canon
#     + bidirectional repo-overlap containment, and '..' symlink-traversal closure across all validators
group_21() {
make_fixture_case "sec21-mktemp-dotdot" 1 1 1

_G21_TMP_PATHS=()
trap _cleanup_g21 EXIT INT TERM HUP

local out_f="$FX_DIR/g21.out"
local err_f="$FX_DIR/g21.err"
local active_repo="${_OMATAINER_CI_ACTIVE_REPO:-$ROOT}"
local test_script="$ROOT/scripts/test-ci-local.sh"
local missing_home="$FX_DIR/nonexistent-home"

# 21.1 Non-vacuous hostile mktemp validation across ALL 3 cleanup-owned sites (4 branches):
#      Site 1 (CI_TMPDIR, TMPDIR unset, call #1), Site 2 (CI_WORK, adopted TMPDIR, call #1),
#      Site 3a (TEST_TMPDIR short-HOME ot.XXXXXX, TMPDIR unset, call #3), and
#      Site 3b (TEST_TMPDIR /tmp/oma-t.XXXXXX fallback, adopted TMPDIR, call #2)
local mk_dir="$FX_DIR/mk-cases"
local mk_bin="$mk_dir/mk-bin"
local mk_home="$mk_dir/home"
local mk_cache="$mk_home/.cache"
local mk_adopted="$mk_home/adopted-tmp"
local mk_sent_outside="$mk_dir/outside-sentinel"
local mk_counter="$mk_dir/mk.count"
local real_mktemp="$MKTEMP_BIN"
mkdir -p -m 700 -- "$mk_dir" "$mk_cache" "$mk_adopted" "$mk_sent_outside"
printf 'KEEP_OUTSIDE\n' > "$mk_sent_outside/keep.txt"

cp -a -- "$FX_BIN" "$mk_bin"
rm -f -- "$mk_bin/mktemp"
cat > "$mk_bin/mktemp" <<EOF
#!${REAL_BASH}
set -euo pipefail
n=0
if [[ -f "${mk_counter}" ]]; then
  read -r n < "${mk_counter}" || n=0
fi
n=\$((n + 1))
printf '%d\n' "\$n" > "${mk_counter}"
if (( n != \${SEC21_MK_TARGET_CALL:-1} )); then
  exec "${real_mktemp}" "\$@"
fi
if [[ "\${SEC21_MK_MODE:-}" == "fail_after_create" ]]; then
  mkdir -p -m 700 -- "\${SEC21_MK_OUT}"
  printf 'KEEP_FAILRC\n' > "\${SEC21_MK_OUT}/keep.txt"
  printf '%s\n' "\${SEC21_MK_OUT}"
  exit 2
fi
printf '%s\n' "\${SEC21_MK_OUT}"
exit 0
EOF
chmod 0755 -- "$mk_bin/mktemp"

run_mk_private_site_21() {
  local site_lbl="$1" site_home="$2" parent="$3" prefix="$4" tmpdir_env="$5" target_call="$6" fail_msg="$7" ov_msg="$8"
  local p_x="$parent/${prefix}x"
  local p_local="$parent/keep-local"
  local p_sym="$parent/${prefix}sym"
  local p_nl="$parent/${prefix}a"$'\n'"b"
  local p_empty="$parent/${prefix}"
  local p_ro="$parent/${prefix}ro"
  local p_fail="$parent/${prefix}failrc"
  local p_wrap="$parent/${prefix}wrap"
  local p_wrap_repo="$p_wrap/repo"

  mkdir -p -m 700 -- "$p_x" "$p_local" "$p_nl" "$p_empty" "$p_ro"
  printf 'KEEP_LOCAL\n' > "$p_local/keep.txt"
  printf 'KEEP_NL\n' > "$p_nl/keep.txt"
  printf 'KEEP_EMPTY_SUFFIX\n' > "$p_empty/keep.txt"
  printf 'KEEP_RO0500\n' > "$p_ro/keep.txt"
  chmod 0500 -- "$p_ro"
  ln -sfn "$mk_sent_outside" "$p_sym"

  local -a base_env=("HOME=$site_home" "PATH=$mk_bin" "_OMATAINER_CI_ACTIVE_REPO=$active_repo")
  if [[ -n "$tmpdir_env" ]]; then
    base_env+=("TMPDIR=$tmpdir_env")
  fi

  local p_spec p_rest p_name p_mode p_out p_expect_err
  for p_spec in \
    "outside|normal|$mk_sent_outside|$fail_msg" \
    "traversal|normal|${p_x}/../keep-local|$fail_msg" \
    "trailing_slash_sym|normal|${p_sym}/|$fail_msg" \
    "embedded_nl|normal|${p_nl}|$fail_msg" \
    "empty_suffix|normal|${p_empty}|$fail_msg" \
    "ro0500|normal|${p_ro}|is not readable/writable/searchable" \
    "fail_after_create|fail_after_create|${p_fail}|$fail_msg"; do
    p_name="${p_spec%%|*}"; p_rest="${p_spec#*|}"
    p_mode="${p_rest%%|*}"; p_rest="${p_rest#*|}"
    p_out="${p_rest%%|*}"
    p_expect_err="${p_rest#*|}"
    [[ -n "$p_expect_err" ]] || fail "21.1 $site_lbl ($p_name) empty expected error pattern"
    rm -f -- "$mk_counter"
    rm -rf -- "$p_fail"
    run_adv none 15 "$FX_REPO" "$out_f" "$err_f" \
      "${base_env[@]}" \
      "FLEET_CI_REPO_DIR=$FX_REPO" \
      "SEC21_MK_TARGET_CALL=$target_call" \
      "SEC21_MK_MODE=$p_mode" \
      "SEC21_MK_OUT=$p_out" \
      -- "$REAL_BASH" -- "$CI_LOCAL"
    (( LAST_RC == 1 )) || fail "21.1 $site_lbl ($p_name) expected rc=1, got $LAST_RC err=$(cat -- "$err_f")"
    [[ "$(cat -- "$mk_counter" 2>/dev/null || true)" == "$target_call" ]] \
      || fail "21.1 $site_lbl ($p_name) vacuous: mktemp count=$(cat -- "$mk_counter" 2>/dev/null || echo 0) expected $target_call"
    grep -Fq "$p_expect_err" "$err_f" \
      || fail "21.1 $site_lbl ($p_name) expected '$p_expect_err', got: $(cat -- "$err_f")"
    if [[ "$p_name" == "fail_after_create" ]]; then
      [[ -f "$p_fail/keep.txt" ]] || fail "21.1 $site_lbl (fail_after_create) improperly owned/deleted $p_fail!"
      rm -rf -- "$p_fail"
    fi
  done

  # Bidirectional repo-overlap: hostile mktemp returns $p_wrap containing nested $p_wrap_repo
  populate_stub_repo "$p_wrap_repo"
  printf 'KEEP_NESTED_REPO\n' > "$p_wrap_repo/keep-repo.txt"
  rm -f -- "$mk_counter"
  run_adv none 15 "$p_wrap_repo" "$out_f" "$err_f" \
    "${base_env[@]}" \
    "FLEET_CI_REPO_DIR=$p_wrap_repo" \
    "SEC21_MK_TARGET_CALL=$target_call" \
    "SEC21_MK_MODE=normal" \
    "SEC21_MK_OUT=$p_wrap" \
    -- "$REAL_BASH" -- "$CI_LOCAL"
  (( LAST_RC == 1 )) || fail "21.1 $site_lbl (bidirectional_overlap) expected rc=1, got $LAST_RC err=$(cat -- "$err_f")"
  [[ "$(cat -- "$mk_counter" 2>/dev/null || true)" == "$target_call" ]] \
    || fail "21.1 $site_lbl (bidirectional_overlap) vacuous: mktemp count=$(cat -- "$mk_counter" 2>/dev/null || echo 0) expected $target_call"
  grep -Fq "$ov_msg" "$err_f" \
    || fail "21.1 $site_lbl (bidirectional_overlap) expected '$ov_msg', got: $(cat -- "$err_f")"
  [[ -f "$p_wrap_repo/keep-repo.txt" ]] \
    || fail "21.1 $site_lbl (bidirectional_overlap) DELETED nested repo sentinel!"

  # Verify all sentinels survived untouched, then clean up test artifacts
  chmod 0700 -- "$p_ro"
  [[ -f "$mk_sent_outside/keep.txt" ]] || fail "21.1 $site_lbl deleted outside sentinel!"
  [[ -f "$p_local/keep.txt" ]] || fail "21.1 $site_lbl deleted keep-local sentinel!"
  [[ -f "$p_nl/keep.txt" ]] || fail "21.1 $site_lbl deleted embedded-nl sentinel!"
  [[ -f "$p_empty/keep.txt" ]] || fail "21.1 $site_lbl deleted empty-suffix sentinel!"
  [[ -f "$p_ro/keep.txt" ]] || fail "21.1 $site_lbl deleted ro0500 sentinel!"
  rm -rf -- "$p_x" "$p_local" "$p_sym" "$p_nl" "$p_empty" "$p_ro" "$p_fail" "$p_wrap"
  [[ -z "$(ls -A -- "$parent")" ]] || fail "21.1 $site_lbl left unexpected entries in $parent: $(ls -A -- "$parent")"
}

# Site 1: CI_TMPDIR (TMPDIR unset -> call #1)
run_mk_private_site_21 "Site1:CI_TMPDIR" "$mk_home" "$mk_cache" "omatainer-ci." "" 1 \
  "Failed to create private temporary directory" \
  "Refusing TMPDIR overlapping repository directory:"

# Site 2: CI_WORK (adopted in-HOME TMPDIR -> call #1)
run_mk_private_site_21 "Site2:CI_WORK" "$mk_home" "$mk_adopted" "omatainer-work." "$mk_adopted" 1 \
  "Failed to create private work directory" \
  "Refusing CI work directory overlapping repository directory:"

# Site 3a: TEST_TMPDIR short-HOME branch ($CANON_HOME/.cache/ot.XXXXXX, 15-byte /tmp/oma-XXXXXX -> 15+17=32<=32, TMPDIR unset -> call #3)
local s3a_home=""
s3a_home="$("$MKTEMP_BIN" -d -- /tmp/oma-XXXXXX)"
_G21_TMP_PATHS+=("$s3a_home")
mkdir -p -m 700 -- "$s3a_home/.cache"
run_mk_private_site_21 "Site3a:TEST_TMPDIR(ot)" "$s3a_home" "$s3a_home/.cache" "ot." "" 3 \
  "Failed to create private test temporary directory" \
  "Refusing TEST_TMPDIR overlapping repository directory:"
safe_rm_dir "$s3a_home"

# Site 3b: TEST_TMPDIR /tmp/oma-t.XXXXXX fallback branch (long HOME + adopted TMPDIR -> call #2;
#          parallel-safe atomic unique /tmp paths, NEVER runs ls -A /tmp!)
local s3b_tag="$$-${BASHPID:-$$}"
local s3b_x="" s3b_local="" s3b_ro="" s3b_wrap=""
s3b_x="$("$MKTEMP_BIN" -d -- /tmp/oma-t.XXXXXX)"
s3b_local="$("$MKTEMP_BIN" -d -- /tmp/oma-k.XXXXXX)"
s3b_ro="$("$MKTEMP_BIN" -d -- /tmp/oma-t.XXXXXX)"
s3b_wrap="$("$MKTEMP_BIN" -d -- /tmp/oma-t.XXXXXX)"
local s3b_sym="/tmp/oma-t.sym-${s3b_tag}"
local s3b_nl="/tmp/oma-t.nl-${s3b_tag}"$'\n'"b"
local s3b_fail="/tmp/oma-t.failrc-${s3b_tag}"
local s3b_wrap_repo="$s3b_wrap/repo"
_G21_TMP_PATHS+=("$s3b_x" "$s3b_local" "$s3b_ro" "$s3b_wrap" "$s3b_sym" "$s3b_nl" "$s3b_fail")

mkdir -p -m 700 -- "$s3b_nl"
printf 'KEEP_S3B_LOCAL\n' > "$s3b_local/keep.txt"
printf 'KEEP_S3B_NL\n' > "$s3b_nl/keep.txt"
printf 'KEEP_S3B_RO0500\n' > "$s3b_ro/keep.txt"
chmod 0500 -- "$s3b_ro"
ln -sfn "$mk_sent_outside" "$s3b_sym"

local s3b_spec s3b_rest s3b_name s3b_mode s3b_out s3b_expect
for s3b_spec in \
  "outside|normal|$mk_sent_outside|Failed to create private test temporary directory" \
  "traversal|normal|${s3b_x}/../${s3b_local#/tmp/}|Failed to create private test temporary directory" \
  "trailing_slash_sym|normal|${s3b_sym}/|Failed to create private test temporary directory" \
  "embedded_nl|normal|${s3b_nl}|Failed to create private test temporary directory" \
  "ro0500|normal|${s3b_ro}|is not readable/writable/searchable" \
  "fail_after_create|fail_after_create|${s3b_fail}|Failed to create private test temporary directory"; do
  s3b_name="${s3b_spec%%|*}"; s3b_rest="${s3b_spec#*|}"
  s3b_mode="${s3b_rest%%|*}"; s3b_rest="${s3b_rest#*|}"
  s3b_out="${s3b_rest%%|*}"
  s3b_expect="${s3b_rest#*|}"
  rm -f -- "$mk_counter"
  rm -rf -- "$s3b_fail"
  run_adv none 15 "$FX_REPO" "$out_f" "$err_f" \
    "HOME=$mk_home" "PATH=$mk_bin" "TMPDIR=$mk_adopted" \
    "FLEET_CI_REPO_DIR=$FX_REPO" "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
    "SEC21_MK_TARGET_CALL=2" \
    "SEC21_MK_MODE=$s3b_mode" \
    "SEC21_MK_OUT=$s3b_out" \
    -- "$REAL_BASH" -- "$CI_LOCAL"
  (( LAST_RC == 1 )) || fail "21.1 Site3b:TEST_TMPDIR (/tmp, $s3b_name) expected rc=1, got $LAST_RC err=$(cat -- "$err_f")"
  [[ "$(cat -- "$mk_counter" 2>/dev/null || true)" == "2" ]] \
    || fail "21.1 Site3b:TEST_TMPDIR (/tmp, $s3b_name) vacuous: mktemp count=$(cat -- "$mk_counter" 2>/dev/null || echo 0)"
  grep -Fq "$s3b_expect" "$err_f" \
    || fail "21.1 Site3b:TEST_TMPDIR (/tmp, $s3b_name) expected '$s3b_expect', got: $(cat -- "$err_f")"
  if [[ "$s3b_name" == "fail_after_create" ]]; then
    [[ -f "$s3b_fail/keep.txt" ]] || fail "21.1 Site3b (fail_after_create) improperly owned/deleted $s3b_fail!"
    rm -rf -- "$s3b_fail"
  fi
  [[ -z "$(ls -A -- "$mk_adopted")" ]] || fail "21.1 Site3b ($s3b_name) leaked CI_WORK in mk_adopted: $(ls -A -- "$mk_adopted")"
done

# Site 3b bidirectional repo-overlap: hostile mktemp returns $s3b_wrap containing nested $s3b_wrap_repo
populate_stub_repo "$s3b_wrap_repo"
printf 'KEEP_S3B_NESTED_REPO\n' > "$s3b_wrap_repo/keep-repo.txt"
rm -f -- "$mk_counter"
run_adv none 15 "$s3b_wrap_repo" "$out_f" "$err_f" \
  "HOME=$mk_home" "PATH=$mk_bin" "TMPDIR=$mk_adopted" \
  "FLEET_CI_REPO_DIR=$s3b_wrap_repo" "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
  "SEC21_MK_TARGET_CALL=2" \
  "SEC21_MK_MODE=normal" \
  "SEC21_MK_OUT=$s3b_wrap" \
  -- "$REAL_BASH" -- "$CI_LOCAL"
(( LAST_RC == 1 )) || fail "21.1 Site3b (bidirectional_overlap) expected rc=1, got $LAST_RC err=$(cat -- "$err_f")"
[[ "$(cat -- "$mk_counter" 2>/dev/null || true)" == "2" ]] \
  || fail "21.1 Site3b (bidirectional_overlap) vacuous: mktemp count=$(cat -- "$mk_counter" 2>/dev/null || echo 0)"
grep -Fq "Refusing TEST_TMPDIR overlapping repository directory:" "$err_f" \
  || fail "21.1 Site3b (bidirectional_overlap) unexpected err: $(cat -- "$err_f")"
[[ -f "$s3b_wrap_repo/keep-repo.txt" ]] \
  || fail "21.1 Site3b (bidirectional_overlap) DELETED nested repo sentinel!"
[[ -z "$(ls -A -- "$mk_adopted")" ]] || fail "21.1 Site3b (bidirectional_overlap) leaked CI_WORK in mk_adopted"

chmod 0700 -- "$s3b_ro"
[[ -f "$mk_sent_outside/keep.txt" ]] || fail "21.1 Site3b deleted outside sentinel!"
[[ -f "$s3b_local/keep.txt" ]] || fail "21.1 Site3b deleted s3b_local sentinel!"
[[ -f "$s3b_nl/keep.txt" ]] || fail "21.1 Site3b deleted s3b_nl sentinel!"
[[ -f "$s3b_ro/keep.txt" ]] || fail "21.1 Site3b deleted s3b_ro sentinel!"
_cleanup_g21
for s3b_chk in "$s3a_home" "$s3b_x" "$s3b_local" "$s3b_ro" "$s3b_wrap" "$s3b_sym" "$s3b_nl" "$s3b_fail"; do
  [[ ! -e "$s3b_chk" && ! -L "$s3b_chk" ]] || fail "21.1 failed to remove /tmp test artifact: $s3b_chk"
done

# 21.2 '..' symlink-traversal closure across FLEET_CI_REPO_DIR, git_top, ci-local.sh $0, & test-ci-local.sh $0
#      (separate $dd_test_repo keeps $dd_repo/scripts/test-ci-local.sh as stub exit 0 -> zero fork-bomb!)
local dd_root="$FX_DIR/dotdot"
local dd_real_sub="$dd_root/real_sub"
local dd_other_sub="$dd_root/other_sub"
local dd_sym_sub="$dd_root/sym_sub"
local dd_repo="$dd_root/repo"
local dd_test_repo="$dd_root/test-repo"
mkdir -p -m 700 -- "$dd_real_sub" "$dd_other_sub" "$dd_test_repo/scripts"
ln -s "$dd_real_sub" "$dd_sym_sub"

populate_stub_repo "$dd_repo"
cp -- "$CI_LOCAL" "$dd_repo/scripts/ci-local.sh"
chmod 0755 -- "$dd_repo/scripts/ci-local.sh"
init_git_fixture "$dd_repo"

cp -- "$test_script" "$dd_test_repo/scripts/test-ci-local.sh"
chmod 0755 -- "$dd_test_repo/scripts/test-ci-local.sh"

# (a) Negative: FLEET_CI_REPO_DIR with absolute & non-leading relative '..' MUST fail closed
local bad_repo
for bad_repo in "$dd_root/sym_sub/../repo" "sym_sub/../repo" "./sym_sub/../repo"; do
  run_adv none 15 "$dd_root" "$out_f" "$err_f" \
    "HOME=$FX_HOME" "PATH=$FX_BIN" "TMPDIR=$FX_TMP" \
    "FLEET_CI_REPO_DIR=$bad_repo" "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
    -- "$REAL_BASH" -- "$CI_LOCAL"
  (( LAST_RC == 1 )) || fail "21.2 FLEET_CI_REPO_DIR='$bad_repo' expected rc=1, got $LAST_RC"
  grep -Fq "refusing '..' component in repository directory" "$err_f" \
    || fail "21.2 FLEET_CI_REPO_DIR='$bad_repo' unexpected err: $(cat -- "$err_f")"
done

run_adv none 15 "$dd_other_sub" "$out_f" "$err_f" \
  "HOME=$FX_HOME" "PATH=$FX_BIN" "TMPDIR=$FX_TMP" \
  "FLEET_CI_REPO_DIR=../sym_sub/../repo" "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
  -- "$REAL_BASH" -- "$CI_LOCAL"
(( LAST_RC == 1 )) || fail "21.2 FLEET_CI_REPO_DIR='../sym_sub/../repo' expected rc=1, got $LAST_RC"
grep -Fq "refusing '..' component in repository directory" "$err_f" \
  || fail "21.2 FLEET_CI_REPO_DIR='../sym_sub/../repo' unexpected err: $(cat -- "$err_f")"

# (b) Negative & Positive: git_top (git rev-parse --show-toplevel) '..' closure
local git_top_bin="$FX_DIR/dd-git-top-bin"
cp -a -- "$FX_BIN" "$git_top_bin"
rm -f -- "$git_top_bin/git"
cat > "$git_top_bin/git" <<EOF
#!${REAL_BASH}
if [[ "\${1:-}" == "rev-parse" && "\${2:-}" == "--show-toplevel" ]]; then
  printf '%s\n' "\${STUB_GIT_TOP}"
  exit 0
fi
exec "${REAL_GIT}" "\$@"
EOF
chmod 0755 -- "$git_top_bin/git"

local bad_top
for bad_top in "$dd_root/sym_sub/../repo" "src/.." "./src/.."; do
  run_adv none 15 "$dd_repo" "$out_f" "$err_f" \
    "HOME=$FX_HOME" "PATH=$git_top_bin" "TMPDIR=$FX_TMP" \
    "FLEET_CI_REPO_DIR=$dd_repo" "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
    "STUB_GIT_TOP=$bad_top" \
    -- "$REAL_BASH" -- "$CI_LOCAL"
  (( LAST_RC == 1 )) || fail "21.2 git_top='$bad_top' expected rc=1, got $LAST_RC"
  grep -Fq "refusing '..' component in git toplevel" "$err_f" \
    || fail "21.2 git_top='$bad_top' unexpected err: $(cat -- "$err_f")"
done

run_adv none 30 "$dd_repo" "$out_f" "$err_f" \
  "HOME=$FX_HOME" "PATH=$git_top_bin" "TMPDIR=$FX_TMP" \
  "FLEET_CI_REPO_DIR=$dd_repo" "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
  "STUB_GIT_TOP=../repo" \
  -- "$REAL_BASH" -- "$CI_LOCAL"
(( LAST_RC == 0 )) || fail "21.2 clean leading git_top='../repo' failed (rc=$LAST_RC) err=$(cat -- "$err_f")"
grep -Fq "ALL STAGES PASSED" "$out_f" || fail "21.2 git_top='../repo' missing ALL STAGES PASSED"
assert_no_scratch_leaks "21.2 git_top='../repo'" 1 "$FX_TMP" "$FX_HOME" "$out_f"

# (c) Negative: ci-local.sh $0 traversing sym_sub/../repo under BASHOPTS=bash_source_fullpath (FLEET_CI_REPO_DIR unset)
local bad_inv
for bad_inv in \
  "$dd_root/sym_sub/../repo/scripts/ci-local.sh" \
  "sym_sub/../repo/scripts/ci-local.sh" \
  "./sym_sub/../repo/scripts/ci-local.sh"; do
  run_adv none 15 "$dd_root" "$out_f" "$err_f" \
    "HOME=$FX_HOME" "PATH=$FX_BIN" "TMPDIR=$FX_TMP" \
    "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
    "BASHOPTS=bash_source_fullpath" \
    -- "$REAL_BASH" -- "$bad_inv"
  (( LAST_RC == 1 )) || fail "21.2 ci-local.sh \$0='$bad_inv' expected rc=1, got $LAST_RC"
  grep -Eq "refusing '\.\.' component in (script|invoked script) directory" "$err_f" \
    || fail "21.2 ci-local.sh \$0='$bad_inv' unexpected err: $(cat -- "$err_f")"
done

run_adv none 15 "$dd_other_sub" "$out_f" "$err_f" \
  "HOME=$FX_HOME" "PATH=$FX_BIN" "TMPDIR=$FX_TMP" \
  "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
  "BASHOPTS=bash_source_fullpath" \
  -- "$REAL_BASH" -- "../sym_sub/../repo/scripts/ci-local.sh"
(( LAST_RC == 1 )) || fail "21.2 ci-local.sh \$0='../sym_sub/../...' expected rc=1, got $LAST_RC"
grep -Eq "refusing '\.\.' component in (script|invoked script) directory" "$err_f" \
  || fail "21.2 ci-local.sh \$0='../sym_sub/../...' unexpected err: $(cat -- "$err_f")"

# (d) Negative: test-ci-local.sh $0 traversing sym_sub/../test-repo under BASHOPTS=bash_source_fullpath (double-fused!)
for bad_inv in \
  "$dd_root/sym_sub/../test-repo/scripts/test-ci-local.sh" \
  "sym_sub/../test-repo/scripts/test-ci-local.sh" \
  "./sym_sub/../test-repo/scripts/test-ci-local.sh"; do
  run_adv none 15 "$dd_root" "$out_f" "$err_f" \
    "HOME=$missing_home" "PATH=$FX_BIN" "_OMATAINER_CI_TEST_ACTIVE=1" \
    "BASHOPTS=bash_source_fullpath" \
    -- "$REAL_BASH" -- "$bad_inv"
  (( LAST_RC == 1 )) || fail "21.2 test-ci-local.sh \$0='$bad_inv' expected rc=1, got $LAST_RC"
  grep -Eq "refusing '\.\.' component in (test script|invoked test script) directory" "$err_f" \
    || fail "21.2 test-ci-local.sh \$0='$bad_inv' unexpected err: $(cat -- "$err_f")"
done

run_adv none 15 "$dd_other_sub" "$out_f" "$err_f" \
  "HOME=$missing_home" "PATH=$FX_BIN" "_OMATAINER_CI_TEST_ACTIVE=1" \
  "BASHOPTS=bash_source_fullpath" \
  -- "$REAL_BASH" -- "../sym_sub/../test-repo/scripts/test-ci-local.sh"
(( LAST_RC == 1 )) || fail "21.2 test-ci-local.sh \$0='../sym_sub/../...' expected rc=1, got $LAST_RC"
grep -Eq "refusing '\.\.' component in (test script|invoked test script) directory" "$err_f" \
  || fail "21.2 test-ci-local.sh \$0='../sym_sub/../...' unexpected err: $(cat -- "$err_f")"

# (e) Positive: clean leading ../repo & ./../repo via FLEET_CI_REPO_DIR and $0 (both scripts) MUST pass cleanly
local good_dd
for good_dd in "../repo" "./../repo"; do
  run_adv none 30 "$dd_other_sub" "$out_f" "$err_f" \
    "HOME=$FX_HOME" "PATH=$FX_BIN" "TMPDIR=$FX_TMP" \
    "FLEET_CI_REPO_DIR=$good_dd" "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
    -- "$REAL_BASH" -- "$CI_LOCAL"
  (( LAST_RC == 0 )) || fail "21.2 clean FLEET_CI_REPO_DIR='$good_dd' failed (rc=$LAST_RC) err=$(cat -- "$err_f")"
  grep -Fq "ALL STAGES PASSED" "$out_f" || fail "21.2 clean FLEET_CI_REPO_DIR='$good_dd' missing ALL STAGES PASSED"
  assert_no_scratch_leaks "21.2 clean FLEET_CI_REPO_DIR='$good_dd'" 1 "$FX_TMP" "$FX_HOME" "$out_f"
done

for good_dd in "../repo/scripts/ci-local.sh" "./../repo/scripts/ci-local.sh"; do
  run_adv none 30 "$dd_other_sub" "$out_f" "$err_f" \
    "HOME=$FX_HOME" "PATH=$FX_BIN" "TMPDIR=$FX_TMP" \
    "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
    -- "$REAL_BASH" -- "$good_dd"
  (( LAST_RC == 0 )) || fail "21.2 clean ci-local.sh \$0='$good_dd' failed (rc=$LAST_RC) err=$(cat -- "$err_f")"
  grep -Fq "ALL STAGES PASSED" "$out_f" || fail "21.2 clean ci-local.sh \$0='$good_dd' missing ALL STAGES PASSED"
  assert_no_scratch_leaks "21.2 clean ci-local.sh \$0='$good_dd'" 1 "$FX_TMP" "$FX_HOME" "$out_f"
done

for good_dd in "../test-repo/scripts/test-ci-local.sh" "./../test-repo/scripts/test-ci-local.sh"; do
  run_adv none 15 "$dd_other_sub" "$out_f" "$err_f" \
    "HOME=$missing_home" "PATH=$FX_BIN" "_OMATAINER_CI_TEST_ACTIVE=1" \
    -- "$REAL_BASH" -- "$good_dd"
  (( LAST_RC == 1 )) || fail "21.2 clean test-ci-local.sh \$0='$good_dd' expected recursion-guard rc=1, got $LAST_RC"
  grep -Fq "Refusing nested recursive invocation of scripts/test-ci-local.sh" "$err_f" \
    || fail "21.2 clean test-ci-local.sh \$0='$good_dd' unexpected err: $(cat -- "$err_f")"
done

_cleanup_g21
pass "3fed0a7 3-site (4-branch) hostile mktemp _mk_dir/_mk_rc/_mk_canon + bidirectional repo-overlap and '..' symlink-traversal closure"
}

# Run all 21 isolated regression groups in parallel (bounded by CI_TEST_JOBS
# and available RAM so 5 GB RAM / zram hosts never swap-thrash).
CI_TEST_JOBS="${_REQ_TEST_JOBS:-}"
if [[ -z "$CI_TEST_JOBS" ]]; then
  _cpus="$(nproc 2>/dev/null || echo 4)"
  if [[ "$_cpus" =~ ^[1-9][0-9]*$ ]]; then
    CI_TEST_JOBS="$_cpus"
  else
    CI_TEST_JOBS=4
  fi
  _total_mb=0
  _avail_mb=0
  if [[ -r /proc/meminfo ]]; then
    _total_mb="$(awk '$1 == "MemTotal:" { printf "%d\n", int($2 / 1024); exit }' /proc/meminfo)"
    _avail_mb="$(awk '$1 == "MemAvailable:" { printf "%d\n", int($2 / 1024); exit }' /proc/meminfo)"
  fi
  if [[ "$_total_mb" =~ ^[0-9]+$ ]] && (( _total_mb > 0 && _total_mb < 8192 )); then
    if [[ "$_avail_mb" =~ ^[0-9]+$ ]] && (( _avail_mb > 0 && _avail_mb < 1536 )); then
      if (( CI_TEST_JOBS > 2 )); then CI_TEST_JOBS=2; fi
    else
      if (( CI_TEST_JOBS > 3 )); then CI_TEST_JOBS=3; fi
    fi
  else
    if (( CI_TEST_JOBS > 8 )); then CI_TEST_JOBS=8; fi
  fi
fi
[[ "$CI_TEST_JOBS" =~ ^[1-9][0-9]*$ ]] || fail "CI_TEST_JOBS must be a positive integer (got '$CI_TEST_JOBS')"

TEST_GROUPS=(group_1 group_2 group_3 group_4 group_5 group_6 group_7 group_8 group_9 group_10 group_11 group_12 group_13 group_14 group_15 group_16 group_17 group_18 group_19 group_20 group_21)
# Launch heaviest groups first (LPT: 17 has ~100 tool-decoy runs; 20/21 run 3fed0a7 regressions), then report 1..21 in order.
LAUNCH_GROUPS=(group_17 group_20 group_21 group_19 group_18 group_16 group_14 group_13 group_12 group_11 group_15 group_7 group_9 group_6 group_2 group_5 group_4 group_8 group_1 group_3 group_10)
(( ${#LAUNCH_GROUPS[@]} == ${#TEST_GROUPS[@]} )) || fail "LAUNCH_GROUPS and TEST_GROUPS count mismatch"
declare -A _SEEN_LAUNCH=()
declare -A _VALID_GROUPS=()
for g in "${TEST_GROUPS[@]}"; do
  _VALID_GROUPS["$g"]=1
done
for g in "${LAUNCH_GROUPS[@]}"; do
  [[ -n "${_VALID_GROUPS[$g]:-}" ]] || fail "Unknown group in LAUNCH_GROUPS: $g"
  [[ -z "${_SEEN_LAUNCH[$g]:-}" ]] || fail "Duplicate group in LAUNCH_GROUPS: $g"
  _SEEN_LAUNCH["$g"]=1
done
(( ${#_SEEN_LAUNCH[@]} == ${#TEST_GROUPS[@]} )) || fail "LAUNCH_GROUPS missing one or more TEST_GROUPS"
declare -A GROUP_BY_PID=()
declare -A GROUP_RCS=()

BEFORE_OMA_TMP="$TEST_ROOT/_before_oma_tmp.txt"
AFTER_OMA_TMP="$TEST_ROOT/_after_oma_tmp.txt"
"$FIND_BIN" /tmp -maxdepth 1 -name 'oma-*' -print 2>/dev/null | sort > "$BEFORE_OMA_TMP" || true

_reap_one() {
  (( ${#ACTIVE_PIDS[@]} > 0 )) || return 0
  local done_pid="" rc=0
  if (( BASH_VERSINFO[0] > 5 || (BASH_VERSINFO[0] == 5 && BASH_VERSINFO[1] >= 1) )); then
    wait -n -p done_pid "${ACTIVE_PIDS[@]}" || rc=$?
    if [[ -z "$done_pid" || -z "${GROUP_BY_PID[$done_pid]+x}" ]]; then
      done_pid="${ACTIVE_PIDS[0]}"
      rc=0
      wait "$done_pid" || rc=$?
    fi
  else
    done_pid="${ACTIVE_PIDS[0]}"
    wait "$done_pid" || rc=$?
  fi
  local done_group="${GROUP_BY_PID[$done_pid]}"
  GROUP_RCS["$done_group"]="$rc"
  unset 'GROUP_BY_PID[$done_pid]'
  local -a next_active=()
  local p=""
  for p in "${ACTIVE_PIDS[@]}"; do
    if [[ "$p" != "$done_pid" ]]; then
      next_active+=("$p")
    fi
  done
  ACTIVE_PIDS=("${next_active[@]}")
}

for g in "${LAUNCH_GROUPS[@]}"; do
  while (( ${#ACTIVE_PIDS[@]} >= CI_TEST_JOBS )); do
    _reap_one
  done
  rm -f -- "$TEST_ROOT/_${g}.ok"
  (
    trap - EXIT INT TERM HUP
    CLEANUP_DONE=1
    ACTIVE_PIDS=()
    "$g"
    : > "$TEST_ROOT/_${g}.ok"
  ) >"$TEST_ROOT/_${g}.log" 2>&1 &
  pid=$!
  GROUP_BY_PID["$pid"]="$g"
  ACTIVE_PIDS+=("$pid")
done

while (( ${#ACTIVE_PIDS[@]} > 0 )); do
  _reap_one
done

ANY_FAILED=0
for g in "${TEST_GROUPS[@]}"; do
  rc="${GROUP_RCS[$g]:-1}"
  has_ok=0
  if [[ -f "$TEST_ROOT/_${g}.ok" ]]; then
    has_ok=1
  fi
  if (( rc == 0 && has_ok == 1 )); then
    cat -- "$TEST_ROOT/_${g}.log"
    PASS_COUNT=$((PASS_COUNT + 1))
  else
    if [[ -s "$TEST_ROOT/_${g}.log" ]]; then
      cat -- "$TEST_ROOT/_${g}.log" >&2 || true
    fi
    printf 'FAIL: %s failed (exit=%s, ok_sentinel=%d)\n' "$g" "$rc" "$has_ok" >&2 || true
    ANY_FAILED=1
  fi
done

"$FIND_BIN" /tmp -maxdepth 1 -name 'oma-*' -print 2>/dev/null | sort > "$AFTER_OMA_TMP" || true
if ! diff -u "$BEFORE_OMA_TMP" "$AFTER_OMA_TMP" >/dev/null 2>&1; then
  printf 'FAIL: leaked /tmp/oma-* directories detected after test run:\n' >&2 || true
  diff -u "$BEFORE_OMA_TMP" "$AFTER_OMA_TMP" >&2 || true
  ANY_FAILED=1
fi

if (( ANY_FAILED != 0 || PASS_COUNT != ${#TEST_GROUPS[@]} )); then
  exit 1
fi

printf '\nALL %d CI-LOCAL REGRESSION GROUPS PASSED\n' "$PASS_COUNT"
