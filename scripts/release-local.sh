#!/usr/bin/env bash
if [ -z "${BASH_VERSION:-}" ]; then
  printf 'error: release-local.sh requires bash (run: bash scripts/release-local.sh)\n' >&2
  exit 1
fi
set -euo pipefail

# Reproducible local test, Ubuntu 22.04 (glibc <= 2.35) container build,
# sandboxed installer verification, and atomic GitHub Release publisher.

readonly REPO_SLUG="michaelmonetized/omatainer"
readonly DEFAULT_TARGET="x86_64-unknown-linux-gnu"
readonly CONTAINER_IMAGE="public.ecr.aws/ubuntu/ubuntu:22.04@sha256:b682e31336cc8e0a73ed91ab32b7a95e32591c5ff09994490a20accf9b3600f9"
readonly -a BUILDER_APT_PACKAGES=(
  build-essential
  pkg-config
  libasound2-dev
  ca-certificates
)
readonly -a ALLOWED_DT_NEEDED=(
  libasound.so.2
  libgcc_s.so.1
  libm.so.6
  libc.so.6
  ld-linux-x86-64.so.2
)
readonly -a REQUIRED_DT_NEEDED=(
  libasound.so.2
  libc.so.6
)
readonly MAX_GLIBC_VERSION="2.35"
readonly EXPECTED_GIT_AUTHOR_NAME="Michael C. Hurley"
readonly EXPECTED_GIT_AUTHOR_EMAIL="michaelmonetized@gmail.com"
readonly SEMVER_RE='^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-[0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*)?$'
readonly TARGET_RE='^[a-z0-9_]+-[a-z0-9_]+-[a-z0-9_]+(-[a-z0-9_]+)?$'
readonly NETWORK_RE='^[a-zA-Z0-9._:/=-]+$'
readonly MAX_METADATA_BYTES=262144

ROOT="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
CALLER_PWD="$(pwd -P)"

TAG=""
VERSION=""
TARGET="$DEFAULT_TARGET"
DO_PUBLISH=0
DO_VERIFY_PUBLISHED=0
SKIP_CHECKS=0
STRICT_FMT=0
STRICT_CLIPPY=0
REBUILD_IMAGE=0
CLEAN_CACHE=0
RUNTIME_REQ="auto"
RUNTIME=""
RUNTIME_FLAVOR=""
RUNTIME_ROOTLESS="false"
JOBS=""
CACHE_DIR_ARG=""
OUT_DIR_ARG=""
CONTAINER_NETWORK=""

CACHE_DIR=""
OUT_DIR=""
RUN_TMP=""
STAGE_DIST=""
LOG_FILE=""
TOOLCHAIN_REAL=""
BUILDER_IMAGE=""
BUILDER_IMAGE_ID=""
CONTAINER_NAME=""
BIN_PATH=""
TARBALL_NAME=""
EXPECTED_COMMIT_SHA=""
SOURCE_DATE_EPOCH_VAL=""
TAG_OBJECT_SHA=""
RELEASE_TITLE=""
RELEASE_URL=""

DRAFT_CREATE_STARTED=0
CREATED_DRAFT_ID=""
PUBLISHED=0
CLEANUP_DONE=0
LOCK_HELD=0
STAGING_TEMPS=()

FMT_STATUS="skipped"
CLIPPY_STATUS="skipped"
CARGO_TEST_STATUS="skipped"
INSTALL_TEST_STATUS="skipped"
INTEGRITY_STATUS="not-run"
WORKFLOW_STATE="not-checked"
ELF_SUMMARY="not-run"
SANDBOX_STATUS="not-run"
PUBLIC_VERIFY_STATUS="not-run"

usage() {
  cat <<'EOF'
Usage: scripts/release-local.sh [OPTIONS]

Build, verify, and optionally publish an Omatainer Linux x86_64 release locally
inside a digest-pinned Ubuntu 22.04 (glibc <= 2.35) container.

By default, runs local checks, builds and packages into --out-dir, and executes
sandboxed install.sh verification without making any git or GitHub mutations.

Options:
  --tag <vX.Y.Z>              Release tag (default: v<Cargo.toml version>)
  --target <triple>           Target triple (default: x86_64-unknown-linux-gnu)
  --publish                   Tag, push main + tag atomically, publish GitHub Release,
                              and verify public URLs end-to-end
  --verify-published          Read-only post-publish verification against GitHub
                              (skips container build; mutually exclusive with --publish)
  --runtime <auto|podman|docker>
                              Container runtime selection (default: auto)
  --jobs <N>                  Cargo build parallelism (default: auto-sized for RAM)
  --cache-dir <dir>           Disk-backed build cache dir
                              (default: ${XDG_CACHE_HOME:-~/.cache}/omatainer-release)
  --out-dir <dir>             Output artifact directory (default: <repo>/dist)
  --strict-fmt                Fail if cargo fmt --check reports diffs (default: warn)
  --strict-clippy             Pass -D warnings to cargo clippy
  --skip-checks               Skip slow host cargo/test-install checks (build-only;
                              rejected with --publish or --verify-published)
  --rebuild-image             Force rebuilding the local Ubuntu 22.04 builder image
  --clean-cache               Wipe cached container target directory before building
  --container-network <mode>  Optional network mode for builder image apt-get build
  -h, --help                  Show this help message

Examples:
  bash scripts/release-local.sh                 # Local check, build, and sandbox verify
  bash scripts/release-local.sh --tag v0.1.2    # Pin tag explicitly (no git/GitHub changes)
  bash scripts/release-local.sh --publish       # Full verify, build, tag, push, and publish
  bash scripts/release-local.sh --verify-published --tag v0.1.2
EOF
}

log_line() {
  if [[ -n "$LOG_FILE" && ! -L "$LOG_FILE" ]]; then
    printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >> "$LOG_FILE" 2>/dev/null || true
  fi
}

die() {
  printf 'error: %s\n' "$*" >&2
  log_line "ERROR: $*"
  exit 1
}

warn() {
  printf 'warning: %s\n' "$*" >&2
  log_line "WARN: $*"
}

info() {
  printf '==> %s\n' "$*"
  log_line "INFO: $*"
}

init_color_env() {
  if [[ ! -t 1 || ! -t 2 || -n "${NO_COLOR:-}" ]]; then
    export NO_COLOR=1
    export CARGO_TERM_COLOR=never
    export BUILDKIT_PROGRESS=plain
  fi
}

has_control_chars() {
  local val="$1"
  [[ "$val" == *$'\n'* || "$val" == *$'\r'* ]] && return 0
  LC_ALL=C bash -c '[[ "$1" =~ [[:cntrl:]] ]]' _ "$val"
}

validate_semver_tag() {
  local tag="$1"
  LC_ALL=C bash -c '[[ "$1" =~ $2 ]]' _ "$tag" "$SEMVER_RE"
}

run_low_prio() {
  local -a prefix=()
  if command -v nice >/dev/null 2>&1; then
    prefix+=(nice -n 10)
  fi
  if command -v ionice >/dev/null 2>&1; then
    prefix+=(ionice -c 2 -n 7)
  fi
  if [[ "$LOCK_HELD" -eq 1 ]]; then
    "${prefix[@]}" "$@" 9>&-
  else
    "${prefix[@]}" "$@"
  fi
}

run_unlocked() {
  if [[ "$LOCK_HELD" -eq 1 ]]; then
    "$@" 9>&-
  else
    "$@"
  fi
}

register_staging_temp() {
  STAGING_TEMPS+=("$1")
}

cleanup() {
  local exit_code=$?
  if [[ "$CLEANUP_DONE" -eq 1 ]]; then
    return 0
  fi
  CLEANUP_DONE=1

  if [[ "$exit_code" -ne 0 ]]; then
    log_line "ERROR: exiting with status=${exit_code}"
  else
    log_line "EXIT: status=0"
  fi

  if [[ -n "$CONTAINER_NAME" && -n "$RUNTIME" ]]; then
    run_unlocked "$RUNTIME" rm -f "$CONTAINER_NAME" >/dev/null 2>&1 || true
  fi

  if [[ "$PUBLISHED" -eq 0 ]]; then
    if [[ -n "$CREATED_DRAFT_ID" && "$CREATED_DRAFT_ID" =~ ^[0-9]+$ ]]; then
      local is_draft=""
      is_draft="$(run_unlocked gh api "repos/${REPO_SLUG}/releases/${CREATED_DRAFT_ID}" --jq '.draft' 2>/dev/null || echo unknown)"
      if [[ "$is_draft" == "true" ]]; then
        printf 'warning: removing unpublished draft release id %s (git tag %s intentionally preserved)\n' \
          "$CREATED_DRAFT_ID" "$TAG" >&2
        log_line "WARN: removing unpublished draft release id ${CREATED_DRAFT_ID} (preserving tag ${TAG})"
        run_unlocked gh api -X DELETE "repos/${REPO_SLUG}/releases/${CREATED_DRAFT_ID}" >/dev/null 2>&1 || true
      fi
    elif [[ "$DRAFT_CREATE_STARTED" -eq 1 && -n "$TAG" ]]; then
      local orphan_ids=""
      orphan_ids="$(run_unlocked gh api --paginate --slurp "repos/${REPO_SLUG}/releases" 2>/dev/null | python3 -I -B -c '
import json, sys
tag = sys.argv[1]
pages = json.load(sys.stdin)
releases = [r for page in pages for r in (page if isinstance(page, list) else [page])]
for r in releases:
    if r.get("tag_name") == tag and r.get("draft") is True:
        print(r["id"])
' "$TAG" 2>/dev/null || true)"
      local oid=""
      while IFS= read -r oid; do
        if [[ "$oid" =~ ^[0-9]+$ ]]; then
          printf 'warning: removing partial draft release id %s (git tag %s intentionally preserved)\n' \
            "$oid" "$TAG" >&2
          log_line "WARN: removing partial draft release id ${oid} (preserving tag ${TAG})"
          run_unlocked gh api -X DELETE "repos/${REPO_SLUG}/releases/${oid}" >/dev/null 2>&1 || true
        fi
      done <<< "$orphan_ids"
    fi
  fi

  local t
  for t in "${STAGING_TEMPS[@]:-}"; do
    [[ -n "$t" && "$t" != "/" ]] || continue
    chmod -R u+rwx -- "$t" 2>/dev/null || true
    rm -rf -- "$t" 2>/dev/null || true
  done

  if [[ -n "$RUN_TMP" && "$RUN_TMP" != "/" && -d "$RUN_TMP" ]]; then
    chmod -R u+rwx -- "$RUN_TMP" 2>/dev/null || true
    rm -rf -- "$RUN_TMP" 2>/dev/null || true
  fi

  if [[ "$LOCK_HELD" -eq 1 ]]; then
    exec 9>&- 2>/dev/null || true
    LOCK_HELD=0
  fi
}

on_signal() {
  local code="$1"
  trap - INT TERM HUP
  exit "$code"
}

trap cleanup EXIT
trap 'on_signal 130' INT
trap 'on_signal 143' TERM
trap 'on_signal 129' HUP

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --tag)
        [[ $# -ge 2 && -n "$2" && "$2" != --* ]] || die "--tag requires a SemVer value like v0.1.2 (run with --help for usage)"
        TAG="$2"
        shift
        ;;
      --tag=*)
        TAG="${1#--tag=}"
        [[ -n "$TAG" ]] || die "--tag requires a non-empty SemVer value (run with --help for usage)"
        ;;
      --target)
        [[ $# -ge 2 && -n "$2" && "$2" != --* ]] || die "--target requires a target triple (run with --help for usage)"
        TARGET="$2"
        shift
        ;;
      --target=*)
        TARGET="${1#--target=}"
        [[ -n "$TARGET" ]] || die "--target requires a non-empty target triple (run with --help for usage)"
        ;;
      --publish)
        DO_PUBLISH=1
        ;;
      --verify-published)
        DO_VERIFY_PUBLISHED=1
        ;;
      --runtime)
        [[ $# -ge 2 && -n "$2" && "$2" != --* ]] || die "--runtime requires one of: auto, podman, docker (run with --help for usage)"
        RUNTIME_REQ="$2"
        shift
        ;;
      --runtime=*)
        RUNTIME_REQ="${1#--runtime=}"
        [[ -n "$RUNTIME_REQ" ]] || die "--runtime requires one of: auto, podman, docker (run with --help for usage)"
        ;;
      --jobs)
        [[ $# -ge 2 && -n "$2" && "$2" != --* ]] || die "--jobs requires a positive integer (run with --help for usage)"
        JOBS="$2"
        shift
        ;;
      --jobs=*)
        JOBS="${1#--jobs=}"
        [[ -n "$JOBS" ]] || die "--jobs requires a positive integer (run with --help for usage)"
        ;;
      --cache-dir)
        [[ $# -ge 2 && -n "$2" && "$2" != --* ]] || die "--cache-dir requires a directory path (run with --help for usage)"
        CACHE_DIR_ARG="$2"
        shift
        ;;
      --cache-dir=*)
        CACHE_DIR_ARG="${1#--cache-dir=}"
        [[ -n "$CACHE_DIR_ARG" ]] || die "--cache-dir requires a non-empty directory path (run with --help for usage)"
        ;;
      --out-dir)
        [[ $# -ge 2 && -n "$2" && "$2" != --* ]] || die "--out-dir requires a directory path (run with --help for usage)"
        OUT_DIR_ARG="$2"
        shift
        ;;
      --out-dir=*)
        OUT_DIR_ARG="${1#--out-dir=}"
        [[ -n "$OUT_DIR_ARG" ]] || die "--out-dir requires a non-empty directory path (run with --help for usage)"
        ;;
      --container-network)
        [[ $# -ge 2 && -n "$2" && "$2" != --* ]] || die "--container-network requires a network name/mode (run with --help for usage)"
        CONTAINER_NETWORK="$2"
        shift
        ;;
      --container-network=*)
        CONTAINER_NETWORK="${1#--container-network=}"
        [[ -n "$CONTAINER_NETWORK" ]] || die "--container-network requires a non-empty network name/mode (run with --help for usage)"
        ;;
      --strict-fmt)
        STRICT_FMT=1
        ;;
      --strict-clippy)
        STRICT_CLIPPY=1
        ;;
      --skip-checks)
        SKIP_CHECKS=1
        ;;
      --rebuild-image)
        REBUILD_IMAGE=1
        ;;
      --clean-cache)
        CLEAN_CACHE=1
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      -*)
        die "unknown option '$1' (run with --help for usage)"
        ;;
      *)
        die "unexpected positional argument '$1' (run with --help for usage)"
        ;;
    esac
    shift
  done

  if [[ "$DO_PUBLISH" -eq 1 && "$DO_VERIFY_PUBLISHED" -eq 1 ]]; then
    die "--publish and --verify-published cannot be combined (run with --help for usage)"
  fi
  if [[ "$DO_PUBLISH" -eq 1 && "$SKIP_CHECKS" -eq 1 ]]; then
    die "--skip-checks is not allowed with --publish; full verification is required before publishing"
  fi
  if [[ "$DO_VERIFY_PUBLISHED" -eq 1 && "$SKIP_CHECKS" -eq 1 ]]; then
    die "--skip-checks cannot be combined with --verify-published (run with --help for usage)"
  fi

  case "$RUNTIME_REQ" in
    auto|podman|docker) ;;
    *) die "invalid --runtime '$RUNTIME_REQ' (expected auto, podman, or docker)" ;;
  esac

  if [[ -n "$JOBS" ]]; then
    if ! LC_ALL=C bash -c '[[ "$1" =~ ^[1-9][0-9]*$ ]]' _ "$JOBS"; then
      die "invalid --jobs '$JOBS' (expected a positive integer)"
    fi
  fi

  if ! LC_ALL=C bash -c '[[ "$1" =~ $2 ]]' _ "$TARGET" "$TARGET_RE"; then
    die "invalid --target '$TARGET' (expected a Rust target triple)"
  fi
  if [[ "$TARGET" != "$DEFAULT_TARGET" ]]; then
    die "unsupported --target '$TARGET'; only '${DEFAULT_TARGET}' has a verified container ABI profile"
  fi

  if [[ -n "$CONTAINER_NETWORK" ]]; then
    if [[ "$CONTAINER_NETWORK" == -* ]] || has_control_chars "$CONTAINER_NETWORK" || ! LC_ALL=C bash -c '[[ "$1" =~ $2 ]]' _ "$CONTAINER_NETWORK" "$NETWORK_RE"; then
      die "invalid --container-network '$CONTAINER_NETWORK' (must match ${NETWORK_RE} and not start with '-')"
    fi
  fi

  if [[ -n "$TAG" ]]; then
    if has_control_chars "$TAG" || ! validate_semver_tag "$TAG"; then
      die "invalid --tag '$TAG' (expected SemVer like v0.1.2)"
    fi
    if [[ "$TAG" == "v0.1.1" ]]; then
      die "refusing to target immutable historical release v0.1.1; bump Cargo.toml/CHANGELOG.md to a new SemVer tag"
    fi
  fi
}

