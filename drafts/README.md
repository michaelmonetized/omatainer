# Release & Maintainer Notes

This directory holds point-in-time maintainer documentation and archived pre-CI release notes:

- [pr-consolidation-plan.md](pr-consolidation-plan.md) — Ephemeral `release/v0.2.0` consolidation guide for the stacked PR DAG (`#358`–`#540`). Delete once `v0.2.0` lands on `main` and superseded PRs are closed.
- [triage-issues-and-prs.md](triage-issues-and-prs.md) — Frozen `2026-12-06` inventory snapshot of the 174 open PRs and 361 open issues (with unposted draft comments for Michael).
- [release-notes-v0.1.1.md](release-notes-v0.1.1.md) — Archived pre-CI GitHub Release notes and About/Topics checklist used to publish `v0.1.1` manually.

## Standard Release Flow (`v0.1.2` and later)

[CHANGELOG.md](../CHANGELOG.md) is the single source of truth for GitHub Releases — do **not** mint new `drafts/release-notes-vX.Y.Z.md` files for routine releases ([scripts/render-release-notes.py](../scripts/render-release-notes.py) renders release notes directly from `CHANGELOG.md`, with `drafts/release-notes-<tag>.md` supported only as an opt-in override for major milestones).

Releases are built, verified, and published locally inside a digest-pinned Ubuntu 22.04 (`glibc <= 2.35`) container using [scripts/release-local.sh](../scripts/release-local.sh) — see [docs/RELEASING.md](../docs/RELEASING.md) for the complete procedure:

1. Bump version in lockstep across `Cargo.toml`, `Cargo.lock`, `plugin/manifest.json`, and add the `## [X.Y.Z]` section + bottom compare link in `CHANGELOG.md`.
2. Commit on `main` (author `Michael C. Hurley`) after passing `gitleaks git --staged --redact --no-banner`, and verify `.github/workflows/release.yml` is disabled on GitHub (`gh workflow disable release.yml`).
3. Run a local build and full sandboxed verification (no git/GitHub mutations):

```bash
bash scripts/release-local.sh --tag vX.Y.Z
```

4. Inspect `dist/release-notes.md` and `dist/SHA256SUMS`, then tag, push, publish atomically, and verify the live HTTPS release assets:

```bash
bash scripts/release-local.sh --tag vX.Y.Z --publish
```

`scripts/release-local.sh` runs the Rust and installer test suites, compiles the `glibc <= 2.35` Linux `x86_64` binary inside Ubuntu 22.04 (Podman or Docker), bundles `LICENSE` + `THIRD_PARTY_LICENSES.txt`, verifies ELF ABI and sandboxed installs/upgrades, atomically pushes `main` + the annotated tag, publishes the GitHub Release (`omatainer-vX.Y.Z-x86_64-unknown-linux-gnu.tar.gz`, `install.sh`, `SHA256SUMS`), and verifies the public HTTPS install path.
