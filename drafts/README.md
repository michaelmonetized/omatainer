# Release & Maintainer Notes

This directory holds point-in-time maintainer documentation and archived pre-CI release notes:

- [pr-consolidation-plan.md](pr-consolidation-plan.md) — Ephemeral `release/v0.2.0` consolidation guide for the stacked PR DAG (`#358`–`#540`). Delete once `v0.2.0` lands on `main` and superseded PRs are closed.
- [triage-issues-and-prs.md](triage-issues-and-prs.md) — Frozen `2026-12-06` inventory snapshot of the 174 open PRs and 361 open issues (with unposted draft comments for Michael).
- [release-notes-v0.1.1.md](release-notes-v0.1.1.md) — Archived pre-CI GitHub Release notes and About/Topics checklist used to publish `v0.1.1` manually.

## Standard Release Flow (`v0.1.2` and later)

[CHANGELOG.md](../CHANGELOG.md) is the single source of truth for GitHub Releases — do **not** mint new `drafts/release-notes-vX.Y.Z.md` files for routine releases (the workflow renders release notes automatically via `scripts/render-release-notes.py`, with `drafts/release-notes-<tag>.md` supported only as an opt-in override for major milestones).

1. Bump version in lockstep across `Cargo.toml`, `Cargo.lock`, `plugin/manifest.json`, and add the `## [X.Y.Z]` section + bottom compare link in `CHANGELOG.md`.
2. Commit and push to `main`, then verify a green dry-run (`gh workflow run release.yml --ref main -f dry_run=true`).
3. Create and push the annotated SemVer tag:

```bash
git tag -a vX.Y.Z -m "omatainer vX.Y.Z"
git push origin refs/tags/vX.Y.Z
```

`.github/workflows/release.yml` runs the test suite, compiles the `glibc <= 2.35` Linux `x86_64` binary, bundles `LICENSE` + `THIRD_PARTY_LICENSES.txt`, verifies ABI/installers in sandboxes, and atomically publishes the GitHub Release with `omatainer-vX.Y.Z-x86_64-unknown-linux-gnu.tar.gz`, `install.sh`, and `SHA256SUMS`.
