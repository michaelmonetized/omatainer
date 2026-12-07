# Changelog

All notable changes to Omatainer are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.1.2] - 2026-12-06

Prebuilt Linux `x86_64` releases and a no-Rust installer for 64-bit Intel/AMD Linux desktops (Ubuntu 22.04+, Debian 12+, Fedora 36+, Arch, and Omarchy).

### Added
- **Reproducible Linux `x86_64` container release pipeline (`scripts/release-local.sh`, `docs/RELEASING.md`)**: Added a local Podman/Docker release workflow with shared deterministic packaging (`scripts/package-release.sh`), `glibc <= 2.35` compatibility builds inside a digest-pinned Ubuntu 22.04 container, ELF ABI and sandboxed installer verification, `SHA256SUMS` generation, bundled `THIRD_PARTY_LICENSES.txt` alongside `LICENSE` (MIT), and `.github/workflows/release.yml` kept as a matching reference specification.
- **Prebuilt no-Rust installer (`install.sh`)**: Added root `install.sh` (also attached to each GitHub Release) supporting `--bin-only`, `--dry-run`, `--version <tag>`, `--from-dir <dir>`, `--from-source`, and offline installation inside unpacked release tarballs, with HTTPS-only redirect verification (`curl` and `wget`), strict SHA-256 verification, tar entry-type/path validation, and clean delegation to `scripts/install-omarchy.sh`.
- **Tarball & custom-binary installer support**: Added `--binary <path>` and automatic unpacked-tarball detection to `scripts/install-omarchy.sh`, plus pre-commit `omatainer --version` smoke-test verification on the target filesystem with actionable compatibility diagnostics.
- **Prebuilt-first documentation**: Updated `README.md` to lead with the no-Rust prebuilt Linux `x86_64` install and 10-second first-sound quickstart, keeping source builds and runtime dependencies cleanly separated.

### Fixed
- **Vanilla Hyprland false Omarchy detection**: Restricted Omarchy auto-detection in `scripts/install-omarchy.sh` to actual Omarchy markers (`omarchy` CLI, `~/.config/omarchy`, or `hyprland.lua`) instead of bare `~/.config/hypr`, and changed standalone Linux installation output from a stderr warning to normal info output.
- **Installer hardening & post-install UX**: Refused root execution, hardened source-asset copies (`cp -P --`, non-symlink regular file checks, isolated `python3 -I -B`), eliminated per-process `stat` forks in `restart_stale_follower()`, fixed split `stdout`/`stderr` warning output, and added desktop launcher, `PATH`, upgrade, and first-sound instructions to the install summary.

### Upgrading from `v0.1.1`
- No audio engine, DSP, MIDI, or UI behavior changed between `v0.1.1` and `v0.1.2`. Upgrading is optional, safe in-place, and preserves existing Omarchy/Hyprland configuration; restart any open Omatainer window after upgrading.

### Included from `v0.1.1`
- Dual DJ decks (spinning platters, 3-band waveforms, pitch lock, match, loops, hot cues, 3-band EQ/cut/solo), 8×8 session clip launcher, 16-pad sampler & synth, 13-device stackable per-track/scene FX rack, background-scanned `~/Music` crate with built-in stems, built-in USB class-compliant MIDI maps, hardened Unix-socket CLI/IPC, transactional Omarchy + standalone Linux install, and live Omarchy theme/font sync + Quickshell bar widget.

## [0.1.1] - 2026-12-06

First tagged public release on `main`, focused on reliable installation across Omarchy and standalone Linux desktops, first-run stability, CLI/IPC hardening, and accurate quickstart documentation.

### Added
- **Standalone Linux installer support**: `scripts/install-omarchy.sh` now supports `--bin-only`, `--skip-build`, `--dry-run`, and `--help`, checking build prerequisites (`cargo`, `cc`, `pkg-config`, `alsa`) with distro-specific install hints for Arch/Omarchy, Debian/Ubuntu, and Fedora.
- **Transactional install with rollback**: Extracted Omarchy/Hyprland config patching into `scripts/patch-omarchy-configs.py` with full JSONC comment handling, `shell.json` layout checks, atomic file writes, same-filesystem Quickshell plugin validation/swap, and automatic rollback on failure or signal interruption (`scripts/test-install.sh`).
- **CLI flags & IPC controls**: Added `omatainer --help`, `omatainer --version`, `omatainer ctl --help`, `omatainer ctl fx-track <1..=8>`, `omatainer ctl fx-add <name>`, `omatainer ctl fx-close`, and `OMATAINER_RUNTIME_DIR` runtime-directory override.
- **Compact status bar & UI discoverability**: Added a slim top status bar displaying clickable `PLAY`/`STOP`, BPM and bar.beat, explicit `AUDIO <rate>` / `SILENT` status, live load/error messages, and `MIDI` / `? Keys` toggles, plus hover tooltips on platters, hot cues, EQ/gain rotaries, and sequencer cells.
- **Expanded Linux audio support & silent-mode fallback**: Added `F64`, `I32`, `U32`, `I8`, and `U8` sample format support plus `supported_output_configs` fallback for USB DACs/DJ interfaces, and non-fatal silent-mode fallback when no PipeWire/ALSA device is available.
- **README quickstart & screenshots**: Rewrote `README.md` with real desktop and bar-widget screenshots, a 2-minute Linux/Omarchy quickstart, accurate controls table, troubleshooting guide, and an honest `v0.1.1` vs PR #500+ roadmap breakdown.

