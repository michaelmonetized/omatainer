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
# skipping version-manager shims (e.g. mise/asdf/vp) that fail inside sandboxed HOMEs.
resolve_bin() {
  local name="$1"
  local found="" resolved="" dir="" dir_norm=""
  local -a search_dirs=()
  IFS=':' read -r -a search_dirs <<< "${PATH:-}"
  search_dirs+=("/usr/local/bin" "/usr/bin" "/bin")
  if [[ -n "${HOME:-}" ]]; then
    search_dirs+=("$HOME/.local/bin")
  fi
  for dir in "${search_dirs[@]}"; do
    [[ -n "$dir" && "$dir" == /* ]] || continue
    dir_norm="$dir"
    while [[ "$dir_norm" == *"//"* ]]; do
      dir_norm="${dir_norm//\/\//\/}"
    done
    while [[ "$dir_norm" != "/" && "$dir_norm" == */ ]]; do
      dir_norm="${dir_norm%/}"
    done
    case "$dir_norm" in
      */mise/shims|*/.asdf/shims|*/asdf/shims|*/.vite-plus/bin) continue ;;
    esac
    [[ -f "$dir_norm/$name" && -x "$dir_norm/$name" ]] || continue
    resolved="$(readlink -f -- "$dir_norm/$name" 2>/dev/null || true)"
    [[ -n "$resolved" && -f "$resolved" && -x "$resolved" ]] || continue
    case "$resolved" in
      */mise/shims/*|*/.asdf/shims/*|*/asdf/shims/*|*/.vite-plus/bin/*) continue ;;
    esac
    case "$(basename -- "$resolved")" in
      mise|asdf|vp|shim) continue ;;
    esac
    printf '%s\n' "$resolved"
    return 0
  done
  if found="$(type -P -- "$name" 2>/dev/null)" && [[ "$found" == /* && -f "$found" && -x "$found" ]]; then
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
REAL_CAT="$(resolve_bin cat)"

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
        "shopt", "export", "exec", "printf", "exit", "wait", "env",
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

# 14.3 gitleaks decoys: non-exec, FIFO-only, FIFO-before-real, mise-symlink-only, mise-symlink-before-real, shim-dir-only
local gl_nonexec="$FX_DIR/gl-nonexec"
local gl_fifo="$FX_DIR/gl-fifo"
local gl_mise="$FX_DIR/gl-mise"
local gl_shim="$FX_DIR/gl-shim/mise/shims"
mkdir -p -m 700 -- "$gl_nonexec" "$gl_fifo" "$gl_mise" "$gl_shim"
printf '#!%s\nexit 0\n' "$REAL_BASH" > "$gl_nonexec/gitleaks"
chmod 0644 "$gl_nonexec/gitleaks"
mkfifo -m 0755 "$gl_fifo/gitleaks"
ln -s "$fake_mise_real/mise" "$gl_mise/gitleaks"
ln -s "$REAL_GITLEAKS" "$gl_shim/gitleaks"

local g_spec g_lbl g_path
for g_spec in \
  "nonexec|$gl_nonexec:$no_gl_bin" \
  "fifo_only|$gl_fifo:$no_gl_bin" \
  "fifo_before_real|$gl_fifo:$FX_BIN" \
  "mise_symlink_only|$gl_mise:$no_gl_bin" \
  "mise_symlink_before_real|$gl_mise:$FX_BIN" \
  "shim_dir_only|$gl_shim:$no_gl_bin"; do
  IFS='|' read -r g_lbl g_path <<< "$g_spec"
  run_adv none 15 "$FX_REPO" "$out_f" "$err_f" \
    "HOME=$FX_HOME" \
    "PATH=$g_path" \
    "TMPDIR=$FX_TMP" \
    "FLEET_CI_REPO_DIR=$FX_REPO" \
    "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
    -- "$REAL_BASH" -- "$CI_LOCAL"
  (( LAST_RC == 1 )) || fail "14.3 gitleaks $g_lbl expected rc=1, got $LAST_RC err=$(cat -- "$err_f")"
  grep -Fq "gitleaks is required on PATH" "$err_f" \
    || fail "14.3 gitleaks $g_lbl unexpected stderr: $(cat -- "$err_f")"
  [[ ! -s "$mise_hits" ]] || fail "14.3 gitleaks $g_lbl executed mise decoy!"
  assert_no_scratch_leaks "14.3 gitleaks $g_lbl" 0 "$FX_TMP" "$FX_HOME" "$out_f"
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

# 14.4 git & cargo FIFO decoys (both fifo_only and fifo_before_real fail closed without hanging)
local git_fifo="$FX_DIR/git-fifo"
local cargo_fifo="$FX_DIR/cargo-fifo"
mkdir -p -m 700 -- "$git_fifo" "$cargo_fifo"
mkfifo -m 0755 "$git_fifo/git"
mkfifo -m 0755 "$cargo_fifo/cargo"

for g_spec in "git_fifo_only|$git_fifo:$no_git_bin|git is not found" \
              "git_fifo_before_real|$git_fifo:$FX_BIN|git is not found" \
              "cargo_fifo_only|$cargo_fifo:$no_cargo_bin|Required tool not found on PATH: cargo" \
              "cargo_fifo_before_real|$cargo_fifo:$FX_BIN|Required tool not found on PATH: cargo"; do
  IFS='|' read -r g_lbl g_path g_msg <<< "$g_spec"
  run_adv none 15 "$FX_REPO" "$out_f" "$err_f" \
    "HOME=$FX_HOME" \
    "PATH=$g_path" \
    "TMPDIR=$FX_TMP" \
    "FLEET_CI_REPO_DIR=$FX_REPO" \
    "_OMATAINER_CI_ACTIVE_REPO=$active_repo" \
    -- "$REAL_BASH" -- "$CI_LOCAL"
  (( LAST_RC == 1 )) || fail "14.4 $g_lbl expected rc=1, got $LAST_RC err=$(cat -- "$err_f")"
  grep -Fq "$g_msg" "$err_f" || fail "14.4 $g_lbl unexpected stderr: $(cat -- "$err_f")"
  assert_no_scratch_leaks "14.4 $g_lbl" 0 "$FX_TMP" "$FX_HOME" "$out_f"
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
"${REAL_PYTHON3}" -I -B - <<'PY'
import os, sys
banned = {
    "EXECIGNORE", "BASH_COMPAT", "_fleet_ci_fd0", "_fleet_ci_fd1", "_fleet_ci_fd2",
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
    "EXECIGNORE", "BASH_COMPAT", "_fleet_ci_fd0", "_fleet_ci_fd1", "_fleet_ci_fd2",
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
  "EXECIGNORE=*" \
  "BASH_COMPAT=4.2" \
  "_fleet_ci_fd0=99" \
  "_fleet_ci_fd1=99" \
  "_fleet_ci_fd2=99" \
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

# Run all 15 isolated regression groups in parallel (bounded by CI_TEST_JOBS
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

TEST_GROUPS=(group_1 group_2 group_3 group_4 group_5 group_6 group_7 group_8 group_9 group_10 group_11 group_12 group_13 group_14 group_15)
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
