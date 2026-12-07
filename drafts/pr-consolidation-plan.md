# Omatainer `release/v0.2.0` PR Consolidation Plan

**Status:** Internal maintainer guidance for Michael (read-only analysis; zero PRs, branches, issues, or tags were modified).  
**Snapshot timestamp (UTC):** `2026-12-06T19:34:00Z`  
**Verified `origin/main` base:** `9e3447f` (`v0.1.1`; `v0.1.2` adds prebuilt CI/installer without expanding the 12-file conflict set below)  
**Verified repository inventory:** `174` open PRs (`151` Ready, `23` Draft; `172` MERGEABLE, `1` CONFLICTING `#529`, `1` UNKNOWN `#358`), `333` remote branches (`1` `main`, `152` `stack/*`, `1` `fix/human-ui`, `23` `craft/*`, `156` `backup/m1pro16-20261125/*`).  
**Companion inventory:** See [triage-issues-and-prs.md](triage-issues-and-prs.md#2-open-pull-requests-triage-174-open-prs) for the full 174-PR table and 361-issue inventory (frozen as of `2026-12-06`).

---

## TL;DR & Cutline Decision

Do **not** merge or rebase 174 stacked PRs one by one. Create a single integration branch `release/v0.2.0` from your chosen spine cutline, perform **one true merge** with `origin/main` (carrying forward `v0.1.1`/`v0.1.2` release infrastructure and CLI parity), ship `v0.2.0`, **retarget surviving child PRs before deleting base branches**, and batch-close the superseded spine PRs.

| Cutline Option | Tip PR & Branch | Commits vs `cae546c` | Diff Size | Ancestor Status | Pros | Risks / Trade-offs |
| --- | --- | --- | --- | --- | --- | --- |
| **Option A (Recommended)** | **`#516 (fix/human-ui)`** | 596 commits (incl. 18 merges) | 1,367 files, `+500,882 / -2,639` | Ready tip, but transitively includes **3 Draft PRs**: `#500 (stack/remaining-backlog)`, `#509 (stack/hardware-resurrection)`, `#510 (stack/app-completion)` | Matches the Oct 11 local desktop build; includes simplified UI, producer migration, DJ onboarding, hardware controls, and tag `controller-profiles-1.0.0` (`2406224`); cleanly retires 151 of 174 PRs in one release | Larger review/test surface (~500k LOC); pulls in Draft hardware work (`#509` original NS7 driver) that needs explicit smoke-testing or feature scoping |
| **Option B (Two-stage)** | **`#505 (stack/issue-133-linux-backends)`** | 311 commits (0 merges) | 730 files, `+206,931 / -2,186` | **100% Ready** (zero Draft ancestors) | Smaller, cleaner linear spine of P0–P2 fixes and core architecture (`#2`–`#133`); zero unfinished Draft code | Defers `#500`, `#509`, `#510`, `#516`, and all 23 `craft/*` PRs to `v0.3.0`; still faces the exact same 12 conflicting files against `main` |

**Recommendation:** Choose **Option A (`#516 fix/human-ui`)** if the Oct 11 desktop experience (minus unfinished NS7 hardware acceptance, which can remain tracked on issue `#508`) passes CI and hardware smoke tests; otherwise cut `v0.2.0` at **Option B (`#505`)** and stage `#500`→`#516` as `v0.3.0`. Defer all 23 `craft/*` PRs (`#518`–`#540`) to `v0.2.1` / `v0.3.0`.

---

## Verified PR & Branch Topology

```text
origin/main (cae546c -> 9e3447f v0.1.1 -> v0.1.2)
  └── #358 (stack/issue-2-scene-index) [READY, conflicts w/ main on README.md & src/main.rs]
        └── ... 146 linear Ready PRs (#359..#504) ...
              └── #505 (stack/issue-133-linux-backends) [READY]  <-- Option B cutline
                    └── #500 (stack/remaining-backlog) [DRAFT]
                          └── #509 (stack/hardware-resurrection) [DRAFT]
                                └── #510 (stack/app-completion) [DRAFT]
                                      └── #516 (fix/human-ui) [READY]  <-- Option A cutline
                                            ├── #518 (craft/shared-ui) [READY]
                                            │     └── #519 (craft/shared-ui-workspaces) [READY]
                                            │           └── #531 (craft/keyboard-access) [DRAFT]
                                            │                 └── #534 (craft/keyboard-audio-prerequisite) [DRAFT]*
                                            │                       └── #540 (craft/keyboard-audio-fields) [DRAFT]
                                            └── #520 (craft/native-plugins) [DRAFT] -> #521 -> #522 -> #523
                                                  ├── #527 (craft/suite-fixtures) [READY]  (leaf)
                                                  ├── #524 -> #526 -> #528 -> #530 (craft/audio-delivery-batch)*
                                                  │     ├── #539 (craft/audio-delivery-header-validation) [DRAFT] (leaf)
                                                  │     └── #533 -> #536 -> #538 (craft/audio-delivery-7-1) [DRAFT] (leaf)
                                                  └── #525 (craft/routing-capture) [DRAFT] (leaf; diverged +3 commits)
                                                        └── #529 (craft/routing-depth) [DRAFT, CONFLICTING vs #525]
                                                              └── #532 -> #535 -> #537 (craft/routing-surround-71-after-51) [DRAFT] (leaf)

* Cross-track merges: #530 (craft/audio-delivery-batch) and #534 (craft/keyboard-audio-prerequisite)
  merge commits descending from #529 (craft/routing-depth), making 10 downstream craft/* branches
  ancestrally dependent on #529.
```

### Non-PR `stack/*` Remote Branches (2 branches)

There are `152` `stack/*` + `1` `fix/human-ui` = `153` spine branches vs `151` spine PRs. The 2 un-PR'd `stack/*` branches are:
1. `origin/stack/issue-134-variable-grid` — already an ancestor of `#500 (stack/remaining-backlog)` (`git merge-base --is-ancestor` verified true).
2. `origin/stack/issue-135-waveform-grid` — sibling fork containing 2 unmerged commits (`8636366`, `bd34fc9`) whose waveform work was consolidated into `#500`; inspect `git log origin/stack/remaining-backlog..origin/stack/issue-135-waveform-grid` before deleting.

---

## Verified Conflicts & Silent Integration Traps

### 1. The 12 Conflicting Files Against `origin/main` (Identical for `#505` and `#516`)

Verified via `git merge-tree --write-tree`: both `#505 (stack/issue-133-linux-backends)` and `#516 (fix/human-ui)` conflict with `origin/main` on the exact same 12 files (while `.gitignore` auto-merges cleanly and all additive `v0.1.1`/`v0.1.2` files — `.github/workflows/release.yml`, `install.sh`, `scripts/patch-omarchy-configs.py`, `scripts/package-release.sh`, `scripts/render-release-notes.py`, `scripts/generate-third-party-licenses.py`, `scripts/check-release-integrity.py`, `scripts/release-local.sh`, `scripts/test-install.sh`, `docs/RELEASING.md`, `CHANGELOG.md`, `docs/screenshots/*`, `drafts/*` — merge without conflict):

| File(s) | Recommended Resolution Policy on `release/v0.2.0` |
| --- | --- |
| `src/engine/audio.rs`, `src/engine/dsp.rs`, `src/engine/mod.rs`, `src/theme.rs`, `src/ui.rs` | Take the cutline (`#516` or `#505`) implementation, then audit that `v0.1.1`'s silent-mode fallback and `v0.1.1` P0–P2 regression tests (`#2`, `#34`, `#36`, `#45`–`#47`, `#74`, `#79`) remain covered. |
| `src/main.rs` | Take the cutline (`#516` or `#505`), **and explicitly restore `--version` and `--help`** (see Silent Trap #2 below). |
| `Cargo.toml`, `Cargo.lock` | Take the cutline's dependency graph, set `[package].version = "0.2.0"`, preserve `homepage`/`repository`/`description` metadata, and regenerate `Cargo.lock` cleanly on a build machine with >16 GB RAM/disk. |
| `plugin/BarWidget.qml`, `plugin/Service.qml` | Take the cutline's feature hooks while preserving `v0.1.1`'s `Text.PlainText`, `Accessible` properties, FIFO queue, and strict `1..=8` validation; validate with `omarchy plugin validate` and `qmllint`. |
| `scripts/install-omarchy.sh` | Reconcile deliberately — do **not** pick `--ours` or `--theirs` blindly (see Silent Trap #3 below). |
| `README.md` | Keep `v0.1.2`'s prebuilt-first structure, hero quickstart, screenshots, and `## Current Release (v0.1.x) vs Roadmap (PR #500+)` heading (keeping `CHANGELOG.md:60`'s cross-file anchor `#current-release-v01x-vs-roadmap-pr-500` synchronized if the heading is renamed for `v0.2.0`), updating the feature highlights for `v0.2.0`. |

### 2. Four Silent Non-Conflicting Traps (Will Not Show Up as Git Merge Conflicts)

1. **Orphaned `src/ipc.rs` (`main`) vs modular `src/ipc_{server,request,schema,transport,follow}.rs` (`#505`/`#516`):** `src/ipc.rs` was added in `v0.1.1` and will survive a merge as dead code. Audit parity (`OMATAINER_RUNTIME_DIR`, `ctl reload-theme`, `ctl follow` JSON, bounded 8 KiB / 32-client limits) against the modular `ipc_*.rs` files, then `git rm src/ipc.rs`.
2. **`--version` / `--help` regression in `#505` and `#516 (fix/human-ui)`:** `src/startup.rs` (`Launch::parse`) on both `#505` and `#516` rejects `--version` with `Error: unknown startup argument`. Both `install.sh` and `.github/workflows/release.yml` run `omatainer --version` as a release/pre-commit smoke test — **you must restore `--version` (printing `omatainer 0.2.0`) and `--help` before cutting `v0.2.0`**.
3. **Competing installers & release packagers on `#505` / `#516`:** Both `#505` and `#516` replaced `scripts/install-omarchy.sh` with a 5-line wrapper around `scripts/install-transaction.py` + `scripts/install-executable.py` (and `#516` also adds `scripts/license-manifest.py` + `licenses/` + a Node.js 22 `scripts/release-package.mjs`), which conflicts conceptually with `main`'s zero-Rust `install.sh` + `scripts/install-omarchy.sh` (`--bin-only`, `--binary`, `--dry-run`, `--skip-build`) + `scripts/patch-omarchy-configs.py` + `scripts/package-release.sh` + `.github/workflows/release.yml`. Decide on **one** installer contract and **one** packager (recommended: keep `main`'s `.github/workflows/release.yml` + `install.sh` + `scripts/package-release.sh` + `scripts/install-omarchy.sh` `--bin-only`/`--binary` interface, integrating any `licenses/` receipts needed by `#516`, and retire duplicate `release-package.mjs` / competing installer wrappers).
4. **Silent metadata & CI dependency drift:**
   - `plugin/manifest.json` was not modified by `#516`, so it will stay at `0.1.2` after merging unless explicitly bumped to `0.2.0` (which will otherwise fail `scripts/check-release-integrity.py`, and `plugin_manifest_version_matches_cargo_pkg_version` if ported from `v0.1.1`'s `src/ui.rs`).
   - `#516` introduces three additional native Linux dependencies beyond `libasound2-dev`: `cpal` feature `realtime-dbus` (`libdbus-1-dev` / `libdbus-1.so.3`), `src/media_location/linux.rs` (`libudev-dev` / `libudev.so.1`), and `vendor/vst3-host` (`libxcb1-dev` / `libxcb.so.1`). Add all three `-dev` packages and `DT_NEEDED` allowlist entries (`libdbus-1.so.3`, `libudev.so.1`, `libxcb.so.1`) to `scripts/release-local.sh` (and keep `.github/workflows/release.yml` in sync if maintained as a reference spec).

### 3. Handling `#529 (craft/routing-depth)` vs `#525 (craft/routing-capture)` (Do NOT Rebase `#529`)

- **Why `#529` is `CONFLICTING`:** `#529` forked from `#525` at `68f2d4d`; `#525` later received 3 amended/follow-up commits (`b927ec0`, `93868ef`, `3613cbf`) that overlap parallel commits inside `#529` (`36ac75e`, `e677d48`, `75c226b`), causing content conflicts on 4 files:
  - `licenses/manifest.json`
  - `src/audio_delivery/tests/fixed_send_tests.rs`
  - `src/engine/performance.rs`
  - `src/engine/project/tests/fixed_send_tests.rs`
- **Why you must NOT rebase `#529` onto `#525`:** `#529` is **not** a leaf — **10 downstream `craft/*` branches** descend from `#529` (`#530` `craft/audio-delivery-batch`, `#532` `craft/routing-speakers`, `#533` `craft/audio-delivery-surround`, `#534` `craft/keyboard-audio-prerequisite`, `#535` `craft/routing-surround-51`, `#536` `craft/audio-delivery-5-1`, `#537` `craft/routing-surround-71-after-51`, `#538` `craft/audio-delivery-7-1`, `#539` `craft/audio-delivery-header-validation`, `#540` `craft/keyboard-audio-fields`), while `#525` is a leaf. Rebasing `#529` would orphan/diverge all 10 downstream branches.
- **Recommended resolution (post-`v0.2.0`, when resuming `craft/*`):**
  1. Create a local backup ref before touching anything: `git branch backup/pr-525 origin/craft/routing-capture && git branch backup/pr-529 origin/craft/routing-depth`.
  2. Diff the 3 unique commits on `#525` (`git log -p origin/craft/routing-depth..origin/craft/routing-capture`) against `#529`'s parallel commits.
  3. Cherry-pick only genuinely missing deltas from those 3 commits onto `#529` (or record `#525` as superseded by `#529`), keeping `#529`'s commit history intact so all 10 downstream branches remain fast-forward descendants.

---

## Resource Guardrails (Host & CI)

- **Do NOT run `cargo build` or `cargo test` for the 500k-line `release/v0.2.0` branch on `intelpro` (8 GB RAM):** A full `#516` `target/` directory requires 4–10+ GB disk and causes heavy OOM thrashing on 8 GB RAM (the Oct 11 `#516` release binary alone grew from 15.6 MB to 47 MB). Run full `v0.2.0` Rust builds on GitHub Actions or a higher-RAM workstation.
- **Avoid rebasing 174 stacked branches locally:** Creating a single `release/v0.2.0` integration merge avoids object-store bloat and `git gc` RAM spikes (if repacking locally, bound memory with `git -c pack.windowMemory=256m gc`).
- **GitHub Actions runner disk budget for `v0.2.0` (~14 GB free on `ubuntu-24.04`):** Keeping `test` and `build` as separate parallel jobs in `.github/workflows/release.yml` prevents `target/debug` and `target/release` from coexisting. If the 500k-line `v0.2.0` build approaches runner disk limits, add a pre-build disk-reclamation step freeing `/usr/share/dotnet`, `/opt/ghc`, and `/usr/local/lib/android`.

---

## Step-by-Step Consolidation Phases

### Phase 1 — Decide Cutline & Preflight

- [ ] Confirm cutline: **Option A `#516 (fix/human-ui)`** (recommended) or **Option B `#505 (stack/issue-133-linux-backends)`**.
- [ ] Run read-only preflight (`gh auth status`, `git fetch origin --tags --prune`).
- [ ] Verify ancestry of the chosen cutline (`git merge-base --is-ancestor origin/stack/issue-133-linux-backends origin/fix/human-ui`) and inspect `origin/stack/issue-135-waveform-grid` (`8636366`, `bd34fc9`) for anything missing from `#500`.

### Phase 2 — Build & Verify `release/v0.2.0` in an Isolated Worktree

- [ ] Create an isolated worktree off the chosen cutline and merge `origin/main` with **one true merge commit** (never squash-merge — preserving `#516` / `#505` as a git ancestor of `main` keeps all downstream `craft/*` or `#500+` PRs cleanly re-targetable):

<details>
<summary>Worktree & single-merge commands (Option A: #516)</summary>

```bash
git fetch origin --tags --prune
git worktree add -b release/v0.2.0 ../omatainer-v020 origin/fix/human-ui
cd ../omatainer-v020

# True merge of origin/main into release/v0.2.0 (resolving the 12 conflict files per table above)
git merge origin/main --no-ff -m "Merge main (v0.1.2 release infra) into release/v0.2.0"

# Resolve the 4 silent traps:
# 1. Retire src/ipc.rs after confirming parity with src/ipc_*.rs
# 2. Restore --version and --help in src/main.rs / src/startup.rs
# 3. Reconcile scripts/install-omarchy.sh & release packagers (keep install.sh + release.yml)
# 4. Bump Cargo.toml, Cargo.lock, plugin/manifest.json, CHANGELOG.md to 0.2.0;
#    add libdbus-1-dev, libudev-dev, libxcb1-dev (and libdbus-1.so.3, libudev.so.1,
#    libxcb.so.1 in ALLOWED_DT_NEEDED) to scripts/release-local.sh (and release.yml reference)
```

Abort/rollback if needed before committing: `git merge --abort` (or remove the worktree cleanly with `git worktree remove ../omatainer-v020`).

</details>

- [ ] **Verification Gates (all must pass before merging to `main`):**
  - [ ] `v0.1.1`/`v0.1.2` non-regression audit: `.github/workflows/release.yml`, `install.sh`, `scripts/{install-omarchy.sh,patch-omarchy-configs.py,package-release.sh,render-release-notes.py,generate-third-party-licenses.py,check-release-integrity.py,release-local.sh,test-install.sh}`, `docs/RELEASING.md`, `docs/screenshots/*`, `CHANGELOG.md`, `README.md` prebuilt quickstart, `--version`/`--help`, and the 20 `v0.1.1` fixes (`#2`, `#26`–`#32`, `#34`, `#36`, `#45`–`#47`, `#66`, `#74`, `#79`, `#90`–`#93`) are intact.
  - [ ] `python3 -B scripts/check-release-integrity.py --root . --expected-tag v0.2.0` and `python3 -B scripts/render-release-notes.py --self-test && python3 -B scripts/render-release-notes.py --tag v0.2.0 --changelog CHANGELOG.md --drafts-dir drafts >/dev/null` pass.
  - [ ] Full Rust suite `cargo test --locked` passes in CI (including `CONTRACT.md` clauses C1–C7 `engine::tests::contract_*` and all new `v0.2.0` subsystem tests).
  - [ ] `bash scripts/test-install.sh`, `omarchy plugin validate plugin`, and `qmllint plugin/Service.qml plugin/BarWidget.qml` pass.
  - [ ] Sandboxed upgrade test from `v0.1.2` -> `v0.2.0` passes (idempotent config patches, atomic binary/plugin swap, zero duplicate Hyprland/JSONC entries).
  - [ ] Manual hardware smoke check on Omarchy (PipeWire/ALSA audio, USB MIDI, Quickshell bar widget, dual decks, clip grid).

### Phase 3 — Merge to `main` & Cut `v0.2.0`

- [ ] Merge `release/v0.2.0` into `main` using a **true merge commit (NO squash-merge)** so `#516` (`79bfbd6`) (or `#505`) is a true git ancestor of `main`.
- [ ] Run `bash scripts/release-local.sh --tag v0.2.0` (following [docs/RELEASING.md](../docs/RELEASING.md)) on a Linux `x86_64` build host and confirm local checks, container ABI build, and sandboxed installer E2E pass.
- [ ] Run `bash scripts/release-local.sh --tag v0.2.0 --publish` to create annotated tag `v0.2.0`, push atomically, publish the GitHub Release with tarball, `install.sh`, and `SHA256SUMS`, and verify public HTTPS downloads.

### Phase 4 — Retarget Surviving PRs First, Then Batch-Close Superseded PRs

**Critical GitHub ordering rule:** Retarget surviving child PRs to `main` **BEFORE** deleting their old base branch (`fix/human-ui` or `stack/issue-133-linux-backends`). Deleting a PR's base branch on GitHub automatically closes the child PR.

- [ ] **Step 4.1 — Retarget surviving downstream roots to `main`:**
  - If Option A (`#516`) landed: retarget **`#518 (craft/shared-ui)`** and **`#520 (craft/native-plugins)`** to `--base main`.
  - If Option B (`#505`) landed: retarget **`#500 (stack/remaining-backlog)`** to `--base main`.
- [ ] **Step 4.2 — Dry-run preview before closing superseded PRs or deleting branches:**

<details>
<summary>Read-only dry-run preview & safe batch-close commands (Option A: #358..#516)</summary>

```bash
# 1. Retarget surviving craft/* root PRs BEFORE deleting any branch:
gh pr edit 518 --repo michaelmonetized/omatainer --base main
gh pr edit 520 --repo michaelmonetized/omatainer --base main

# 2. Dry-run preview: refresh origin/main and list open PRs whose head commit is now an ancestor of origin/main
git fetch origin --prune
gh pr list --repo michaelmonetized/omatainer --state open --limit 250 \
  --json number,headRefName,headRefOid,title \
  | python3 -c '
import json, subprocess, sys
prs = json.load(sys.stdin)
for p in sorted(prs, key=lambda x: x["number"]):
    rc = subprocess.run(
        ["git", "merge-base", "--is-ancestor", p["headRefOid"], "origin/main"],
        stderr=subprocess.DEVNULL,
    ).returncode
    if rc == 0:
        print("SUPERSEDED #{number} ({headRefName}) — {title}".format(**p))
'

# 3. Only after inspecting the preview list, close each superseded PR with a reference note:
# gh pr close <num> --repo michaelmonetized/omatainer \
#   --comment "Consolidated and shipped on main in v0.2.0 (<release-url>). Closing as superseded."

# 4. Delete ONLY the remote head branches of explicitly closed superseded PRs
#    (NEVER wildcard-delete backup/m1pro16-20261125/* or active craft/* branches).
```

</details>

- [ ] **Step 4.3 — Post-release housekeeping:**
  - Close the 20 `v0.1.1`-resolved issues (`#2`, `#26`–`#32`, `#34`, `#36`, `#45`–`#47`, `#66`, `#74`, `#79`, `#90`–`#93`) and any issues resolved in `v0.2.0`.
  - Decide whether to retain or annotate the historical `controller-profiles-1.0.0` pre-release tag (now an ancestor of `main` under Option A).
  - Keep the `156` `backup/m1pro16-20261125/*` branches untouched as a read-only safety net until `v0.2.0` has been verified live (archive as lightweight tags before ever pruning).
  - Delete this ephemeral `drafts/pr-consolidation-plan.md` file (and remove its links in `drafts/README.md` and `drafts/triage-issues-and-prs.md` so `check-release-integrity.py` stays green) once `v0.2.0` is live and superseded PRs are closed.

---

## Recommended Repository-Level Release Guardrails

To harden the GitHub Actions release trust boundary on `michaelmonetized/omatainer` beyond workflow-level checks:

1. **Tag Protection Ruleset (`refs/tags/v*`):** Block tag deletion and non-fast-forward updates on `v*` tags so published releases remain immutable at the Git layer.
2. **Protected GitHub Actions Environment (`release`):** Optionally attach `environment: release` to `publish-release` restricted to `main` and `v*` tags, preventing any non-default branch from running a modified workflow with `contents: write`.
