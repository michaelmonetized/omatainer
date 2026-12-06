# omatainer

**Open-source Linux DAW, 8×8 clip launcher, 16-pad sampler, and dual-deck live DJ software written in Rust** — built for PipeWire/ALSA audio, USB class-compliant MIDI controllers, and native Omarchy / Hyprland integration (or standalone Linux desktops).

![Omatainer main Linux DAW and dual-deck DJ desktop window showing Decks A and B with spinning platters and 3-band vertical waveforms, crossfader, 16-pad sampler, track crate with built-in stems, 8x8 session clip grid, and top status bar](docs/screenshots/omatainer-main.png)

*Main workspace (`v0.1.1`): dual DJ decks with 3-band vertical waveforms, 16-pad sampler, searchable crate, 8×8 session clip launcher, and live transport/audio status bar.*

```bash
git clone https://github.com/michaelmonetized/omatainer.git
cd omatainer
./scripts/install-omarchy.sh              # Omarchy + Hyprland + Quickshell bar chip
# On any other Linux desktop, run: ./scripts/install-omarchy.sh --bin-only
```

## Contents

- [Quickstart (Linux & Omarchy)](#quickstart-linux--omarchy)
- [Workspace Regions](#workspace-regions)
- [Controls & Shortcuts](#controls--shortcuts)
- [Per-Track & Scene FX Rack](#per-track--scene-fx-rack)
- [Shipped in v0.1.1 vs Roadmap (PR #500+)](#shipped-in-v011-vs-roadmap-pr-500)
- [Supported USB MIDI Controllers](#supported-usb-midi-controllers)
- [CLI & Unix Socket IPC](#cli--unix-socket-ipc)
- [Troubleshooting](#troubleshooting)
- [Paths & Verification](#paths--verification)

## Quickstart (Linux & Omarchy)

### 1. Prerequisites

You need a Rust toolchain (`cargo`), a C compiler (`cc`), `pkg-config`, and ALSA development headers (PipeWire's ALSA compatibility works out of the box):

| Distro | Install command |
| --- | --- |
| **Omarchy / Arch Linux** | `sudo pacman -S rust base-devel pkgconf alsa-lib` |
| **Debian / Ubuntu** | `sudo apt install cargo build-essential pkg-config libasound2-dev` |
| **Fedora** | `sudo dnf install cargo gcc pkgconf-pkg-config alsa-lib-devel` |

### 2. Install or Run from Source

- **Omarchy desktop (recommended on Omarchy):**
  ```bash
  ./scripts/install-omarchy.sh
  ```
  Builds a release binary, atomically installs `~/.local/bin/omatainer`, installs the desktop entry/icon, validates and installs the Quickshell bar widget, patches Hyprland rules/keybinds and the theme-reload hook transactionally (with automatic rollback on failure). Use `--dry-run` to preview without changing any files, or `--skip-build` to reuse an existing release binary.
- **Standalone Linux desktop (GNOME, KDE, Sway, Hyprland without Omarchy, X11/Wayland):**
  ```bash
  ./scripts/install-omarchy.sh --bin-only
  ```
  Installs `~/.local/bin/omatainer`, a desktop launcher with an explicit `Exec=` path, the SVG icon, and `~/.config/omatainer/` (no `python3`, Omarchy, or Hyprland required).
- **Run directly without installing:**
  ```bash
  cargo run --release
  ```

### 3. Make Sound in 10 Seconds (No Files Needed)

1. Launch `omatainer` (or press **`SUPER+O`** on Omarchy). The default session loads a 4-track house sketch (*House Kit*, *Bassline*, *Stab*, *Pad*) and preloads built-in drum and harmony stems onto Decks A and B.
2. Press **`SPACE`** (or click **PLAY** in the top bar) to start the session. Press **`1`** or **`2`** to switch scenes.
3. Click either platter (or press **`Q`** / **`P`**) to play Decks A and B, drag the crossfader (or press **`[`** / **`]`**), play the 16 sampler pads, or drag and drop `.wav`, `.mp3`, `.flac`, `.ogg`, `.aiff`, `.m4a`, or `.aac` tracks onto either half of the window. Tracks in `~/Music` are indexed automatically in the background.

## Workspace Regions

Omatainer runs one clock and one mixer in a single window — decks are live mixer buses alongside the clip launcher:

1. **Top status bar**: Clickable `PLAY`/`STOP` toggle, tempo and `bar.beat` counter, explicit `AUDIO <rate>` or `SILENT` status indicator, live load/compose messages, and `MIDI` / `? Keys` toggles.
2. **Dual DJ decks (top row)**: Pitch lock (`L`), pitch fader and range (`8`/`16`/`50`), 8 hot cues, bass/mid/treble/gain rotaries (click to cut, right-click to solo), spinning BPM/remaining-time platters, loop/quantize/match controls, side-by-side 3-band vertical waveforms, and crossfader.
3. **16-pad sampler (upper middle)**: Three built-in sample banks (`Kit`, `Perc`, `Hits`) plus playable synth modes (`drums`, `analog`, `keys`, `pad`) with octave shift (`^`/`v`). Shift-click any sequencer cell to compose directly from the pads.
4. **Searchable crate (lower middle)**: Built-in stems (`Drums (session)`, `Harmony (session)`) plus background-scanned `~/Music` tracks sorted by BPM → key → title, with `/` or `Ctrl+F` search and `→ A` / `→ B` deck loading.
5. **8×8 session clip grid & FX rack (bottom)**: 8 tracks × 8 scenes with mute/solo track headers, quantized scene launch, one-shot/loop clip triggering, and track gain rotaries (`Ctrl+click` any track gain knob or scene number to swap into the FX chain).

## Controls & Shortcuts

Press **`?`** or **`F1`** inside Omatainer at any time to open the in-app shortcuts window.

| Keys | Action |
| --- | --- |
| `SPACE` | Play / stop session |
| `1–8` | Launch scene 1 through 8 |
| `Q` / `A` / `W` | Deck A play, cue, sync (also selects Deck A) |
| `P` / `L` / `O` | Deck B play, cue, sync (also selects Deck B) |
| `[` / `]` | Nudge crossfader left / right |
| `Up` / `Down` | Move crate selection |
| `/` or `Ctrl+F` | Focus crate search (typing suppresses transport shortcuts) |
| `F` / `Shift+F` | Load selected crate track to active deck / Deck B |
| `?` or `F1` | Toggle shortcuts window |
| `Ctrl+M` | Toggle MIDI devices window |
| `ESC` | Leave search focus, close dialogs, or exit FX chain |
| `SUPER+O` | Launch or focus window (Omarchy Hyprland install) |
| `SUPER+SHIFT+SPACE` | Play / stop session from any workspace (Omarchy Hyprland install) |

<details>
<summary>Mouse gestures reference</summary>

- **Platter**: Click = play/pause · Right-click = cue · Drag = vinyl scratch · Shift-click = unload deck
- **Hot cues (`1`–`8`)**: Click = set or jump · Shift-click = clear cue
- **Deck EQ / gain (`b`, `m`, `t`, `g`)**: Drag = adjust · Click = kill/cut · Right-click = solo band
- **Loop (`I/O`)**: Click = loop in · Right-click = loop out · `×2` / `½` / `↻` reloop 4 bars · `⇄` match favored deck
- **Track header**: Click = mute · Right-click = solo
- **Scene button (`1`–`8`)**: Click = launch/stop · Right-click = restart · Shift-click = layer scene · Ctrl-click = scene FX
- **Clip cell**: Click = fire once · Right-click = fire looping · Shift-click = arm pad compose target
- **Track gain knob**: Drag = gain · Click = mute · Right-click = solo · Ctrl-click = open track FX chain

</details>

## Per-Track & Scene FX Rack

Every track and scene supports a stackable top-to-bottom FX chain (`comp`, `spread`, `balance`, `reverb`, `chorus`, `delay`, `gate`, `arp`, `drive`, `filter`, `eq3`, `eq5`, `eq8`). `Ctrl+click` any track gain rotary (or run `omatainer ctl fx-track 1`) to open its rack; press `ESC` to return to the session grid.

![Omatainer track FX rack showing Drums FX chain with active comp, delay, and reverb devices and wet mix and parameter sliders](docs/screenshots/omatainer-fx.png)

*Per-track FX rack (`Drums fx`): stackable real-time processors with per-device bypass, wet/dry mix, and parameter sliders.*

### Omarchy Bar Widget

On Omarchy, the Quickshell bar widget sits quietly as an `omatainer` chip when idle and expands to live transport/BPM state (`PLAY · 124bpm`) while running, with left-click popup controls, right-click play/stop, and middle-click tap tempo:

![Omatainer Omarchy Quickshell bar widget showing the idle omatainer chip in a dark top bar](docs/screenshots/omatainer-bar-widget.png)

*Omarchy Quickshell bar widget (`plugin/BarWidget.qml`, idle chip): expands to live transport/BPM readout and popup controls when Omatainer is running.*

## Shipped in v0.1.1 vs Roadmap (PR #500+)

Omatainer `v0.1.1` on `main` is a clean, self-contained release focused on immediate playability and reliable Linux/Omarchy installation:

- **Shipped in `v0.1.1` (`main`):** Dual DJ decks (platters, 3-band waveforms, pitch lock, match, loops, hot cues, 3-band EQ/cut/solo), 8×8 session clip launcher, 16-pad sampler & synth with shift-click pad compose, 13-device stackable FX rack, background-scanned crate + built-in stems, built-in USB class-compliant MIDI profiles, strict Unix-socket CLI/IPC, transactional Omarchy + standalone Linux installer, and live Omarchy theme/font sync.
- **In progress on development branches (`PR #500` and downstream `stack/*` / `craft/*` branches — planned for `v0.2.0`):** Arrange timeline view, dedicated Piano Roll editor, native project save/load and undo history, interactive MIDI learn persistence, MIDI clock/LED feedback, JACK/PipeWire graph routing, and original NS7 native kernel/ALSA driver integration. *(Note: the existing `controller-profiles-1.0.0` git tag points to an unmerged development branch, not `main`.)*

## Supported USB MIDI Controllers

Hardware is optional — keyboard and mouse work out of the box. Any USB class-compliant MIDI controller on Linux connects automatically, and built-in starter maps ship in `src/engine/midi.rs` for:

- **Pioneer / AlphaTheta**: DDJ-FX, DDJ-FLX, DDJ-SB, DDJ-SZ, DDJ-400, DDJ-200
- **Akai**: APC Mini, APC40, MPK, MPC, LPD, MPD
- **Numark**: Original NS7 and NS7FX (basic class-compliant MIDI mappings on `v0.1.1`)
- **Generic USB class-compliant MIDI**: Live note input plays the selected track; standard CCs map master (`CC 7`), crossfader (`CC 10`), and filter (`CC 1`)

## CLI & Unix Socket IPC

Omatainer exposes a bounded, private Unix-socket control surface for scripts, keybinds, and the Omarchy shell bar:

```bash
omatainer --version
omatainer --help
omatainer ctl --help
omatainer ctl status
omatainer ctl togglePlay
omatainer ctl scene 1           # Launch scene 1..8
omatainer ctl deckA             # Toggle Deck A playback
omatainer ctl fx-track 1        # Open/toggle Track 1 FX chain
omatainer ctl follow            # Stream JSON status updates
omatainer ctl reload-theme      # Force theme and font reload
omarchy-shell -q omatainer togglePlay
```

## Troubleshooting

- **App opens with `SILENT` in the top bar (no sound):** PipeWire or ALSA reported no default output device. Check `wpctl status` or `pactl info` (ensure PipeWire/WirePlumber is running and an output sink is active), then restart `omatainer`. Omatainer intentionally stays usable in silent mode instead of crashing.
- **`omatainer: command not found` after install:** `~/.local/bin` is not in your shell `$PATH`. Add `export PATH="$HOME/.local/bin:$PATH"` to your shell profile or run `~/.local/bin/omatainer` directly. Desktop launchers installed by `install-omarchy.sh` already embed the full binary path.
- **USB MIDI controller is plugged in but unresponsive:** Press `Ctrl+M` (or click `MIDI` in the top bar) to verify the device is listed. On Linux, ensure your user belongs to the `audio` group (or has PipeWire/ALSA sequencer permissions) and plug in the controller before launching `omatainer`.
- **Launching `omatainer` exits immediately with `info: omatainer is already running`:** Another instance holds `omatainer.lock` in your runtime directory. Switch to the existing window, or isolate a second test instance with `OMATAINER_RUNTIME_DIR="$(mktemp -d)" omatainer`.
- **Omarchy bar chip shows `engine idle`:** Left-click the chip and click **Open** (or press `SUPER+O`). After upgrading, the installer restarts any stale `omatainer ctl follow` worker automatically.
- **`?` does not open shortcuts on a non-US keyboard layout:** Press **`F1`** or click **`? Keys`** in the top-right corner of the status bar.

## Paths & Verification

<details>
<summary>Installed paths and developer test suite</summary>

| Item | Path |
| --- | --- |
| Binary | `~/.local/bin/omatainer` |
| Desktop entry | `~/.local/share/applications/org.omarchy.omatainer.desktop` |
| Control socket | `$XDG_RUNTIME_DIR/omatainer.sock` (or `$OMATAINER_RUNTIME_DIR/omatainer.sock`, fallback `/tmp/omatainer-<uid>/omatainer.sock`) |
| Instance lock | `$XDG_RUNTIME_DIR/omatainer.lock` |
| Config | `~/.config/omatainer/` |
| Quickshell plugin | `~/.config/omarchy/plugins/omatainer/` |
| Omarchy theme | `~/.local/state/omarchy/current/theme/colors.toml` |

Verify audio/control contracts ([CONTRACT.md](CONTRACT.md)) and installer rollback tests locally:

```bash
cargo test --locked
cargo build --release --locked
bash scripts/test-install.sh
```

</details>

See [CHANGELOG.md](CHANGELOG.md) for release history and [LICENSE](LICENSE) (MIT).
