# omatainer

**Open-source Linux DAW, 8×8 clip launcher, 16-pad sampler, and dual-deck Linux DJ software written in Rust** — built for PipeWire/ALSA audio, USB class-compliant MIDI controllers, Wayland/X11 desktops, and optional Omarchy / Hyprland integration.

[Latest Release (Linux x86_64 binary + SHA256SUMS)](https://github.com/michaelmonetized/omatainer/releases/latest) · [Changelog](CHANGELOG.md) · [License (MIT)](LICENSE)

![Omatainer main Linux DAW and dual-deck DJ desktop window showing Decks A and B with spinning platters and 3-band waveforms, crossfader, 16-pad sampler, track crate with built-in stems, 8x8 session clip grid, and top status bar](docs/screenshots/omatainer-main.png)

*Main workspace (`v0.1.x`): dual DJ decks with 3-band vertical waveforms, 16-pad sampler, searchable crate, 8×8 session clip launcher, and live transport/audio status bar.*

```bash
tmp="$(mktemp -d)" && \
  curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL https://github.com/michaelmonetized/omatainer/releases/latest/download/install.sh > "$tmp/install.sh" && \
  bash "$tmp/install.sh"
rm -rf "$tmp"
```

**64-bit Intel/AMD Linux (`x86_64`) · No Rust toolchain, no `sudo`, no `git clone` required.** Works out of the box on Ubuntu 22.04+, Debian 12+, Pop!_OS 22.04+, Linux Mint 21+, Fedora 36+, Arch Linux, and Omarchy (auto-detects Omarchy bar/Hyprland integration). Prefer to inspect first? Read [install.sh](install.sh), use [manual release archive verification](#quickstart-linux--omarchy), pass `--dry-run`, or [build from source](#build-from-source-arm64-older-distros-or-developers).

## Contents

- [Quickstart (Linux & Omarchy)](#quickstart-linux--omarchy)
- [Workspace Regions](#workspace-regions)
- [Controls & Shortcuts](#controls--shortcuts)
- [Per-Track & Scene FX Rack](#per-track--scene-fx-rack)
- [Omarchy Bar Widget](#omarchy-bar-widget)
- [Current Release (v0.1.x) vs Roadmap (PR #500+)](#current-release-v01x-vs-roadmap-pr-500)
- [Supported USB MIDI Controllers](#supported-usb-midi-controllers)
- [CLI & Unix Socket IPC](#cli--unix-socket-ipc)
- [Troubleshooting](#troubleshooting)
- [Paths & Verification](#paths--verification)

## Quickstart (Linux & Omarchy)

### 1. Install Prebuilt Binary (64-bit Intel/AMD Linux — No Rust Required)

The prebuilt Linux `x86_64` binary works out of the box on **Ubuntu 22.04+, Debian 12+, Pop!_OS 22.04+, Linux Mint 21+, Fedora 36+, Arch Linux, and Omarchy** (glibc 2.35+). The installer downloads the ready-to-run app archive and automatically checks its download fingerprint (SHA-256) against the GitHub Release `SHA256SUMS` manifest over HTTPS to confirm the file was not corrupted or tampered with.

**Omarchy or auto-detected standalone Linux (recommended):**

```bash
tmp="$(mktemp -d)" && \
  curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL https://github.com/michaelmonetized/omatainer/releases/latest/download/install.sh > "$tmp/install.sh" && \
  bash "$tmp/install.sh"
rm -rf "$tmp"
```

- On **Omarchy**, this installs `~/.local/bin/omatainer`, the desktop launcher/icon, the Quickshell bar widget, Hyprland window rules/keybinds, and the live theme-reload hook transactionally (with automatic rollback on error).
- On **any other Linux desktop** (GNOME, KDE, Sway, vanilla Hyprland, X11/Wayland), this installs `~/.local/bin/omatainer`, the `.desktop` app launcher, the icon, and `~/.config/omatainer/` cleanly with no Python, Hyprland, or Omarchy files touched.

**Force standalone desktop install (binary + app launcher + icon only):**

```bash
tmp="$(mktemp -d)" && \
  curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL https://github.com/michaelmonetized/omatainer/releases/latest/download/install.sh > "$tmp/install.sh" && \
  bash "$tmp/install.sh" --bin-only
rm -rf "$tmp"
```

**Verify the install** (if `~/.local/bin` is not yet in your shell `$PATH`, run `~/.local/bin/omatainer --version`):

```bash
omatainer --version
```

**Upgrading from `v0.1.1` (or any earlier install):** Re-run the install command above — it fetches the latest installer, updates `~/.local/bin/omatainer` atomically in place, and preserves existing Omarchy/Hyprland configuration. Restart any open Omatainer window afterward to switch to the new version.

### 2. Make Sound in 10 Seconds (No Files Needed)

1. Open **Omatainer** from your desktop application menu (or run `omatainer` in a terminal, or press **`SUPER+O`** on Omarchy). Confirm the top bar shows `AUDIO <rate>` (if it shows `SILENT`, see [Troubleshooting](#troubleshooting)). The default session loads a 4-track house sketch (*House Kit*, *Bassline*, *Stab*, *Pad*) and preloads built-in drum and harmony stems onto Decks A and B.
2. Press **`SPACE`** (or click **PLAY** in the top bar) to start Scene 1. Press **`2`** to switch to the *Fill* drum variation on Track 1 (or `Shift+click` Scene 2 to layer it over Scene 1), and press **`1`** to return to the full sketch.
3. Click either platter (or press **`Q`** / **`P`**) to play Decks A and B, drag the crossfader (or press **`[`** / **`]`**), play the 16 sampler pads, or drag and drop `.wav`, `.mp3`, `.flac`, `.ogg`, `.aiff`/`.aif`, `.m4a`, or `.aac` tracks onto either half of the window. Tracks in `~/Music` (and `~/music`) are indexed automatically in the background.

While Omatainer is open, you can also verify local script/keybind control from a terminal with `omatainer ctl status` (see [CLI & Unix Socket IPC](#cli--unix-socket-ipc)).

<details>
<summary>Manual download & SHA-256 verification (or wget fallback)</summary>

If you prefer to download and inspect the archive yourself from [GitHub Releases](https://github.com/michaelmonetized/omatainer/releases/latest) (ignore GitHub's `Source code` archives unless compiling):

```bash
# Replace vX.Y.Z with the latest tag shown on the Releases page (e.g. v0.1.2)
TAG="vX.Y.Z"
TARBALL="omatainer-${TAG}-x86_64-unknown-linux-gnu.tar.gz"
BASE="https://github.com/michaelmonetized/omatainer/releases/download/${TAG}"

curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSLO "${BASE}/${TARBALL}" && \
  curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSLO "${BASE}/SHA256SUMS" && \
  awk -v f="${TARBALL}" 'substr($0, 67) == f' SHA256SUMS | sha256sum -c - && \
  tar --no-same-owner --no-same-permissions -xzf "${TARBALL}" && \
  cd "omatainer-${TAG}-x86_64-unknown-linux-gnu" && \
  ./install.sh
```

You can also test-drive `./omatainer` directly from the unpacked folder without installing, or pass `./install.sh --bin-only` for standalone Linux.

*(Note: `SHA256SUMS` verifies file integrity against the GitHub Release manifest over HTTPS; it is not an independent GPG/Sigstore signature.)*

**Minimal Ubuntu/Debian without `curl` (`wget` fallback):**

```bash
tmp="$(mktemp -d)" && \
  wget --secure-protocol=TLSv1_2 -qO "$tmp/install.sh" https://github.com/michaelmonetized/omatainer/releases/latest/download/install.sh && \
  bash "$tmp/install.sh"
rm -rf "$tmp"
```

`install.sh` automatically uses `wget` (enforcing HTTPS-only redirects) if `curl` is not installed.

</details>

<details>
<summary>Installer options (--dry-run, --version, --from-dir, --from-source)</summary>

Preview planned actions without modifying any files:

```bash
(
  tmp="$(mktemp -d)" || exit 1
  trap 'rm -rf -- "$tmp"' EXIT
  curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL \
    https://github.com/michaelmonetized/omatainer/releases/latest/download/install.sh > "$tmp/install.sh" && \
    bash "$tmp/install.sh" --dry-run
)
```

Replace `--dry-run` in the command above with any of these options:

| Option | Effect |
| --- | --- |
| `--dry-run` | Preview planned actions without modifying any files |
| `--bin-only` | Force standalone Linux install (binary, `.desktop` launcher, icon, config dir) |
| `--version v0.1.2` | Pin a specific release tag (or set `OMATAINER_VERSION=v0.1.2`) |
| `--help` | Print all installer options and exit |

Offline install from a local directory containing `install.sh`, `SHA256SUMS`, and the release tarball:

```bash
bash ./dist/install.sh --from-dir ./dist
```

Build and install from a local git clone using Cargo:

```bash
git clone https://github.com/michaelmonetized/omatainer.git
cd omatainer
bash ./install.sh --from-source
```

</details>

### Runtime Dependencies (Prebuilt Binary)

Most Linux desktop installations already include these shared libraries. On minimal server/container or bare window-manager installs, ensure you have ALSA audio (`libasound.so.2`), keyboard handling (`libxkbcommon.so.0`), OpenGL/EGL (`libEGL.so.1` / `libGL.so.1`), and your Wayland or X11 client libraries (PipeWire's ALSA compatibility works out of the box):

| Distro | Runtime audio package (if `libasound.so.2` is missing) |
| --- | --- |
| **Omarchy / Arch Linux** | `sudo pacman -S alsa-lib libxkbcommon` |
| **Ubuntu 24.04+** | `sudo apt install libasound2t64 libxkbcommon0` |
| **Debian 12 / Ubuntu 22.04** | `sudo apt install libasound2 libxkbcommon0` |
| **Fedora** | `sudo dnf install alsa-lib libxkbcommon` |

### Build from Source (ARM64, Older Distros, or Developers)

If you are on **ARM / Raspberry Pi / Apple Silicon Linux (`aarch64`)**, an **older Linux distribution** (glibc < 2.35), NixOS/musl, or contributing code, build from source using Rust (`cargo`), a C compiler (`cc`), `pkg-config`, and ALSA development headers:

| Distro | Build prerequisites |
| --- | --- |
| **Omarchy / Arch Linux** | `sudo pacman -S rust base-devel pkgconf alsa-lib` |
| **Debian / Ubuntu** | `sudo apt install cargo build-essential pkg-config libasound2-dev` |
| **Fedora** | `sudo dnf install cargo gcc pkgconf-pkg-config alsa-lib-devel` |

Clone and install on Omarchy (or any auto-detected standalone Linux desktop):

```bash
git clone https://github.com/michaelmonetized/omatainer.git
cd omatainer
./scripts/install-omarchy.sh
```

Force standalone desktop install from source (no Python, Omarchy, or Hyprland required):

```bash
./scripts/install-omarchy.sh --bin-only
```

Run directly from a source checkout without installing:

```bash
cargo run --release
```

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

## Omarchy Bar Widget

On Omarchy, the Quickshell bar widget sits quietly as an `omatainer` chip when idle and expands to live transport/BPM state (`PLAY · 124bpm`) while running, with left-click popup controls, right-click play/stop, and middle-click tap tempo:

![Omatainer Omarchy Quickshell bar widget showing the idle omatainer chip in a dark top bar](docs/screenshots/omatainer-bar-widget.png)

*Omarchy Quickshell bar widget (`plugin/BarWidget.qml`, idle chip): expands to live transport/BPM readout and popup controls when Omatainer is running.*

## Current Release (v0.1.x) vs Roadmap (PR #500+)

The `v0.1.x` releases on `main` are clean, self-contained builds focused on immediate playability and reliable Linux/Omarchy installation (including prebuilt Linux `x86_64` binaries starting in `v0.1.2`):

- **Shipped on `main` (`v0.1.x`):** Dual DJ decks (platters, 3-band waveforms, pitch lock, match, loops, hot cues, 3-band EQ/cut/solo), 8×8 session clip launcher, 16-pad sampler & synth with shift-click pad compose, 13-device stackable FX rack, background-scanned crate + built-in stems, built-in USB class-compliant MIDI profiles, strict Unix-socket CLI/IPC, prebuilt Linux `x86_64` release tarballs + SHA-256 verified `install.sh`, transactional Omarchy + standalone Linux installer, and live Omarchy theme/font sync.
- **In progress on development branches (`PR #500` and downstream `stack/*` / `craft/*` branches — planned for `v0.2.0`):** Arrange timeline view, dedicated Piano Roll editor, native project save/load and undo history, interactive MIDI learn persistence, MIDI clock/LED feedback, JACK/PipeWire graph routing, and original NS7 native kernel/ALSA driver integration. *(Note: the existing `controller-profiles-1.0.0` git tag points to an unmerged development branch, not `main`.)*

## Supported USB MIDI Controllers

Hardware is optional — keyboard and mouse work out of the box. Any USB class-compliant MIDI controller on Linux connects automatically, and built-in starter maps ship in `src/engine/midi.rs` for:

- **Pioneer / AlphaTheta**: DDJ-FX, DDJ-FLX, DDJ-SB, DDJ-SZ, DDJ-400, DDJ-200
- **Akai**: APC Mini, APC40, MPK, MPC, LPD, MPD
- **Numark**: Original NS7 and NS7FX (basic class-compliant MIDI mappings on `v0.1.x`)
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

- **Installer reports non-Linux OS (`detected OS 'Darwin'`), unsupported architecture (`aarch64`), `GLIBC_` mismatch, dynamic-loader error (`prebuilt binary cannot execute on this dynamic loader` / `ld-linux-x86-64.so.2`), or missing `libasound.so.2`:** Omatainer is Linux-only, and prebuilt binaries target 64-bit Intel/AMD Linux (`x86_64`, glibc 2.35+ — Ubuntu 22.04+, Debian 12+, Fedora 36+, Arch, Omarchy). On ARM64, older distros, or musl, follow [Build from Source](#build-from-source-arm64-older-distros-or-developers) (`git clone https://github.com/michaelmonetized/omatainer.git && cd omatainer && ./scripts/install-omarchy.sh`); on NixOS, enable `programs.nix-ld` or build from source. If `libasound.so.2` is missing on a minimal desktop, install the distro package listed in [Runtime Dependencies](#runtime-dependencies-prebuilt-binary).
- **Installer fails with `error: refusing to run as root`:** Both `install.sh` and `scripts/install-omarchy.sh` install per-user under `$HOME/.local` and `$XDG_CONFIG_HOME` and refuse `root`. Re-run as your normal desktop user without `sudo`.
- **`omatainer --version` works, but the window fails to open:** Confirm you are inside an active graphical Wayland or X11 session (`WAYLAND_DISPLAY` or `DISPLAY` is set — not a bare TTY or non-forwarded SSH shell) and that OpenGL/EGL (`libEGL.so.1` / `libGL.so.1`) and `libxkbcommon.so.0` are installed (see [Runtime Dependencies](#runtime-dependencies-prebuilt-binary)).
- **App opens with `SILENT` in the top bar (no sound):** PipeWire or ALSA reported no default output device. Check `wpctl status` or `pactl info` (ensure PipeWire/WirePlumber is running and an output sink is active), then restart `omatainer`. Omatainer intentionally stays usable in silent mode instead of crashing.
- **`omatainer: command not found` after install:** `~/.local/bin` is not in your shell `$PATH`. You can already open **Omatainer** from your desktop application launcher (the `.desktop` file embeds the full binary path), run `~/.local/bin/omatainer` directly, or add `export PATH="$HOME/.local/bin:$PATH"` to your shell profile (`fish_add_path ~/.local/bin` in fish).
- **USB MIDI controller is plugged in but unresponsive:** Press `Ctrl+M` (or click `MIDI` in the top bar) to check detected devices — if it only lists `keyboard + mouse · built-in`, no USB MIDI port was visible at launch. On Linux, ensure your user belongs to the `audio` group (or has PipeWire/ALSA sequencer permissions), connect the controller before starting `omatainer`, and restart the app.
- **`omatainer ctl ...` fails with `error: omatainer is not running` or `runtime dir <path> has insecure permissions <mode> (must be 0700)`:** Launch the `omatainer` GUI first so it binds its Unix control socket. If you set a custom `OMATAINER_RUNTIME_DIR`, use a dedicated non-symlink directory owned by your user with `0700` permissions (for example `install -d -m 700 "$HOME/.cache/omatainer-rt"` or `chmod 700 "$OMATAINER_RUNTIME_DIR"` — never change permissions on `/tmp`), ensure `XDG_RUNTIME_DIR` is not group/world-writable, and pass the same `OMATAINER_RUNTIME_DIR` to both `omatainer` and `omatainer ctl ...`.
- **Launching `omatainer` exits immediately with `info: omatainer is already running`:** Another instance holds `omatainer.lock` in your runtime directory. Switch to the existing window, or isolate a second test instance with `OMATAINER_RUNTIME_DIR="$(mktemp -d)" omatainer` (using that same `OMATAINER_RUNTIME_DIR` for any `omatainer ctl` commands targeting it).
- **Status bar reports `load failed (...)` when loading a track:** Omatainer decodes `.wav`, `.mp3`, `.flac`, `.ogg`, `.aiff`/`.aif`, `.m4a`, and `.aac` files. Verify the file is readable, uncorrupted, and not DRM-protected.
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
