#!/usr/bin/env python3
"""Render GitHub Release title and notes directly from CHANGELOG.md.

Single source of truth for v0.1.2+ releases (with optional opt-in override
at drafts/release-notes-<tag>.md, stripped from `---` onward).
"""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

REPO_SLUG = "michaelmonetized/omatainer"
HERO_ALT = (
    "Omatainer main Linux DAW and dual-deck DJ desktop window showing Decks A and B "
    "with spinning platters and 3-band waveforms, crossfader, 16-pad sampler, track "
    "crate with built-in stems, 8x8 session clip grid, and top status bar"
)
SEMVER_RE = re.compile(
    r"^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-[0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*)?$"
)
RELATIVE_MD_LINK_RE = re.compile(r"\]\((?!https?://|mailto:|#)([^)]+)\)")
ANSI_ESCAPE_RE = re.compile(r"\x1b")
EMPTY_IMG_ALT_RE = re.compile(r"!\[\s*\]\(")


def extract_changelog_section(changelog_text: str, version: str) -> tuple[str, str | None]:
    """Return (section_body, previous_version) for `## [<version>]`."""
    lines = changelog_text.splitlines()
    start_idx = None
    end_idx = len(lines)
    prev_version: str | None = None

    heading_re = re.compile(r"^## \[([^\]]+)\]")
    ref_link_re = re.compile(r"^\[([^\]]+)\]:\s+https?://")
    in_fence = False

    for i, line in enumerate(lines):
        if line.strip().startswith("```"):
            in_fence = not in_fence
            continue
        if in_fence:
            continue
        m = heading_re.match(line)
        if m:
            found_ver = m.group(1)
            if start_idx is None:
                if found_ver == version:
                    start_idx = i + 1
            else:
                end_idx = i
                prev_version = found_ver
                break
        elif start_idx is not None and ref_link_re.match(line):
            end_idx = i
            break

    if start_idx is None:
        raise ValueError(f"CHANGELOG.md does not contain a '## [{version}]' section")

    body = "\n".join(lines[start_idx:end_idx]).strip()
    if not body:
        raise ValueError(f"CHANGELOG.md section '## [{version}]' is empty")
    return body, prev_version


def derive_title(tag: str, changelog_section: str) -> str:
    """Derive a clean, plain-text, keyword-rich GitHub Release title."""
    first_para = ""
    for line in changelog_section.splitlines():
        s = line.strip()
        if not s:
            if first_para:
                break
            continue
        if s.startswith(("#", "-", "*")):
            break
        first_para = (first_para + " " + s).strip()
        if first_para.endswith("."):
            break

    # Strip Markdown links and inline formatting (keeping underscores in identifiers like x86_64).
    cleaned = re.sub(r"\[([^\]]+)\]\([^)]+\)", r"\1", first_para)
    cleaned = re.sub(r"[`*[\]]", "", cleaned)
    if "Prebuilt Linux x86_64" in cleaned and "no-Rust installer" in cleaned:
        return f"Omatainer {tag} — Prebuilt Linux x86_64 Binary & No-Rust Installer"
    if cleaned:
        headline = re.split(r"\.(?:\s|$)", cleaned, maxsplit=1)[0].strip()
        if headline and len(headline) <= 64:
            return f"Omatainer {tag} — {headline}"
    return f"Omatainer {tag} — Linux DAW & Dual-Deck DJ Release"