canonicalize_dir_arg() {
  local raw="$1"
  local label="$2"
  [[ -n "$raw" ]] || die "${label} must not be empty"
  if has_control_chars "$raw"; then
    die "${label} contains invalid control characters"
  fi

  local stripped="$raw"
  while [[ "$stripped" == */ && "$stripped" != "/" ]]; do
    stripped="${stripped%/}"
  done
  [[ -n "$stripped" ]] || stripped="/"
  if [[ "$stripped" != /* ]]; then
    stripped="${CALLER_PWD}/${stripped}"
  fi
  if [[ -L "$stripped" ]]; then
    die "${label} must not be a symlink: $raw"
  fi

  python3 -I -B - "$stripped" "$label" <<'PY'
import os, sys
from pathlib import Path

raw_path = sys.argv[1]
label = sys.argv[2]
norm = os.path.normpath(raw_path)
if norm.startswith("//"):
    norm = "/" + norm.lstrip("/")
p = Path(norm)

# Check every existing ancestor and the target itself for symlinks.
cur = Path("/")
for part in p.parts[1:]:
    cur = cur / part
    if cur.is_symlink():
        raise SystemExit(f"error: {label} traverses or points to a symlink: {cur}")

print(str(p))
PY
}

nearest_existing_dir() {
  local p="$1"
  while [[ ! -d "$p" && "$p" != "/" ]]; do
    p="$(dirname -- "$p")"
  done
  printf '%s' "$p"
}

check_free_space_gib() {
  local path="$1"
  local min_gib="$2"
  local label="$3"
  local probe
  probe="$(nearest_existing_dir "$path")"
  local df_out=""
  df_out="$(LC_ALL=C df -Pk -- "$probe" 2>/dev/null)" || die "failed to inspect free disk space for ${label} ($probe)"
  local avail_kb=""
  avail_kb="$(awk 'NR==2 { print $4 }' <<< "$df_out")"
  if [[ ! "$avail_kb" =~ ^[0-9]+$ ]]; then
    die "could not parse free disk space for ${label} ($probe)"
  fi
  local min_kb=$((min_gib * 1024 * 1024))
  if [[ "$avail_kb" -lt "$min_kb" ]]; then
    local avail_mib=$((avail_kb / 1024))
    die "insufficient free disk space for ${label} at ${probe}: ${avail_mib} MiB available, need at least ${min_gib} GiB (override with --cache-dir or --out-dir)"
  fi
}

auto_detect_jobs() {
  python3 -I -B - <<'PY'
import os
from pathlib import Path

mem_total_kb = 0
mem_avail_kb = 0
try:
    for line in Path("/proc/meminfo").read_text(encoding="utf-8").splitlines():
        if line.startswith("MemTotal:"):
            mem_total_kb = int(line.split()[1])
        elif line.startswith("MemAvailable:"):
            mem_avail_kb = int(line.split()[1])
except OSError:
    pass

has_disk_swap = False
try:
    for line in Path("/proc/swaps").read_text(encoding="utf-8").splitlines()[1:]:
        parts = line.split()
        if parts and not parts[0].startswith("/dev/zram"):
            has_disk_swap = True
            break
except OSError:
    pass

cpus = os.cpu_count() or 2
gib = 1024 * 1024
if (mem_avail_kb and mem_avail_kb < 3 * gib) or (mem_total_kb and mem_total_kb <= 6 * gib and not has_disk_swap):
    print(1)
elif mem_total_kb and mem_total_kb <= 8 * gib:
    print(2)
else:
    print(min(cpus, 4))
PY
}

validate_paths_and_env() {
  if [[ "$(id -u)" -eq 0 ]]; then
    die "refusing to run as root; run as your normal desktop user"
  fi

  local os arch
  os="$(uname -s)"
  arch="$(uname -m)"
  if [[ "$os" != "Linux" || "$arch" != "x86_64" ]]; then
    die "release-local.sh requires Linux x86_64 (detected ${os} ${arch})"
  fi

  [[ -n "${HOME:-}" && -d "$HOME" ]] || die "HOME must point to an existing directory"
  local home_real
  home_real="$(CDPATH='' cd -- "$HOME" && pwd -P)"

  local cmd
  for cmd in git python3 curl sha256sum tar gzip cmp find awk sed stat readlink mktemp flock; do
    command -v "$cmd" >/dev/null 2>&1 || die "required command '${cmd}' not found on PATH"
  done
  if [[ "$DO_VERIFY_PUBLISHED" -eq 0 ]]; then
    for cmd in rustc cargo file readelf ldd ldconfig; do
      command -v "$cmd" >/dev/null 2>&1 || die "required build/verification command '${cmd}' not found on PATH"
    done
  fi
  if [[ "$DO_PUBLISH" -eq 1 || "$DO_VERIFY_PUBLISHED" -eq 1 ]]; then
    command -v gh >/dev/null 2>&1 || die "required command 'gh' not found on PATH (install GitHub CLI and run 'gh auth login')"
  fi
  if [[ "$DO_PUBLISH" -eq 1 ]]; then
    command -v gitleaks >/dev/null 2>&1 || die "required command 'gitleaks' not found on PATH (mandatory secret gate before --publish)"
  fi

  [[ -f "$ROOT/Cargo.toml" && ! -L "$ROOT/Cargo.toml" ]] || die "Cargo.toml not found at $ROOT/Cargo.toml"
  VERSION="$(python3 -I -B -c 'import pathlib, tomllib, sys; print(tomllib.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))["package"]["version"])' "$ROOT/Cargo.toml")" \
    || die "failed to parse package.version from $ROOT/Cargo.toml"
  [[ -n "$VERSION" ]] || die "empty package.version in $ROOT/Cargo.toml"

  if [[ -z "$TAG" ]]; then
    TAG="v${VERSION}"
  fi
  validate_semver_tag "$TAG" || die "derived tag '$TAG' is not valid SemVer"
  if [[ "$TAG" == "v0.1.1" ]]; then
    die "refusing to target immutable historical release v0.1.1; bump Cargo.toml/CHANGELOG.md to a new SemVer tag"
  fi
  if [[ "$DO_VERIFY_PUBLISHED" -eq 1 ]]; then
    VERSION="${TAG#v}"
  elif [[ "$TAG" != "v${VERSION}" ]]; then
    die "requested --tag '${TAG}' does not match Cargo.toml version 'v${VERSION}'"
  fi
  TARBALL_NAME="omatainer-${TAG}-${TARGET}.tar.gz"

  local raw_cache="${CACHE_DIR_ARG:-${XDG_CACHE_HOME:-$home_real/.cache}/omatainer-release}"
  local raw_out="${OUT_DIR_ARG:-$ROOT/dist}"

  CACHE_DIR="$(canonicalize_dir_arg "$raw_cache" "--cache-dir")"
  OUT_DIR="$(canonicalize_dir_arg "$raw_out" "--out-dir")"

  local p
  for p in "$CACHE_DIR" "$OUT_DIR"; do
    if [[ "$p" == "/" || "$p" == "$home_real" || "$p" == "$ROOT" || "$p" == "$ROOT/.git" || "$p" == "$ROOT/.git/"* ]]; then
      die "refusing unsafe directory path: $p"
    fi
  done
  if [[ "$CACHE_DIR" == "$OUT_DIR" || "$CACHE_DIR" == "$OUT_DIR/"* || "$OUT_DIR" == "$CACHE_DIR/"* ]]; then
    die "--cache-dir ($CACHE_DIR) and --out-dir ($OUT_DIR) must be distinct non-overlapping directories"
  fi
  if [[ "$CACHE_DIR" == "/tmp" || "$CACHE_DIR" == "/tmp/"* || "$CACHE_DIR" == "/dev/shm" || "$CACHE_DIR" == "/dev/shm/"* ]]; then
    die "--cache-dir must be on persistent disk, not under /tmp or /dev/shm: $CACHE_DIR"
  fi
  if [[ "$ROOT" == *:* || "$CACHE_DIR" == *:* ]]; then
    die "repository or cache path contains ':', which is unsafe for container bind mounts"
  fi

  local cache_probe
  cache_probe="$(nearest_existing_dir "$CACHE_DIR")"
  local cache_fs=""
  cache_fs="$(LC_ALL=C stat -f -c '%T' -- "$cache_probe" 2>/dev/null || true)"
  if [[ "$cache_fs" == "tmpfs" || "$cache_fs" == "ramfs" ]]; then
    die "--cache-dir ($CACHE_DIR) resides on ${cache_fs}; pass a disk-backed --cache-dir to avoid exhausting RAM"
  fi
  local probe_perm=""
  probe_perm="$(LC_ALL=C stat -c '%a' -- "$cache_probe" 2>/dev/null || true)"
  if [[ "$probe_perm" =~ ^[0-7]{3,4}$ ]] && (( (8#$probe_perm & 0002) != 0 )); then
    die "--cache-dir parent ($cache_probe) is world-writable; choose a private user-owned directory"
  fi

  if [[ "$DO_PUBLISH" -eq 1 ]]; then
    local inside_dir
    for inside_dir in "$OUT_DIR" "$CACHE_DIR"; do
      if [[ "$inside_dir" == "$ROOT/"* ]]; then
        if ! git -C "$ROOT" check-ignore -q -- "${inside_dir%/}/"; then
          die "path inside repository ($inside_dir) is not ignored by .gitignore; choose a gitignored or external path for --publish"
        fi
      fi
    done
  fi

  if [[ -z "$JOBS" ]]; then
    JOBS="$(auto_detect_jobs)"
  fi

  local old_umask
  old_umask="$(umask)"
  umask 077
  mkdir -p -- "$CACHE_DIR"
  umask "$old_umask"

  [[ ! -L "$CACHE_DIR" && -d "$CACHE_DIR" && -O "$CACHE_DIR" ]] \
    || die "--cache-dir must be a user-owned non-symlink directory: $CACHE_DIR"

  local managed
  for managed in "$CACHE_DIR/logs" "$CACHE_DIR/cargo-home" "$CACHE_DIR/target"; do
    if [[ -L "$managed" ]]; then
      die "refusing symlinked cache subdirectory: $managed"
    fi
  done

  local lock_path="$CACHE_DIR/.release.lock"
  [[ ! -L "$lock_path" ]] || die "refusing symlinked lock file: $lock_path"
  exec 9>"$lock_path"
  if ! flock -n 9; then
    exec 9>&- 2>/dev/null || true
    die "another release-local.sh process holds lock $lock_path; wait for it to finish to avoid overloading this machine"
  fi
  LOCK_HELD=1

  old_umask="$(umask)"
  umask 077
  mkdir -p -- "$CACHE_DIR/logs"
  RUN_TMP="$(mktemp -d "$CACHE_DIR/run.XXXXXX")"
  mkdir -p -- "$RUN_TMP/host-tmp"
  umask "$old_umask"
  export TMPDIR="$RUN_TMP/host-tmp"
  export TMP="$TMPDIR"
  export TEMP="$TMPDIR"

  LOG_FILE="$CACHE_DIR/logs/release-${TAG}-$(date -u +%Y%m%dT%H%M%SZ).log"
  [[ ! -L "$LOG_FILE" ]] || die "refusing symlinked log file: $LOG_FILE"
  : > "$LOG_FILE"
  log_line "START: release-local.sh tag=${TAG} target=${TARGET} publish=${DO_PUBLISH} verify_published=${DO_VERIFY_PUBLISHED} jobs=${JOBS}"

  if [[ "$DO_VERIFY_PUBLISHED" -eq 0 ]]; then
    check_free_space_gib "$CACHE_DIR" 4 "cache directory (--cache-dir)"
    check_free_space_gib "$OUT_DIR" 1 "output directory (--out-dir)"
  fi
}

check_podman_subids() {
  python3 -I -B - <<'PY'
import os, pwd, sys
from pathlib import Path

uid = os.getuid()
user = pwd.getpwuid(uid).pw_name

for path in (Path("/etc/subuid"), Path("/etc/subgid")):
    if not path.is_file():
        raise SystemExit(f"missing {path}; rootless podman apt-get requires subordinate ID ranges >= 65536")
    total = 0
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split(":")
        if len(parts) != 3:
            continue
        if parts[0] in (user, str(uid)):
            try:
                total += int(parts[2])
            except ValueError:
                pass
    if total < 65536:
        raise SystemExit(
            f"rootless podman subordinate range in {path} for {user} is {total} (< 65536); apt-get inside container will fail"
        )
PY
}

probe_runtime() {
  local cand="$1"
  command -v "$cand" >/dev/null 2>&1 || return 1
  run_unlocked "$cand" info >/dev/null 2>&1 || return 1
  return 0
}

detect_container_runtime() {
  if [[ "$RUNTIME_REQ" == "auto" ]]; then
    if probe_runtime podman; then
      RUNTIME="podman"
    elif probe_runtime docker; then
      RUNTIME="docker"
    else
      die "neither 'podman' nor 'docker' is usable (rootless podman or accessible docker daemon required; check 'podman info' or 'docker info')"
    fi
  else
    if ! probe_runtime "$RUNTIME_REQ"; then
      die "requested container runtime '${RUNTIME_REQ}' is unavailable or permission-denied (verify '${RUNTIME_REQ} info')"
    fi
    RUNTIME="$RUNTIME_REQ"
  fi

  local ver_out="" info_out=""
  ver_out="$(run_unlocked "$RUNTIME" --version 2>&1 || true)"
  if [[ "$RUNTIME" == "podman" ]] || grep -qi 'podman' <<< "$ver_out"; then
    RUNTIME_FLAVOR="podman"
    RUNTIME_ROOTLESS="$(run_unlocked "$RUNTIME" info --format '{{.Host.Security.Rootless}}' 2>/dev/null || echo false)"
    if [[ "$RUNTIME_ROOTLESS" == "true" ]]; then
      local subid_err=""
      if ! subid_err="$(check_podman_subids 2>&1)"; then
        die "$subid_err"
      fi
    fi
    local graph_root=""
    graph_root="$(run_unlocked "$RUNTIME" info --format '{{.Store.GraphRoot}}' 2>/dev/null || true)"
    if [[ -n "$graph_root" ]]; then
      check_free_space_gib "$graph_root" 2 "podman container storage"
    fi
  else
    RUNTIME_FLAVOR="docker"
    info_out="$(run_unlocked "$RUNTIME" info --format '{{json .SecurityOptions}}' 2>/dev/null || true)"
    if grep -Fq 'rootless' <<< "$info_out"; then
      RUNTIME_ROOTLESS="true"
    else
      RUNTIME_ROOTLESS="false"
    fi
  fi

  local raw_sysroot=""
  raw_sysroot="$(rustc --print sysroot 2>/dev/null || true)"
  [[ -n "$raw_sysroot" ]] || die "failed to locate host Rust sysroot via 'rustc --print sysroot'"
  TOOLCHAIN_REAL="$(readlink -f -- "$raw_sysroot")"
  if [[ -z "$TOOLCHAIN_REAL" || -L "$TOOLCHAIN_REAL" || ! -d "$TOOLCHAIN_REAL" ]]; then
    die "resolved host Rust sysroot is invalid: '$TOOLCHAIN_REAL'"
  fi
  if has_control_chars "$TOOLCHAIN_REAL" || [[ "$TOOLCHAIN_REAL" == *:* ]]; then
    die "resolved host Rust sysroot contains unsafe characters: '$TOOLCHAIN_REAL'"
  fi
  case "$TOOLCHAIN_REAL" in
    /|/usr|/usr/local)
      die "host Rust sysroot ($TOOLCHAIN_REAL) is a system prefix; use a rustup toolchain so host cc/ld do not shadow Ubuntu 22.04 inside the container"
      ;;
  esac
  if [[ -e "$TOOLCHAIN_REAL/bin/cc" || -e "$TOOLCHAIN_REAL/bin/gcc" || -e "$TOOLCHAIN_REAL/bin/pkg-config" ]]; then
    die "host Rust sysroot ($TOOLCHAIN_REAL/bin) contains cc/gcc/pkg-config and would shadow Ubuntu 22.04 toolchain binaries; use an isolated rustup toolchain"
  fi
  if [[ ! -x "$TOOLCHAIN_REAL/bin/rustc" || ! -x "$TOOLCHAIN_REAL/bin/cargo" ]]; then
    die "host Rust sysroot missing executable rustc/cargo at '$TOOLCHAIN_REAL/bin'"
  fi
  local rustc_vv=""
  rustc_vv="$("$TOOLCHAIN_REAL/bin/rustc" -vV 2>/dev/null || true)"
  if ! grep -Fxq "host: ${TARGET}" <<< "$rustc_vv"; then
    die "host Rust sysroot does not target ${TARGET} (rustc -vV: $(head -n 5 <<< "$rustc_vv" | tr '\n' ' '))"
  fi

  info "container runtime: ${RUNTIME} (flavor=${RUNTIME_FLAVOR}, rootless=${RUNTIME_ROOTLESS}, jobs=${JOBS})"
}

assert_no_existing_release() {
  local existing_matches=""
  existing_matches="$(run_unlocked gh api --paginate --slurp "repos/${REPO_SLUG}/releases" | python3 -I -B -c '
import json, sys
tag = sys.argv[1]
pages = json.load(sys.stdin)
releases = [r for page in pages for r in (page if isinstance(page, list) else [page])]
ids = [str(r["id"]) for r in releases if r.get("tag_name") == tag]
print(" ".join(ids))
' "$TAG")" || die "failed to query existing GitHub Releases for ${REPO_SLUG}"

  if [[ -n "$existing_matches" ]]; then
    die "release for tag ${TAG} already exists on ${REPO_SLUG} (ids: ${existing_matches}); refusing to overwrite an immutable release (bump to a new SemVer tag)"
  fi
  if run_unlocked gh release view -R "$REPO_SLUG" "$TAG" >/dev/null 2>&1; then
    die "gh release view found an existing release for tag ${TAG}; refusing to overwrite an immutable release"
  fi
}

assert_workflow_disabled() {
  local wf_state=""
  wf_state="$(run_unlocked gh api "repos/${REPO_SLUG}/actions/workflows/release.yml" --jq '.state')" \
    || die "failed to query .github/workflows/release.yml state via GitHub API; refusing to proceed fail-open"
  WORKFLOW_STATE="$wf_state"
  case "$wf_state" in
    disabled_manually|disabled_inactivity|disabled_fork)
      ;;
    active)
      die ".github/workflows/release.yml is still active on GitHub; run 'gh workflow disable release.yml' before --publish"
      ;;
    *)
      die ".github/workflows/release.yml returned unexpected state '${wf_state}'; expected disabled_manually before --publish"
      ;;
  esac

  local runs_json=""
  runs_json="$(run_unlocked gh api "repos/${REPO_SLUG}/actions/workflows/release.yml/runs?per_page=10")" \
    || die "failed to query GitHub Actions runs for release.yml; refusing to proceed fail-open"
  local active_runs=""
  active_runs="$(python3 -I -B -c '
import json, sys
data = json.loads(sys.argv[1])
active = [
    str(r.get("id"))
    for r in data.get("workflow_runs", [])
    if r.get("status") in ("queued", "in_progress", "waiting", "pending", "requested")
]
print(" ".join(active))
' "$runs_json")" || die "failed to parse GitHub Actions runs JSON for release.yml"
  if [[ -n "$active_runs" ]]; then
    die "found active GitHub Actions runs for release.yml (ids: ${active_runs}); wait for them to stop before --publish"
  fi
}

preflight_publish() {
  info "running fail-fast publish preflight for ${TAG}"

  local dirty=""
  dirty="$(git -C "$ROOT" status --porcelain=v1 --untracked-files=all)"
  if [[ -n "$dirty" ]]; then
    die "working tree is dirty; commit or clean all changes before --publish"
  fi

  local cur_ref=""
  cur_ref="$(git -C "$ROOT" symbolic-ref --quiet HEAD 2>/dev/null || true)"
  if [[ "$cur_ref" != "refs/heads/main" ]]; then
    die "--publish must run from branch 'main' (currently '${cur_ref:-detached HEAD}')"
  fi

  local origin_url=""
  origin_url="$(git -C "$ROOT" remote get-url origin 2>/dev/null || true)"
  if ! LC_ALL=C bash -c '[[ "$1" =~ ^(git@github\.com:|https://github\.com/)'"${REPO_SLUG}"'(\.git)?$ ]]' _ "$origin_url"; then
    die "origin remote ('$origin_url') does not match ${REPO_SLUG}"
  fi

  info "fetching origin/main"
  run_unlocked git -C "$ROOT" fetch --no-tags origin refs/heads/main:refs/remotes/origin/main \
    || die "failed to fetch origin/main"

  if ! git -C "$ROOT" merge-base --is-ancestor refs/remotes/origin/main HEAD; then
    die "local main is behind or diverged from origin/main; fast-forward or rebase before --publish"
  fi

  local wf_diff="" wf_status=""
  wf_diff="$(git -C "$ROOT" diff --name-only refs/remotes/origin/main..HEAD -- .github/workflows)"
  wf_status="$(git -C "$ROOT" status --porcelain=v1 -- .github/workflows)"
  if [[ -n "$wf_diff" || -n "$wf_status" ]]; then
    die "detected changes under .github/workflows; workflow files must remain untouched"
  fi

  local expected_id="${EXPECTED_GIT_AUTHOR_NAME}|${EXPECTED_GIT_AUTHOR_EMAIL}|${EXPECTED_GIT_AUTHOR_NAME}|${EXPECTED_GIT_AUTHOR_EMAIL}"
  local commit_ids=""
  commit_ids="$(git -C "$ROOT" log --format='%H %an|%ae|%cn|%ce' refs/remotes/origin/main..HEAD)"
  local head_id=""
  head_id="$(git -C "$ROOT" log -1 --format='%H %an|%ae|%cn|%ce' HEAD)"
  local check_lines=""
  if [[ -n "$commit_ids" ]]; then
    check_lines="${commit_ids}"$'\n'"${head_id}"
  else
    check_lines="${head_id}"
  fi
  local line sha ident
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    sha="${line%% *}"
    ident="${line#* }"
    if [[ "$ident" != "$expected_id" ]]; then
      die "commit ${sha} has author/committer '${ident}'; expected '${expected_id}'"
    fi
  done <<< "$check_lines"

  local commit_msgs="$RUN_TMP/commit-messages.txt"
  git -C "$ROOT" log --format='%B' refs/remotes/origin/main..HEAD > "$commit_msgs"
  if [[ -s "$commit_msgs" ]]; then
    python3 -I -B "$ROOT/scripts/check-release-integrity.py" --check-text "$commit_msgs" >/dev/null \
      || die "unpushed commit messages failed policy hygiene check"
  fi

  info "scanning main history with gitleaks"
  local gl_override
  for gl_override in "$ROOT/.gitleaks.toml" "$ROOT/.gitleaksignore"; do
    if [[ -e "$gl_override" || -L "$gl_override" ]]; then
      die "refusing unexpected gitleaks override file in repository root: $gl_override"
    fi
  done
  local empty_ignore="$RUN_TMP/empty.gitleaksignore"
  : > "$empty_ignore"
  chmod 0600 "$empty_ignore"
  run_unlocked env -u GITLEAKS_CONFIG -u GITLEAKS_CONFIG_TOML \
    gitleaks git --no-banner --no-color --redact --ignore-gitleaks-allow \
    --gitleaks-ignore-path "$empty_ignore" --log-opts="HEAD" "$ROOT" >/dev/null \
    || die "gitleaks found potential secrets in main history; resolve before --publish"

  run_unlocked gh auth status >/dev/null 2>&1 \
    || die "gh CLI is not authenticated; run 'gh auth login' before --publish"

  assert_workflow_disabled
  assert_no_existing_release

  EXPECTED_COMMIT_SHA="$(git -C "$ROOT" rev-parse HEAD)"
  if ! LC_ALL=C bash -c '[[ "$1" =~ ^[0-9a-f]{40}$ ]]' _ "$EXPECTED_COMMIT_SHA"; then
    die "unexpected HEAD commit SHA '$EXPECTED_COMMIT_SHA'"
  fi

  local local_tag_exists=0 local_tag_sha=""
  if git -C "$ROOT" show-ref --verify --quiet "refs/tags/${TAG}"; then
    local_tag_exists=1
    local tag_meta=""
    tag_meta="$(git -C "$ROOT" for-each-ref --format='%(objecttype)|%(taggername)|%(taggeremail)|%(objectname)' "refs/tags/${TAG}")"
    local expected_tag_prefix="tag|${EXPECTED_GIT_AUTHOR_NAME}|<${EXPECTED_GIT_AUTHOR_EMAIL}>|"
    if [[ "$tag_meta" != "${expected_tag_prefix}"* ]]; then
      die "existing local tag ${TAG} is not an annotated tag by ${EXPECTED_GIT_AUTHOR_NAME} <${EXPECTED_GIT_AUTHOR_EMAIL}> (got: ${tag_meta})"
    fi
    local tag_commit=""
    tag_commit="$(git -C "$ROOT" rev-parse "refs/tags/${TAG}^{commit}")"
    if [[ "$tag_commit" != "$EXPECTED_COMMIT_SHA" ]]; then
      die "existing local tag ${TAG} points to ${tag_commit}, expected HEAD ${EXPECTED_COMMIT_SHA}"
    fi
    local_tag_sha="${tag_meta##*|}"
  fi

  local remote_ls=""
  remote_ls="$(run_unlocked git -C "$ROOT" ls-remote origin "refs/tags/${TAG}" "refs/tags/${TAG}^{}")"
  if [[ -n "$remote_ls" ]]; then
    local remote_tag_sha="" remote_commit_sha=""
    remote_tag_sha="$(awk -v r="refs/tags/${TAG}" '$2 == r { print $1 }' <<< "$remote_ls")"
    remote_commit_sha="$(awk -v r="refs/tags/${TAG}^{}" '$2 == r { print $1 }' <<< "$remote_ls")"
    if [[ -z "$remote_commit_sha" ]]; then
      die "remote tag ${TAG} exists as a lightweight tag; refusing to publish against non-annotated tag"
    fi
    if [[ "$remote_commit_sha" != "$EXPECTED_COMMIT_SHA" ]]; then
      die "remote tag ${TAG} points to ${remote_commit_sha}, expected HEAD ${EXPECTED_COMMIT_SHA}"
    fi
    if [[ "$local_tag_exists" -ne 1 || "$local_tag_sha" != "$remote_tag_sha" ]]; then
      die "remote tag ${TAG} already exists (${remote_tag_sha}) without a matching local tag; run 'git fetch origin tag ${TAG}' first"
    fi
  fi

  info "publish preflight passed (HEAD=${EXPECTED_COMMIT_SHA}, workflow=${WORKFLOW_STATE})"
}

run_local_checks() {
  info "running release integrity and release-notes self-tests"
  python3 -I -B "$ROOT/scripts/check-release-integrity.py" --root "$ROOT" --expected-tag "$TAG"
  python3 -I -B "$ROOT/scripts/render-release-notes.py" --self-test
  INTEGRITY_STATUS="pass"

  if [[ "$SKIP_CHECKS" -eq 1 ]]; then
    warn "skipping slow host cargo/test-install checks (--skip-checks; build-only mode)"
    return 0
  fi

  local host_path="${TOOLCHAIN_REAL}/bin:${PATH}"

  info "running cargo fmt --check"
  if PATH="$host_path" run_unlocked "$TOOLCHAIN_REAL/bin/cargo" fmt --manifest-path "$ROOT/Cargo.toml" --check >/dev/null 2>&1; then
    FMT_STATUS="pass"
  else
    if [[ "$STRICT_FMT" -eq 1 ]]; then
      die "cargo fmt --check failed (--strict-fmt enabled); run 'cargo fmt' to format Rust sources"
    fi
    FMT_STATUS="warn-preexisting-diff"
    warn "cargo fmt --check reported formatting diffs (advisory; pass --strict-fmt to fail closed)"
  fi

  info "running cargo clippy --locked --all-targets (jobs=${JOBS})"
  local -a clippy_args=(clippy --manifest-path "$ROOT/Cargo.toml" --locked --all-targets)
  if [[ "$STRICT_CLIPPY" -eq 1 ]]; then
    clippy_args+=(-- -D warnings)
  fi
  local clippy_log="$RUN_TMP/clippy.log"
  PATH="$host_path" \
    CARGO_INCREMENTAL=0 \
    CARGO_BUILD_JOBS="$JOBS" \
    CARGO_PROFILE_DEV_DEBUG=line-tables-only \
    run_low_prio "$TOOLCHAIN_REAL/bin/cargo" "${clippy_args[@]}" >"$clippy_log" 2>&1 || {
      cat -- "$clippy_log" >&2
      die "cargo clippy --locked --all-targets failed"
    }
  cat -- "$clippy_log" >&2
  local clippy_warns=""
  clippy_warns="$(grep -c '^warning:' "$clippy_log" || true)"
  CLIPPY_STATUS="pass (0 errors, ${clippy_warns} warnings)"
  log_line "CHECK: cargo_clippy=${CLIPPY_STATUS}"

  info "running cargo test --locked (jobs=${JOBS})"
  # Compile tests on disk-backed TMPDIR, then execute with a short private 0700
  # /tmp dir so Unix-domain socket test paths stay under Linux's 108-byte SUN_LEN.
  local test_log="$RUN_TMP/cargo-test.log"
  local test_threads="${RUST_TEST_THREADS:-2}"
  if [[ ! "$test_threads" =~ ^[1-9][0-9]*$ ]]; then
    test_threads=2
  fi
  TMPDIR="$RUN_TMP/host-tmp" \
    TMP="$RUN_TMP/host-tmp" \
    TEMP="$RUN_TMP/host-tmp" \
    PATH="$host_path" \
    CARGO_INCREMENTAL=0 \
    CARGO_BUILD_JOBS="$JOBS" \
    CARGO_PROFILE_DEV_DEBUG=line-tables-only \
    CARGO_PROFILE_TEST_DEBUG=line-tables-only \
    run_low_prio "$TOOLCHAIN_REAL/bin/cargo" test --manifest-path "$ROOT/Cargo.toml" --locked --no-run >"$test_log" 2>&1 || {
      cat -- "$test_log" >&2
      die "cargo test --locked --no-run failed"
    }
  local test_tmp=""
  local old_test_umask
  old_test_umask="$(umask)"
  umask 077
  test_tmp="$(mktemp -d /tmp/omatainer-t.XXXXXX)"
  umask "$old_test_umask"
  register_staging_temp "$test_tmp"
  TMPDIR="$test_tmp" \
    TMP="$test_tmp" \
    TEMP="$test_tmp" \
    PATH="$host_path" \
    CARGO_INCREMENTAL=0 \
    CARGO_BUILD_JOBS="$JOBS" \
    CARGO_PROFILE_DEV_DEBUG=line-tables-only \
    CARGO_PROFILE_TEST_DEBUG=line-tables-only \
    run_low_prio "$TOOLCHAIN_REAL/bin/cargo" test --manifest-path "$ROOT/Cargo.toml" --locked -- --test-threads="$test_threads" >>"$test_log" 2>&1 || {
      cat -- "$test_log" >&2
      die "cargo test --locked failed"
    }
  cat -- "$test_log"
  local test_summary=""
  test_summary="$(grep -E '^test result:' "$test_log" | tail -n 1 || true)"
  CARGO_TEST_STATUS="pass (${test_summary:-ok})"
  log_line "CHECK: cargo_test=${CARGO_TEST_STATUS}"

  info "running sandboxed installer test suite (scripts/test-install.sh)"
  local inst_log="$RUN_TMP/test-install.log"
  run_unlocked bash "$ROOT/scripts/test-install.sh" >"$inst_log" 2>&1 || {
    cat -- "$inst_log" >&2
    die "scripts/test-install.sh failed"
  }
  cat -- "$inst_log"
  local pass_cnt=""
  pass_cnt="$(grep -c '^PASS: ' "$inst_log" || true)"
  INSTALL_TEST_STATUS="pass (${pass_cnt} passed)"
  log_line "CHECK: test_install=${INSTALL_TEST_STATUS}"
}

build_in_container() {
  if ! LC_ALL=C bash -c '[[ "$1" =~ ^[^@[:space:]]+@sha256:[0-9a-f]{64}$ ]]' _ "$CONTAINER_IMAGE"; then
    die "CONTAINER_IMAGE is not digest-pinned: '$CONTAINER_IMAGE'"
  fi

  local docker_ctx="$RUN_TMP/docker-ctx"
  mkdir -p -- "$docker_ctx"
  {
    printf 'FROM %s\n' "$CONTAINER_IMAGE"
    printf 'RUN DEBIAN_FRONTEND=noninteractive apt-get update \\\n'
    printf '  && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \\\n'
    local pkg
    for pkg in "${BUILDER_APT_PACKAGES[@]}"; do
      printf '    %s \\\n' "$pkg"
    done
    printf '  && rm -rf /var/lib/apt/lists/*\n'
  } > "$docker_ctx/Dockerfile"

  local df_hash=""
  df_hash="$(sha256sum < "$docker_ctx/Dockerfile" | awk '{print substr($1, 1, 12)}')"
  BUILDER_IMAGE="localhost/omatainer-builder:ubuntu2204-${df_hash}"

  local need_build=0
  if [[ "$REBUILD_IMAGE" -eq 1 ]]; then
    need_build=1
  elif ! run_unlocked "$RUNTIME" image inspect "$BUILDER_IMAGE" >/dev/null 2>&1; then
    need_build=1
  fi

  if [[ "$need_build" -eq 1 ]]; then
    info "building Ubuntu 22.04 builder image (${BUILDER_IMAGE})"
    local -a build_args=(build --platform linux/amd64 -t "$BUILDER_IMAGE")
    if [[ "$REBUILD_IMAGE" -eq 1 ]]; then
      build_args+=(--no-cache)
    fi
    if [[ "$RUNTIME_FLAVOR" == "podman" ]]; then
      build_args+=(--pull=missing)
    elif ! run_unlocked "$RUNTIME" image inspect "$CONTAINER_IMAGE" >/dev/null 2>&1; then
      build_args+=(--pull)
    fi
    if [[ -n "$CONTAINER_NETWORK" ]]; then
      build_args+=(--network "$CONTAINER_NETWORK")
    fi
    build_args+=("$docker_ctx")
    if ! run_low_prio "$RUNTIME" "${build_args[@]}"; then
      die "builder container image build failed (if apt-get hit a DNS error under rootless podman/VPN, inspect container DNS or retry with --container-network)"
    fi
  else
    info "reusing cached Ubuntu 22.04 builder image (${BUILDER_IMAGE})"
  fi

  BUILDER_IMAGE_ID="$(run_unlocked "$RUNTIME" image inspect --format '{{.Id}}' "$BUILDER_IMAGE")" \
    || die "failed to inspect builder image ID for ${BUILDER_IMAGE}"
  [[ -n "$BUILDER_IMAGE_ID" ]] || die "empty builder image ID for ${BUILDER_IMAGE}"

  local target_dir="$CACHE_DIR/target"
  local cargo_home_dir="$CACHE_DIR/cargo-home"
  local container_tmp="$RUN_TMP/container-tmp"
  [[ ! -L "$target_dir" && ! -L "$cargo_home_dir" ]] \
    || die "refusing symlinked cache subdirectories under $CACHE_DIR"

  local rustc_vv=""
  rustc_vv="$("$TOOLCHAIN_REAL/bin/rustc" -vV)"
  local expected_stamp=""
  expected_stamp="$(printf 'image=%s\npackages=%s\nbuilder_id=%s\n%s\n' \
    "$CONTAINER_IMAGE" "${BUILDER_APT_PACKAGES[*]}" "$BUILDER_IMAGE_ID" "$rustc_vv")"
  local stamp_file="$target_dir/.abi-stamp"

  local need_wipe=0
  if [[ "$CLEAN_CACHE" -eq 1 ]]; then
    need_wipe=1
  elif [[ -d "$target_dir" ]]; then
    if [[ ! -f "$stamp_file" || -L "$stamp_file" ]]; then
      need_wipe=1
    elif [[ "$(cat -- "$stamp_file" 2>/dev/null || true)" != "$expected_stamp" ]]; then
      need_wipe=1
    fi
  fi

  if [[ "$need_wipe" -eq 1 && -n "$CACHE_DIR" && "$CACHE_DIR" != "/" && ! -L "$target_dir" && -d "$target_dir" ]]; then
    info "clearing cached container target directory (ABI stamp mismatch or --clean-cache)"
    rm -rf -- "$target_dir"
  fi

  mkdir -p -- "$cargo_home_dir" "$target_dir" "$container_tmp"
  printf '%s\n' "$expected_stamp" > "$stamp_file"
  rm -f -- "$target_dir/release/omatainer"

  info "pre-fetching locked Cargo crates into ${cargo_home_dir}"
  if ! CARGO_HOME="$cargo_home_dir" PATH="${TOOLCHAIN_REAL}/bin:${PATH}" \
    run_low_prio "$TOOLCHAIN_REAL/bin/cargo" fetch --locked --offline --manifest-path "$ROOT/Cargo.toml" --target "$TARGET" >/dev/null 2>&1; then
    CARGO_HOME="$cargo_home_dir" PATH="${TOOLCHAIN_REAL}/bin:${PATH}" \
      run_low_prio "$TOOLCHAIN_REAL/bin/cargo" fetch --locked --manifest-path "$ROOT/Cargo.toml" --target "$TARGET" \
      || die "failed to fetch locked Cargo dependencies into $cargo_home_dir"
  fi

  CONTAINER_NAME="omatainer-build-$$-$(date -u +%s)"
  local -a run_args=(
    run --rm --init
    --name "$CONTAINER_NAME"
    --platform linux/amd64
    --network=none
    --cap-drop=ALL
    --security-opt=no-new-privileges:true
    --security-opt=label=disable
  )
  if [[ "$RUNTIME_FLAVOR" == "podman" ]]; then
    if [[ "$RUNTIME_ROOTLESS" == "true" ]]; then
      run_args+=(--userns=keep-id)
    else
      run_args+=(--user "$(id -u):$(id -g)")
    fi
  else
    if [[ "$RUNTIME_ROOTLESS" != "true" ]]; then
      run_args+=(--user "$(id -u):$(id -g)")
    fi
  fi

  run_args+=(
    -v "${ROOT}:/work:ro"
    -v "${TOOLCHAIN_REAL}:/opt/rust-toolchain:ro"
    -v "${cargo_home_dir}:/cargo-home"
    -v "${target_dir}:/tmp/target"
    -v "${container_tmp}:/tmp/build-tmp"
    -w /work
    -e HOME=/tmp/build-tmp
    -e TMPDIR=/tmp/build-tmp
    -e CARGO_HOME=/cargo-home
    -e CARGO_TARGET_DIR=/tmp/target
    -e CARGO_INCREMENTAL=0
    -e "CARGO_BUILD_JOBS=${JOBS}"
    -e CARGO_PROFILE_RELEASE_STRIP=symbols
    -e CARGO_PROFILE_RELEASE_LTO=thin
    -e CARGO_TERM_COLOR=never
    -e NO_COLOR=1
    -e "EXPECTED_VERSION=${VERSION}"
    -e PATH="/opt/rust-toolchain/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
    "$BUILDER_IMAGE"
    bash -euo pipefail -c '
      rustc --version
      cargo --version
      nice -n 10 cargo build --release --locked --offline
      actual_ver="$(/tmp/target/release/omatainer --version)"
      if [[ "$actual_ver" != "omatainer ${EXPECTED_VERSION}" ]]; then
        echo "error: in-container glibc 2.35 version check failed (expected '\''omatainer ${EXPECTED_VERSION}'\'', got '\''${actual_ver}'\'')" >&2
        exit 1
      fi
      /tmp/target/release/omatainer ctl --help >/dev/null
      echo "in-container glibc 2.35 smoke test passed: ${actual_ver}"
    '
  )

  info "compiling release binary inside Ubuntu 22.04 container (offline, jobs=${JOBS})"
  run_low_prio "$RUNTIME" "${run_args[@]}"
  CONTAINER_NAME=""
  BIN_PATH="$target_dir/release/omatainer"
}

verify_elf_and_cli() {
  info "verifying ELF ABI (glibc <= ${MAX_GLIBC_VERSION}, DT_NEEDED, stripped) and CLI smoke tests"
  [[ ! -L "$BIN_PATH" && -f "$BIN_PATH" && -x "$BIN_PATH" ]] \
    || die "built binary missing or not executable at $BIN_PATH"

  local ldconfig_out=""
  ldconfig_out="$(LC_ALL=C ldconfig -p 2>/dev/null || true)"
  if ! grep -Fq "libasound.so.2" <<< "$ldconfig_out"; then
    die "host is missing ALSA runtime library libasound.so.2 required for host CLI smoke tests"
  fi

  local file_desc=""
  file_desc="$(LC_ALL=C file -b -- "$BIN_PATH")"
  printf '    ELF: %s\n' "$file_desc"
  if [[ "$file_desc" != *"ELF 64-bit LSB"* || "$file_desc" != *"x86-64"* ]]; then
    die "release binary is not an x86-64 64-bit LSB ELF: $file_desc"
  fi
  if [[ "$file_desc" == *"not stripped"* || "$file_desc" != *", stripped"* ]]; then
    die "release binary is not stripped: $file_desc"
  fi

  local elf_sections=""
  elf_sections="$(LC_ALL=C readelf -W -S -- "$BIN_PATH")"
  if grep -Eq '\.(symtab|debug_info)\b' <<< "$elf_sections"; then
    die "release binary still contains .symtab or .debug_info sections"
  fi

  local ldd_out=""
  ldd_out="$(LC_ALL=C ldd -- "$BIN_PATH")" || die "ldd failed on $BIN_PATH"
  if grep -Fq "not found" <<< "$ldd_out"; then
    die "ldd reported missing shared libraries on $BIN_PATH:"$'\n'"$ldd_out"
  fi

  local abi_out=""
  abi_out="$(LC_ALL=C python3 -I -B - "$BIN_PATH" "$MAX_GLIBC_VERSION" \
    "$(IFS=,; printf '%s' "${ALLOWED_DT_NEEDED[*]}")" \
    "$(IFS=,; printf '%s' "${REQUIRED_DT_NEEDED[*]}")" 2>&1 <<'PY'
import re, subprocess, sys

bin_path = sys.argv[1]
max_glibc = tuple(int(x) for x in sys.argv[2].split("."))
allowed = set(sys.argv[3].split(","))
required = set(sys.argv[4].split(","))

dyn = subprocess.check_output(["readelf", "-d", bin_path], text=True)
if re.search(r"\((?:RPATH|RUNPATH)\)", dyn):
    raise SystemExit("release binary contains unexpected RPATH/RUNPATH entry")

needed = set(re.findall(r"\(NEEDED\)\s+Shared library: \[([^\]]+)\]", dyn))
unexpected = needed - allowed
missing = required - needed
if unexpected:
    raise SystemExit(f"unexpected DT_NEEDED libraries: {sorted(unexpected)}")
if missing:
    raise SystemExit(f"missing required DT_NEEDED libraries: {sorted(missing)}")

ver_out = subprocess.check_output(["readelf", "-V", bin_path], text=True)
if "GLIBC_PRIVATE" in ver_out:
    raise SystemExit("release binary references forbidden GLIBC_PRIVATE symbols")

glibc_vers = sorted(
    {tuple(int(x) for x in m.split(".")) for m in re.findall(r"GLIBC_([0-9]+(?:\.[0-9]+)+)", ver_out)}
)
if not glibc_vers:
    raise SystemExit("no GLIBC symbol versions found")
max_found = glibc_vers[-1]
if max_found > max_glibc:
    raise SystemExit(
        f"binary requires GLIBC_{'.'.join(map(str, max_found))} > {'.'.join(map(str, max_glibc))}"
    )

print(
    f"DT_NEEDED={sorted(needed)} MAX_GLIBC={'.'.join(map(str, max_found))}"
)
PY
)" || die "ELF ABI verification failed: ${abi_out}"
  ELF_SUMMARY="$abi_out"
  printf '    ABI: %s\n' "$ELF_SUMMARY"
  log_line "ABI: ${ELF_SUMMARY}"

  local actual_ver=""
  actual_ver="$("$BIN_PATH" --version)"
  if [[ "$actual_ver" != "omatainer ${VERSION}" ]]; then
    die "expected 'omatainer ${VERSION}', got '${actual_ver}'"
  fi
  "$BIN_PATH" --help >/dev/null
  "$BIN_PATH" ctl --help >/dev/null
  if "$BIN_PATH" --unknown-flag-should-fail >/dev/null 2>&1; then
    die "invalid CLI flag should exit non-zero"
  fi

  local smoke_home="$RUN_TMP/smoke-home"
  local no_gui_rt="$RUN_TMP/rt"
  local old_umask
  old_umask="$(umask)"
  umask 077
  mkdir -p -- "$smoke_home"
  if [[ "${#no_gui_rt}" -gt 85 ]]; then
    no_gui_rt="$(mktemp -d /tmp/omatainer-rt.XXXXXX)"
    register_staging_temp "$no_gui_rt"
  else
    mkdir -p -- "$no_gui_rt"
  fi
  umask "$old_umask"
  if HOME="$smoke_home" XDG_RUNTIME_DIR="" OMATAINER_RUNTIME_DIR="$no_gui_rt" "$BIN_PATH" ctl status >/dev/null 2>&1; then
    die "ctl status with no running GUI should exit non-zero"
  fi
}

validate_sha256sums_format() {
  local sums_path="$1"
  python3 -I -B - "$sums_path" "$TARBALL_NAME" <<'PY'
import pathlib, re, sys
lines = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8").splitlines()
expected = [sys.argv[2], "install.sh"]
if len(lines) != 2:
    raise SystemExit(f"expected 2 lines in SHA256SUMS, got {len(lines)}")
for line, fname in zip(lines, expected):
    if not re.fullmatch(r"[0-9a-f]{64}  " + re.escape(fname), line):
        raise SystemExit(f"malformed SHA256SUMS line for {fname}: {line!r}")
PY
}

package_and_render_release() {
  info "generating THIRD_PARTY_LICENSES.txt (offline)"
  local lic_file="$RUN_TMP/THIRD_PARTY_LICENSES.txt"
  CARGO_HOME="$CACHE_DIR/cargo-home" PATH="${TOOLCHAIN_REAL}/bin:${PATH}" \
    python3 -I -B "$ROOT/scripts/generate-third-party-licenses.py" \
    --manifest-path "$ROOT/Cargo.toml" \
    --target "$TARGET" \
    --offline \
    --output "$lic_file" \
    || die "failed to generate THIRD_PARTY_LICENSES.txt"

  [[ ! -L "$lic_file" && -f "$lic_file" && -s "$lic_file" ]] || die "THIRD_PARTY_LICENSES.txt is empty"
  local marker
  for marker in \
    "MPL-2.0 Source Code Availability Notice" \
    "https://crates.io/crates/symphonia/" \
    "https://www.mozilla.org/en-US/MPL/2.0/" \
    "Embedded Default Font Notices (epaint_default_fonts)" \
    "fonts/UFL.txt" \
    "fonts/OFL.txt" \
    "fonts/Hack-Regular.txt" \
    "fonts/emoji-icon-font-mit-license.txt"; do
    grep -Fq "$marker" "$lic_file" || die "THIRD_PARTY_LICENSES.txt missing required compliance section: $marker"
  done

  SOURCE_DATE_EPOCH_VAL="$(git -C "$ROOT" show -s --format=%ct HEAD)"
  if [[ ! "$SOURCE_DATE_EPOCH_VAL" =~ ^[0-9]+$ ]]; then
    die "failed to derive numeric SOURCE_DATE_EPOCH from git HEAD (got '$SOURCE_DATE_EPOCH_VAL')"
  fi

  STAGE_DIST="$RUN_TMP/stage-dist"
  mkdir -p -- "$STAGE_DIST"

  info "packaging deterministic release tarball (SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH_VAL})"
  local tarball_path=""
  tarball_path="$(SOURCE_DATE_EPOCH="$SOURCE_DATE_EPOCH_VAL" run_low_prio bash "$ROOT/scripts/package-release.sh" \
    --third-party-licenses "$lic_file" \
    "$TAG" "$TARGET" "$BIN_PATH" "$STAGE_DIST")"
  [[ "$(basename -- "$tarball_path")" == "$TARBALL_NAME" ]] \
    || die "unexpected packaged tarball name: $tarball_path (expected $TARBALL_NAME)"

  local tar_root="${TARBALL_NAME%.tar.gz}"
  local tar_list=""
  tar_list="$(LC_ALL=C tar -tzf "$tarball_path")"
  if grep -Eq '(^|/)\.git(/|$)|(^|/)drafts(/|$)|(^|/)target(/|$)|(^|/)docs(/|$)|test-install\.sh|release-local\.sh|ci-local\.sh|test-ci-local\.sh|test-release-scripts\.py' <<< "$tar_list"; then
    die "release tarball contains disallowed dev/doc/test files"
  fi
  local req
  for req in omatainer install.sh scripts/install-omarchy.sh scripts/patch-omarchy-configs.py LICENSE THIRD_PARTY_LICENSES.txt plugin/manifest.json; do
    grep -Fxq "${tar_root}/${req}" <<< "$tar_list" || die "release tarball missing required entry: ${req}"
  done

  local tar_check_dir="$RUN_TMP/tar-check"
  mkdir -p -- "$tar_check_dir"
  tar -xzf "$tarball_path" -C "$tar_check_dir" \
    "${tar_root}/LICENSE" \
    "${tar_root}/THIRD_PARTY_LICENSES.txt" \
    "${tar_root}/install.sh"
  cmp -s "$ROOT/LICENSE" "$tar_check_dir/${tar_root}/LICENSE" \
    || die "tarball LICENSE does not match repository LICENSE"
  cmp -s "$lic_file" "$tar_check_dir/${tar_root}/THIRD_PARTY_LICENSES.txt" \
    || die "tarball THIRD_PARTY_LICENSES.txt does not match generated license file"
  cmp -s "$ROOT/install.sh" "$tar_check_dir/${tar_root}/install.sh" \
    || die "tarball install.sh does not match repository install.sh"

  [[ ! -L "$ROOT/install.sh" && -f "$ROOT/install.sh" && -s "$ROOT/install.sh" ]] \
    || die "repository install.sh missing or symlinked"
  cp -P -- "$ROOT/install.sh" "$STAGE_DIST/install.sh"
  chmod 0755 "$STAGE_DIST/install.sh"

  (
    cd -- "$STAGE_DIST"
    LC_ALL=C sha256sum "$TARBALL_NAME" install.sh > SHA256SUMS
    sha256sum -c --strict SHA256SUMS >/dev/null
  )

  validate_sha256sums_format "$STAGE_DIST/SHA256SUMS"

  local bad_stage=""
  bad_stage="$(find -P "$STAGE_DIST" -mindepth 1 \( -type l -o ! -type f \))"
  if [[ -n "$bad_stage" ]]; then
    die "unexpected non-regular entry in stage-dist: $bad_stage"
  fi
  local stage_files="" expected_stage=""
  stage_files="$(find -P "$STAGE_DIST" -mindepth 1 -maxdepth 1 -printf '%f\n' | LC_ALL=C sort)"
  expected_stage="$(printf '%s\ninstall.sh\nSHA256SUMS\n' "$TARBALL_NAME" | LC_ALL=C sort)"
  if [[ "$stage_files" != "$expected_stage" ]]; then
    die "unexpected stage-dist inventory: $stage_files"
  fi

  info "rendering release title and notes from CHANGELOG.md"
  mkdir -p -- "$RUN_TMP/meta"
  python3 -I -B "$ROOT/scripts/render-release-notes.py" \
    --tag "$TAG" \
    --changelog "$ROOT/CHANGELOG.md" \
    --drafts-dir "$ROOT/drafts" \
    --output-title "$RUN_TMP/meta/release-title.txt" \
    --output-body "$RUN_TMP/meta/release-notes.md"
  RELEASE_TITLE="$(cat -- "$RUN_TMP/meta/release-title.txt")"

  python3 -I -B "$ROOT/scripts/check-release-integrity.py" \
    --check-text "$RUN_TMP/meta/release-title.txt" \
    --check-text "$RUN_TMP/meta/release-notes.md" >/dev/null \
    || die "rendered release title or notes failed policy/ANSI hygiene check"
}

assert_sandbox_clean() {
  local home="$1"
  local tmpd="$2"
  local leftovers=""
  leftovers="$(find "$home" \( -name '.omatainer.*' -o -name '.*.tmp.*' \))"
  if [[ -n "$leftovers" ]]; then
    die "leftover temp/backup files in sandbox HOME ($home): $leftovers"
  fi
  if [[ -n "$(ls -A "$tmpd" 2>/dev/null || true)" ]]; then
    die "leftover temp files in sandbox TMPDIR ($tmpd): $(ls -A "$tmpd")"
  fi
}

make_allowlist_bin_dir() {
  local dir="$1"
  shift
  mkdir -p -- "$dir"
  local cmd p
  for cmd in "$@"; do
    p="$(command -v "$cmd" 2>/dev/null || true)"
    if [[ -n "$p" ]]; then
      ln -sf "$p" "$dir/$cmd"
    fi
  done
}

verify_sandbox_installs() {
  info "running sandboxed install.sh E2E verification against staged release artifacts"
  local sb_root="$RUN_TMP/sandbox"
  local sb_tmp="$sb_root/tmp"
  local no_py_bin="$sb_root/no-py-bin"
  mkdir -p -- "$sb_root" "$sb_tmp" "$no_py_bin"

  local -a core_cmds=(
    bash sh uname dirname basename pwd id getent grep awk sed tr cut head tail wc cat
    mktemp mkdir cp chmod mv rm rmdir stat readlink find tar gzip sha256sum cmp
  )
  make_allowlist_bin_dir "$no_py_bin" "${core_cmds[@]}"
  if PATH="$no_py_bin" command -v cargo >/dev/null 2>&1 || PATH="$no_py_bin" command -v python3 >/dev/null 2>&1; then
    die "stripped NO_PY_BIN unexpectedly contains cargo or python3"
  fi

  local staged_inst="$STAGE_DIST/install.sh"
  local sums_before=""
  sums_before="$(sha256sum < "$STAGE_DIST/SHA256SUMS" | awk '{print $1}')"

  # Case 1: --from-dir --dry-run (zero mutations)
  local h1="$sb_root/home-dry"
  mkdir -p -- "$h1"
  local dry_out=""
  dry_out="$(run_unlocked env -u OMATAINER_VERSION HOME="$h1" XDG_CONFIG_HOME="$h1/.config" XDG_DATA_HOME="$h1/.local/share" \
    HYPRLAND_INSTANCE_SIGNATURE="" TMPDIR="$sb_tmp" PATH="$no_py_bin" \
    bash "$staged_inst" --from-dir "$STAGE_DIST" --dry-run)"
  grep -Fq "release ${TAG}" <<< "$dry_out" || die "Case 1 (--from-dir --dry-run) missing release tag in output"
  grep -Fq "dry-run complete (no files changed)" <<< "$dry_out" || die "Case 1 missing dry-run summary"
  [[ -z "$(ls -A "$h1" 2>/dev/null || true)" ]] || die "Case 1 (--dry-run) mutated sandbox HOME"
  assert_sandbox_clean "$h1" "$sb_tmp"

  # Case 2: Piped stdin + --from-dir + --bin-only (no cargo/python3)
  local h2="$sb_root/home-piped"
  mkdir -p -- "$h2"
  run_unlocked env -u OMATAINER_VERSION HOME="$h2" XDG_CONFIG_HOME="$h2/.config" XDG_DATA_HOME="$h2/.local/share" \
    HYPRLAND_INSTANCE_SIGNATURE="" TMPDIR="$sb_tmp" PATH="$no_py_bin" \
    bash -s -- --from-dir "$STAGE_DIST" --bin-only < "$staged_inst" >/dev/null
  [[ "$("$h2/.local/bin/omatainer" --version)" == "omatainer ${VERSION}" ]] || die "Case 2 installed binary version mismatch"
  "$h2/.local/bin/omatainer" --help >/dev/null
  "$h2/.local/bin/omatainer" ctl --help >/dev/null
  [[ -f "$h2/.local/share/applications/org.omarchy.omatainer.desktop" ]] || die "Case 2 missing .desktop entry"
  [[ -f "$h2/.local/share/icons/hicolor/scalable/apps/org.omarchy.omatainer.svg" ]] || die "Case 2 missing .svg icon"
  assert_sandbox_clean "$h2" "$sb_tmp"

  # Case 3: In-place v0.1.1 -> current standalone upgrade (--bin-only)
  local h3="$sb_root/home-upgrade-bin"
  mkdir -p -- "$h3/.local/bin"
  printf '#!/usr/bin/env bash\necho "omatainer 0.1.1"\n' > "$h3/.local/bin/omatainer"
  chmod 0755 "$h3/.local/bin/omatainer"
  local old_inode="" new_inode="" up_out=""
  old_inode="$(stat -c %i "$h3/.local/bin/omatainer")"
  up_out="$(run_unlocked env -u OMATAINER_VERSION HOME="$h3" XDG_CONFIG_HOME="$h3/.config" XDG_DATA_HOME="$h3/.local/share" \
    HYPRLAND_INSTANCE_SIGNATURE="" TMPDIR="$sb_tmp" PATH="$no_py_bin" \
    bash -s -- --from-dir "$STAGE_DIST" --bin-only < "$staged_inst" 2>/dev/null)"
  new_inode="$(stat -c %i "$h3/.local/bin/omatainer")"
  [[ "$old_inode" != "$new_inode" ]] || die "Case 3 standalone upgrade did not atomically replace binary inode"
  [[ "$("$h3/.local/bin/omatainer" --version)" == "omatainer ${VERSION}" ]] || die "Case 3 upgraded binary version mismatch"
  grep -Fq "upgraded omatainer ${VERSION}" <<< "$up_out" || die "Case 3 missing upgrade summary"
  grep -Fq "Upgrade note:" <<< "$up_out" || die "Case 3 missing Upgrade note"
  assert_sandbox_clean "$h3" "$sb_tmp"

  # Case 4: Manual README/Release Notes awk+sha256sum+tar verification, direct binary run,
  #         unpacked tarball install from /tmp CWD, and negative tamper rejection
  local unpack_root="$sb_root/unpack"
  local h4="$sb_root/home-unpacked"
  mkdir -p -- "$unpack_root" "$h4"
  (
    cd -- "$STAGE_DIST"
    awk -v f="$TARBALL_NAME" 'substr($0, 67) == f' SHA256SUMS | sha256sum -c - >/dev/null
  )
  tar --no-same-owner --no-same-permissions -xzf "$STAGE_DIST/$TARBALL_NAME" -C "$unpack_root"
  local unpacked_dir="$unpack_root/${TARBALL_NAME%.tar.gz}"
  [[ "$("$unpacked_dir/omatainer" --version)" == "omatainer ${VERSION}" ]] || die "Case 4 direct unpacked binary failed"
  (
    cd -- /tmp
    run_unlocked env -u OMATAINER_VERSION HOME="$h4" XDG_CONFIG_HOME="$h4/.config" XDG_DATA_HOME="$h4/.local/share" \
      HYPRLAND_INSTANCE_SIGNATURE="" TMPDIR="$sb_tmp" PATH="$no_py_bin" \
      "$unpacked_dir/install.sh" --bin-only >/dev/null
  )
  [[ "$("$h4/.local/bin/omatainer" --version)" == "omatainer ${VERSION}" ]] || die "Case 4 unpacked install failed"
  assert_sandbox_clean "$h4" "$sb_tmp"

  # Negative tamper test on a corrupted copy of the built tarball
  local tamper_dir="$sb_root/tamper-dist"
  local h_tamper="$sb_root/home-tamper"
  mkdir -p -- "$tamper_dir" "$h_tamper"
  cp -P -- "$STAGE_DIST/$TARBALL_NAME" "$tamper_dir/$TARBALL_NAME"
  cp -P -- "$STAGE_DIST/SHA256SUMS" "$tamper_dir/SHA256SUMS"
  printf 'tamper' >> "$tamper_dir/$TARBALL_NAME"
  if run_unlocked env -u OMATAINER_VERSION HOME="$h_tamper" XDG_CONFIG_HOME="$h_tamper/.config" XDG_DATA_HOME="$h_tamper/.local/share" \
    HYPRLAND_INSTANCE_SIGNATURE="" TMPDIR="$sb_tmp" PATH="$no_py_bin" \
    bash "$staged_inst" --from-dir "$tamper_dir" --bin-only >/dev/null 2>&1; then
    die "Case 4 tamper check failed: corrupted tarball was not rejected"
  fi
  [[ ! -e "$h_tamper/.local/bin/omatainer" ]] || die "Case 4 tamper failure mutated sandbox HOME"
  assert_sandbox_clean "$h_tamper" "$sb_tmp"

  # Real host omarchy plugin validate & qmllint on extracted tarball plugin/
  if command -v omarchy >/dev/null 2>&1; then
    run_unlocked omarchy plugin validate "$unpacked_dir/plugin" >/dev/null \
      || die "Case 4 real omarchy plugin validate failed on extracted tarball plugin/"
  fi
  if command -v qmllint >/dev/null 2>&1; then
    run_unlocked qmllint "$unpacked_dir/plugin/Service.qml" "$unpacked_dir/plugin/BarWidget.qml" >/dev/null \
      || die "Case 4 real qmllint failed on extracted tarball plugin/"
  fi

  # Case 5: Allowlisted Omarchy sandbox (fresh install + v0.1.1 -> current in-place upgrade; NO /usr/bin)
  local omarchy_bin="$sb_root/omarchy-bin"
  make_allowlist_bin_dir "$omarchy_bin" "${core_cmds[@]}" python3
  cat > "$omarchy_bin/omarchy" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
  cat > "$omarchy_bin/hyprctl" <<'STUB'
#!/usr/bin/env bash
case "${1:-}" in
  configerrors) echo "ok" ;;
esac
exit 0
STUB
  chmod 0755 "$omarchy_bin/omarchy" "$omarchy_bin/hyprctl"
  if PATH="$omarchy_bin" command -v cargo >/dev/null 2>&1 \
    || PATH="$omarchy_bin" command -v cc >/dev/null 2>&1 \
    || PATH="$omarchy_bin" command -v pkg-config >/dev/null 2>&1; then
    die "allowlisted OMARCHY_BIN unexpectedly contains cargo, cc, or pkg-config"
  fi

  local h5="$sb_root/home-omarchy-fresh"
  mkdir -p -- "$h5/.config/omarchy" "$h5/.config/hypr/apps"
  printf 'require("hypr.apps.synchro")\n' > "$h5/.config/hypr/hyprland.lua"
  run_unlocked env -u OMATAINER_VERSION HOME="$h5" XDG_CONFIG_HOME="$h5/.config" XDG_DATA_HOME="$h5/.local/share" \
    HYPRLAND_INSTANCE_SIGNATURE="local-test" TMPDIR="$sb_tmp" PATH="$omarchy_bin" \
    bash "$staged_inst" --from-dir "$STAGE_DIST" >/dev/null
  [[ "$("$h5/.local/bin/omatainer" --version)" == "omatainer ${VERSION}" ]] || die "Case 5 fresh Omarchy binary mismatch"
  [[ -f "$h5/.config/omarchy/plugins/omatainer/manifest.json" ]] || die "Case 5 fresh Omarchy plugin missing"
  grep -Fq 'require("hypr.apps.omatainer")' "$h5/.config/hypr/hyprland.lua" || die "Case 5 hyprland.lua not patched"
  [[ -f "$h5/.config/hypr/apps/omatainer.lua" ]] || die "Case 5 omatainer.lua rule missing"
  [[ -x "$h5/.config/omarchy/hooks/theme-set.d/omatainer-reload" ]] || die "Case 5 theme reload hook missing"
  [[ -f "$h5/.local/share/applications/org.omarchy.omatainer.desktop" ]] || die "Case 5 desktop entry missing"
  assert_sandbox_clean "$h5" "$sb_tmp"

  # Case 5b: In-place v0.1.1 -> current Omarchy upgrade
  local h5u="$sb_root/home-omarchy-upgrade"
  mkdir -p -- \
    "$h5u/.local/bin" \
    "$h5u/.config/hypr/apps" \
    "$h5u/.config/omarchy/extensions" \
    "$h5u/.config/omarchy/plugins/omatainer" \
    "$h5u/.config/omarchy/hooks/theme-set.d"
  printf '#!/usr/bin/env bash\necho "omatainer 0.1.1"\n' > "$h5u/.local/bin/omatainer"
  chmod 0755 "$h5u/.local/bin/omatainer"
  printf '{"schemaVersion":1,"id":"omatainer","version":"0.1.1"}\n' > "$h5u/.config/omarchy/plugins/omatainer/manifest.json"
  printf 'require("hypr.apps.synchro")\nrequire("hypr.apps.omatainer")\n' > "$h5u/.config/hypr/hyprland.lua"
  cat > "$h5u/.config/hypr/bindings.lua" <<'EOF'
o.bind("SUPER + RETURN", "Terminal", "foot")
o.rebind("SUPER + O", "Omatainer", o.launch_sole("org.omarchy.omatainer", "omatainer"))
o.rebind("SUPER + SHIFT + SPACE", "Omatainer play/stop", "omatainer ctl togglePlay")
EOF
  cat > "$h5u/.config/omarchy/shell.json" <<'EOF'
{
  "plugins": [
    {"id": "omarchy.audio"},
    {"id": "omatainer"}
  ],
  "bar": {
    "layout": {
      "left": [],
      "right": [
        {"id": "omarchy.audio"},
        {"id": "omatainer"}
      ]
    }
  }
}
EOF
  cat > "$h5u/.config/omarchy/extensions/omarchy-menu.jsonc" <<'EOF'
{
  "apps.terminal": {"icon": "t", "label": "Terminal"},
  "apps.omatainer": {"icon": "󰎆", "label": "Omatainer", "command": "omatainer"}
}
EOF
  cat > "$h5u/.config/omarchy/hooks/theme-set.d/omatainer-reload" <<'EOF'
#!/usr/bin/env bash
# Trigger immediate Omarchy theme/font reload on a running omatainer instance.
"${HOME:?}/.local/bin/omatainer" ctl reload-theme >/dev/null 2>&1 || true
EOF
  chmod 0755 "$h5u/.config/omarchy/hooks/theme-set.d/omatainer-reload"

  local cfg_before="" cfg_after="" oma_old_inode="" oma_new_inode="" oma_up_out=""
  oma_old_inode="$(stat -c %i "$h5u/.local/bin/omatainer")"
  cfg_before="$(LC_ALL=C sha256sum \
    "$h5u/.config/hypr/hyprland.lua" \
    "$h5u/.config/hypr/bindings.lua" \
    "$h5u/.config/omarchy/shell.json" \
    "$h5u/.config/omarchy/extensions/omarchy-menu.jsonc")"

  oma_up_out="$(run_unlocked env -u OMATAINER_VERSION HOME="$h5u" XDG_CONFIG_HOME="$h5u/.config" XDG_DATA_HOME="$h5u/.local/share" \
    HYPRLAND_INSTANCE_SIGNATURE="local-test" TMPDIR="$sb_tmp" PATH="$omarchy_bin" \
    bash "$staged_inst" --from-dir "$STAGE_DIST" 2>/dev/null)"
  oma_new_inode="$(stat -c %i "$h5u/.local/bin/omatainer")"
  cfg_after="$(LC_ALL=C sha256sum \
    "$h5u/.config/hypr/hyprland.lua" \
    "$h5u/.config/hypr/bindings.lua" \
    "$h5u/.config/omarchy/shell.json" \
    "$h5u/.config/omarchy/extensions/omarchy-menu.jsonc")"

  [[ "$oma_old_inode" != "$oma_new_inode" ]] || die "Case 5b Omarchy upgrade did not swap binary inode"
  [[ "$("$h5u/.local/bin/omatainer" --version)" == "omatainer ${VERSION}" ]] || die "Case 5b Omarchy upgraded binary mismatch"
  grep -Fq "\"version\": \"${VERSION}\"" "$h5u/.config/omarchy/plugins/omatainer/manifest.json" \
    || die "Case 5b Omarchy plugin manifest version was not updated to ${VERSION}"
  [[ "$cfg_before" == "$cfg_after" ]] || die "Case 5b Omarchy upgrade mutated already-patched config files"
  grep -Fq "upgraded omatainer ${VERSION}" <<< "$oma_up_out" || die "Case 5b missing upgrade summary"
  assert_sandbox_clean "$h5u" "$sb_tmp"

  # Case 6: Real GNU wget capability and install.sh fallback selection
  if command -v wget >/dev/null 2>&1; then
    local wget_bin="$sb_root/wget-only-bin"
    local h6="$sb_root/home-wget"
    mkdir -p -- "$wget_bin" "$h6"
    cp -a "$no_py_bin"/* "$wget_bin/"
    ln -sf "$(command -v wget)" "$wget_bin/wget"
    local wget_help=""
    wget_help="$("$wget_bin/wget" --help 2>&1 || true)"
    grep -Fq -- "--max-redirect" <<< "$wget_help" || die "Case 6 host wget missing --max-redirect"
    grep -Fq -- "--secure-protocol" <<< "$wget_help" || die "Case 6 host wget missing --secure-protocol"
    local wget_dry=""
    wget_dry="$(run_unlocked env -u OMATAINER_VERSION HOME="$h6" XDG_CONFIG_HOME="$h6/.config" XDG_DATA_HOME="$h6/.local/share" \
      HYPRLAND_INSTANCE_SIGNATURE="" TMPDIR="$sb_tmp" PATH="$wget_bin" \
      bash "$staged_inst" --dry-run)"
    grep -Fq "(wget)" <<< "$wget_dry" || die "Case 6 install.sh --dry-run did not select wget"
    [[ -z "$(ls -A "$h6" 2>/dev/null || true)" ]] || die "Case 6 wget --dry-run mutated sandbox HOME"
    assert_sandbox_clean "$h6" "$sb_tmp"
  fi

  local sums_after=""
  sums_after="$(sha256sum < "$STAGE_DIST/SHA256SUMS" | awk '{print $1}')"
  [[ "$sums_before" == "$sums_after" ]] || die "STAGE_DIST SHA256SUMS changed during sandbox tests"
  SANDBOX_STATUS="pass (6/6 cases including v0.1.1->${TAG} standalone+Omarchy upgrades)"
}

atomic_write_out_file() {
  local src="$1"
  local dst="$2"
  local mode="$3"
  [[ ! -L "$src" && -f "$src" && -r "$src" && -s "$src" ]] || die "invalid staged artifact source: $src"
  if [[ -L "$dst" || -d "$dst" ]]; then
    die "refusing to overwrite symlink or directory in --out-dir: $dst"
  fi
  local tmp=""
  tmp="$(mktemp "$OUT_DIR/.omatainer-release.tmp.XXXXXX")"
  register_staging_temp "$tmp"
  cp -P -- "$src" "$tmp"
  chmod "$mode" "$tmp"
  mv -f -- "$tmp" "$dst"
}

write_manifest_json() {
  local published_flag="$1"
  local manifest_tmp="$RUN_TMP/release-manifest.json"
  python3 -I -B - "$manifest_tmp" "$STAGE_DIST" "$OUT_DIR" "$TARBALL_NAME" \
    "$REPO_SLUG" "$TAG" "$VERSION" "$TARGET" "$EXPECTED_COMMIT_SHA" "$SOURCE_DATE_EPOCH_VAL" \
    "$TAG_OBJECT_SHA" "$CREATED_DRAFT_ID" "$RELEASE_URL" "$published_flag" \
    "$INTEGRITY_STATUS" "$WORKFLOW_STATE" "$FMT_STATUS" "$CLIPPY_STATUS" "$CARGO_TEST_STATUS" "$INSTALL_TEST_STATUS" \
    "$ELF_SUMMARY" "$SANDBOX_STATUS" "$PUBLIC_VERIFY_STATUS" <<'PY'
import hashlib, json, pathlib, sys
from datetime import datetime, timezone

out_tmp = pathlib.Path(sys.argv[1])
stage_dist = pathlib.Path(sys.argv[2])
out_dir = pathlib.Path(sys.argv[3])
tarball = sys.argv[4]
repo_slug, tag, version, target, commit_sha, sde = sys.argv[5:11]
tag_obj_sha, release_id, release_url, pub_flag = sys.argv[11:15]
integ_st, wf_st, fmt_st, clippy_st, test_st, inst_st, elf_sum, sb_st, pub_st = sys.argv[15:24]

assets = {}
for name in (tarball, "install.sh", "SHA256SUMS"):
    p = stage_dist / name if (stage_dist / name).is_file() else out_dir / name
    data = p.read_bytes()
    assets[name] = {
        "sha256": hashlib.sha256(data).hexdigest(),
        "bytes": len(data),
    }

payload = {
    "schema_version": 1,
    "generated_at_utc": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "repo": repo_slug,
    "tag": tag,
    "version": version,
    "target": target,
    "commit_sha": commit_sha,
    "source_date_epoch": int(sde) if sde.isdigit() else None,
    "tag_object_sha": tag_obj_sha or None,
    "release_id": int(release_id) if release_id.isdigit() else None,
    "release_url": release_url or None,
    "published": pub_flag == "1",
    "workflow_state": wf_st,
    "checks": {
        "release_integrity": integ_st,
        "cargo_fmt": fmt_st,
        "cargo_clippy": clippy_st,
        "cargo_test": test_st,
        "test_install": inst_st,
        "elf_abi": elf_sum,
        "sandbox_e2e": sb_st,
        "public_verify": pub_st,
    },
    "upload_assets": assets,
}
out_tmp.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")
PY
  atomic_write_out_file "$manifest_tmp" "$OUT_DIR/release-manifest.json" 0644
}

stage_outputs() {
  info "staging verified release artifacts into ${OUT_DIR}"
  mkdir -p -- "$OUT_DIR"
  [[ ! -L "$OUT_DIR" && -d "$OUT_DIR" ]] || die "--out-dir is not a regular directory: $OUT_DIR"
  local symlinks_in_out=""
  symlinks_in_out="$(find -P "$OUT_DIR" -mindepth 1 -maxdepth 1 -type l)"
  if [[ -n "$symlinks_in_out" ]]; then
    die "--out-dir contains symlinks; clean them before staging: $symlinks_in_out"
  fi

  atomic_write_out_file "$STAGE_DIST/$TARBALL_NAME" "$OUT_DIR/$TARBALL_NAME" 0644
  atomic_write_out_file "$STAGE_DIST/install.sh" "$OUT_DIR/install.sh" 0755
  atomic_write_out_file "$STAGE_DIST/SHA256SUMS" "$OUT_DIR/SHA256SUMS" 0644
  atomic_write_out_file "$RUN_TMP/THIRD_PARTY_LICENSES.txt" "$OUT_DIR/THIRD_PARTY_LICENSES.txt" 0644
  atomic_write_out_file "$RUN_TMP/meta/release-notes.md" "$OUT_DIR/release-notes.md" 0644
  atomic_write_out_file "$RUN_TMP/meta/release-title.txt" "$OUT_DIR/release-title.txt" 0644

  (
    cd -- "$OUT_DIR"
    sha256sum -c --strict SHA256SUMS >/dev/null
  ) || die "staged OUT_DIR failed sha256sum -c --strict SHA256SUMS"
  cmp -s "$STAGE_DIST/$TARBALL_NAME" "$OUT_DIR/$TARBALL_NAME" || die "OUT_DIR tarball mismatch vs STAGE_DIST"
  cmp -s "$STAGE_DIST/install.sh" "$OUT_DIR/install.sh" || die "OUT_DIR install.sh mismatch vs STAGE_DIST"
  cmp -s "$STAGE_DIST/SHA256SUMS" "$OUT_DIR/SHA256SUMS" || die "OUT_DIR SHA256SUMS mismatch vs STAGE_DIST"

  write_manifest_json "0"
}

verify_tag_pinned() {
  local attempt=1
  while [[ "$attempt" -le 5 ]]; do
    local ref_json=""
    if ref_json="$(run_unlocked gh api "repos/${REPO_SLUG}/git/ref/tags/${TAG}" 2>/dev/null)"; then
      local parsed=""
      if parsed="$(python3 -I -B -c '
import json, sys
d = json.loads(sys.argv[1])
tag = sys.argv[2]
if not isinstance(d, dict) or d.get("ref") != f"refs/tags/{tag}":
    sys.exit(1)
obj = d["object"]
print(obj["type"], obj["sha"], sep="\t")
' "$ref_json" "$TAG" 2>/dev/null)"; then
        local obj_type="" obj_sha="" hops=0 deref_ok=1
        IFS=$'\t' read -r obj_type obj_sha <<< "$parsed"
        while [[ "$obj_type" == "tag" ]]; do
          hops=$((hops + 1))
          if [[ "$hops" -gt 5 ]]; then
            die "remote tag ${TAG} dereference exceeded 5 hops"
          fi
          local tag_json=""
          if ! tag_json="$(run_unlocked gh api "repos/${REPO_SLUG}/git/tags/${obj_sha}" 2>/dev/null)"; then
            deref_ok=0
            break
          fi
          local next_parsed=""
          next_parsed="$(python3 -I -B -c '
import json, sys
obj = json.loads(sys.argv[1])["object"]
print(obj["type"], obj["sha"], sep="\t")
' "$tag_json")" || { deref_ok=0; break; }
          IFS=$'\t' read -r obj_type obj_sha <<< "$next_parsed"
        done
        if [[ "$deref_ok" -eq 1 && "$obj_type" == "commit" && "$obj_sha" == "$EXPECTED_COMMIT_SHA" ]]; then
          return 0
        fi
        if [[ "$deref_ok" -eq 1 && "$obj_type" == "commit" && "$obj_sha" != "$EXPECTED_COMMIT_SHA" ]]; then
          die "remote tag ${TAG} resolves to commit ${obj_sha}, expected ${EXPECTED_COMMIT_SHA}"
        fi
      fi
    fi
    attempt=$((attempt + 1))
    if [[ "$attempt" -le 5 ]]; then
      sleep 2
    fi
  done
  die "failed to verify remote tag ${TAG} resolves to ${EXPECTED_COMMIT_SHA}"
}

create_annotated_release_tag() {
  if ! git -C "$ROOT" show-ref --verify --quiet "refs/tags/${TAG}"; then
    info "creating annotated tag ${TAG} as ${EXPECTED_GIT_AUTHOR_NAME}"
    env \
      "GIT_AUTHOR_NAME=${EXPECTED_GIT_AUTHOR_NAME}" \
      "GIT_AUTHOR_EMAIL=${EXPECTED_GIT_AUTHOR_EMAIL}" \
      "GIT_COMMITTER_NAME=${EXPECTED_GIT_AUTHOR_NAME}" \
      "GIT_COMMITTER_EMAIL=${EXPECTED_GIT_AUTHOR_EMAIL}" \
      git -C "$ROOT" \
      -c "user.name=${EXPECTED_GIT_AUTHOR_NAME}" \
      -c "user.email=${EXPECTED_GIT_AUTHOR_EMAIL}" \
      tag -a "$TAG" -m "omatainer ${TAG}" "$EXPECTED_COMMIT_SHA"
  fi
}

publish_github_release() {
  info "re-verifying git state and staged artifacts before publishing ${TAG}"

  local dirty=""
  dirty="$(git -C "$ROOT" status --porcelain=v1 --untracked-files=all)"
  [[ -z "$dirty" ]] || die "working tree became dirty during build; aborting --publish"

  local cur_ref=""
  cur_ref="$(git -C "$ROOT" symbolic-ref --quiet HEAD 2>/dev/null || true)"
  [[ "$cur_ref" == "refs/heads/main" ]] \
    || die "branch changed during build (expected refs/heads/main, got '${cur_ref:-detached HEAD}'); aborting --publish"

  local cur_sha=""
  cur_sha="$(git -C "$ROOT" rev-parse HEAD)"
  [[ "$cur_sha" == "$EXPECTED_COMMIT_SHA" ]] \
    || die "HEAD changed during build (${EXPECTED_COMMIT_SHA} -> ${cur_sha}); aborting --publish"

  run_unlocked git -C "$ROOT" fetch --no-tags origin refs/heads/main:refs/remotes/origin/main \
    || die "failed to re-fetch origin/main before tagging"
  git -C "$ROOT" merge-base --is-ancestor refs/remotes/origin/main HEAD \
    || die "origin/main moved ahead during build; aborting before creating tag ${TAG}"

  (
    cd -- "$STAGE_DIST"
    sha256sum -c --strict SHA256SUMS >/dev/null
  ) || die "STAGE_DIST failed final SHA256SUMS verification"
  cmp -s "$STAGE_DIST/$TARBALL_NAME" "$OUT_DIR/$TARBALL_NAME" || die "tarball parity mismatch before upload"
  cmp -s "$STAGE_DIST/install.sh" "$OUT_DIR/install.sh" || die "install.sh parity mismatch before upload"
  cmp -s "$STAGE_DIST/SHA256SUMS" "$OUT_DIR/SHA256SUMS" || die "SHA256SUMS parity mismatch before upload"

  assert_workflow_disabled
  assert_no_existing_release

  create_annotated_release_tag

  local tag_meta=""
  tag_meta="$(git -C "$ROOT" for-each-ref --format='%(objecttype)|%(taggername)|%(taggeremail)|%(objectname)' "refs/tags/${TAG}")"
  local expected_tag_prefix="tag|${EXPECTED_GIT_AUTHOR_NAME}|<${EXPECTED_GIT_AUTHOR_EMAIL}>|"
  if [[ "$tag_meta" != "${expected_tag_prefix}"* ]]; then
    die "local tag ${TAG} failed annotated tagger check: ${tag_meta}"
  fi
  TAG_OBJECT_SHA="${tag_meta##*|}"
  local tag_commit=""
  tag_commit="$(git -C "$ROOT" rev-parse "refs/tags/${TAG}^{commit}")"
  [[ "$tag_commit" == "$EXPECTED_COMMIT_SHA" ]] \
    || die "local tag ${TAG} points to ${tag_commit}, expected ${EXPECTED_COMMIT_SHA}"

  info "pushing main and ${TAG} atomically to origin"
  run_unlocked git -C "$ROOT" push --atomic origin refs/heads/main "refs/tags/${TAG}" \
    || die "atomic push of main and ${TAG} failed"

  verify_tag_pinned

  local expected_sizes_json=""
  expected_sizes_json="$(python3 -I -B -c '
import hashlib, json, pathlib, sys
d = pathlib.Path(sys.argv[1])
out = {}
for name in sys.argv[2:]:
    p = d / name
    data = p.read_bytes()
    out[name] = {"size": len(data), "sha256": hashlib.sha256(data).hexdigest()}
print(json.dumps(out))
' "$STAGE_DIST" "$TARBALL_NAME" install.sh SHA256SUMS)"

  local is_prerelease=0
  local -a create_flags=(--draft --verify-tag --title "$RELEASE_TITLE" --notes-file "$RUN_TMP/meta/release-notes.md")
  if [[ "$TAG" == *-* ]]; then
    is_prerelease=1
    create_flags+=(--prerelease)
  fi

  info "creating draft GitHub Release ${TAG} with 3 assets"
  DRAFT_CREATE_STARTED=1
  (
    cd -- "$STAGE_DIST"
    run_unlocked gh release create -R "$REPO_SLUG" "$TAG" \
      "./${TARBALL_NAME}" "./install.sh" "./SHA256SUMS" \
      "${create_flags[@]}" >/dev/null
  )

  info "verifying uploaded draft assets (count, state, byte sizes, digests)"
  local verified=0 attempt=1 rel_json=""
  while [[ "$attempt" -le 5 ]]; do
    rel_json="$(run_unlocked gh api --paginate --slurp "repos/${REPO_SLUG}/releases" 2>/dev/null | python3 -I -B -c '
import json, sys
tag = sys.argv[1]
pages = json.load(sys.stdin)
releases = [r for page in pages for r in (page if isinstance(page, list) else [page])]
matches = [r for r in releases if r.get("tag_name") == tag and r.get("draft") is True]
if len(matches) == 1:
    print(json.dumps(matches[0]))
' "$TAG" 2>/dev/null || true)"
    if [[ -n "$rel_json" ]]; then
      CREATED_DRAFT_ID="$(python3 -I -B -c 'import json, sys; print(json.loads(sys.argv[1])["id"])' "$rel_json")"
      if python3 -I -B -c '
import json, sys
rel = json.loads(sys.argv[1])
expected = json.loads(sys.argv[2])
assets = rel.get("assets", [])
if len(assets) != len(expected):
    sys.exit(1)
seen = set()
for a in assets:
    name = a.get("name")
    if name not in expected or name in seen:
        sys.exit(1)
    if a.get("state") != "uploaded":
        sys.exit(1)
    if a.get("size") != expected[name]["size"]:
        sys.exit(1)
    digest = a.get("digest")
    if isinstance(digest, str) and digest.startswith("sha256:"):
        if digest[len("sha256:"):].lower() != expected[name]["sha256"]:
            sys.exit(1)
    seen.add(name)
sys.exit(0 if seen == set(expected.keys()) else 1)
' "$rel_json" "$expected_sizes_json"; then
        verified=1
        break
      fi
    fi
    attempt=$((attempt + 1))
    if [[ "$attempt" -le 5 ]]; then
      sleep 2
    fi
  done

  if [[ "$verified" -ne 1 || ! "$CREATED_DRAFT_ID" =~ ^[0-9]+$ ]]; then
    die "failed to verify all 3 uploaded assets on draft release for ${TAG}"
  fi

  verify_tag_pinned

  info "publishing GitHub Release ${TAG} (id=${CREATED_DRAFT_ID})"
  local pub_ok=0 last_patch_err="" patch_out=""
  attempt=1
  while [[ "$attempt" -le 5 ]]; do
    patch_out=""
    if [[ "$is_prerelease" -eq 1 ]]; then
      if patch_out="$(run_unlocked gh api -X PATCH "repos/${REPO_SLUG}/releases/${CREATED_DRAFT_ID}" \
        -F draft=false -F prerelease=true -f make_latest=false 2>&1)"; then
        pub_ok=1
        PUBLISHED=1
        break
      fi
    else
      if patch_out="$(run_unlocked gh api -X PATCH "repos/${REPO_SLUG}/releases/${CREATED_DRAFT_ID}" \
        -F draft=false -F prerelease=false -f make_latest=true 2>&1)"; then
        pub_ok=1
        PUBLISHED=1
        break
      fi
    fi
    last_patch_err="$(tr '\r\n' '  ' <<< "$patch_out" | sed 's/[[:space:]]\+/ /g; s/^ //; s/ $//')"
    warn "publish PATCH attempt ${attempt}/5 failed (${last_patch_err:-unknown error}); checking live draft state"
    if [[ "$(run_unlocked gh api "repos/${REPO_SLUG}/releases/${CREATED_DRAFT_ID}" --jq '.draft' 2>/dev/null || echo unknown)" == "false" ]]; then
      pub_ok=1
      PUBLISHED=1
      break
    fi
    attempt=$((attempt + 1))
    if [[ "$attempt" -le 5 ]]; then
      sleep 2
    fi
  done

  if [[ "$pub_ok" -ne 1 ]]; then
    die "failed to publish draft release ${CREATED_DRAFT_ID} for ${TAG} (${last_patch_err:-unknown error})"
  fi

  RELEASE_URL="$(run_unlocked gh api "repos/${REPO_SLUG}/releases/${CREATED_DRAFT_ID}" --jq '.html_url' 2>/dev/null || true)"
  if [[ -z "$RELEASE_URL" ]]; then
    RELEASE_URL="https://github.com/${REPO_SLUG}/releases/tag/${TAG}"
  fi
  write_manifest_json "1"
}

curl_https_get() {
  local url="$1"
  local dest="$2"
  local max_time="$3"
  local max_bytes="${4:-0}"
  local -a extra=()
  if [[ "$max_bytes" -gt 0 ]]; then
    extra=(--max-filesize "$max_bytes")
  fi
  rm -f -- "$dest"
  local meta=""
  meta="$(run_unlocked curl \
    --proto '=https' --proto-redir '=https' --tlsv1.2 \
    -fsSL \
    --max-redirs 10 \
    --connect-timeout 15 \
    --max-time "$max_time" \
    "${extra[@]}" \
    -o "$dest" \
    -w '%{http_code}\t%{url_effective}' \
    -- "$url" 2>/dev/null)" || return 1
  local code="" eff=""
  IFS=$'\t' read -r code eff <<< "$meta"
  [[ "$code" == "200" && -s "$dest" ]] || return 1
  if [[ "$max_bytes" -gt 0 ]]; then
    local sz=""
    sz="$(wc -c < "$dest" | tr -d '[:space:]')"
    [[ "$sz" =~ ^[0-9]+$ && "$sz" -le "$max_bytes" ]] || return 1
  fi
  printf '%s' "$eff"
}

curl_https_head_effective() {
  local url="$1"
  local meta=""
  meta="$(run_unlocked curl \
    --proto '=https' --proto-redir '=https' --tlsv1.2 \
    -fsSLI \
    --max-redirs 10 \
    --connect-timeout 15 \
    --max-time 30 \
    -o /dev/null \
    -w '%{http_code}\t%{url_effective}' \
    -- "$url" 2>/dev/null)" || return 1
  local code="" eff=""
  IFS=$'\t' read -r code eff <<< "$meta"
  [[ "$code" == "200" && -n "$eff" ]] || return 1
  printf '%s' "$eff"
}

verify_public_release() {
  info "verifying published GitHub Release ${TAG} over HTTPS"
  local is_prerelease=0
  [[ "$TAG" == *-* ]] && is_prerelease=1

  local expected_inst="$ROOT/install.sh"
  if [[ -n "$STAGE_DIST" && ! -L "$STAGE_DIST/install.sh" && -f "$STAGE_DIST/install.sh" && -s "$STAGE_DIST/install.sh" ]]; then
    expected_inst="$STAGE_DIST/install.sh"
  fi
  [[ ! -L "$expected_inst" && -f "$expected_inst" && -s "$expected_inst" ]] \
    || die "local reference install.sh missing or symlinked: $expected_inst"

  local expected_sums="" expected_tb=""
  if [[ -n "$STAGE_DIST" && ! -L "$STAGE_DIST/SHA256SUMS" && -f "$STAGE_DIST/SHA256SUMS" && -s "$STAGE_DIST/SHA256SUMS" \
    && ! -L "$STAGE_DIST/$TARBALL_NAME" && -f "$STAGE_DIST/$TARBALL_NAME" && -s "$STAGE_DIST/$TARBALL_NAME" ]]; then
    expected_sums="$STAGE_DIST/SHA256SUMS"
    expected_tb="$STAGE_DIST/$TARBALL_NAME"
  elif [[ ! -L "$OUT_DIR/SHA256SUMS" && -f "$OUT_DIR/SHA256SUMS" && -s "$OUT_DIR/SHA256SUMS" \
    && ! -L "$OUT_DIR/$TARBALL_NAME" && -f "$OUT_DIR/$TARBALL_NAME" && -s "$OUT_DIR/$TARBALL_NAME" ]] \
    && grep -Fq "  ${TARBALL_NAME}" "$OUT_DIR/SHA256SUMS"; then
    expected_sums="$OUT_DIR/SHA256SUMS"
    expected_tb="$OUT_DIR/$TARBALL_NAME"
  fi

  local expected_hero="$ROOT/docs/screenshots/omatainer-main.png"
  [[ ! -L "$expected_hero" && -f "$expected_hero" && -s "$expected_hero" ]] \
    || die "local reference hero screenshot missing or symlinked: $expected_hero"

  if [[ -z "$RELEASE_TITLE" ]]; then
    RELEASE_TITLE="$(python3 -I -B "$ROOT/scripts/render-release-notes.py" \
      --tag "$TAG" --changelog "$ROOT/CHANGELOG.md" --drafts-dir "$ROOT/drafts" \
      --output-title "$RUN_TMP/verify-title.txt" --output-body "$RUN_TMP/verify-body.md" \
      && cat -- "$RUN_TMP/verify-title.txt")"
  fi

  local pub_dir="$RUN_TMP/pub-verify"
  mkdir -p -- "$pub_dir"
  local dl_base="https://github.com/${REPO_SLUG}/releases/download/${TAG}"
  local latest_base="https://github.com/${REPO_SLUG}/releases/latest/download"
  local hero_url="https://raw.githubusercontent.com/${REPO_SLUG}/${TAG}/docs/screenshots/omatainer-main.png"

  local ok=0 attempt=1 last_reason=""
  while [[ "$attempt" -le 12 ]]; do
    last_reason=""
    local attempt_ok=1

    # 1. Fast metadata & tag-pinned small assets first (avoid re-downloading multi-MB tarball on retry)
    if ! curl_https_get "${dl_base}/SHA256SUMS" "$pub_dir/SHA256SUMS" 60 "$MAX_METADATA_BYTES" >/dev/null; then
      attempt_ok=0; last_reason="download failed: ${dl_base}/SHA256SUMS"
    elif ! validate_sha256sums_format "$pub_dir/SHA256SUMS" >/dev/null 2>&1; then
      attempt_ok=0; last_reason="downloaded SHA256SUMS failed strict 2-line format validation"
    elif [[ -n "$expected_sums" ]] && ! cmp -s "$expected_sums" "$pub_dir/SHA256SUMS"; then
      attempt_ok=0; last_reason="downloaded SHA256SUMS differs from local SHA256SUMS"
    fi

    if [[ "$attempt_ok" -eq 1 ]]; then
      if ! curl_https_get "${dl_base}/install.sh" "$pub_dir/install.sh" 60 "$MAX_METADATA_BYTES" >/dev/null; then
        attempt_ok=0; last_reason="download failed: ${dl_base}/install.sh"
      elif ! cmp -s "$expected_inst" "$pub_dir/install.sh"; then
        attempt_ok=0; last_reason="downloaded tag install.sh differs from local install.sh"
      fi
    fi

    # 2. Tag-pinned hero screenshot
    if [[ "$attempt_ok" -eq 1 ]]; then
      if ! curl_https_get "$hero_url" "$pub_dir/omatainer-main.png" 60 0 >/dev/null; then
        attempt_ok=0; last_reason="download failed: ${hero_url}"
      elif ! cmp -s "$expected_hero" "$pub_dir/omatainer-main.png"; then
        attempt_ok=0; last_reason="downloaded hero screenshot differs from local file"
      fi
    fi

    # 3. Stable vs prerelease /releases/latest verification (exact un-headered user CDN path)
    if [[ "$attempt_ok" -eq 1 ]]; then
      if [[ "$is_prerelease" -eq 0 ]]; then
        local latest_api=""
        latest_api="$(run_unlocked gh api "repos/${REPO_SLUG}/releases/latest" 2>/dev/null || true)"
        if [[ -z "$latest_api" ]] || ! python3 -I -B -c '
import json, sys
d = json.loads(sys.argv[1])
sys.exit(0 if d.get("tag_name") == sys.argv[2] and d.get("name") == sys.argv[3] and d.get("draft") is False else 1)
' "$latest_api" "$TAG" "$RELEASE_TITLE"; then
          attempt_ok=0; last_reason="GitHub API releases/latest does not match tag=${TAG}, title='${RELEASE_TITLE}', draft=false"
        fi

        if [[ "$attempt_ok" -eq 1 ]]; then
          local latest_eff=""
          latest_eff="$(curl_https_head_effective "https://github.com/${REPO_SLUG}/releases/latest" || true)"
          if [[ "${latest_eff%%[?#]*}" != "https://github.com/${REPO_SLUG}/releases/tag/${TAG}" ]]; then
            attempt_ok=0; last_reason="releases/latest resolved to '${latest_eff}', expected .../releases/tag/${TAG}"
          fi
        fi

        if [[ "$attempt_ok" -eq 1 ]]; then
          if ! curl_https_get "${latest_base}/install.sh" "$pub_dir/latest-install.sh" 60 "$MAX_METADATA_BYTES" >/dev/null; then
            attempt_ok=0; last_reason="download failed: ${latest_base}/install.sh"
          elif ! cmp -s "$expected_inst" "$pub_dir/latest-install.sh"; then
            attempt_ok=0; last_reason="releases/latest/download/install.sh differs from local install.sh"
          fi
        fi

        if [[ "$attempt_ok" -eq 1 ]]; then
          if ! curl_https_get "${latest_base}/SHA256SUMS" "$pub_dir/latest-SHA256SUMS" 60 "$MAX_METADATA_BYTES" >/dev/null; then
            attempt_ok=0; last_reason="download failed: ${latest_base}/SHA256SUMS"
          elif ! cmp -s "$pub_dir/SHA256SUMS" "$pub_dir/latest-SHA256SUMS"; then
            attempt_ok=0; last_reason="releases/latest/download/SHA256SUMS differs from tag SHA256SUMS"
          fi
        fi
      else
        local pre_eff=""
        pre_eff="$(curl_https_head_effective "https://github.com/${REPO_SLUG}/releases/latest" || true)"
        if [[ -z "$pre_eff" ]]; then
          attempt_ok=0; last_reason="failed to probe /releases/latest for prerelease check"
        elif [[ "${pre_eff%%[?#]*}" == "https://github.com/${REPO_SLUG}/releases/tag/${TAG}" ]]; then
          attempt_ok=0; last_reason="prerelease ${TAG} unexpectedly became /releases/latest"
        fi
      fi
    fi

    # 4. Download full release tarball only after all fast metadata/CDN checks pass
    if [[ "$attempt_ok" -eq 1 ]]; then
      if ! curl_https_get "${dl_base}/${TARBALL_NAME}" "$pub_dir/${TARBALL_NAME}" 300 0 >/dev/null; then
        attempt_ok=0; last_reason="download failed: ${dl_base}/${TARBALL_NAME}"
      elif [[ -n "$expected_tb" ]] && ! cmp -s "$expected_tb" "$pub_dir/${TARBALL_NAME}"; then
        attempt_ok=0; last_reason="downloaded tarball differs from local tarball"
      elif ! (cd -- "$pub_dir" && sha256sum -c --strict SHA256SUMS >/dev/null); then
        attempt_ok=0; last_reason="downloaded release assets failed sha256sum -c --strict SHA256SUMS"
      fi
    fi

    if [[ "$attempt_ok" -eq 1 ]]; then
      ok=1
      break
    fi

    warn "public verification attempt ${attempt}/12 pending (${last_reason}); retrying in 5s"
    attempt=$((attempt + 1))
    if [[ "$attempt" -le 12 ]]; then
      sleep 5
    fi
  done

  if [[ "$ok" -ne 1 ]]; then
    die "public release verification failed after 12 attempts (${last_reason}); release ${TAG} remains published — re-run with --verify-published once CDN propagates"
  fi

  # Verify zero GitHub Actions runs exist for this tag (and head commit when known), fail-closed
  local tag_runs_json="" tag_runs=""
  tag_runs_json="$(run_unlocked gh api "repos/${REPO_SLUG}/actions/runs?branch=${TAG}&per_page=10")" \
    || die "failed to query GitHub Actions runs for tag ${TAG}"
  tag_runs="$(python3 -I -B -c '
import json, sys
tag = sys.argv[1]
data = json.loads(sys.argv[2])
runs = [str(r.get("id")) for r in data.get("workflow_runs", []) if r.get("head_branch") == tag]
print(" ".join(runs))
' "$TAG" "$tag_runs_json")" || die "failed to parse GitHub Actions runs JSON for tag ${TAG}"
  if [[ -n "$tag_runs" ]]; then
    die "unexpected GitHub Actions runs detected for tag ${TAG}: ${tag_runs}"
  fi
  if [[ -n "$EXPECTED_COMMIT_SHA" ]]; then
    local sha_runs_json="" sha_runs=""
    sha_runs_json="$(run_unlocked gh api "repos/${REPO_SLUG}/actions/runs?head_sha=${EXPECTED_COMMIT_SHA}&per_page=20")" \
      || die "failed to query GitHub Actions runs for commit ${EXPECTED_COMMIT_SHA}"
    sha_runs="$(python3 -I -B -c '
import json, sys
sha = sys.argv[1]
data = json.loads(sys.argv[2])
runs = [str(r.get("id")) for r in data.get("workflow_runs", []) if r.get("head_sha") == sha]
print(" ".join(runs))
' "$EXPECTED_COMMIT_SHA" "$sha_runs_json")" || die "failed to parse GitHub Actions runs JSON for commit ${EXPECTED_COMMIT_SHA}"
    if [[ -n "$sha_runs" ]]; then
      die "unexpected GitHub Actions runs detected for commit ${EXPECTED_COMMIT_SHA}: ${sha_runs}"
    fi
  fi

  # Live sandboxed E2E install using the publicly downloaded install.sh (with bounded retry for edge consistency)
  info "running live sandboxed E2E install from downloaded public install.sh"
  local live_bin="$pub_dir/curl-stripped-bin"
  mkdir -p -- "$live_bin"
  make_allowlist_bin_dir "$live_bin" \
    bash sh uname dirname basename pwd id getent grep awk sed tr cut head tail wc cat \
    mktemp mkdir cp chmod mv rm rmdir stat readlink find tar gzip sha256sum cmp curl sleep

  local live_script="$pub_dir/install.sh"
  local -a live_args=(--bin-only)
  if [[ "$is_prerelease" -eq 0 ]]; then
    live_script="$pub_dir/latest-install.sh"
  else
    live_args=(--version "$TAG" --bin-only)
  fi

  local live_ok=0 live_attempt=1
  while [[ "$live_attempt" -le 3 ]]; do
    local live_home="$pub_dir/live-home-${live_attempt}"
    local live_tmp="$pub_dir/live-tmp-${live_attempt}"
    rm -rf -- "$live_home" "$live_tmp"
    mkdir -p -- "$live_home" "$live_tmp"

    if run_unlocked env -u OMATAINER_VERSION HOME="$live_home" XDG_CONFIG_HOME="$live_home/.config" XDG_DATA_HOME="$live_home/.local/share" \
      HYPRLAND_INSTANCE_SIGNATURE="" TMPDIR="$live_tmp" PATH="$live_bin" \
      bash "$live_script" "${live_args[@]}" --dry-run >/dev/null \
      && [[ -z "$(ls -A "$live_home" 2>/dev/null || true)" ]] \
      && [[ -z "$(ls -A "$live_tmp" 2>/dev/null || true)" ]] \
      && run_unlocked env -u OMATAINER_VERSION HOME="$live_home" XDG_CONFIG_HOME="$live_home/.config" XDG_DATA_HOME="$live_home/.local/share" \
      HYPRLAND_INSTANCE_SIGNATURE="" TMPDIR="$live_tmp" PATH="$live_bin" \
      bash "$live_script" "${live_args[@]}" >/dev/null \
      && [[ "$("$live_home/.local/bin/omatainer" --version)" == "omatainer ${VERSION}" ]] \
      && "$live_home/.local/bin/omatainer" --help >/dev/null; then
      assert_sandbox_clean "$live_home" "$live_tmp"
      live_ok=1
      break
    fi

    warn "live public install.sh E2E attempt ${live_attempt}/3 failed; retrying in 5s"
    live_attempt=$((live_attempt + 1))
    if [[ "$live_attempt" -le 3 ]]; then
      sleep 5
    fi
  done
  [[ "$live_ok" -eq 1 ]] || die "live public install.sh sandboxed E2E failed after 3 attempts"

  cp -P -- "$pub_dir/SHA256SUMS" "$RUN_TMP/verified-public-SHA256SUMS"
  PUBLIC_VERIFY_STATUS="pass"
  log_line "PUBLIC_VERIFY: pass tag=${TAG} url=https://github.com/${REPO_SLUG}/releases/tag/${TAG}"
  if [[ "$DO_PUBLISH" -eq 1 ]]; then
    write_manifest_json "1"
  fi
}

print_final_summary() {
  echo ""
  if [[ "$DO_VERIFY_PUBLISHED" -eq 1 ]]; then
    info "public verification complete for ${TAG} (PASS)"
    echo "    Release URL:   https://github.com/${REPO_SLUG}/releases/tag/${TAG}"
    if [[ "$TAG" != *-* ]]; then
      echo "    Installer URL: https://github.com/${REPO_SLUG}/releases/latest/download/install.sh"
    else
      echo "    Installer URL: https://github.com/${REPO_SLUG}/releases/download/${TAG}/install.sh"
    fi
    echo "    Log file:      ${LOG_FILE}"
    if [[ -f "$RUN_TMP/verified-public-SHA256SUMS" ]]; then
      echo "    SHA256SUMS:"
      sed 's/^/      /' "$RUN_TMP/verified-public-SHA256SUMS"
      log_line "VERIFIED_SHA256SUMS: $(tr '\n' '; ' < "$RUN_TMP/verified-public-SHA256SUMS")"
    fi
    return 0
  fi

  local sums_flat=""
  sums_flat="$(tr '\n' '; ' < "$OUT_DIR/SHA256SUMS")"
  log_line "SUMMARY: commit=${EXPECTED_COMMIT_SHA} tag=${TAG} tag_obj=${TAG_OBJECT_SHA:-none} url=${RELEASE_URL:-none} sums=${sums_flat}"

  if [[ "$DO_PUBLISH" -eq 1 ]]; then
    info "published GitHub Release ${TAG} (PASS)"
    echo "    Commit SHA:    ${EXPECTED_COMMIT_SHA}"
    echo "    Tag Object:    ${TAG_OBJECT_SHA}"
    echo "    Release URL:   ${RELEASE_URL}"
    if [[ "$TAG" != *-* ]]; then
      echo "    Installer URL: https://github.com/${REPO_SLUG}/releases/latest/download/install.sh"
    fi
    echo "    Artifacts dir: ${OUT_DIR}"
    echo "    Log file:      ${LOG_FILE}"
    echo "    SHA256SUMS:"
    sed 's/^/      /' "$OUT_DIR/SHA256SUMS"
  else
    info "local release build and verification complete for ${TAG} (no git/GitHub changes made)"
    echo "    Release title: ${RELEASE_TITLE}"
    echo "    Artifacts dir: ${OUT_DIR}"
    echo "      - ${OUT_DIR}/${TARBALL_NAME}"
    echo "      - ${OUT_DIR}/install.sh"
    echo "      - ${OUT_DIR}/SHA256SUMS"
    echo "      - ${OUT_DIR}/THIRD_PARTY_LICENSES.txt"
    echo "      - ${OUT_DIR}/release-notes.md"
    echo "      - ${OUT_DIR}/release-title.txt"
    echo "      - ${OUT_DIR}/release-manifest.json"
    echo "    Log file:      ${LOG_FILE}"
    echo "    SHA256SUMS:"
    sed 's/^/      /' "$OUT_DIR/SHA256SUMS"
    echo "    Next step:     Review ${OUT_DIR}/release-notes.md, then run:"
    echo "                   bash scripts/release-local.sh --tag ${TAG} --publish"
  fi
}

main() {
  init_color_env
  parse_args "$@"
  validate_paths_and_env

  if [[ "$DO_VERIFY_PUBLISHED" -eq 1 ]]; then
    run_unlocked gh auth status >/dev/null 2>&1 \
      || die "gh CLI is not authenticated; run 'gh auth login' before --verify-published"
    verify_public_release
    print_final_summary
    return 0
  fi

  if [[ "$DO_PUBLISH" -eq 1 ]]; then
    preflight_publish
  else
    EXPECTED_COMMIT_SHA="$(git -C "$ROOT" rev-parse HEAD)"
    if [[ -n "$(git -C "$ROOT" status --porcelain=v1 --untracked-files=all)" ]]; then
      warn "working tree has uncommitted changes; outputs in ${OUT_DIR} are local test artifacts only"
    fi
  fi

  detect_container_runtime

  run_local_checks
  build_in_container
  verify_elf_and_cli
  package_and_render_release
  verify_sandbox_installs
  stage_outputs

  if [[ "$DO_PUBLISH" -eq 1 ]]; then
    publish_github_release
    verify_public_release
  fi

  print_final_summary
}

main "$@"
