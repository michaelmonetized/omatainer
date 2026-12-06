#!/usr/bin/env python3
"""Atomic, idempotent config patchers for Omatainer's Omarchy/Hyprland integration."""

from __future__ import annotations

import json
import os
import re
import shutil
import sys
import tempfile
from pathlib import Path


def strip_jsonc_comments(text: str) -> str:
    """Remove // and /* ... */ comments outside JSON string literals."""
    out: list[str] = []
    i = 0
    n = len(text)
    in_str = False
    escape = False
    while i < n:
        ch = text[i]
        if in_str:
            out.append(ch)
            if escape:
                escape = False
            elif ch == "\\":
                escape = True
            elif ch == '"':
                in_str = False
            i += 1
            continue

        if ch == '"':
            in_str = True
            out.append(ch)
            i += 1
        elif ch == "/" and i + 1 < n and text[i + 1] == "/":
            i += 2
            while i < n and text[i] != "\n":
                i += 1
        elif ch == "/" and i + 1 < n and text[i + 1] == "*":
            i += 2
            closed = False
            while i + 1 < n:
                if text[i] == "*" and text[i + 1] == "/":
                    i += 2
                    closed = True
                    break
                if text[i] == "\n":
                    out.append("\n")
                i += 1
            if not closed:
                raise ValueError("unterminated block comment in JSONC")
        else:
            out.append(ch)
            i += 1
    return "".join(out)


def strip_trailing_commas(text: str) -> str:
    """Remove trailing commas before } or ] outside JSON string literals."""
    out: list[str] = []
    i = 0
    n = len(text)
    in_str = False
    escape = False
    while i < n:
        ch = text[i]
        if in_str:
            out.append(ch)
            if escape:
                escape = False
            elif ch == "\\":
                escape = True
            elif ch == '"':
                in_str = False
            i += 1
            continue
        if ch == '"':
            in_str = True
            out.append(ch)
            i += 1
            continue
        if ch == ",":
            j = i + 1
            while j < n and text[j] in " \t\r\n":
                j += 1
            if j < n and text[j] in "}]":
                i += 1
                continue
        out.append(ch)
        i += 1
    return "".join(out)


def parse_jsonc(text: str) -> object:
    cleaned = strip_trailing_commas(strip_jsonc_comments(text))
    return json.loads(cleaned)


def find_root_open_brace(text: str) -> int:
    """Find index of the first '{' outside comments and string literals."""
    i = 0
    n = len(text)
    in_str = False
    escape = False
    while i < n:
        ch = text[i]
        if in_str:
            if escape:
                escape = False
            elif ch == "\\":
                escape = True
            elif ch == '"':
                in_str = False
            i += 1
            continue
        if ch == '"':
            in_str = True
            i += 1
        elif ch == "/" and i + 1 < n and text[i + 1] == "/":
            i += 2
            while i < n and text[i] != "\n":
                i += 1
        elif ch == "/" and i + 1 < n and text[i + 1] == "*":
            i += 2
            while i + 1 < n:
                if text[i] == "*" and text[i + 1] == "/":
                    i += 2
                    break
                i += 1
            else:
                return -1
        elif ch == "{":
            return i
        else:
            i += 1
    return -1


def strip_lua_line(line: str, in_block: bool) -> tuple[str, bool]:
    """Strip Lua --[[ ... ]] and -- comments from a single line, tracking block state."""
    out: list[str] = []
    i = 0
    n = len(line)
    in_sq = False
    in_dq = False
    esc = False
    while i < n:
        if in_block:
            end = line.find("]]", i)
            if end == -1:
                break
            in_block = False
            i = end + 2
            continue
        ch = line[i]
        if esc:
            out.append(ch)
            esc = False
            i += 1
            continue
        if ch == "\\" and (in_sq or in_dq):
            out.append(ch)
            esc = True
            i += 1
            continue
        if ch == "'" and not in_dq:
            in_sq = not in_sq
            out.append(ch)
            i += 1
            continue
        if ch == '"' and not in_sq:
            in_dq = not in_dq
            out.append(ch)
            i += 1
            continue
        if not in_sq and not in_dq and ch == "-" and i + 1 < n and line[i + 1] == "-":
            if i + 3 < n and line[i + 2] == "[" and line[i + 3] == "[":
                in_block = True
                i += 4
                continue
            break
        out.append(ch)
        i += 1
    return "".join(out), in_block


