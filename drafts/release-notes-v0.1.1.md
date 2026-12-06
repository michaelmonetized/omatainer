# Omatainer v0.1.1 — First Tagged Public Release

Omatainer is a **Linux DAW, 8×8 clip launcher, 16-pad sampler, and dual-deck live DJ surface written in Rust**, with USB class-compliant MIDI, PipeWire/ALSA audio, and optional Omarchy/Hyprland integration.

`v0.1.1` is the first tagged public release on `main`. It hardens installation for both Omarchy and standalone Linux desktops, eliminates the top first-run crash and usability bugs from the initial `0.1.0` commit (`cae546c`), and adds a clear quickstart with real screenshots.

![Omatainer main desktop window showing dual DJ decks with spinning platters and 3-band waveforms, 16-pad sampler, track crate, 8x8 session clip grid, and top status bar](https://raw.githubusercontent.com/michaelmonetized/omatainer/v0.1.1/docs/screenshots/omatainer-main.png)

## Highlights

- **2-minute install on Omarchy or any Linux desktop**: `scripts/install-omarchy.sh` now supports `--bin-only` (standalone Linux without Omarchy/Hyprland/Python), `--skip-build`, `--dry-run`, `--help`, distro prerequisite hints, atomic binary replacement while running, and transactional rollback on failure.
- **Safer, faster first run**: Async `~/Music` scanning, working built-in `"Drums (session)"` and `"Harmony (session)"` crate stems, a slim top status bar with clickable `PLAY`/`STOP` and `AUDIO`/`SILENT` status, hover tooltips for hidden mouse gestures, and non-fatal silent mode if PipeWire/ALSA has no active output device.
- **Hardened CLI & Unix-socket IPC**: Added `--help`, `--version`, `ctl --help`, strict JSON/argument validation, private `0700` runtime directory isolation (`OMATAINER_RUNTIME_DIR` override), `File::try_lock()` single-instance ownership, persistent `ctl follow`, and real `ctl reload-theme`.
- **Broader Linux audio compatibility**: Supports `F32`, `F64`, `I16`, `U16`, `I32`, `U32`, `I8`, and `U8` audio formats plus `supported_output_configs` fallback for USB DACs and DJ interfaces.

## Install & Quickstart

**Omarchy** (full desktop + Hyprland + Quickshell bar widget):

```bash
git clone https://github.com/michaelmonetized/omatainer.git
cd omatainer
./scripts/install-omarchy.sh
```

**Any other Linux desktop** (binary + `.desktop` launcher + icon only):

```bash
git clone https://github.com/michaelmonetized/omatainer.git
cd omatainer
./scripts/install-omarchy.sh --bin-only
```

Press **Space** to play the built-in 4-track house sketch, click either platter (or press **Q** / **P**) to spin Decks A and B, press **?** or **F1** for shortcuts, or drop WAV/MP3/FLAC/OGG/AIFF/M4A/AAC files onto a deck.

## Bug Fixes

- **Engine & Audio**: Rejected out-of-bounds scene indexes across CLI, IPC, and engine (`#2`); updated Deck Sync (`W`/`O`) to target the opposing deck's pitched BPM (or session BPM); reduced RT snapshot overhead (`Arc` waveform peaks and non-blocking `publish_try()`).
- **Installer**: Atomic binary staging (`#26`), transactional multi-file backup/rollback with `scripts/patch-omarchy-configs.py` (`#27`), strict Hyprland `reload` / new `configerrors` validation (`#90`), and standalone Linux support.
- **CLI & IPC**: Strict JSON/range validation and non-zero exit codes (`#28`, `#92`), synchronous IPC bind (`#29`), 5s read/write timeouts + 8 KiB request cap + 32-client limit (`#30`), lock-protected live socket preservation (`#31`), `0700` fallback runtime directory (`#32`), valid JSON in persistent `ctl follow` (`#91`), and real `ctl reload-theme` (`#93`).
- **UI, Theme & Plugin**: Typed built-in crate stems (`#34`), background `~/Music` scanner + virtualized rows (`#36`), visible status bar (`#45`), text-input shortcut gating + stepped `Escape` (`#46`), UTF-8 safe `colors.toml` hex parsing (`#47`), `Service.qml` `scene(n)` forwarding & FIFO queue + `BarWidget.qml` accessibility (`#66`), restored documented shortcuts (`#74`), and non-blocking `omarchy font current` / `fc-match` SFNT-validated font loading (`#79`).

Full details: [CHANGELOG.md](https://github.com/michaelmonetized/omatainer/blob/v0.1.1/CHANGELOG.md) · [Control Contract](https://github.com/michaelmonetized/omatainer/blob/v0.1.1/CONTRACT.md) · [Full Commit Diff (`cae546c...v0.1.1`)](https://github.com/michaelmonetized/omatainer/compare/cae546c...v0.1.1)

## What's Next

Larger features under development on stacked development branches (including PR #500 and downstream branches) — such as native project save/load, undo history, Arrange timeline, Piano Roll, hardware controller feedback, and PipeWire/JACK graph routing — are tracked separately for `v0.2.0`.

---

## Maintainer Checklist (Do NOT include below this line in the published GitHub Release)

### Suggested GitHub Repo "About" & Topics
- **Description:** `Linux DAW, 8×8 clip launcher, and dual-deck live DJ surface in Rust with USB MIDI, PipeWire/ALSA audio, and Omarchy/Hyprland integration`
- **Topics:** `rust`, `daw`, `dj`, `linux`, `linux-audio`, `midi`, `pipewire`, `alsa`, `hyprland`, `omarchy`

### Tag & Release Commands
```bash
git tag -a v0.1.1 -m "omatainer v0.1.1"
git push origin v0.1.1
# Strip everything from the --- separator onward before publishing:
sed '/^---$/,$d' drafts/release-notes-v0.1.1.md | gh release create v0.1.1 \
  --title "omatainer v0.1.1" \
  --notes-file -
```
