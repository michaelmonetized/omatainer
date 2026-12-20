#!/usr/bin/env bash
# Deterministically package an omatainer release tarball.
# Shared by .github/workflows/release.yml and scripts/test-install.sh.
set -euo pipefail

SCRIPT_SOURCE="${BASH_SOURCE[0]}"
[[ -f "$SCRIPT_SOURCE" && ! -L "$SCRIPT_SOURCE" ]] || {
  echo "error: missing or symlinked script path: $SCRIPT_SOURCE" >&2
  exit 1
}
ROOT="$(CDPATH='' cd -- "$(dirname -- "$SCRIPT_SOURCE")/.." && pwd -P)"
THIRD_PARTY_LICENSES=""

usage() {
  cat <<'EOF'
Usage: scripts/package-release.sh [--third-party-licenses <path>] <tag> <target> <binary-path> <out-dir>

Packages a reproducible, single-root release archive:
  <out-dir>/omatainer-<tag>-<target>.tar.gz
EOF
}

die() {
  echo "error: $*" >&2
  exit 1
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --third-party-licenses)
      [[ $# -ge 2 && -n "$2" ]] || die "--third-party-licenses requires a path"
      THIRD_PARTY_LICENSES="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --)
      shift
      break
      ;;
    -*)
      die "unknown option '$1'"
      ;;
    *)
      break
      ;;
  esac
done

