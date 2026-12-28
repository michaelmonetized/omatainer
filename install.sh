#!/usr/bin/env bash
if [ -z "${BASH_VERSION:-}" ]; then
  printf 'error: install.sh requires bash (run: bash install.sh, not sh install.sh)\n' >&2
  exit 1
fi
set -euo pipefail

# Prebuilt Linux x86_64 installer for Omatainer (no Rust toolchain required).
# Downloads the release archive and SHA256SUMS over HTTPS, verifies the SHA-256
# digest and archive contents, and delegates transactional installation to the
# bundled scripts/install-omarchy.sh.

REPO_BASE="https://github.com/michaelmonetized/omatainer/releases"
TARGET_TRIPLE="x86_64-unknown-linux-gnu"
SEMVER_RE='^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-[0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*)?$'
MAX_SHA256SUMS_BYTES=65536
MAX_TAR_ENTRIES=200

WORK_DIR=""
CHILD_PID=""
CLEANUP_DONE=0

usage() {
  cat <<'EOF'
Usage: install.sh [OPTIONS]

Install Omatainer on 64-bit Intel/AMD Linux (x86_64) using a prebuilt GitHub
Release archive verified with SHA-256 — no Rust toolchain required.

Auto-detects Omarchy (full desktop, Quickshell bar widget, Hyprland rules) or
standalone Linux (binary, desktop launcher, icon).

Common options:
  --bin-only           Install binary, desktop launcher, icon, and config dir only
  --dry-run            Show planned actions without modifying any files
  -h, --help           Show this help message

Advanced options:
  --version <tag>      Install a specific release tag (e.g. v0.1.2; or set OMATAINER_VERSION)
  --from-dir <dir>     Install offline from a local directory containing SHA256SUMS + tarball
  --from-source        Build and install from a local git checkout using Cargo

Examples:
  bash install.sh                  # Auto-detect Omarchy or standalone Linux
  bash install.sh --bin-only       # Standalone Linux (Ubuntu, Debian, Fedora, Arch, etc.)
EOF
}

die() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

info() {
  printf '==> %s\n' "$*"
}