def render_from_changelog(tag: str, changelog_text: str) -> tuple[str, str]:
    version = tag[1:]
    section, prev_ver = extract_changelog_section(changelog_text, version)
    title = derive_title(tag, section)
    tarball = f"omatainer-{tag}-x86_64-unknown-linux-gnu.tar.gz"
    stem = f"omatainer-{tag}-x86_64-unknown-linux-gnu"
    base_dl = f"https://github.com/{REPO_SLUG}/releases/download/{tag}"

    compare_link = (
        f"https://github.com/{REPO_SLUG}/compare/v{prev_ver}...{tag}"
        if prev_ver
        else f"https://github.com/{REPO_SLUG}/releases/tag/{tag}"
    )
    compare_label = f"`v{prev_ver}...{tag}`" if prev_ver else f"`{tag}`"

    parts = [
        (
            "Omatainer is an open-source **Linux DAW, 8×8 clip launcher, 16-pad sampler, "
            "and dual-deck Linux DJ software written in Rust** — built for PipeWire/ALSA audio, "
            "USB class-compliant MIDI controllers, and optional Omarchy / Hyprland integration."
        ),
        "",
        f"![{HERO_ALT}](https://raw.githubusercontent.com/{REPO_SLUG}/{tag}/docs/screenshots/omatainer-main.png)",
        "",
        "## Prebuilt Linux x86_64 Install (No Rust Required)",
        "",
        (
            "Works out of the box on **64-bit Intel/AMD Linux PCs** running **Ubuntu 22.04+, "
            "Debian 12+, Pop!_OS 22.04+, Linux Mint 21+, Fedora 36+, Arch Linux, or Omarchy** "
            "(glibc 2.35+). No Rust toolchain, C compiler, `sudo`, or `git clone` required."
        ),
        "",
        "**Guided install (downloads the release archive and automatically checks its SHA-256 download fingerprint):**",
        "",
        "```bash",
        'tmp="$(mktemp -d)" && \\',
        f"  curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL {base_dl}/install.sh > \"$tmp/install.sh\" && \\",
        f'  bash "$tmp/install.sh" --version {tag}',
        'rm -rf "$tmp"',
        "```",
        "",
        "Auto-detects Omarchy (binary + launcher + Quickshell bar widget + Hyprland rules) or standalone Linux (binary + app launcher + icon). Pass `--bin-only` to force standalone mode, or `--dry-run` to preview without changing any files.",
        "",
        "## Make Sound in 10 Seconds",
        "",
        "1. Launch **Omatainer** from your desktop application menu (or run `omatainer` / press **`SUPER+O`** on Omarchy).",
        "2. Press **`SPACE`** to play the built-in 4-track house sketch, or press **`1`**–**`8`** to switch scenes.",
        "3. Click either platter (or press **`Q`** / **`P`**) to spin Decks A and B, press **`?`** or **`F1`** for shortcuts, or drop WAV/MP3/FLAC/OGG/AIFF/M4A/AAC tracks onto a deck.",
        "",
        "## Attached Release Assets",
        "",
        f"- `{tarball}` — Ready-to-run Linux `x86_64` app archive (`omatainer` binary, offline `install.sh`, desktop entry/icon, Omarchy plugin, `LICENSE`, and `THIRD_PARTY_LICENSES.txt`). Ignore GitHub's `Source code` archives unless compiling.",
        f"- `install.sh` — Standalone guided installer (installs the latest release by default; pass `--version {tag}` to install `{tag}` specifically).",
        "- `SHA256SUMS` — SHA-256 download fingerprints covering the release archive and `install.sh`.",
        "",
        "<details>",
        "<summary>Manual download, SHA-256 verification &amp; build from source (ARM64 / older distros)</summary>",
        "",
        "```bash",
        f"curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSLO {base_dl}/{tarball} && \\",
        f"  curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSLO {base_dl}/SHA256SUMS && \\",
        f"  awk -v f='{tarball}' 'substr($0, 67) == f' SHA256SUMS | sha256sum -c - && \\",
        f"  tar --no-same-owner --no-same-permissions -xzf {tarball} && \\",
        f"  cd {stem} && \\",
        "  ./install.sh",
        "```",
        "",
        "You can also run `./omatainer` directly inside the unpacked folder to test-drive without installing.",
        "",
        "On ARM64 (Raspberry Pi / Apple Silicon Linux) or older distros (glibc < 2.35), clone the repository and run `./scripts/install-omarchy.sh` (or `./scripts/install-omarchy.sh --bin-only`) to build from source.",
        "",
        "</details>",
        "",
        f"## What's in {tag}",
        "",
        section,
        "",
        "---",
        "",
        (
            f"[CHANGELOG.md](https://github.com/{REPO_SLUG}/blob/{tag}/CHANGELOG.md) · "
            f"[Control Contract](https://github.com/{REPO_SLUG}/blob/{tag}/CONTRACT.md) · "
            f"[Full Diff ({compare_label})]({compare_link})"
        ),
    ]
    body = "\n".join(parts).strip() + "\n"
    return title, body