[[ $# -eq 4 ]] || die "expected 4 positional arguments: <tag> <target> <binary-path> <out-dir>"

TAG="$1"
TARGET="$2"
BINARY_PATH="$3"
OUT_DIR="$4"

SEMVER_RE='^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-[0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*)?$'
TARGET_RE='^[a-z0-9_]+-[a-z0-9_]+-[a-z0-9_]+(-[a-z0-9_]+)?$'

if ! LC_ALL=C bash -c '[[ "$1" =~ $2 ]]' _ "$TAG" "$SEMVER_RE"; then
  die "invalid release tag '$TAG' (expected SemVer like v0.1.2)"
fi
if ! LC_ALL=C bash -c '[[ "$1" =~ $2 ]]' _ "$TARGET" "$TARGET_RE"; then
  die "invalid target triple '$TARGET'"
fi

[[ ! -L "$BINARY_PATH" && -f "$BINARY_PATH" && -r "$BINARY_PATH" && -s "$BINARY_PATH" ]] \
  || die "binary path must be a non-empty regular non-symlink file: $BINARY_PATH"

if [[ -n "$THIRD_PARTY_LICENSES" ]]; then
  [[ ! -L "$THIRD_PARTY_LICENSES" && -f "$THIRD_PARTY_LICENSES" && -r "$THIRD_PARTY_LICENSES" && -s "$THIRD_PARTY_LICENSES" ]] \
    || die "third-party licenses file must be a non-empty regular non-symlink file: $THIRD_PARTY_LICENSES"
fi

[[ -n "$OUT_DIR" ]] || die "out-dir must not be empty"
while [[ "$OUT_DIR" != "/" && "$OUT_DIR" == */ ]]; do
  OUT_DIR="${OUT_DIR%/}"
done
[[ "$OUT_DIR" != "/" ]] || die "refusing root directory as out-dir"
[[ ! -L "$OUT_DIR" ]] || die "out-dir must not be a symlink: $OUT_DIR"
if [[ -e "$OUT_DIR" && ! -d "$OUT_DIR" ]]; then
  die "out-dir exists and is not a directory: $OUT_DIR"
fi

ARCHIVE_STEM="omatainer-${TAG}-${TARGET}"
TARBALL_NAME="${ARCHIVE_STEM}.tar.gz"
WORK_DIR=""
OUT_TMP=""
CLEANUP_DONE=0

cleanup() {
  local rc=$?
  if (( CLEANUP_DONE == 1 )); then
    return "$rc"
  fi
  CLEANUP_DONE=1
  set +e
  if [[ -n "$OUT_TMP" && "$OUT_TMP" != "/" && ! -L "$OUT_TMP" && -f "$OUT_TMP" ]]; then
    rm -f -- "$OUT_TMP"
  fi
  if [[ -n "$WORK_DIR" && "$WORK_DIR" != "/" && ! -L "$WORK_DIR" && -d "$WORK_DIR" ]]; then
    find "$WORK_DIR" -type d ! -perm -u+rwx -exec chmod u+rwx -- {} \; 2>/dev/null || true
    rm -rf -- "$WORK_DIR"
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

pkg_tmp_base="${TMPDIR:-/tmp}"
while [[ "$pkg_tmp_base" != "/" && "$pkg_tmp_base" == */ ]]; do
  pkg_tmp_base="${pkg_tmp_base%/}"
done
[[ -d "$pkg_tmp_base" && ! -L "$pkg_tmp_base" ]] || die "TMPDIR must be an existing non-symlink directory: $pkg_tmp_base"

old_umask="$(umask)"
umask 077
WORK_DIR="$(mktemp -d "$pkg_tmp_base/omatainer-pkg.XXXXXX")"
umask "$old_umask"

STAGE="$WORK_DIR/$ARCHIVE_STEM"
mkdir -p "$STAGE/scripts" "$STAGE/contrib" "$STAGE/plugin"

copy_checked() {
  local src="$1"
  local dst="$2"
  local mode="$3"
  [[ ! -L "$src" && -f "$src" && -r "$src" && -s "$src" ]] || die "required asset missing or symlinked: $src"
  cp -P -- "$src" "$dst"
  chmod "$mode" "$dst"
}

copy_checked "$BINARY_PATH" "$STAGE/omatainer" 0755
copy_checked "$ROOT/install.sh" "$STAGE/install.sh" 0755
copy_checked "$ROOT/scripts/install-omarchy.sh" "$STAGE/scripts/install-omarchy.sh" 0755
copy_checked "$ROOT/scripts/patch-omarchy-configs.py" "$STAGE/scripts/patch-omarchy-configs.py" 0755

for f in omatainer.lua org.omarchy.omatainer.desktop org.omarchy.omatainer.svg; do
  copy_checked "$ROOT/contrib/$f" "$STAGE/contrib/$f" 0644
done

for f in manifest.json BarWidget.qml Service.qml; do
  copy_checked "$ROOT/plugin/$f" "$STAGE/plugin/$f" 0644
done

for doc in README.md CHANGELOG.md LICENSE; do
  if [[ -e "$ROOT/$doc" || -L "$ROOT/$doc" ]]; then
    copy_checked "$ROOT/$doc" "$STAGE/$doc" 0644
  elif [[ "$doc" == "LICENSE" ]]; then
    die "required LICENSE file missing at $ROOT/LICENSE"
  fi
done

cmp -s "$ROOT/LICENSE" "$STAGE/LICENSE" || die "staged LICENSE does not match repository LICENSE"

if [[ -n "$THIRD_PARTY_LICENSES" ]]; then
  copy_checked "$THIRD_PARTY_LICENSES" "$STAGE/THIRD_PARTY_LICENSES.txt" 0644
fi

# Normalize directory permissions for deterministic archive headers.
chmod 0755 "$STAGE" "$STAGE/scripts" "$STAGE/contrib" "$STAGE/plugin"

if [[ -z "${SOURCE_DATE_EPOCH:-}" ]]; then
  if command -v git >/dev/null 2>&1 \
    && git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1 \
    && git -C "$ROOT" rev-parse --verify HEAD >/dev/null 2>&1; then
    SOURCE_DATE_EPOCH="$(git -C "$ROOT" show -s --format=%ct HEAD)"
  else
    SOURCE_DATE_EPOCH=0
  fi
fi
if ! LC_ALL=C bash -c '[[ "$1" =~ ^[0-9]+$ ]]' _ "$SOURCE_DATE_EPOCH"; then
  die "SOURCE_DATE_EPOCH must be a non-negative integer (got '$SOURCE_DATE_EPOCH')"
fi

mkdir -p -- "$OUT_DIR"
[[ -d "$OUT_DIR" && ! -L "$OUT_DIR" ]] || die "out-dir is not a regular directory: $OUT_DIR"
if [[ -L "$OUT_DIR/$TARBALL_NAME" || ( -e "$OUT_DIR/$TARBALL_NAME" && ! -f "$OUT_DIR/$TARBALL_NAME" ) ]]; then
  die "refusing to overwrite symlink or non-regular destination: $OUT_DIR/$TARBALL_NAME"
fi

TMP_TAR="$WORK_DIR/$TARBALL_NAME"
LC_ALL=C tar \
  --sort=name \
  --owner=0 \
  --group=0 \
  --numeric-owner \
  --mtime="@${SOURCE_DATE_EPOCH}" \
  -C "$WORK_DIR" \
  -cf - "$ARCHIVE_STEM" | gzip -9n > "$TMP_TAR"

# Verify archive integrity before moving into out-dir: only regular files and dirs.
tar_listing="$(LC_ALL=C tar -tvzf "$TMP_TAR")" || die "failed to inspect packaged archive: $TMP_TAR"
[[ -n "$tar_listing" ]] || die "packaged archive listing is empty: $TMP_TAR"
bad_modes="$(awk '$1 !~ /^[-d][r-][w-][x-][r-][w-][x-][r-][w-][x-]$/ { print; exit }' <<< "$tar_listing")"
if [[ -n "$bad_modes" ]]; then
  die "packaged archive contained disallowed entry mode: $bad_modes"
fi

old_umask="$(umask)"
umask 077
OUT_TMP="$(mktemp "$OUT_DIR/.omatainer-pkg.tmp.XXXXXX")"
umask "$old_umask"
cp -P -- "$TMP_TAR" "$OUT_TMP"
chmod 0644 "$OUT_TMP"
mv -f -- "$OUT_TMP" "$OUT_DIR/$TARBALL_NAME"
OUT_TMP=""
printf '%s\n' "$OUT_DIR/$TARBALL_NAME"
