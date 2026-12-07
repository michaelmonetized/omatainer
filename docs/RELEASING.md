# Releasing Omatainer Locally

Omatainer builds, verifies, and publishes Linux `x86_64` releases locally from a maintainer workstation using a digest-pinned Ubuntu 22.04 (`glibc <= 2.35`) container — no GitHub Actions runners are required.

The repository keeps `.github/workflows/release.yml` untouched and disabled on GitHub as a matching reference specification. All routine releases use [`scripts/release-local.sh`](../scripts/release-local.sh).

## Contents

- [Quick Release (Recommended)](#quick-release-recommended)
- [Prerequisites and Host Setup](#prerequisites-and-host-setup)
- [Version Bump Checklist](#version-bump-checklist)
- [Generated vs Uploaded Artifacts](#generated-vs-uploaded-artifacts)
- [Manual Step-by-Step Procedure](#manual-step-by-step-procedure)
- [Recovery, Immutability, and Troubleshooting](#recovery-immutability-and-troubleshooting)

## Quick Release (Recommended)

From a clean `main` branch after completing the version bump:

```bash
# 1. Confirm GitHub Actions release workflow is disabled (one-time per repo)
gh workflow disable release.yml

# 2. Run full local checks, Ubuntu 22.04 container build, ABI checks,
#    packaging, and sandboxed installer E2E (makes zero git/GitHub changes)
bash scripts/release-local.sh --tag v0.1.2

# 3. Inspect the rendered release title, notes, and SHA256SUMS in dist/
cat dist/release-title.txt
cat dist/release-notes.md
cat dist/SHA256SUMS

# 4. Tag v0.1.2 (annotated), push main + tag atomically, publish atomically,
#    and verify all public HTTPS URLs + live sandboxed install.sh
bash scripts/release-local.sh --tag v0.1.2 --publish
```

## Prerequisites and Host Setup

### Required Tools

- **Linux `x86_64` host** with standard core utilities (`bash`, `git`, `python3`, `curl`, `sha256sum`, `tar`, `gzip`, `file`, `readelf`, `ldd`, `flock`).
- **Rustup toolchain (`x86_64-unknown-linux-gnu`)**: `scripts/release-local.sh` mounts the active rustup sysroot read-only into the Ubuntu 22.04 build container. Distro-packaged system prefixes (`/usr`, `/usr/local`) are rejected so host `cc`/`ld` never shadow Ubuntu 22.04's glibc 2.35 toolchain.
- **Host ALSA development headers** for running `cargo test --locked` locally (Arch/Omarchy: `alsa-lib pkgconf`; Debian/Ubuntu: `libasound2-dev pkg-config`; Fedora: `alsa-lib-devel pkgconf-pkg-config`).
- **Container runtime**: Rootless `podman` (recommended) or `docker`. When using rootless Podman, `/etc/subuid` and `/etc/subgid` must allocate at least `65536` subordinate IDs so `apt-get` inside the Ubuntu 22.04 image can drop privileges to `_apt`.
- **Publishing tools (`--publish`)**: Authenticated GitHub CLI (`gh auth login` with `repo` scope) and `gitleaks` on `PATH`.

### Git Identity and Workflow State

Set the repository-local commit and tagger identity explicitly before creating release commits or tags:

```bash
git config --local user.name "Michael C. Hurley"
git config --local user.email "michaelmonetized@gmail.com"
```

Keep `.github/workflows/release.yml` disabled on GitHub so pushing `v*` tags never triggers duplicate or unwanted remote workflow runs:

```bash
gh workflow disable release.yml
gh api repos/michaelmonetized/omatainer/actions/workflows/release.yml --jq '.state'
# Expected: disabled_manually
```

### Low-RAM and Disk-Space Guardrails

- **Persistent disk-backed cache**: By default, `scripts/release-local.sh` stores its Cargo registry cache, container target directory, per-run scratch space (`TMPDIR`), and run logs under `${XDG_CACHE_HOME:-$HOME/.cache}/omatainer-release` — never on a RAM-backed `/tmp` `tmpfs`. Ensure at least `4 GiB` free on `--cache-dir`, `1 GiB` free on `--out-dir`, and `2 GiB` free on container image storage.
- **Single serialized build & automatic parallelism**: A non-blocking `flock` lock prevents concurrent release builds. `--jobs` auto-sizes to `1` on constrained hosts (`MemAvailable < 3 GiB` or `<= 6 GiB` RAM without disk swap) so Thin-LTO release linking avoids memory thrashing. All heavy host and in-container steps run with `nice -n 10` (and `ionice -c 2 -n 7` when available).

## Version Bump Checklist

Before running `scripts/release-local.sh` for a new version `X.Y.Z`:

1. Update `[package].version` in [`Cargo.toml`](../Cargo.toml), the `omatainer` package entry in [`Cargo.lock`](../Cargo.lock), and `"version"` in [`plugin/manifest.json`](../plugin/manifest.json) to `X.Y.Z`.
2. Add a `## [X.Y.Z] - YYYY-MM-DD` section at the top of [`CHANGELOG.md`](../CHANGELOG.md) and a matching bottom compare link `[X.Y.Z]: https://github.com/michaelmonetized/omatainer/compare/...`.
   - Keep the lead paragraph concise and plain-text friendly so [`scripts/render-release-notes.py`](../scripts/render-release-notes.py) derives a clean release title.
   - Do **not** put relative Markdown links inside `CHANGELOG.md` release sections (they 404 on GitHub Releases and are rejected by `render-release-notes.py`). Use inline code backticks or full `https://` URLs instead.
3. Run the release integrity check and secret scan before committing:

```bash
python3 -I -B scripts/check-release-integrity.py --root . --expected-tag vX.Y.Z
gitleaks git --staged --redact --no-banner
```

4. Verify commit attribution on `main` (`git log -1 --format='%an <%ae> / %cn <%ce>'` must be `Michael C. Hurley <michaelmonetized@gmail.com>`).

## Generated vs Uploaded Artifacts

`scripts/release-local.sh` stages verification files into `dist/` (gitignored), but uploads **only** the 3 public release assets to GitHub Releases:

| File | Uploaded to GitHub Release | Purpose |
| --- | --- | --- |
| `omatainer-vX.Y.Z-x86_64-unknown-linux-gnu.tar.gz` | **Yes** | Deterministic Linux `x86_64` archive (`omatainer` binary, offline `install.sh`, installer/patcher scripts, desktop entry/icon, Quickshell plugin, `README.md`, `CHANGELOG.md`, `LICENSE`, and bundled `THIRD_PARTY_LICENSES.txt`) |
| `install.sh` | **Yes** | Standalone HTTPS + SHA-256 prebuilt installer served at `/releases/latest/download/install.sh` |
| `SHA256SUMS` | **Yes** | Bare-basename SHA-256 manifest covering the tarball and `install.sh` |
| `THIRD_PARTY_LICENSES.txt` | No (bundled inside tarball) | Offline-generated crate license inventory, MPL-2.0 source availability notice, and all 4 embedded `epaint_default_fonts` licenses |
| `release-notes.md` | No (passed as `--notes-file`) | Rendered GitHub Release body derived from `CHANGELOG.md` |
| `release-title.txt` | No (passed as `--title`) | Rendered single-line GitHub Release title |
| `release-manifest.json` | No (local provenance only) | Local JSON summary of commit SHA, tag SHA, release URL, check statuses, and asset digests |

## Manual Step-by-Step Procedure

If you need to inspect or run any phase manually without `scripts/release-local.sh`:

### 1. Run Local Checks

```bash
python3 -I -B scripts/check-release-integrity.py --root . --expected-tag vX.Y.Z
python3 -I -B scripts/render-release-notes.py --self-test
cargo fmt --check || true   # Advisory until v0.2.0 formats legacy src/
CARGO_INCREMENTAL=0 CARGO_BUILD_JOBS=1 nice -n 10 cargo clippy --locked --all-targets
CARGO_INCREMENTAL=0 CARGO_BUILD_JOBS=1 nice -n 10 cargo test --locked
bash scripts/test-install.sh
```

### 2. Build the `glibc <= 2.35` Binary Inside Ubuntu 22.04

Use the exact digest-pinned base image from `.github/workflows/release.yml` (`public.ecr.aws/ubuntu/ubuntu:22.04@sha256:b682e31336cc8e0a73ed91ab32b7a95e32591c5ff09994490a20accf9b3600f9`):

```bash
CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/omatainer-release"
TOOLCHAIN="$(readlink -f "$(rustc --print sysroot)")"
mkdir -p "$CACHE/cargo-home" "$CACHE/target" "$CACHE/container-tmp" "$CACHE/docker-ctx"

cat > "$CACHE/docker-ctx/Dockerfile" <<'EOF'
FROM public.ecr.aws/ubuntu/ubuntu:22.04@sha256:b682e31336cc8e0a73ed91ab32b7a95e32591c5ff09994490a20accf9b3600f9
RUN DEBIAN_FRONTEND=noninteractive apt-get update \
  && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    build-essential \
    pkg-config \
    libasound2-dev \
    ca-certificates \
  && rm -rf /var/lib/apt/lists/*
EOF

nice -n 10 podman build --platform linux/amd64 --pull=missing \
  -t localhost/omatainer-builder:ubuntu2204 "$CACHE/docker-ctx"

CARGO_HOME="$CACHE/cargo-home" "$TOOLCHAIN/bin/cargo" fetch --locked \
  --target x86_64-unknown-linux-gnu

rm -f "$CACHE/target/release/omatainer"
nice -n 10 podman run --rm --init --platform linux/amd64 --network=none \
  --userns=keep-id --cap-drop=ALL --security-opt=no-new-privileges:true \
  --security-opt=label=disable \
  -v "${PWD}:/work:ro" \
  -v "${TOOLCHAIN}:/opt/rust-toolchain:ro" \
  -v "${CACHE}/cargo-home:/cargo-home" \
  -v "${CACHE}/target:/tmp/target" \
  -v "${CACHE}/container-tmp:/tmp/build-tmp" \
  -w /work \
  -e HOME=/tmp/build-tmp \
  -e TMPDIR=/tmp/build-tmp \
  -e CARGO_HOME=/cargo-home \
  -e CARGO_TARGET_DIR=/tmp/target \
  -e CARGO_INCREMENTAL=0 \
  -e CARGO_BUILD_JOBS=1 \
  -e CARGO_PROFILE_RELEASE_STRIP=symbols \
  -e CARGO_PROFILE_RELEASE_LTO=thin \
  -e PATH="/opt/rust-toolchain/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
  localhost/omatainer-builder:ubuntu2204 \
  bash -euo pipefail -c 'nice -n 10 cargo build --release --locked --offline'
```

### 3. Generate Licenses, Package Tarball, and Render Notes

```bash
TAG="vX.Y.Z"
TARGET="x86_64-unknown-linux-gnu"
BIN="$CACHE/target/release/omatainer"

CARGO_HOME="$CACHE/cargo-home" PATH="$TOOLCHAIN/bin:$PATH" \
  python3 -I -B scripts/generate-third-party-licenses.py \
  --manifest-path Cargo.toml --target "$TARGET" --offline \
  --output dist/THIRD_PARTY_LICENSES.txt

SOURCE_DATE_EPOCH="$(git show -s --format=%ct HEAD)" \
  bash scripts/package-release.sh \
  --third-party-licenses dist/THIRD_PARTY_LICENSES.txt \
  "$TAG" "$TARGET" "$BIN" dist

cp -P -- install.sh dist/install.sh
chmod 0755 dist/install.sh
(cd dist && LC_ALL=C sha256sum "omatainer-${TAG}-${TARGET}.tar.gz" install.sh > SHA256SUMS && sha256sum -c --strict SHA256SUMS)

python3 -I -B scripts/render-release-notes.py \
  --tag "$TAG" --changelog CHANGELOG.md --drafts-dir drafts \
  --output-title dist/release-title.txt --output-body dist/release-notes.md
```

### 4. Tag, Push, and Publish Atomically

```bash
# Scan main history and create annotated tag
gitleaks git --no-banner --redact --log-opts="HEAD" .
GIT_COMMITTER_NAME="Michael C. Hurley" GIT_COMMITTER_EMAIL="michaelmonetized@gmail.com" \
  git -c user.name="Michael C. Hurley" -c user.email="michaelmonetized@gmail.com" \
  tag -a "$TAG" -m "omatainer ${TAG}"
git push --atomic origin refs/heads/main "refs/tags/${TAG}"

# Create draft release with all 3 assets attached in one call, verify, then publish
TITLE="$(cat dist/release-title.txt)"
(
  cd dist
  gh release create -R michaelmonetized/omatainer "$TAG" \
    "./omatainer-${TAG}-${TARGET}.tar.gz" "./install.sh" "./SHA256SUMS" \
    --draft --verify-tag --title "$TITLE" --notes-file ./release-notes.md
)

# Inspect the created draft ID via GitHub API, confirm 3 uploaded assets and byte sizes, then publish:
# Stable release (note lowercase -f for make_latest string):
gh api -X PATCH "repos/michaelmonetized/omatainer/releases/<DRAFT_ID>" \
  -F draft=false -F prerelease=false -f make_latest=true
```

### 5. Verify Public HTTPS URLs and Checksums

```bash
tmp="$(mktemp -d)"
curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL \
  https://github.com/michaelmonetized/omatainer/releases/latest/download/install.sh -o "$tmp/install.sh"
cmp -s dist/install.sh "$tmp/install.sh"

BASE="https://github.com/michaelmonetized/omatainer/releases/download/${TAG}"
curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL "${BASE}/SHA256SUMS" -o "$tmp/SHA256SUMS"
cmp -s dist/SHA256SUMS "$tmp/SHA256SUMS"
curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL "${BASE}/omatainer-${TAG}-${TARGET}.tar.gz" \
  -o "$tmp/omatainer-${TAG}-${TARGET}.tar.gz"
(cd "$tmp" && sha256sum -c --strict SHA256SUMS)
curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSLI \
  "https://raw.githubusercontent.com/michaelmonetized/omatainer/${TAG}/docs/screenshots/omatainer-main.png" >/dev/null
rm -rf "$tmp"
```

## Recovery, Immutability, and Troubleshooting

- **Published releases and tags are immutable**: Never overwrite or delete a published release or force-move a published `v*` tag. If a defect is found after publishing, commit a fix on `main` and cut the next SemVer patch release (`vX.Y.(Z+1)`).
- **Interrupted draft uploads**: If `--publish` fails before the final `PATCH draft=false`, the unified `EXIT` trap removes only the unpublished draft release and intentionally preserves the git tag. Fix the transient issue and re-run `bash scripts/release-local.sh --tag vX.Y.Z --publish`.
- **CDN propagation retries**: If the release published cleanly (`draft=false`) but public HTTPS verification timed out waiting for CDN caches, run read-only verification without rebuilding:

```bash
bash scripts/release-local.sh --verify-published --tag vX.Y.Z
```

- **Rootless Podman DNS failures during `apt-get`**: On hosts using split-DNS VPNs, `podman build` may fail to resolve Debian/Ubuntu mirrors. Retry with `--container-network <mode>` (applies strictly to the `apt-get` image build; `cargo build` always runs offline with `--network=none`).
- **Formatting drift (`cargo fmt --check`)**: `v0.1.x` leaves legacy `src/` formatting untouched to minimize merge conflicts with `v0.2.0`; pass `--strict-fmt` once `v0.2.0` formats `src/`.