cleanup() {
  local rc=$?
  if (( CLEANUP_DONE == 1 )); then
    return "$rc"
  fi
  CLEANUP_DONE=1
  trap '' INT TERM HUP
  set +e
  if [[ -n "$WORK_DIR" && "$WORK_DIR" != "/" && ! -L "$WORK_DIR" && -d "$WORK_DIR" ]]; then
    chmod -R u+rwx -- "$WORK_DIR" 2>/dev/null || true
    rm -rf -- "$WORK_DIR" || true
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

trap cleanup EXIT
trap 'on_signal 130' INT
trap 'on_signal 143' TERM
trap 'on_signal 129' HUP

make_work_dir() {
  if [[ -n "$WORK_DIR" && -d "$WORK_DIR" ]]; then
    return 0
  fi
  local old_umask
  old_umask="$(umask)"
  umask 077
  WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/omatainer-install.XXXXXX")" || die "failed to create temporary directory"
  umask "$old_umask"
}

validate_semver_tag() {
  local tag="$1"
  LC_ALL=C bash -c '[[ "$1" =~ $2 ]]' _ "$tag" "$SEMVER_RE"
}

sanitize_err_file() {
  local file="$1"
  LC_ALL=C tr '\r\n' '  ' < "$file" 2>/dev/null \
    | LC_ALL=C tr -d '[:cntrl:]' \
    | LC_ALL=C awk '{ gsub(/[[:space:]]+/, " "); sub(/^ /, ""); sub(/ $/, ""); print }' \
    || true
}

sanitize_last_hdr_line() {
  local file="$1"
  LC_ALL=C awk '{ gsub(/\r/, ""); gsub(/[[:cntrl:]]/, ""); sub(/^[[:space:]]+/, ""); sub(/[[:space:]]+$/, ""); if (length($0) > 0) line=$0 } END { print line }' < "$file" 2>/dev/null || true
}

check_platform() {
  local os arch
  os="$(uname -s)"
  arch="$(uname -m)"
  if [[ "$os" != "Linux" ]]; then
    die "detected OS '$os'; Omatainer is Linux-only (prebuilt binaries target Linux x86_64). No files were changed."
  fi
  if [[ "$arch" != "x86_64" ]]; then
    die "detected Linux architecture '$arch'; prebuilt binaries target 64-bit Intel/AMD (x86_64). No files were changed. Build from source instead: git clone https://github.com/michaelmonetized/omatainer.git && cd omatainer && ./scripts/install-omarchy.sh"
  fi
}

detect_downloader() {
  local curl_path=""
  curl_path="$(command -v curl 2>/dev/null || true)"
  if [[ -n "$curl_path" && "$curl_path" != /snap/* ]]; then
    printf 'curl'
  elif command -v wget >/dev/null 2>&1; then
    printf 'wget'
  elif [[ -n "$curl_path" ]]; then
    printf 'curl-snap'
  else
    die "neither 'curl' nor 'wget' was found. Install curl or wget, or download the release tarball manually from https://github.com/michaelmonetized/omatainer/releases/latest. No files were changed."
  fi
}

detect_hasher() {
  if command -v sha256sum >/dev/null 2>&1; then
    printf 'sha256sum'
  elif command -v shasum >/dev/null 2>&1; then
    printf 'shasum'
  else
    die "neither 'sha256sum' nor 'shasum' was found; refusing to install without SHA-256 verification. No files were changed."
  fi
}

compute_sha256() {
  local file="$1"
  local hasher="$2"
  local out=""
  if [[ "$hasher" == "sha256sum" ]]; then
    out="$(sha256sum < "$file")" || die "sha256sum failed on $file. No files were changed."
  else
    out="$(shasum -a 256 < "$file")" || die "shasum -a 256 failed on $file. No files were changed."
  fi
  local digest="${out%%[[:space:]]*}"
  digest="$(printf '%s' "$digest" | LC_ALL=C tr '[:upper:]' '[:lower:]')"
  if ! LC_ALL=C bash -c '[[ "$1" =~ ^[0-9a-f]{64}$ ]]' _ "$digest"; then
    die "checksum tool returned unexpected digest format '$digest'. No files were changed."
  fi
  printf '%s' "$digest"
}

resolve_https_redirect_url() {
  local base_url="$1"
  local loc="$2"
  loc="${loc%$'\r'}"
  if [[ "$loc" == //* ]]; then
    loc="https:${loc}"
  elif [[ "$loc" == /* ]]; then
    # Resolve absolute-path redirect against current https://host[:port] origin.
    local origin="${base_url#https://}"
    origin="https://${origin%%/*}"
    loc="${origin}${loc}"
  fi
  if ! LC_ALL=C bash -c '[[ "$1" =~ ^https://[^[:space:][:cntrl:]]+$ ]]' _ "$loc"; then
    die "refused insecure or malformed redirect location '$loc' while downloading over HTTPS. No files were changed."
  fi
  printf '%s' "$loc"
}

wget_fetch_https() {
  local url="$1"
  local dest="$2"
  local max_bytes="${3:-0}"
  local hop=0
  local cur_url="$url"
  local hdr_file="$WORK_DIR/wget.headers"

  while [[ "$hop" -lt 10 ]]; do
    if ! LC_ALL=C bash -c '[[ "$1" =~ ^https://[^[:space:][:cntrl:]]+$ ]]' _ "$cur_url"; then
      die "refused non-HTTPS URL '$cur_url'. No files were changed."
    fi
    rm -f -- "$dest" "$hdr_file"
    local rc=0
    LC_ALL=C wget \
      --max-redirect=0 \
      --secure-protocol=TLSv1_2 \
      --timeout=30 \
      --tries=2 \
      -q -S \
      -O "$dest" \
      -- "$cur_url" < /dev/null 2>"$hdr_file" &
    CHILD_PID=$!
    wait "$CHILD_PID" || rc=$?
    CHILD_PID=""

    local status=""
    status="$(LC_ALL=C awk '/^[[:space:]]*HTTP\/[0-9.]+[[:space:]]+[0-9][0-9][0-9]([[:space:]]|$)/ { s=$2 } END { print s }' < "$hdr_file" 2>/dev/null || true)"

    if [[ "$rc" -eq 0 && ( -z "$status" || "$status" == "200" ) ]]; then
      [[ -s "$dest" ]] || die "downloaded empty response from $cur_url. No files were changed."
      if [[ "$max_bytes" -gt 0 ]]; then
        local sz
        sz="$(wc -c < "$dest" | tr -d '[:space:]')"
        [[ "$sz" -le "$max_bytes" ]] || die "downloaded metadata exceeded size limit ($sz > $max_bytes bytes). No files were changed."
      fi
      rm -f -- "$hdr_file"
      return 0
    fi

    case "$status" in
      301|302|303|307|308)
        local raw_loc=""
        raw_loc="$(LC_ALL=C awk '/^[[:space:]]*[Ll][Oo][Cc][Aa][Tt][Ii][Oo][Nn]:[[:space:]]*/ { sub(/^[[:space:]]*[Ll][Oo][Cc][Aa][Tt][Ii][Oo][Nn]:[[:space:]]*/, ""); sub(/[[:space:]\r]+$/, ""); loc=$0 } END { print loc }' < "$hdr_file")"
        [[ -n "$raw_loc" ]] || die "HTTPS redirect ($status) from $cur_url had no Location header. No files were changed."
        cur_url="$(resolve_https_redirect_url "$cur_url" "$raw_loc")"
        hop=$((hop + 1))
        continue
        ;;
      *)
        local err_line=""
        err_line="$(sanitize_last_hdr_line "$hdr_file")"
        rm -f -- "$dest" "$hdr_file"
        die "download failed for $cur_url (wget exit $rc${status:+, HTTP $status}${err_line:+: $err_line}). No files were changed."
        ;;
    esac
  done

  rm -f -- "$dest" "$hdr_file"
  die "too many HTTPS redirects while fetching $url. No files were changed."
}

wget_resolve_latest_tag() {
  local _out_var="$1"
  local _cur_url="${REPO_BASE}/latest"
  local _hdr_file="$WORK_DIR/wget.latest.headers"
  local _hop=0

  while [[ "$_hop" -lt 10 ]]; do
    rm -f -- "$_hdr_file"
    local _rc=0
    LC_ALL=C wget \
      --spider \
      --max-redirect=0 \
      --secure-protocol=TLSv1_2 \
      --timeout=30 \
      --tries=2 \
      -q -S \
      -- "$_cur_url" < /dev/null 2>"$_hdr_file" &
    CHILD_PID=$!
    wait "$CHILD_PID" || _rc=$?
    CHILD_PID=""

    local _status=""
    _status="$(LC_ALL=C awk '/^[[:space:]]*HTTP\/[0-9.]+[[:space:]]+[0-9][0-9][0-9]([[:space:]]|$)/ { s=$2 } END { print s }' < "$_hdr_file" 2>/dev/null || true)"

    case "$_status" in
      301|302|303|307|308)
        local _raw_loc=""
        _raw_loc="$(LC_ALL=C awk '/^[[:space:]]*[Ll][Oo][Cc][Aa][Tt][Ii][Oo][Nn]:[[:space:]]*/ { sub(/^[[:space:]]*[Ll][Oo][Cc][Aa][Tt][Ii][Oo][Nn]:[[:space:]]*/, ""); sub(/[[:space:]\r]+$/, ""); loc=$0 } END { print loc }' < "$_hdr_file")"
        [[ -n "$_raw_loc" ]] || die "failed to resolve latest release redirect (missing Location header). No files were changed."
        _cur_url="$(resolve_https_redirect_url "$_cur_url" "$_raw_loc")"
        if [[ "$_cur_url" == */releases/tag/* ]]; then
          rm -f -- "$_hdr_file"
          printf -v "$_out_var" '%s' "${_cur_url##*/releases/tag/}"
          return 0
        fi
        _hop=$((_hop + 1))
        ;;
      *)
        local _err_line=""
        _err_line="$(sanitize_last_hdr_line "$_hdr_file")"
        rm -f -- "$_hdr_file"
        die "could not resolve latest release tag from ${REPO_BASE}/latest (wget exit $_rc${_status:+, HTTP $_status}${_err_line:+: $_err_line}). Pass --version v0.1.2 or check your connection. No files were changed."
        ;;
    esac
  done

  rm -f -- "$_hdr_file"
  die "too many redirects resolving ${REPO_BASE}/latest. No files were changed."
}

fetch_https_file() {
  local downloader="$1"
  local url="$2"
  local dest="$3"
  local max_bytes="${4:-0}"

  if [[ "$downloader" == "curl" || "$downloader" == "curl-snap" ]]; then
    local -a extra=()
    if [[ "$max_bytes" -gt 0 ]]; then
      extra=(--max-filesize "$max_bytes")
    fi
    local err_file="$WORK_DIR/curl.err"
    rm -f -- "$dest" "$err_file"

    if [[ "$downloader" == "curl-snap" ]]; then
      # Snap-confined curl cannot open host /tmp paths via -o; write via host-opened stdout.
      local attempt=1
      local ok=0
      while [[ "$attempt" -le 3 ]]; do
        rm -f -- "$dest" "$err_file"
        local snap_rc=0
        curl \
          --proto '=https' \
          --proto-redir '=https' \
          --tlsv1.2 \
          -fsSL \
          --max-redirs 10 \
          --connect-timeout 15 \
          --max-time 300 \
          --speed-limit 10240 \
          --speed-time 30 \
          "${extra[@]}" \
          -- "$url" < /dev/null > "$dest" 2>"$err_file" &
        CHILD_PID=$!
        wait "$CHILD_PID" || snap_rc=$?
        CHILD_PID=""
        if [[ "$snap_rc" -eq 0 ]]; then
          ok=1
          break
        fi
        attempt=$((attempt + 1))
        if [[ "$attempt" -le 3 ]]; then
          sleep 2 < /dev/null &
          CHILD_PID=$!
          wait "$CHILD_PID" || true
          CHILD_PID=""
        fi
      done
      if [[ "$ok" -ne 1 ]]; then
        local err_msg=""
        err_msg="$(sanitize_err_file "$err_file")"
        rm -f -- "$dest" "$err_file"
        die "failed to download $url (${err_msg:-curl error}). Check your network or pass --version <tag>. No files were changed."
      fi
    else
      local dl_rc=0
      curl \
        --proto '=https' \
        --proto-redir '=https' \
        --tlsv1.2 \
        -fsSL \
        --max-redirs 10 \
        --connect-timeout 15 \
        --max-time 300 \
        --speed-limit 10240 \
        --speed-time 30 \
        --retry 3 \
        --retry-delay 2 \
        --retry-connrefused \
        "${extra[@]}" \
        -o "$dest" \
        -- "$url" < /dev/null 2>"$err_file" &
      CHILD_PID=$!
      wait "$CHILD_PID" || dl_rc=$?
      CHILD_PID=""
      if [[ "$dl_rc" -ne 0 ]]; then
        local err_msg=""
        err_msg="$(sanitize_err_file "$err_file")"
        rm -f -- "$dest" "$err_file"
        die "failed to download $url (${err_msg:-curl error}). Check your network or pass --version <tag>. No files were changed."
      fi
    fi

    rm -f -- "$err_file"
    [[ -s "$dest" ]] || die "downloaded empty file from $url. No files were changed."
    if [[ "$max_bytes" -gt 0 ]]; then
      local sz
      sz="$(wc -c < "$dest" | tr -d '[:space:]')"
      [[ "$sz" -le "$max_bytes" ]] || die "downloaded metadata exceeded size limit ($sz > $max_bytes bytes). No files were changed."
    fi
  else
    wget_fetch_https "$url" "$dest" "$max_bytes"
  fi
}

resolve_latest_tag() {
  local _downloader="$1"
  local _out_var="$2"
  local _tag=""
  if [[ "$_downloader" == "curl" || "$_downloader" == "curl-snap" ]]; then
    local _err_file="$WORK_DIR/curl.latest.err"
    local _url_file="$WORK_DIR/curl.latest.url"
    local _eff_url=""
    local _rc=0
    rm -f -- "$_url_file" "$_err_file"
    curl \
      --proto '=https' \
      --proto-redir '=https' \
      --tlsv1.2 \
      -fsSLI \
      --max-redirs 10 \
      --connect-timeout 15 \
      --max-time 30 \
      --retry 3 \
      --retry-delay 2 \
      --retry-connrefused \
      -o /dev/null \
      -w '%{url_effective}' \
      -- "${REPO_BASE}/latest" < /dev/null > "$_url_file" 2>"$_err_file" &
    CHILD_PID=$!
    wait "$CHILD_PID" || _rc=$?
    CHILD_PID=""
    if [[ "$_rc" -ne 0 ]]; then
      local _err_msg=""
      _err_msg="$(sanitize_err_file "$_err_file")"
      rm -f -- "$_url_file" "$_err_file"
      die "failed to resolve latest GitHub release (${_err_msg:-curl error}). Pass --version v0.1.2 or check your network. No files were changed."
    fi
    _eff_url="$(<"$_url_file")"
    rm -f -- "$_url_file" "$_err_file"
    if [[ "$_eff_url" != */releases/tag/* ]]; then
      die "unexpected latest release redirect URL '$_eff_url' (no published release found?). No files were changed."
    fi
    _tag="${_eff_url##*/releases/tag/}"
    _tag="${_tag%%[?#]*}"
  else
    wget_resolve_latest_tag _tag
    _tag="${_tag%%[?#]*}"
  fi

  validate_semver_tag "$_tag" || die "resolved latest release tag '$_tag' is not a valid SemVer tag. No files were changed."
  printf -v "$_out_var" '%s' "$_tag"
}

parse_sha256sums() {
  local sums_file="$1"
  local expected_tag="$2" # empty in --from-dir auto-detect mode

  [[ ! -L "$sums_file" && -f "$sums_file" && -r "$sums_file" && -s "$sums_file" ]] \
    || die "SHA256SUMS file missing or unreadable: $sums_file. No files were changed."

  local sz
  sz="$(wc -c < "$sums_file" | tr -d '[:space:]')"
  [[ "$sz" -le "$MAX_SHA256SUMS_BYTES" ]] \
    || die "SHA256SUMS exceeds maximum allowed size ($sz > $MAX_SHA256SUMS_BYTES bytes). No files were changed."

  local expected_tarball=""
  if [[ -n "$expected_tag" ]]; then
    expected_tarball="omatainer-${expected_tag}-${TARGET_TRIPLE}.tar.gz"
  fi

  # Portable across gawk, mawk 1.3.4 (Ubuntu 22.04/Debian 12), nawk, and BusyBox awk.
  local parsed=""
  parsed="$(LC_ALL=C awk -v expected="$expected_tarball" -v target="$TARGET_TRIPLE" '
    BEGIN { matches = 0; bad = 0 }
    {
      line = $0
      sub(/\r$/, "", line)
      if (line == "") next
      if (length(line) < 67) { bad = 1; exit 2 }
      raw_hash = substr(line, 1, 64)
      sep = substr(line, 65, 2)
      fname = substr(line, 67)
      if (raw_hash !~ /^[0-9a-fA-F]+$/ || (sep != "  " && sep != " *") || fname ~ /[[:space:][:cntrl:]]/) {
        bad = 1
        exit 2
      }
      hash = tolower(raw_hash)
      if (expected != "") {
        if (fname == expected) {
          matches++
          out_hash = hash
          out_fname = fname
        }
      } else {
        suffix = "-" target ".tar.gz"
        if (index(fname, "omatainer-v") == 1 && length(fname) > length("omatainer-") + length(suffix) && substr(fname, length(fname) - length(suffix) + 1) == suffix) {
          matches++
          out_hash = hash
          out_fname = fname
        }
      }
    }
    END {
      if (bad) exit 2
      if (matches == 0) exit 3
      if (matches > 1) exit 4
      printf "%s\t%s\n", out_hash, out_fname
    }
  ' < "$sums_file")" || {
    local awk_rc=$?
    case "$awk_rc" in
      2) die "SHA256SUMS contains malformed lines. No files were changed." ;;
      3) die "SHA256SUMS does not list a matching ${TARGET_TRIPLE} release archive${expected_tarball:+ ($expected_tarball)}. No files were changed." ;;
      4) die "SHA256SUMS contains duplicate matching ${TARGET_TRIPLE} entries. No files were changed." ;;
      *) die "failed to parse SHA256SUMS. No files were changed." ;;
    esac
  }

  local hash fname
  IFS=$'\t' read -r hash fname <<< "$parsed"
  local tag_from_fname="${fname#omatainer-}"
  tag_from_fname="${tag_from_fname%-"${TARGET_TRIPLE}".tar.gz}"

  validate_semver_tag "$tag_from_fname" \
    || die "tarball filename in SHA256SUMS ('$fname') does not contain a valid SemVer tag. No files were changed."

  if [[ -n "$expected_tag" && "$tag_from_fname" != "$expected_tag" ]]; then
    die "SHA256SUMS tag '$tag_from_fname' does not match requested version '$expected_tag'. No files were changed."
  fi

  printf '%s\t%s\t%s\n' "$hash" "$fname" "$tag_from_fname"
}