def strip_lua_comments(text: str) -> str:
    """Strip Lua --[[ ... ]] and -- comments outside strings for presence checks."""
    out_lines: list[str] = []
    in_block = False
    for line in text.splitlines():
        cleaned, in_block = strip_lua_line(line, in_block)
        out_lines.append(cleaned)
    return "\n".join(out_lines)


def write_atomic(path: Path, content: str) -> None:
    """Atomically write content while preserving permissions and symlink targets."""
    dest = path.resolve(strict=True) if path.is_symlink() else path
    tmp_path: str | None = None
    try:
        with tempfile.NamedTemporaryFile(
            mode="w",
            encoding="utf-8",
            dir=str(dest.parent),
            prefix=f".{dest.name}.tmp.",
            delete=False,
        ) as tf:
            tmp_path = tf.name
            tf.write(content)
            tf.flush()
            os.fsync(tf.fileno())
        shutil.copymode(str(dest), tmp_path)
        os.replace(tmp_path, str(dest))
        tmp_path = None
    finally:
        if tmp_path is not None:
            try:
                os.unlink(tmp_path)
            except OSError:
                pass


def patch_hyprland(path: Path, dry_run: bool) -> str:
    text = path.read_text(encoding="utf-8")
    active = strip_lua_comments(text)
    if re.search(r"""require\s*\(\s*["']hypr\.apps\.omatainer["']\s*\)""", active):
        return f"hyprland.lua already loads omatainer ({path})"

    lines = text.splitlines(keepends=True)
    inserted = False
    in_block = False
    for idx, line in enumerate(lines):
        code_part, in_block = strip_lua_line(line, in_block)
        if re.search(r"""require\s*\(\s*["']hypr\.apps\.synchro["']\s*\)""", code_part):
            nl = "\n" if line.endswith("\n") else ""
            if not nl:
                lines[idx] = line + "\n"
            lines.insert(idx + 1, 'require("hypr.apps.omatainer")\n')
            inserted = True
            break
    if inserted:
        updated = "".join(lines)
    else:
        sep = "" if (not text or text.endswith("\n")) else "\n"
        updated = text + sep + 'require("hypr.apps.omatainer")\n'

    if dry_run:
        return f"dry-run: would patch {path}"
    write_atomic(path, updated)
    return f"patched {path}"


def patch_bindings(path: Path, dry_run: bool) -> str:
    text = path.read_text(encoding="utf-8")
    active = strip_lua_comments(text)
    need_launch = "org.omarchy.omatainer" not in active
    need_toggle = "omatainer ctl togglePlay" not in active
    if not need_launch and not need_toggle:
        return f"bindings.lua already has omatainer ({path})"

    additions: list[str] = []
    if "-- omatainer" not in text:
        additions.append("-- omatainer\n")
    if need_launch:
        additions.append(
            'o.rebind("SUPER + O", "Omatainer", o.launch_sole("org.omarchy.omatainer", "omatainer"))\n'
        )
    if need_toggle:
        additions.append(
            'o.rebind("SUPER + SHIFT + SPACE", "Omatainer play/stop", "omatainer ctl togglePlay")\n'
        )

    prefix = text.rstrip()
    sep = "\n\n" if prefix else ""
    updated = prefix + sep + "".join(additions)
    if dry_run:
        return f"dry-run: would patch {path}"
    write_atomic(path, updated)
    return f"patched {path}"