def render_from_override(tag: str, override_text: str) -> tuple[str, str]:
    """Strip maintainer checklist from `---` onward and strip duplicate leading H1."""
    out_lines: list[str] = []
    title = f"Omatainer {tag}"
    found_title = False
    for line in override_text.splitlines():
        if re.match(r"^---\s*$", line):
            break
        if not found_title and not any(item.strip() for item in out_lines):
            if not line.strip():
                continue
            if line.startswith("# "):
                title = line[2:].strip()
                found_title = True
                continue
        out_lines.append(line)
    body = "\n".join(out_lines).strip() + "\n"
    return title, body


def validate_rendered(title: str, body: str) -> None:
    if not title.strip():
        raise ValueError("rendered release title is empty")
    if "\n" in title:
        raise ValueError("rendered release title must be single-line")
    if not body.strip():
        raise ValueError("rendered release body is empty")
    if body.lstrip().startswith("# "):
        raise ValueError("rendered release body must not start with a duplicate '# ' H1")
    if "Maintainer Checklist" in body:
        raise ValueError("rendered release body leaked 'Maintainer Checklist'")
    if ANSI_ESCAPE_RE.search(title) or ANSI_ESCAPE_RE.search(body):
        raise ValueError("rendered release title or body must not contain raw ANSI escape sequences")
    if EMPTY_IMG_ALT_RE.search(body):
        raise ValueError("rendered release body contains Markdown image with empty alt text")
    rel_links = RELATIVE_MD_LINK_RE.findall(body)
    if rel_links:
        raise ValueError(
            f"rendered release body contains relative links that 404 on GitHub Releases: {rel_links}"
        )