validate_and_extract_tarball() {
  local archive="$1"
  local expected_dir="$2"
  local extract_dir="$3"

  local mode_out="" path_out=""
  mode_out="$(LC_ALL=C tar -tvzf - < "$archive" 2>/dev/null)" || die "archive is corrupt or not a valid gzip tarball. No files were changed."
  path_out="$(LC_ALL=C tar -tzf - < "$archive" 2>/dev/null)" || die "failed to list archive entries. No files were changed."

  [[ -n "$mode_out" && -n "$path_out" ]] || die "archive is empty. No files were changed."

  # Single-pass portable mode validation + count (column $1; works across GNU tar and bsdtar).
  local mode_count=""
  mode_count="$(LC_ALL=C awk -v max="$MAX_TAR_ENTRIES" '
    {
      if (NR > max) { bad = 3; exit 3 }
      if ($1 !~ /^[-d][r-][w-][x-][r-][w-][x-][r-][w-][x-]$/) { bad = 1; exit 1 }
    }
    END {
      if (bad) exit bad
      print NR
    }
  ' <<< "$mode_out")" || {
    local rc=$?
    if [[ "$rc" -eq 3 ]]; then
      die "archive has too many entries (> $MAX_TAR_ENTRIES). No files were changed."
    fi
    die "archive contains disallowed entry type or special permission bits (symlinks, hardlinks, devices, or setuid/setgid are forbidden). No files were changed."
  }

  # Single-pass strict path validation + count on tar -tzf output.
  local path_count=""
  path_count="$(LC_ALL=C awk -v root="$expected_dir" -v max="$MAX_TAR_ENTRIES" '
    {
      if (NR > max) { bad = 3; exit 3 }
      p = $0
      if (p == "" || p ~ /^\// || p ~ /^\.\// || p ~ /^-/) { bad = 1; exit 1 }
      if (p ~ /\\/ || p ~ /[[:cntrl:]]/) { bad = 1; exit 1 }
      if (p == ".." || p ~ /(^|\/)\.\.(\/|$)/) { bad = 1; exit 1 }
      if (p ~ /\/\// || p ~ /(^|\/)\.(\/|$)/) { bad = 1; exit 1 }
      if (p != root && p != root "/" && index(p, root "/") != 1) { bad = 1; exit 1 }
      norm = p
      sub(/\/+$/, "", norm)
      if (seen[norm]++) { bad = 2; exit 2 }
    }
    END {
      if (bad) exit bad
      print NR
    }
  ' <<< "$path_out")" || {
    local rc=$?
    if [[ "$rc" -eq 3 ]]; then
      die "archive has too many entries (> $MAX_TAR_ENTRIES). No files were changed."
    fi
    die "archive failed path safety validation (traversal, unexpected root, or duplicate entry). No files were changed."
  }

  [[ "$mode_count" -gt 0 && "$mode_count" -eq "$path_count" ]] \
    || die "archive listing mismatch (possible embedded newline spoofing). No files were changed."

  local tar_help=""
  tar_help="$(tar --help 2>&1 || true)"
  local -a tar_flags=()
  if [[ "$tar_help" == *"--no-same-owner"* ]]; then
    tar_flags+=(--no-same-owner)
  fi
  if [[ "$tar_help" == *"--no-same-permissions"* ]]; then
    tar_flags+=(--no-same-permissions)
  fi

  mkdir -p "$extract_dir"
  (
    umask 077
    tar "${tar_flags[@]}" -xzf - -C "$extract_dir" < "$archive"
  ) || die "failed to extract archive. No files were changed."

  # Post-extraction defense-in-depth (fail-closed, SIGPIPE-safe, BusyBox find compatible).
  local bad_extracted=""
  bad_extracted="$(find "$extract_dir" \( -type l -o \( ! -type f ! -type d \) \))" \
    || die "failed to audit extracted archive contents. No files were changed."
  if [[ -n "$bad_extracted" ]]; then
    die "extracted archive contained symlinks or special files. No files were changed."
  fi
}

