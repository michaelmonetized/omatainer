# Omatainer Open Issues & PRs Triage

**Snapshot timestamp (UTC):** `2026-12-06T18:39:47Z`  
**Repository:** `michaelmonetized/omatainer`  
**Default branch (`origin/main`):** `cae546c` ("Initial public release of omatainer", 2026-09-30, untagged)  
**Existing tag:** `controller-profiles-1.0.0` (points to an unmerged `stack/*` commit, not on `main`)

> This file is a review-only triage artifact for Michael. No GitHub issues, PRs, labels, comments, or releases were modified externally.

---

## 1. Executive Summary

- **174 open PRs** (`151` non-draft / `23` draft; `1` conflicting: **PR #529**) form a **single stacked DAG** rooted at **PR #358** (`base: main <- stack/issue-2-scene-index`). Zero PRs have been merged into `main`.
- **361 open issues** (`83` `bug` [1 P0, 46 P1, 35 P2, 1 P3], `275` `enhancement`, `3` unlabeled: `#508`, `#515`, `#517`).
- **Adoption blocker:** Anyone visiting `github.com/michaelmonetized/omatainer` today clones `main` (`cae546c`) and hits critical install/first-run bugs (P0 scene abort, non-atomic installer crashing on non-Omarchy/fresh installs, broken built-in crate stems, invisible status bar, typing hijacked by shortcuts, stale README with no screenshots) and sees zero tagged releases.
- **Recommended two-step release path:**
  1. **Ship `v0.1.1` now** directly on `main` and tag/publish `v0.1.1`. This immediately gives Linux/Omarchy users a clean, tested, documented first tagged release without blocking on 500k+ lines of unmerged stacked branches.
  2. **Consolidate the `stack/*` + `craft/*` DAG for `v0.2.0`**, rather than merging 174 stacked PRs individually (see Section 2.3).

---

## 2. Open Pull Requests Triage (174 Open PRs)

### 2.1 Dependency Graph & Cumulative Diff Sizes (Verified via `gh` + `git diff --shortstat`)

| Layer / Track | PR Range | Count | Draft / Ready | Mergeable | Cumulative diff vs `origin/main` | Summary |
| --- | --- | ---: | --- | --- | --- | --- |
| **Root PR** | `#358` | 1 | 1 Ready | MERGEABLE | `stack/issue-2-scene-index` | Only open PR targeting `main` directly |
| **Linear Bug + Feature Spine (post-root)** | `#359`–`#499`, `#501`–`#505` | 146 | 146 Ready | All MERGEABLE | `main..#505`: 730 files, `+206,931 / -2,186` | One-PR-per-issue fixes (`#3`–`#133`) ending at `stack/issue-133-linux-backends` |
| **Consolidated Backlog (PR #500)** | `#500` | 1 | **1 Draft** | MERGEABLE | Base-relative (`#505..#500`): 313 files, `+72,490 / -1,444`; Cumulative (`main..#500`): 850 files, `+278,079 / -2,288` | Live-set preload/fade (`#136`), track gain (`#141`), key analysis (`#142`), smart crates, waveform updates |
| **Hardware Resurrection** | `#509` | 1 | **1 Draft** | MERGEABLE | `main..#509`: 885 files, `+289,343 / -2,537` | Native original NS7 ALSA driver + Pioneer DDJ-SP1 / APC40 mkII / MPD232 stage controls (child of `#500`) |
| **App Completion** | `#510` | 1 | **1 Draft** | MERGEABLE | `main..#510`: 1,367 files, `+500,347 / -2,640` | Producer migration, DJ onboarding, live-release qualification (child of `#509`) |
| **Human UI Simplification** | `#516` | 1 | 1 Ready | MERGEABLE | `main..#516`: 1,367 files, `+500,882 / -2,639` | Simplifies workspace menus and recovery dialogs (child of `#510`; branch point for `craft/*`) |
| **Craft Track A (Shared UI & Keyboard)** | `#518`, `#519`, `#531`, `#534`, `#540` | 5 | 2 Ready, 3 Draft | All MERGEABLE | Forks off `#516` (`fix/human-ui`) | Track inspector, saved workspaces, keyboard authoring |
| **Craft Track B (Plugins, Delivery, Routing, Suite)** | `#520`–`#530`, `#532`–`#533`, `#535`–`#539` | 18 | 1 Ready (`#527`), 17 Draft | **1 CONFLICTING (`#529`)** | Forks off `#516`, branches at `#523` & `#530` | CLAP/LV2 hosting, RF64/AIFF/5.1/7.1 audio delivery, surround routing, suite fixtures |
| **Total** | **`#358`–`#540`** | **174** | **151 Ready, 23 Draft** | **173 MERGEABLE, 1 CONFLICTING** | — | Single DAG rooted at `#358` |

### 2.2 Deep Dive on PR #500 (`stack/remaining-backlog`)

- **Base branch:** `stack/issue-133-linux-backends` (PR `#505`), NOT `main`.
- **State:** `OPEN`, `isDraft: true`, `mergeable: MERGEABLE`, last updated `2026-10-05`.
- **Ancestry note:** `origin/stack/issue-134-variable-grid` is an ancestor of `origin/stack/remaining-backlog` (`git merge-base --is-ancestor` = true), whereas `origin/stack/issue-135-waveform-grid` is a separate sibling fork (not an ancestor; its finished waveform work was consolidated into `#500`).
- **Downstream dependents:** PR `#509` (`stack/hardware-resurrection`) → PR `#510` (`stack/app-completion`) → PR `#516` (`fix/human-ui`) → all 23 `craft/*` PRs (`#518`–`#540`).
- **Recommendation for PR #500:**
  - **Do NOT close or merge PR #500 yet** — `v0.1.1` intentionally ships standalone install/first-run fixes on `main` without superseding `#500`.
  - Keep `#500` as a draft until the base spine `#358`–`#505` is consolidated/merged (or superseded by a single clean `v0.2.0` integration branch starting from `#505` or `#516`).
  - **Action needed on PR #529 (`craft/routing-depth`):** Rebase `#529` onto `craft/routing-capture` (`#525`) when resuming the surround-routing track; it is currently the only `CONFLICTING` PR in the repo. *(Superseded — do **not** rebase `#529`; 10 downstream `craft/*` branches descend from it. See [pr-consolidation-plan.md](pr-consolidation-plan.md#3-handling-529-craftrouting-depth-vs-525-craftrouting-capture-do-not-rebase-529).)*

### 2.3 Recommended Post-`v0.1.1` PR Consolidation Strategy (For Michael)

> **Updated execution guide:** See [pr-consolidation-plan.md](pr-consolidation-plan.md) for the verified post-`v0.1.1`/`v0.1.2` `release/v0.2.0` consolidation procedure, conflict policy, `#529` ancestry analysis, and safe GitHub PR/branch cleanup order.

1. **Ship `v0.1.1` on `main` and publish the `v0.1.1` release** (fast, low-risk public adoption milestone).
2. **Audit whether `#505` (`stack/issue-133-linux-backends`) or `#516` (`fix/human-ui`) is the intended `v0.2.0` cutline** (note: `#516` is the latest non-draft tip on the main spine and matches the Oct 11 local desktop build).
3. **Create a single `release/v0.2.0` integration branch** cleanly incorporating the chosen cutline (`#505` or `#516`) with `v0.1.1`'s installer/README/quickstart improvements preserved, then close superseded intermediate `stack/issue-*` PRs in batch once `v0.2.0` lands.

---

## 3. Open Issues Triage (361 Open Issues)

### 3.1 Issues Fixed Directly in `v0.1.1` — 20 Issues

| Priority | Issues | Summary |
| --- | --- | --- |
| **P0** | `#2` | Out-of-bounds scene index panic (`SIGABRT`) across CLI, IPC, and engine |
| **P1** | `#26`, `#27`, `#28`, `#29`, `#30`, `#31`, `#32`, `#34`, `#36`, `#45`, `#46`, `#47`, `#90` | Atomic executable install, transactional rollback, Hyprland validation, strict/bounded/sync IPC, live-socket lock ownership, private `0700` runtime dir, typed built-in crate stems, async `~/Music` scan, visible status bar, typing focus guard, UTF-8 safe hex colors |
| **P2** | `#66`, `#74`, `#79`, `#91`, `#92`, `#93` | `Service.qml` `scene(n)` forwarding, restored documented shortcuts (`1–8`, `W`/`O`, `[`/`]`, `F`, `?`/`F1`), Omarchy font loading via `fc-match`, valid `ctl follow` JSON, strict IPC argument types, real `ctl reload-theme` |

*(Note: Michael can optionally close or label these 20 issues, noting that `#33` [shell control result reporting] was also substantially improved via `Service.qml`'s serialized FIFO queue.)*

### 3.2 Remaining Open Bug Issues Already Addressed in Unmerged `stack/*` PRs — 63 Bugs

- **Audio engine P1/P2 bugs (`#3`–`#25`, `#48`–`#63`):** 39 real-time DSP, voice release, stereo EQ/filter, FX state/allocation, and MIDI scheduler fixes sitting mergeable in PRs `#359`–`#381` and `#404`–`#419`.
- **Integration, library, MIDI & UI P1–P3 bugs (`#33`, `#35`, `#37`–`#44`, `#64`–`#65`, `#67`–`#73`, `#75`–`#78`, `#80`):** 24 bugs sitting mergeable in PRs `#389`, `#391`, `#393`–`#400`, `#420`–`#421`, `#423`–`#429`, `#431`–`#434`, `#436`.
- **Recommendation:** Tag with milestone `v0.2.0` so they close automatically when the `stack/*` spine merges.

### 3.3 Enhancement & Unlabeled Backlog — 278 Issues

- **P0 Professional Parity Enhancements (15 issues):** `#81`, `#82`, `#83`, `#94`, `#95`, `#96`, `#97`, `#129`, `#130`, `#131`, `#176`, `#177`, `#178`, `#179`, `#511` — most (`#81`–`#131`, `#511`) already have implementations in `#437`–`#510`.
- **P1–P3 Roadmap Enhancements (260 issues):** `#1` (umbrella tracker) and `#84`–`#357` (production devices, arrange timeline, piano roll, stems, modular/Push/video/collaboration workflows).
- **Recent Unlabeled Issues (3 issues):**
  - `#508` — Resurrect original NS7 and stage controllers on Linux/Asahi (linked to draft PR `#509`; keep open for remaining hardware/platter acceptance).
  - `#515` — Simplify the workspace and recovery dialogs (addressed by ready PR `#516`).
  - `#517` — Close workspace and workflow gaps found in the Craft comparison (tracked by `craft/*` PRs `#518`–`#540`).
- **Recommendation:** Apply milestones (`v0.2.0` for `#81`–`#133`, `#508`, `#511`, `#515`; `backlog / future` for `#134`–`#357`, `#517`) so external contributors can immediately distinguish active release bugs from long-term roadmap items.

---

## 4. Draft Comments (Ready for Michael to Review — NOT Posted)

### 4.1 Draft Comment for PR #500 (`stack/remaining-backlog`)

> Keeping this draft parked while we cut a clean `v0.1.1` tag off `main` with standalone Linux/Omarchy install fixes, CLI/IPC hardening, and README quickstart + screenshots.
>
> Next step for `#500` (and downstream `#509` / `#510` / `#516`): consolidate the base spine (`#358`–`#505`) onto `main` into a staged `v0.2.0` integration branch rather than merging 170+ stacked PRs individually. No changes needed in this PR right now.

### 4.2 Draft Closing Note for `v0.1.1` Resolved Issues (`#2`, `#26`–`#32`, `#34`, `#36`, `#45`–`#47`, `#66`, `#74`, `#79`, `#90`–`#93`)

> Fixed on `main` in `v0.1.1` (see `CHANGELOG.md` and the `v0.1.1` release notes). Regression tests are included under `cargo test` and `scripts/test-install.sh`. Please reopen if you still reproduce this on `v0.1.1`.
