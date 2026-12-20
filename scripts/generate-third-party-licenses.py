#!/usr/bin/env python3
"""Generate deterministic THIRD_PARTY_LICENSES.txt from locked Cargo metadata."""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
from pathlib import Path

ROOT_NOTICE_PREFIXES = (
    "license",
    "licence",
    "notice",
    "notices",
    "copyright",
    "copying",
    "ufl",
    "ofl",
    "unlicense",
)


def collect_notice_files(manifest_dir: Path, license_file: str | None) -> list[Path]:
    found: dict[str, Path] = {}
    if manifest_dir.is_symlink() or not manifest_dir.is_dir():
        return []
    manifest_root = manifest_dir.resolve()

    # 1. Explicit license-file declared in Cargo.toml metadata (must stay inside crate dir).
    if license_file and not Path(license_file).is_absolute():
        lf = manifest_root / license_file
        if lf.is_file() and not lf.is_symlink():
            lf_resolved = lf.resolve()
            if lf_resolved.is_relative_to(manifest_root):
                rel = lf_resolved.relative_to(manifest_root).as_posix()
                found[rel] = lf_resolved

    # 2. Case-insensitive crate-root license/notice files.
    for candidate in manifest_root.iterdir():
        if candidate.is_symlink() or not candidate.is_file():
            continue
        low = candidate.name.lower()
        if any(low.startswith(prefix) for prefix in ROOT_NOTICE_PREFIXES):
            found[candidate.name] = candidate

    # 3. Bundled font license/notice texts (e.g. epaint_default_fonts/fonts/{UFL,OFL,Hack-Regular,emoji*}.txt).
    fonts_dir = manifest_root / "fonts"
    if fonts_dir.is_dir() and not fonts_dir.is_symlink():
        for candidate in fonts_dir.iterdir():
            if candidate.is_symlink() or not candidate.is_file():
                continue
            if candidate.suffix.lower() == ".txt" or any(
                candidate.name.lower().startswith(p) for p in ("ofl", "ufl", "license", "licence", "notice")
            ):
                rel = candidate.relative_to(manifest_root).as_posix()
                found[rel] = candidate

    return [found[k] for k in sorted(found)]


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--manifest-path",
        default="Cargo.toml",
        help="Path to Cargo.toml (default: Cargo.toml)",
    )
    parser.add_argument(
        "--target",
        default="x86_64-unknown-linux-gnu",
        help="Rust target triple for cargo metadata --filter-platform",
    )
    parser.add_argument(
        "--output",
        required=True,
        help="Output path for THIRD_PARTY_LICENSES.txt",
    )
    parser.add_argument(
        "--offline",
        action="store_true",
        help="Pass --offline to cargo metadata",
    )
    args = parser.parse_args()

    out_path = Path(args.output)
    if out_path.is_symlink() or (out_path.exists() and not out_path.is_file()):
        sys.stderr.write(f"error: refusing symlink or non-regular output path: {args.output}\n")
        return 1

    cmd = [
        "cargo",
        "metadata",
        "--locked",
        "--format-version",
        "1",
        "--manifest-path",
        args.manifest_path,
        "--filter-platform",
        args.target,
    ]
    if args.offline:
        cmd.append("--offline")

    proc = subprocess.run(cmd, capture_output=True, text=True)
    if proc.returncode != 0:
        sys.stderr.write(f"error: cargo metadata failed:\n{proc.stderr}\n")
        return 1

    meta = json.loads(proc.stdout)
    workspace_members = set(meta.get("workspace_members", []))
    third_party = [
        pkg
        for pkg in meta.get("packages", [])
        if pkg.get("id") not in workspace_members
    ]
    third_party.sort(key=lambda p: (p["name"].lower(), p["name"], p["version"]))

    if not third_party:
        sys.stderr.write("error: no third-party packages found in cargo metadata\n")
        return 1

    mpl_crates: list[dict] = []
    has_epaint_fonts = False

    for pkg in third_party:
        lic = str(pkg.get("license") or "")
        if "MPL-2.0" in lic:
            mpl_crates.append(pkg)
        if pkg["name"] == "epaint_default_fonts":
            has_epaint_fonts = True

    lines: list[str] = [
        "Omatainer Third-Party Licenses and Notices",
        "==========================================",
        "",
        "Omatainer itself is licensed under the MIT License (see LICENSE).",
        f"This file lists third-party crates statically linked into the {args.target} binary,",
        "generated deterministically from Cargo.lock via `cargo metadata --locked`.",
        "",
    ]

    if mpl_crates:
        lines.extend(
            [
                "MPL-2.0 Source Code Availability Notice (MPL-2.0 Sections 3.2(a) and 3.3)",
                "------------------------------------------------------------------------",
                "This binary includes unmodified third-party crates licensed under the Mozilla",
                "Public License 2.0 (MPL-2.0). Corresponding source code for each exact crate",
                "version is publicly available from crates.io (and pinned in Cargo.lock at",
                "https://github.com/michaelmonetized/omatainer/blob/main/Cargo.lock):",
                "",
            ]
        )
        for pkg in mpl_crates:
            repo = pkg.get("repository") or ""
            repo_note = f" (upstream: {repo})" if repo else ""
            lines.append(
                f"  - {pkg['name']} {pkg['version']} [{pkg.get('license', 'MPL-2.0')}]: "
                f"https://crates.io/crates/{pkg['name']}/{pkg['version']}{repo_note}"
            )
        lines.extend(
            [
                "",
                "Full MPL-2.0 license text: https://www.mozilla.org/en-US/MPL/2.0/",
                "",
            ]
        )

    if has_epaint_fonts:
        lines.extend(
            [
                "Embedded Default Font Notices (epaint_default_fonts)",
                "----------------------------------------------------",
                "The UI renderer embeds default fonts distributed by `epaint_default_fonts`:",
                "  - Ubuntu Font Family (Ubuntu-Light.ttf): Ubuntu Font Licence 1.0 (fonts/UFL.txt).",
                "  - Hack (Hack-Regular.ttf): MIT License + Bitstream Vera License (fonts/Hack-Regular.txt).",
                "  - Noto Emoji (NotoEmoji-Regular.ttf): SIL Open Font License 1.1 (fonts/OFL.txt).",
                "  - emoji-icon-font (emoji-icon-font.ttf): MIT License (fonts/emoji-icon-font-mit-license.txt).",
                "",
            ]
        )

    lines.extend(
        [
            f"Dependency Summary ({len(third_party)} crates)",
            "----------------------------------------------",
        ]
    )
    for pkg in third_party:
        lic = pkg.get("license") or pkg.get("license_file") or "UNKNOWN"
        repo = pkg.get("repository") or ""
        suffix = f" — {repo}" if repo else ""
        lines.append(f"- {pkg['name']} {pkg['version']} ({lic}){suffix}")

    lines.extend(
        [
            "",
            "Bundled Upstream License & Notice Texts",
            "=======================================",
            "",
        ]
    )

    epaint_collected: set[str] = set()
    for pkg in third_party:
        manifest_path = Path(pkg["manifest_path"])
        manifest_dir = manifest_path.parent
        manifest_root = manifest_dir.resolve() if manifest_dir.is_dir() else manifest_dir
        notice_files = (
            collect_notice_files(manifest_root, pkg.get("license_file"))
            if manifest_root.is_dir()
            else []
        )
        if not notice_files:
            continue
        for nf in notice_files:
            rel = nf.relative_to(manifest_root).as_posix()
            if pkg["name"] == "epaint_default_fonts":
                epaint_collected.add(rel)
            header = f"--- {pkg['name']} {pkg['version']} ({pkg.get('license') or 'see text'}) :: {rel} ---"
            lines.append(header)
            text = nf.read_text(encoding="utf-8", errors="replace").replace("\r\n", "\n")
            lines.append(text.rstrip("\n"))
            lines.append("")

    if has_epaint_fonts:
        required_font_notices = {
            "fonts/UFL.txt",
            "fonts/OFL.txt",
            "fonts/Hack-Regular.txt",
            "fonts/emoji-icon-font-mit-license.txt",
        }
        missing_fonts = sorted(required_font_notices - epaint_collected)
        if missing_fonts:
            sys.stderr.write(
                f"error: epaint_default_fonts linked but missing required font license texts: {missing_fonts}\n"
            )
            return 1

    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text("\n".join(lines).rstrip("\n") + "\n", encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