def self_test() -> int:
    sample_changelog = """# Changelog

## [0.1.2] - 2026-12-06

Prebuilt Linux `x86_64` releases and a no-Rust installer for desktops.

### Added
- Prebuilt release workflow.

## [0.1.1] - 2026-12-06

First tagged release.

[0.1.2]: https://github.com/michaelmonetized/omatainer/compare/v0.1.1...v0.1.2
"""
    title, body = render_from_changelog("v0.1.2", sample_changelog)
    validate_rendered(title, body)
    assert title == "Omatainer v0.1.2 — Prebuilt Linux x86_64 Binary & No-Rust Installer", f"bad title: {title}"
    assert "omatainer-v0.1.2-x86_64-unknown-linux-gnu.tar.gz" in body
    assert 'bash "$tmp/install.sh" --version v0.1.2' in body
    assert "raw.githubusercontent.com/michaelmonetized/omatainer/v0.1.2/docs/screenshots/omatainer-main.png" in body
    assert "compare/v0.1.1...v0.1.2" in body
    assert "First tagged release." not in body

    # Heading-first changelog section (no intro paragraph) must fall back cleanly, not include bullet '- '.
    heading_only = """# Changelog

## [0.1.3] - 2026-12-20

### Fixed
- Audio glitch on Deck B.
"""
    t3, _ = render_from_changelog("v0.1.3", heading_only)
    assert "— -" not in t3 and t3 == "Omatainer v0.1.3 — Linux DAW & Dual-Deck DJ Release", f"bad heading-first title: {t3}"

    # Intro containing dotted version tokens (v0.1.3 / Ubuntu 24.04) must not truncate mid-token.
    dotted_intro = """# Changelog

## [0.1.4] - 2026-12-21

Fixes PipeWire routing on Ubuntu 24.04 and v0.1.4 stability.
"""
    t4, _ = render_from_changelog("v0.1.4", dotted_intro)
    assert "Ubuntu 24.04" in t4 and "v0.1.4" in t4, f"truncated dotted title: {t4}"

    sample_override = """# Omatainer v0.2.0 — Major Milestone

Public summary paragraph.

---

## Maintainer Checklist
Do not publish this.
"""
    otitle, obody = render_from_override("v0.2.0", sample_override)
    validate_rendered(otitle, obody)
    assert otitle == "Omatainer v0.2.0 — Major Milestone"
    assert "Maintainer Checklist" not in obody
    assert not obody.startswith("# ")

    # Verify relative link guard triggers.
    try:
        validate_rendered("Omatainer v0.1.2", "See [broken](docs/screenshots/omatainer-main.png)\n")
    except ValueError:
        pass
    else:
        raise AssertionError("relative link guard did not catch relative Markdown link")

    # Verify raw ANSI escape guard triggers.
    try:
        validate_rendered("Omatainer v0.1.2", "Bad \x1b[31mcolor\x1b[0m\n")
    except ValueError:
        pass
    else:
        raise AssertionError("ANSI guard did not catch raw escape sequence")

    # Verify empty image alt-text guard triggers.
    try:
        validate_rendered("Omatainer v0.1.2", "![](https://example.com/hero.png)\n")
    except ValueError:
        pass
    else:
        raise AssertionError("alt-text guard did not catch empty Markdown image alt text")

    print("PASS: render-release-notes.py self-test")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tag", help="Release tag (e.g. v0.1.2)")
    parser.add_argument("--changelog", default="CHANGELOG.md", help="Path to CHANGELOG.md")
    parser.add_argument("--drafts-dir", default="drafts", help="Optional override directory")
    parser.add_argument("--output-body", help="Write rendered Markdown body to path")
    parser.add_argument("--output-title", help="Write rendered plain-text title to path")
    parser.add_argument("--self-test", action="store_true", help="Run built-in unit tests")
    args = parser.parse_args()

    if args.self_test:
        return self_test()

    if not args.tag or not SEMVER_RE.match(args.tag):
        sys.stderr.write(f"error: invalid or missing --tag '{args.tag}'\n")
        return 1

    for out_arg in (args.output_title, args.output_body):
        if out_arg:
            out_p = Path(out_arg)
            if out_p.is_symlink() or (out_p.exists() and not out_p.is_file()):
                sys.stderr.write(f"error: refusing symlink or non-regular output path: {out_arg}\n")
                return 1

    drafts_dir = Path(args.drafts_dir)
    if drafts_dir.is_symlink():
        sys.stderr.write(f"error: refusing symlinked --drafts-dir: {args.drafts_dir}\n")
        return 1

    override_path = drafts_dir / f"release-notes-{args.tag}.md"
    if override_path.is_symlink():
        sys.stderr.write(f"error: refusing symlinked release notes override: {override_path}\n")
        return 1

    try:
        if override_path.is_file():
            title, body = render_from_override(args.tag, override_path.read_text(encoding="utf-8"))
        else:
            changelog_path = Path(args.changelog)
            if changelog_path.is_symlink() or not changelog_path.is_file():
                sys.stderr.write(f"error: missing or symlinked changelog: {args.changelog}\n")
                return 1
            changelog_text = changelog_path.read_text(encoding="utf-8")
            title, body = render_from_changelog(args.tag, changelog_text)

        validate_rendered(title, body)
    except (OSError, ValueError) as exc:
        sys.stderr.write(f"error: {exc}\n")
        return 1

    if args.output_title:
        Path(args.output_title).parent.mkdir(parents=True, exist_ok=True)
        Path(args.output_title).write_text(title + "\n", encoding="utf-8")
    else:
        sys.stdout.write(title + "\n")

    if args.output_body:
        Path(args.output_body).parent.mkdir(parents=True, exist_ok=True)
        Path(args.output_body).write_text(body, encoding="utf-8")
    elif not args.output_title:
        sys.stdout.write("\n" + body)

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