### Fixed
- **P0 crash on out-of-bounds scene index (#2)**: Validated scene indexes (`1..=8` on CLI, `0..8` in IPC and engine) across `LaunchScene`, `AddScene`, `ToggleScene`, `RestartScene`, and `FireClip`.
- **Atomic executable replacement & transactional rollback (#26, #27, #90)**: Staged binary replacement with `mktemp` + `mv -f` (preventing `ETXTBSY` when `omatainer` / `ctl follow` is running), removed hardcoded user `HOME` fallback, fixed theme hook runtime path, and surfaced Hyprland `reload` / new `configerrors` failures with automatic rollback.
- **Strict, bounded Unix-socket IPC & private runtime isolation (#28, #29, #30, #31, #32, #91, #92, #93)**:
  - Fixed `ctl follow` to send valid JSON `{"op":"status"}` over a persistent connection with reconnect backoff and clean `BrokenPipe` exit.
  - Rejected malformed JSON, unknown ops, and invalid/out-of-range arguments with `{"ok":false,"error":"..."}` and non-zero CLI exit codes.
  - Enforced 5s read/write timeouts, 8 KiB max request lines (disconnecting oversized frames), and a 32-client concurrency cap.
  - Bound `UnixListener` synchronously on startup inside a validated `0700` private user directory (`0600` socket) guarded by a `File::try_lock()` lockfile so live sockets are never unlinked on slow responses.
  - Wired `ctl reload-theme` to trigger immediate theme and font reload in the GUI.
- **Built-in crate stems failing to load (#34)**: Replaced broken `Path::starts_with("builtin:")` check with a typed `LibSource` enum so `"Drums (session)"` and `"Harmony (session)"` load reliably onto Decks A and B.
- **Startup freeze scanning `~/Music` (#36)**: Moved directory walking and sorting onto a background worker with symlink deduplication and virtualized crate rows (`ScrollArea::show_rows`).
- **Invisible status messages & hijacked typing (#45, #46)**: Surfaced load/decode/compose status in the top bar, suppressed global transport shortcuts while typing in crate search, and added stepped `Escape` focus/dialog dismissal.
- **Restored documented keyboard shortcuts (#74)**: Wired `1–8` scene launch, `W`/`O` deck sync (computing target `sync_bpm` from the opposing deck or session BPM), `[`/`]` crossfader steps, `Up`/`Down` crate navigation, `/` and `Ctrl+F` search focus, `F`/`Shift+F` deck loading, and deduplicated `?`/`F1` help toggle.
- **Theme color UTF-8 panic & Omarchy font loading (#47, #79)**: Made `parse_hex` strictly ASCII-safe for 6/8-digit hex colors and added non-blocking `omarchy font current` + `fc-match` SFNT-validated font loading with Unicode symbol fallback.
- **Quickshell plugin reliability & accessibility (#66)**: Fixed `Service.qml` `scene(n)` forwarding with strict `1..=8` validation and a serialized FIFO command queue; hardened `BarWidget.qml` with `Text.PlainText`, explicit tooltips/labels, error visibility, and `Accessible` properties.
- **Audio snapshot contention**: Switched `Sample.peaks` to `Arc<Vec<[f32; 3]>>`, used non-blocking `publish_try()` in the real-time audio callback, and removed unused `arc-swap`/`rtrb` manifest dependencies.

## [0.1.0] - 2026-09-30

- Initial public release on `main` (`cae546c`, untagged): dual-deck DJ surface, 8×8 session clip launcher, 16-pad sampler, per-track/scene FX chain, USB class-compliant MIDI profiles, Omarchy theme integration, and Quickshell bar widget.

> Note: The tag `controller-profiles-1.0.0` exists on an unmerged development branch (`stack/producer-dj-completion`), not on `main`. See [README.md](README.md#current-release-v01x-vs-roadmap-pr-500) for how the `v0.1.x` releases relate to the stacked development branches (`#358`–`#540`).

[0.1.2]: https://github.com/michaelmonetized/omatainer/compare/v0.1.1...v0.1.2
[0.1.1]: https://github.com/michaelmonetized/omatainer/compare/cae546c...v0.1.1
[0.1.0]: https://github.com/michaelmonetized/omatainer/commit/cae546c