delegate_installer() {
  local installer_path="$1"
  shift
  [[ ! -L "$installer_path" && -f "$installer_path" && -r "$installer_path" ]] \
    || die "missing installer script: $installer_path"

  bash "$installer_path" "$@" < /dev/null &
  CHILD_PID=$!
  local rc=0
  wait "$CHILD_PID" || rc=$?
  CHILD_PID=""
  return "$rc"
}

is_trusted_local_dir() {
  local d="$1"
  [[ -n "$d" && ! -L "$d" && -d "$d" && -O "$d" && ! -k "$d" ]] || return 1
  local perm=""
  perm="$(LC_ALL=C stat -c '%a' "$d" 2>/dev/null || true)"
  [[ "$perm" =~ ^[0-7]{3,4}$ ]] && (( (8#$perm & 0002) == 0 ))
}

is_unpacked_tarball_dir() {
  local dir="$1"
  local script_base=""
  if [[ -n "${BASH_SOURCE[0]:-}" ]]; then
    script_base="$(basename -- "${BASH_SOURCE[0]}")"
  fi
  [[ "$script_base" == "install.sh" ]] || return 1
  is_trusted_local_dir "$dir" || return 1
  is_trusted_local_dir "$dir/scripts" || return 1
  is_trusted_local_dir "$dir/contrib" || return 1
  is_trusted_local_dir "$dir/plugin" || return 1
  [[ ! -e "$dir/Cargo.toml" && ! -L "$dir/Cargo.toml" ]] || return 1
  local sentinel
  for sentinel in \
    "$dir/omatainer" \
    "$dir/scripts/install-omarchy.sh" \
    "$dir/contrib/org.omarchy.omatainer.desktop" \
    "$dir/plugin/manifest.json"; do
    [[ ! -L "$sentinel" && -f "$sentinel" && -O "$sentinel" && -r "$sentinel" && -s "$sentinel" ]] || return 1
  done
  return 0
}

main() {
  local BIN_ONLY=0
  local DRY_RUN=0
  local FROM_SOURCE=0
  local FROM_DIR=""
  local REQUESTED_VERSION=""
  local VERSION_FLAG_SET=0

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --bin-only)
        BIN_ONLY=1
        ;;
      --dry-run)
        DRY_RUN=1
        ;;
      --from-source)
        FROM_SOURCE=1
        ;;
      --version)
        [[ $# -ge 2 && -n "$2" && "$2" != --* ]] || die "--version requires a release tag like v0.1.2 (run with --help for usage)"
        REQUESTED_VERSION="$2"
        VERSION_FLAG_SET=1
        shift
        ;;
      --version=*)
        REQUESTED_VERSION="${1#--version=}"
        [[ -n "$REQUESTED_VERSION" ]] || die "--version requires a non-empty release tag"
        VERSION_FLAG_SET=1
        ;;
      --from-dir)
        [[ $# -ge 2 && -n "$2" && "$2" != --* ]] || die "--from-dir requires a directory path (run with --help for usage)"
        FROM_DIR="$2"
        shift
        ;;
      --from-dir=*)
        FROM_DIR="${1#--from-dir=}"
        [[ -n "$FROM_DIR" ]] || die "--from-dir requires a non-empty directory path"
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

  if [[ "$VERSION_FLAG_SET" -eq 0 && -n "${OMATAINER_VERSION:-}" ]]; then
    REQUESTED_VERSION="$OMATAINER_VERSION"
  fi

  if [[ "$FROM_SOURCE" -eq 1 && ( -n "$FROM_DIR" || -n "$REQUESTED_VERSION" ) ]]; then
    die "--from-source cannot be combined with --from-dir or --version (run with --help for usage)"
  fi
  if [[ -n "$FROM_DIR" && -n "$REQUESTED_VERSION" ]]; then
    die "--from-dir cannot be combined with --version (run with --help for usage)"
  fi

  if [[ "$(id -u)" -eq 0 ]]; then
    die "refusing to run as root; run as your normal desktop user (installs under \$HOME/.local and \$XDG_CONFIG_HOME)"
  fi

  local SCRIPT_DIR=""
  if [[ -n "${BASH_SOURCE[0]:-}" && -f "${BASH_SOURCE[0]}" ]]; then
    SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
  fi

  local -a forward_args=()
  [[ "$BIN_ONLY" -eq 1 ]] && forward_args+=(--bin-only)
  [[ "$DRY_RUN" -eq 1 ]] && forward_args+=(--dry-run)

  # Mode 1: Explicit --from-source
  if [[ "$FROM_SOURCE" -eq 1 ]]; then
    if [[ -n "$SCRIPT_DIR" ]] \
      && is_trusted_local_dir "$SCRIPT_DIR" \
      && is_trusted_local_dir "$SCRIPT_DIR/scripts" \
      && [[ ! -L "$SCRIPT_DIR/Cargo.toml" && -f "$SCRIPT_DIR/Cargo.toml" && -O "$SCRIPT_DIR/Cargo.toml" ]] \
      && [[ ! -L "$SCRIPT_DIR/scripts/install-omarchy.sh" && -f "$SCRIPT_DIR/scripts/install-omarchy.sh" && -O "$SCRIPT_DIR/scripts/install-omarchy.sh" ]]; then
      info "building and installing from local source checkout: $SCRIPT_DIR"
      delegate_installer "$SCRIPT_DIR/scripts/install-omarchy.sh" "${forward_args[@]}"
      return $?
    fi
    local bin_only_hint=""
    if [[ "$BIN_ONLY" -eq 1 ]]; then
      bin_only_hint=" --bin-only"
    fi
    die "--from-source requires a local git checkout with Cargo.toml. Run:
  git clone https://github.com/michaelmonetized/omatainer.git
  cd omatainer
  ./scripts/install-omarchy.sh${bin_only_hint}"
  fi

  # Mode 2: Offline local unpacked release tarball auto-detection
  if [[ -z "$FROM_DIR" && -z "$REQUESTED_VERSION" ]] && is_unpacked_tarball_dir "$SCRIPT_DIR"; then
    check_platform
    info "detected unpacked release archive: $SCRIPT_DIR"
    delegate_installer "$SCRIPT_DIR/scripts/install-omarchy.sh" --binary "$SCRIPT_DIR/omatainer" "${forward_args[@]}"
    return $?
  fi

  check_platform

  if [[ -n "$REQUESTED_VERSION" ]]; then
    validate_semver_tag "$REQUESTED_VERSION" \
      || die "invalid version tag '$REQUESTED_VERSION' (expected SemVer like v0.1.2). No files were changed."
  fi

  local hasher
  hasher="$(detect_hasher)"

  local resolved_tag="" expected_hash="" tarball_name="" archive_path="" archive_owned=0

  # Mode 3: Offline --from-dir <dir> (read-only directory containing SHA256SUMS + tarball)
  if [[ -n "$FROM_DIR" ]]; then
    local clean_dir="${FROM_DIR%/}"
    [[ -n "$clean_dir" ]] || clean_dir="/"
    [[ ! -L "$clean_dir" && -d "$clean_dir" ]] || die "--from-dir must be an existing non-symlink directory: $FROM_DIR. No files were changed."
    clean_dir="$(CDPATH='' cd -- "$clean_dir" && pwd -P)" || die "cannot access --from-dir: $FROM_DIR. No files were changed."

    local bad_from_entries=""
    bad_from_entries="$(find "$clean_dir" -maxdepth 1 \( -type l -o \( ! -type f ! -type d \) \))" \
      || die "failed to inspect --from-dir: $FROM_DIR. No files were changed."
    if [[ -n "$bad_from_entries" ]]; then
      die "--from-dir contains symlinks or special files: $FROM_DIR. No files were changed."
    fi

    local sums_path="$clean_dir/SHA256SUMS"
    local parsed_line
    parsed_line="$(parse_sha256sums "$sums_path" "")"
    IFS=$'\t' read -r expected_hash tarball_name resolved_tag <<< "$parsed_line"

    archive_path="$clean_dir/$tarball_name"
    [[ ! -L "$archive_path" && -f "$archive_path" && -r "$archive_path" && -s "$archive_path" ]] \
      || die "expected release archive missing in --from-dir: $archive_path. No files were changed."

    if [[ "$DRY_RUN" -eq 1 ]]; then
      echo "dry-run: would verify SHA-256 of $archive_path (release $resolved_tag)"
      echo "dry-run: would extract and run scripts/install-omarchy.sh --binary <extracted>/omatainer${forward_args[*]:+ ${forward_args[*]}}"
      info "dry-run complete (no files changed)"
      return 0
    fi

    info "verifying SHA-256 fingerprint for $tarball_name"
    local actual_hash
    actual_hash="$(compute_sha256 "$archive_path" "$hasher")"
    if [[ "$actual_hash" != "$expected_hash" ]]; then
      die "SHA-256 checksum mismatch for $tarball_name (expected $expected_hash, got $actual_hash). No files were changed."
    fi
  else
    # Mode 4: Online prebuilt GitHub Release download
    local downloader
    downloader="$(detect_downloader)"

    if [[ "$DRY_RUN" -eq 1 ]]; then
      local tag_label="${REQUESTED_VERSION:-latest}"
      local base_preview
      if [[ -n "$REQUESTED_VERSION" ]]; then
        base_preview="${REPO_BASE}/download/${REQUESTED_VERSION}"
      else
        base_preview="${REPO_BASE}/latest/download"
      fi
      echo "dry-run: would resolve release tag ($tag_label) and download ${base_preview}/SHA256SUMS over HTTPS ($downloader)"
      echo "dry-run: would download and SHA-256 verify omatainer-<tag>-${TARGET_TRIPLE}.tar.gz"
      echo "dry-run: would extract into a private temporary directory and run scripts/install-omarchy.sh --binary <extracted>/omatainer${forward_args[*]:+ ${forward_args[*]}}"
      info "dry-run complete (no files changed)"
      return 0
    fi

    make_work_dir
    if [[ -n "$REQUESTED_VERSION" ]]; then
      resolved_tag="$REQUESTED_VERSION"
    else
      info "resolving latest Omatainer release"
      resolve_latest_tag "$downloader" resolved_tag
    fi

    local dl_base="${REPO_BASE}/download/${resolved_tag}"
    local sums_file="$WORK_DIR/SHA256SUMS"
    info "downloading SHA256SUMS for $resolved_tag"
    fetch_https_file "$downloader" "${dl_base}/SHA256SUMS" "$sums_file" "$MAX_SHA256SUMS_BYTES"

    local parsed_line
    parsed_line="$(parse_sha256sums "$sums_file" "$resolved_tag")"
    IFS=$'\t' read -r expected_hash tarball_name resolved_tag <<< "$parsed_line"

    archive_path="$WORK_DIR/archive.tar.gz"
    archive_owned=1
    info "downloading $tarball_name"
    fetch_https_file "$downloader" "${dl_base}/${tarball_name}" "$archive_path" 0

    info "verifying SHA-256 fingerprint for $tarball_name"
    local actual_hash
    actual_hash="$(compute_sha256 "$archive_path" "$hasher")"
    if [[ "$actual_hash" != "$expected_hash" ]]; then
      die "SHA-256 checksum mismatch for $tarball_name (expected $expected_hash, got $actual_hash). No files were changed."
    fi
  fi

  make_work_dir
  local expected_dir="${tarball_name%.tar.gz}"
  local extract_dir="$WORK_DIR/extract"
  info "validating and extracting $tarball_name"
  validate_and_extract_tarball "$archive_path" "$expected_dir" "$extract_dir"

  # Free downloaded tarball immediately so /tmp tmpfs does not hold archive + binary + backup simultaneously.
  if [[ "$archive_owned" -eq 1 ]]; then
    rm -f -- "$archive_path"
  fi

  local extracted_root="$extract_dir/$expected_dir"
  local extracted_bin="$extracted_root/omatainer"
  local extracted_installer="$extracted_root/scripts/install-omarchy.sh"

  [[ ! -L "$extracted_bin" && -f "$extracted_bin" && -s "$extracted_bin" ]] \
    || die "extracted archive is missing binary 'omatainer'. No files were changed."
  [[ ! -L "$extracted_installer" && -f "$extracted_installer" && -r "$extracted_installer" ]] \
    || die "extracted archive is missing 'scripts/install-omarchy.sh'. No files were changed."
  chmod 0755 "$extracted_bin"

  delegate_installer "$extracted_installer" --binary "$extracted_bin" "${forward_args[@]}"
}

main "$@"