def patch_shell(path: Path, dry_run: bool) -> str:
    raw = path.read_text(encoding="utf-8")
    data = json.loads(raw)
    if not isinstance(data, dict):
        raise ValueError(f"{path} root must be a JSON object")

    plugins = data.get("plugins")
    if plugins is None:
        plugins = []
        data["plugins"] = plugins
    elif not isinstance(plugins, list):
        raise ValueError(f"{path}: 'plugins' must be a JSON array")

    changed = False
    if not any(isinstance(x, dict) and x.get("id") == "omatainer" for x in plugins):
        plugins.append({"id": "omatainer"})
        changed = True

    bar = data.get("bar")
    if bar is None:
        bar = {}
        data["bar"] = bar
    elif not isinstance(bar, dict):
        raise ValueError(f"{path}: 'bar' must be a JSON object")

    layout = bar.get("layout")
    if layout is None:
        layout = {}
        bar["layout"] = layout
    elif not isinstance(layout, dict):
        raise ValueError(f"{path}: 'bar.layout' must be a JSON object")

    already_in_bar = False
    for section_val in layout.values():
        if isinstance(section_val, list):
            if any(isinstance(x, dict) and x.get("id") == "omatainer" for x in section_val):
                already_in_bar = True
                break

    if not already_in_bar:
        right = layout.get("right")
        if right is None:
            right = []
            layout["right"] = right
        elif not isinstance(right, list):
            raise ValueError(f"{path}: 'bar.layout.right' must be a JSON array")
        idx = next(
            (i for i, x in enumerate(right) if isinstance(x, dict) and x.get("id") == "omarchy.audio"),
            len(right),
        )
        right.insert(idx + 1, {"id": "omatainer", "chipColor": "#89b4fa"})
        changed = True

    if not changed:
        return f"shell.json already configured ({path})"

    rendered = json.dumps(data, indent=2) + "\n"
    json.loads(rendered)  # post-patch validation
    if dry_run:
        return f"dry-run: would patch {path}"
    write_atomic(path, rendered)
    return f"patched {path}"


def patch_menu(path: Path, dry_run: bool) -> str:
    text = path.read_text(encoding="utf-8")
    parsed = parse_jsonc(text)
    if not isinstance(parsed, dict):
        raise ValueError(f"{path} root must be a JSON object")
    if "apps.omatainer" in parsed:
        return f"menu already has omatainer ({path})"

    brace = find_root_open_brace(text)
    if brace == -1:
        raise ValueError(f"{path}: could not locate root '{{' in JSONC")

    comma = "" if len(parsed) == 0 else ","
    entry = (
        '  "apps.omatainer": {'
        '"icon": "󰝚", '
        '"label": "Omatainer", '
        '"action": "omarchy-launch-or-focus org.omarchy.omatainer \'uwsm-app -- omatainer\'", '
        '"description": "DAW + dual-deck DJ"'
        f"}}{comma}\n"
    )
    updated = text[: brace + 1] + "\n" + entry + text[brace + 1 :]
    reparsed = parse_jsonc(updated)
    if not isinstance(reparsed, dict) or "apps.omatainer" not in reparsed:
        raise ValueError(f"{path}: post-patch JSONC validation failed")

    if dry_run:
        return f"dry-run: would patch {path}"
    write_atomic(path, updated)
    return f"patched {path}"


def main(argv: list[str]) -> int:
    args = argv[1:]
    dry_run = False
    if "--dry-run" in args:
        dry_run = True
        args = [a for a in args if a != "--dry-run"]
    if len(args) != 2 or args[0] not in {"hyprland", "bindings", "shell", "menu"}:
        sys.stderr.write(
            "error: usage: patch-omarchy-configs.py [--dry-run] <hyprland|bindings|shell|menu> <path>\n"
        )
        return 2

    mode, target_str = args
    path = Path(target_str)
    try:
        if mode == "hyprland":
            msg = patch_hyprland(path, dry_run)
        elif mode == "bindings":
            msg = patch_bindings(path, dry_run)
        elif mode == "shell":
            msg = patch_shell(path, dry_run)
        else:
            msg = patch_menu(path, dry_run)
    except Exception as exc:
        sys.stderr.write(f"error: failed to patch {path}: {exc}\n")
        return 1

    print(msg)
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
