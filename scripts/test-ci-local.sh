#!/usr/bin/env bash
# Offline regression test suite for scripts/ci-local.sh (R2 fail-closed parity).
# Runs completely isolated on synthetic temp fixtures with stubbed Cargo and
# real bash/python3/git/gitleaks; never mutates the repository or host HOME.
set -euo pipefail

SCRIPT_SOURCE="${BASH_SOURCE[0]}"
[[ -f "$SCRIPT_SOURCE" && ! -L "$SCRIPT_SOURCE" ]] || {
  printf 'FAIL: missing or symlinked test script: %s\n' "$SCRIPT_SOURCE" >&2
  exit 1
}
ROOT="$(CDPATH='' cd -- "$(dirname -- "$SCRIPT_SOURCE")/.." && pwd -P)"
CI_LOCAL="$ROOT/scripts/ci-local.sh"

PASS_COUNT=0
FAIL_COUNT=0
TEST_ROOT=""
CLEANUP_DONE=0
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
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

# Resolve required real host binaries once before constructing isolated PATHs,
# skipping version-manager shims (e.g. mise) that fail inside sandboxed HOMEs.
resolve_bin() {
  local name="$1"
  local found="" resolved="" dir=""
  local -a search_dirs=()
  IFS=':' read -r -a search_dirs <<< "${PATH:-}"
  search_dirs+=("/usr/local/bin" "/usr/bin" "/bin")
  if [[ -n "${HOME:-}" ]]; then
    search_dirs+=("$HOME/.local/bin")
  fi
  for dir in "${search_dirs[@]}"; do
    [[ -n "$dir" && -x "$dir/$name" && ! -d "$dir/$name" ]] || continue
    case "$dir" in
      */mise/shims|*/.asdf/shims) continue ;;
    esac
    resolved="$(readlink -f -- "$dir/$name" 2>/dev/null || true)"
    [[ -n "$resolved" && -x "$resolved" ]] || continue
    case "$(basename -- "$resolved")" in
      mise|asdf|shim) continue ;;
    esac
    printf '%s\n' "$resolved"
    return 0
  done
  if found="$(command -v "$name" 2>/dev/null)" && [[ "$found" == /* && -x "$found" && ! -d "$found" ]]; then
    readlink -f -- "$found"
    return 0
  fi
  fail "required host binary not found on PATH: $name"
}

REAL_BASH="$(resolve_bin bash)"
REAL_PYTHON3="$(resolve_bin python3)"
REAL_GIT="$(resolve_bin git)"
REAL_GITLEAKS="$(resolve_bin gitleaks)"
REAL_PRINTF="$(resolve_bin printf)"

# Pick a disk-backed scratch parent disjoint from $ROOT (never /tmp tmpfs).
SCRATCH_PARENT=""
if [[ -n "${TMPDIR:-}" && -d "$TMPDIR" && ! -L "$TMPDIR" ]]; then
  cand="$(readlink -f -- "$TMPDIR")"
  cand_fs="$(LC_ALL=C stat -f -c '%T' -- "$cand" 2>/dev/null || true)"
  if [[ "$cand" != "$ROOT" && "$cand" != "$ROOT/"* && "$cand_fs" != "tmpfs" && "$cand_fs" != "ramfs" ]]; then
    SCRATCH_PARENT="$cand"
  fi
fi
if [[ -z "$SCRATCH_PARENT" ]]; then
  [[ -n "${HOME:-}" && -d "$HOME" && ! -L "$HOME" ]] || fail "HOME must be a non-symlink directory"
  home_real="$(readlink -f -- "$HOME")"
  mkdir -p -- "$home_real/.cache"
  SCRATCH_PARENT="$home_real/.cache"
fi

old_umask="$(umask)"
umask 077
TEST_ROOT="$(mktemp -d -- "$SCRATCH_PARENT/omatainer-ci-test.XXXXXX")"
umask "$old_umask"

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
    dirname basename env awk grep sed tr cat uname sort tail head ls stat wc readlink; do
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
#!/usr/bin/env bash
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
    printf -- '--- output (%s) ---\n%s\n---\n' "$label" "$LAST_OUT" >&2
    fail "$label: expected exit code $expected, got $LAST_RC"
  fi
}

assert_match() {
  local pattern="$1"
  local label="$2"
  if ! grep -Eq -- "$pattern" <<< "$LAST_OUT"; then
    printf -- '--- output (%s) ---\n%s\n---\n' "$label" "$LAST_OUT" >&2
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
        "shopt", "export", "exec", "printf", "exit", "wait", "env",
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
  local label="$1" expect_banner="$2" fx_tmp="$3" fx_home="$4"
  [[ -d "$fx_tmp" ]] || fail "$label: caller TMPDIR ($fx_tmp) missing after exit"
  if [[ -n "$(ls -A "$fx_tmp")" ]]; then
    fail "$label: leaked scratch entries in caller TMPDIR ($fx_tmp): $(ls -A "$fx_tmp")"
  fi
  if [[ -d "$fx_home/.cache" && -n "$(ls -A "$fx_home/.cache")" ]]; then
    fail "$label: leaked scratch entries in HOME/.cache ($fx_home/.cache): $(ls -A "$fx_home/.cache")"
  fi
  local td=""
  if [[ "$LAST_OUT" =~ test_tmpdir=([^[:space:]]+) ]]; then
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
    "POSIXLY_CORRECT", "TMOUT", "SHELLOPTS", "BASHOPTS",
    "GLOBIGNORE", "FUNCNEST", "BASH_COMPAT", "BASH_XTRACEFD", "PS4",
    "TAR_OPTIONS", "GZIP", "CI_WORK", "EMPTY_IGNORE", "STRICT", "REPO_DIR",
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
    "POSIXLY_CORRECT", "TMOUT", "SHELLOPTS", "BASHOPTS",
    "GLOBIGNORE", "FUNCNEST", "BASH_COMPAT", "BASH_XTRACEFD", "PS4",
    "TAR_OPTIONS", "GZIP", "CI_WORK", "EMPTY_IGNORE", "STRICT", "REPO_DIR",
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

# Run all 11 isolated regression groups in parallel (bounded by CI_TEST_JOBS
# and available RAM so 5 GB RAM / zram hosts never swap-thrash).
CI_TEST_JOBS="${CI_TEST_JOBS:-}"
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

TEST_GROUPS=(group_1 group_2 group_3 group_4 group_5 group_6 group_7 group_8 group_9 group_10 group_11)
declare -A GROUP_BY_PID=()
declare -A GROUP_RCS=()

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

for g in "${TEST_GROUPS[@]}"; do
  while (( ${#ACTIVE_PIDS[@]} >= CI_TEST_JOBS )); do
    _reap_one
  done
  rm -f -- "$TEST_ROOT/_${g}.ok"
  (
    trap - EXIT INT TERM HUP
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
      cat -- "$TEST_ROOT/_${g}.log" >&2
    fi
    printf 'FAIL: %s failed (exit=%s, ok_sentinel=%d)\n' "$g" "$rc" "$has_ok" >&2
    ANY_FAILED=1
  fi
done

if (( ANY_FAILED != 0 || PASS_COUNT != ${#TEST_GROUPS[@]} )); then
  exit 1
fi

printf '\nALL %d CI-LOCAL REGRESSION GROUPS PASSED\n' "$PASS_COUNT"
