#!/usr/bin/env python3
"""Verify release version parity, plugin schema, links/anchors, workflow structure, and policy hygiene."""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

try:
    import tomllib  # Python 3.11+
except ImportError:  # pragma: no cover
    tomllib = None  # type: ignore[assignment]

try:
    import yaml  # type: ignore[import-not-found]
except ImportError:
    yaml = None

REQUIRED_README_TOKENS = (
    "SPACE",
    "1–8",
    "Q",
    "P",
    "F1",
    "Ctrl+M",
    "Ctrl+F",
    "Shift+F",
    "ESC",
    "docs/screenshots/omatainer-main.png",
    "docs/screenshots/omatainer-fx.png",
    "docs/screenshots/omatainer-bar-widget.png",
)

DISALLOWED_PUBLIC_PATTERNS = (
    (re.compile(r"\bAUR\b", re.IGNORECASE), "AUR reference"),
    (re.compile(r"\bPKGBUILD\b", re.IGNORECASE), "PKGBUILD reference"),
    (re.compile(r"\b(?:yay|paru)\b", re.IGNORECASE), "AUR helper reference"),
    (re.compile(r"\b(?:Stripe|MRR|ARR|revenue|pricing|billing)\b", re.IGNORECASE), "billing/revenue term"),
    (re.compile(r"\b\d+(?:[.,]\d+)?\s*(?:USD|EUR|GBP)\b", re.IGNORECASE), "currency figure"),
)

DISALLOWED_MARKDOWN_MONEY_PATTERNS = (
    (re.compile(r"\$\d"), "dollar/money figure"),
)

DISALLOWED_CAMPAIGN_PATTERNS = (
    (re.compile(r"\bhemiuno\b", re.IGNORECASE), "internal venture name"),
    (re.compile(r"\bneon/", re.IGNORECASE), "internal branch name"),
    (re.compile(r"\bhpeliteclient\b", re.IGNORECASE), "internal hostname"),
    (re.compile(r"/home/michael\b"), "hardcoded user home path"),
)

ANSI_ESCAPE_RE = re.compile(r"\x1b")
EMPTY_IMG_ALT_RE = re.compile(r"!\[\s*\]\(")


def github_slug(heading: str) -> str:
    """Approximate GitHub Flavored Markdown heading slug."""
    text = heading.strip().lower()
    text = re.sub(r"\[([^\]]+)\]\([^)]+\)", r"\1", text)
    text = re.sub(r"[`*_~]", "", text)
    text = re.sub(r"[^\w\s-]", "", text, flags=re.UNICODE)
    text = text.replace(" ", "-")
    return text


def parse_headings(md_text: str) -> tuple[list[tuple[int, str]], set[str]]:
    headings: list[tuple[int, str]] = []
    slugs: set[str] = set()
    counts: dict[str, int] = {}
    in_fence = False
    for line in md_text.splitlines():
        if line.strip().startswith("```"):
            in_fence = not in_fence
            continue
        if in_fence:
            continue
        m = re.match(r"^(#{1,6})\s+(.+?)\s*#*$", line)
        if m:
            level = len(m.group(1))
            title = m.group(2)
            headings.append((level, title))
            base = github_slug(title)
            n = counts.get(base, 0)
            slug = base if n == 0 else f"{base}-{n}"
            counts[base] = n + 1
            slugs.add(slug)
    return headings, slugs


def extract_md_links(md_text: str) -> list[str]:
    links: list[str] = []
    in_fence = False
    for line in md_text.splitlines():
        if line.strip().startswith("```"):
            in_fence = not in_fence
            continue
        if in_fence:
            continue
        cleaned = re.sub(r"`[^`]*`", "", line)
        for m in re.finditer(r"!?\[[^\]]*\]\(([^)\s]+)(?:\s+\"[^\"]*\")?\)", cleaned):
            links.append(m.group(1))
    return links


def read_cargo_version(cargo_toml: Path) -> str:
    if cargo_toml.is_symlink() or not cargo_toml.is_file():
        raise ValueError("Cargo.toml missing or symlinked")
    text = cargo_toml.read_text(encoding="utf-8")
    if tomllib is not None:
        data = tomllib.loads(text)
        pkg = data.get("package") if isinstance(data, dict) else None
        ver = pkg.get("version") if isinstance(pkg, dict) else None
        if not isinstance(ver, str) or not ver.strip():
            raise ValueError("Cargo.toml missing string package.version")
        return ver
    m = re.search(r'(?m)^version\s*=\s*"([^"]+)"', text)
    if not m:
        raise ValueError("could not parse version from Cargo.toml")
    return m.group(1)


def read_lock_version(cargo_lock: Path, pkg_name: str = "omatainer") -> str:
    if cargo_lock.is_symlink() or not cargo_lock.is_file():
        raise ValueError("Cargo.lock missing or symlinked")
    text = cargo_lock.read_text(encoding="utf-8")
    if tomllib is not None:
        data = tomllib.loads(text)
        pkgs = data.get("package") if isinstance(data, dict) else None
        if isinstance(pkgs, list):
            matches = [
                str(p["version"])
                for p in pkgs
                if isinstance(p, dict)
                and p.get("name") == pkg_name
                and isinstance(p.get("version"), str)
                and p["version"].strip()
            ]
            if len(matches) == 1:
                return matches[0]
            if len(matches) > 1:
                raise ValueError(f"multiple {pkg_name} entries found in Cargo.lock")
            raise ValueError(f"could not find {pkg_name} version in Cargo.lock")
    m = re.search(
        rf'\[\[package\]\]\s*\nname\s*=\s*"{re.escape(pkg_name)}"\s*\nversion\s*=\s*"([^"]+)"',
        text,
    )
    if not m:
        raise ValueError(f"could not find {pkg_name} version in Cargo.lock")
    return m.group(1)


def check_versions(root: Path, expected_tag: str | None, errors: list[str]) -> str:
    try:
        cargo_ver = read_cargo_version(root / "Cargo.toml")
    except (OSError, ValueError, KeyError, TypeError) as exc:
        errors.append(f"Cargo.toml invalid: {exc}")
        return "unknown"

    try:
        lock_ver = read_lock_version(root / "Cargo.lock")
        if lock_ver != cargo_ver:
            errors.append(f"Cargo.lock version ({lock_ver}) != Cargo.toml ({cargo_ver})")
    except (OSError, ValueError, KeyError, TypeError) as exc:
        errors.append(f"Cargo.lock invalid: {exc}")

    manifest_path = root / "plugin/manifest.json"
    if manifest_path.is_symlink() or not manifest_path.is_file():
        errors.append("plugin/manifest.json missing or symlinked")
    else:
        try:
            manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
            if not isinstance(manifest, dict):
                errors.append("plugin/manifest.json root must be a JSON object")
            else:
                plugin_ver = str(manifest.get("version", ""))
                if plugin_ver != cargo_ver:
                    errors.append(f"plugin/manifest.json version ({plugin_ver}) != Cargo.toml ({cargo_ver})")
        except (OSError, ValueError, TypeError) as exc:
            errors.append(f"plugin/manifest.json invalid JSON: {exc}")

    changelog_path = root / "CHANGELOG.md"
    if changelog_path.is_symlink() or not changelog_path.is_file():
        errors.append("CHANGELOG.md missing or symlinked")
    else:
        try:
            changelog_text = changelog_path.read_text(encoding="utf-8")
        except OSError as exc:
            errors.append(f"CHANGELOG.md unreadable: {exc}")
        else:
            top_heading = re.search(r"(?m)^## \[([^\]]+)\]", changelog_text)
            if not top_heading:
                errors.append("CHANGELOG.md missing any '## [X.Y.Z]' release heading")
            elif top_heading.group(1) != cargo_ver:
                errors.append(
                    f"CHANGELOG.md top heading ({top_heading.group(1)}) != Cargo.toml ({cargo_ver})"
                )

            if f"[{cargo_ver}]: https://github.com/michaelmonetized/omatainer/" not in changelog_text:
                errors.append(f"CHANGELOG.md missing bottom reference link for [{cargo_ver}]")

    if expected_tag and expected_tag != f"v{cargo_ver}":
        errors.append(f"expected tag ({expected_tag}) != v{cargo_ver}")

    return cargo_ver


def check_plugin_manifest(root: Path, errors: list[str]) -> None:
    plugin_dir = root / "plugin"
    if plugin_dir.is_symlink() or not plugin_dir.is_dir():
        errors.append("plugin/ directory missing or symlinked")
        return
    plugin_root = plugin_dir.resolve()
    manifest_path = plugin_dir / "manifest.json"
    if manifest_path.is_symlink() or not manifest_path.is_file():
        errors.append("plugin/manifest.json missing or symlinked")
        return
    try:
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        errors.append(f"plugin/manifest.json invalid JSON: {exc}")
        return
    if not isinstance(manifest, dict):
        errors.append("plugin/manifest.json root must be a JSON object")
        return
    for key in ("schemaVersion", "id", "name", "version", "entryPoints"):
        if key not in manifest:
            errors.append(f"plugin/manifest.json missing required key: {key}")
    entry_points = manifest.get("entryPoints", {})
    if not isinstance(entry_points, dict) or not entry_points:
        errors.append("plugin/manifest.json entryPoints must be a non-empty object")
    else:
        for role, filename in entry_points.items():
            if not isinstance(filename, str) or not filename or Path(filename).is_absolute():
                errors.append(f"plugin/manifest.json entryPoint '{role}' has invalid filename: {filename!r}")
                continue
            target = plugin_dir / filename
            if target.is_symlink() or not target.is_file():
                errors.append(
                    f"plugin/manifest.json entryPoint '{role}' missing or symlinked: {target}"
                )
                continue
            if not target.resolve().is_relative_to(plugin_root):
                errors.append(
                    f"plugin/manifest.json entryPoint '{role}' escapes plugin/: {filename!r}"
                )


def strip_fenced_blocks(md_text: str) -> str:
    prose_lines: list[str] = []
    in_fence = False
    for line in md_text.splitlines():
        if line.strip().startswith("```"):
            in_fence = not in_fence
            continue
        if not in_fence:
            prose_lines.append(line)
    return "\n".join(prose_lines)


def check_markdown_docs(root: Path, errors: list[str]) -> None:
    docs: list[Path] = []
    for req_rel in ("README.md", "CHANGELOG.md", "docs/RELEASING.md"):
        doc_path = root / req_rel
        if doc_path.is_symlink() or not doc_path.is_file():
            errors.append(f"{req_rel} does not exist (or is a symlink)")
        else:
            docs.append(doc_path)

    drafts_dir = root / "drafts"
    if drafts_dir.is_symlink():
        errors.append("drafts/ must not be a symlink")
    elif drafts_dir.is_dir():
        for entry in sorted(drafts_dir.glob("*.md")):
            if entry.is_symlink():
                errors.append(f"drafts/{entry.name} must not be a symlink")
            elif entry.is_file() and entry.name in (
                "pr-consolidation-plan.md",
                "README.md",
                "triage-issues-and-prs.md",
            ):
                docs.append(entry)

    slug_cache: dict[Path, set[str]] = {}
    for doc in docs:
        text = doc.read_text(encoding="utf-8")
        headings, slugs = parse_headings(text)
        slug_cache[doc.resolve()] = slugs

        if doc.name in ("README.md", "pr-consolidation-plan.md", "RELEASING.md"):
            h1_count = sum(1 for lvl, _ in headings if lvl == 1)
            if h1_count != 1:
                errors.append(f"{doc.relative_to(root)} must have exactly 1 H1 (found {h1_count})")
            if headings and headings[0][0] != 1:
                errors.append(
                    f"{doc.relative_to(root)} must start with an H1 heading (found H{headings[0][0]} at '{headings[0][1]}')"
                )
            prev_lvl = 0
            for lvl, title in headings:
                if prev_lvl and lvl > prev_lvl + 1:
                    errors.append(
                        f"{doc.relative_to(root)} skips heading level H{prev_lvl} -> H{lvl} at '{title}'"
                    )
                prev_lvl = lvl

        prose = strip_fenced_blocks(text)
        if EMPTY_IMG_ALT_RE.search(prose):
            errors.append(f"{doc.relative_to(root)}: contains Markdown image with empty alt text")

    for doc in docs:
        text = doc.read_text(encoding="utf-8")
        rel_doc = doc.relative_to(root)
        for link in extract_md_links(text):
            if link.startswith(("http://", "https://", "mailto:")):
                continue
            if link.startswith("#"):
                anchor = link[1:]
                if anchor not in slug_cache[doc.resolve()]:
                    errors.append(f"{rel_doc}: broken internal anchor '#{anchor}'")
                continue
            path_part, _, anchor = link.partition("#")
            if Path(path_part).is_absolute():
                errors.append(f"{rel_doc}: relative link escapes repository root '{link}'")
                continue
            target = (doc.parent / path_part).resolve()
            if not target.is_relative_to(root):
                errors.append(f"{rel_doc}: relative link escapes repository root '{link}'")
                continue
            if not target.exists():
                errors.append(f"{rel_doc}: broken relative link '{link}'")
                continue
            if anchor and target.is_file() and target.suffix == ".md":
                if target not in slug_cache:
                    _, slug_cache[target] = parse_headings(target.read_text(encoding="utf-8"))
                if anchor not in slug_cache[target]:
                    errors.append(f"{rel_doc}: broken cross-file anchor '{link}'")

    readme_path = root / "README.md"
    if readme_path.is_file() and not readme_path.is_symlink():
        readme_text = readme_path.read_text(encoding="utf-8")
        for token in REQUIRED_README_TOKENS:
            if token not in readme_text:
                errors.append(f"README.md missing src/ui.rs test-asserted token: {token!r}")

        expected_install_url = (
            "https://github.com/michaelmonetized/omatainer/releases/latest/download/install.sh"
        )
        if expected_install_url not in readme_text:
            errors.append(f"README.md missing canonical release installer URL: {expected_install_url}")


def check_workflow(root: Path, errors: list[str]) -> None:
    wf_path = root / ".github/workflows/release.yml"
    if wf_path.is_symlink() or not wf_path.is_file():
        errors.append(".github/workflows/release.yml does not exist (or is a symlink)")
        return
    raw = wf_path.read_text(encoding="utf-8")

    # Security / immutability invariants on workflow source.
    if "Swatinem/rust-cache" in raw:
        errors.append("release.yml must not use Swatinem/rust-cache (cache-poisoning risk)")
    if "--clobber" in raw:
        errors.append("release.yml must not pass --clobber to gh release")
    if "--cleanup-tag" in raw:
        errors.append("release.yml must not pass --cleanup-tag to gh release delete")
    if "pull_request" in raw:
        errors.append("release.yml must not trigger on pull_request / pull_request_target")

    # Every `uses:` action must be pinned to a 40-hex commit SHA (fail if 0 found).
    uses_matches = list(re.finditer(r"(?m)^\s*-?\s*uses:\s*([^\s#]+)", raw))
    if not uses_matches:
        errors.append("release.yml contains no pinned 'uses:' actions")
    for m in uses_matches:
        action_ref = m.group(1).strip("'\"")
        if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+@[0-9a-f]{40}", action_ref):
            errors.append(f"release.yml action not pinned to 40-char SHA: {action_ref}")

    # Validate MATRIX_JSON and every container_image (both JSON and YAML forms; fail if 0 found).
    matrix_match = re.search(r"MATRIX_JSON='([^']+)'", raw)
    img_refs: list[str] = []
    if not matrix_match:
        errors.append("release.yml missing MATRIX_JSON single-source-of-truth definition")
    else:
        try:
            matrix_entries = json.loads(matrix_match.group(1))
        except json.JSONDecodeError as exc:
            errors.append(f"release.yml MATRIX_JSON is invalid JSON: {exc}")
            matrix_entries = []
        if not isinstance(matrix_entries, list) or not matrix_entries:
            errors.append("release.yml MATRIX_JSON must be a non-empty JSON array")
        else:
            for entry in matrix_entries:
                for req_key in ("target", "runs_on", "container_image"):
                    if not isinstance(entry, dict) or not entry.get(req_key):
                        errors.append(f"release.yml MATRIX_JSON entry missing '{req_key}'")
                if isinstance(entry, dict) and entry.get("container_image"):
                    img_refs.append(str(entry["container_image"]))

    for m in re.finditer(r'(?m)^\s*-?\s*container_image:\s*([^\s#]+)', raw):
        img_refs.append(m.group(1).strip("'\""))

    if not img_refs:
        errors.append("release.yml contains no digest-pinned container_image entries")
    for img in img_refs:
        if not re.fullmatch(r"[^@]+@sha256:[0-9a-f]{64}", img):
            errors.append(f"release.yml container_image not pinned by @sha256: {img}")

    if yaml is not None:
        try:
            doc = yaml.safe_load(raw)
        except Exception as exc:
            errors.append(f"release.yml failed YAML parse: {exc}")
            return
        if not isinstance(doc, dict):
            errors.append("release.yml did not parse as a YAML mapping")
            return
        triggers = doc.get("on", doc.get(True))
        if not isinstance(triggers, dict) or "push" not in triggers or "workflow_dispatch" not in triggers:
            errors.append("release.yml must define both push and workflow_dispatch triggers")
        if doc.get("permissions") != {}:
            errors.append("release.yml top-level permissions must be {}")
        jobs = doc.get("jobs")
        if not isinstance(jobs, dict):
            errors.append("release.yml jobs must be a YAML mapping")
            return
        for req_job in ("resolve", "test", "build", "publish-release"):
            if req_job not in jobs:
                errors.append(f"release.yml missing required job: {req_job}")
        pub = jobs.get("publish-release")
        if not isinstance(pub, dict):
            errors.append("publish-release job must be a YAML mapping")
            return
        if "is_dry_run == 'false'" not in str(pub.get("if", "")):
            errors.append("publish-release must be gated by is_dry_run == 'false'")
        if pub.get("permissions") != {"contents": "write"}:
            errors.append("publish-release must declare permissions: {contents: write}")
        steps = pub.get("steps")
        if isinstance(steps, list):
            for step in steps:
                if not isinstance(step, dict):
                    continue
                uses_str = str(step.get("uses", ""))
                if uses_str.startswith("actions/checkout"):
                    errors.append("publish-release must not run actions/checkout")
                if uses_str.startswith("actions/download-artifact"):
                    with_cfg = step.get("with")
                    if not isinstance(with_cfg, dict) or with_cfg.get("digest-mismatch") != "error":
                        errors.append("publish-release download-artifact must set digest-mismatch: error")
    else:
        # Structural fallback checks if PyYAML is not installed.
        for marker in (
            "\npermissions: {}\n",
            "is_dry_run == 'false'",
            "digest-mismatch: error",
            "\n  resolve:\n",
            "\n  test:\n",
            "\n  build:\n",
            "\n  publish-release:\n",
        ):
            if marker not in raw:
                errors.append(f"release.yml missing required structural marker: {marker.strip()!r}")


def check_local_release_script(root: Path, errors: list[str]) -> None:
    script_path = root / "scripts/release-local.sh"
    if script_path.is_symlink() or not script_path.is_file():
        errors.append("scripts/release-local.sh does not exist (or is a symlink)")
        return
    raw = script_path.read_text(encoding="utf-8")

    forbidden_literals = (
        ("--clobber", "must not use --clobber"),
        ("--cleanup-tag", "must not use --cleanup-tag"),
    )
    for token, reason in forbidden_literals:
        if token in raw:
            errors.append(f"scripts/release-local.sh {reason}")

    forbidden_regexes = (
        (re.compile(r"\bgh\s+release\s+delete\b"), "must not invoke gh release delete"),
        (re.compile(r"\bgit\b[^\n]*\bpush\b[^\n]*(?:--force\b|--force-with-lease\b|\s-f\b)"), "must not force-push"),
        (re.compile(r"\bgit\b[^\n]*\btag\b[^\n]*(?:--force\b|\s-f\b)"), "must not force-overwrite tags"),
        (re.compile(r"\bgh\s+workflow\s+run\b"), "must not trigger GitHub Actions workflows"),
        (re.compile(r"\bgh\s+pr\s+create\b"), "must not create PRs"),
        (re.compile(r"\bgh\s+issue\s+create\b"), "must not create issues"),
    )
    for pattern, reason in forbidden_regexes:
        if pattern.search(raw):
            errors.append(f"scripts/release-local.sh {reason}")

    required_markers = (
        "--locked",
        "--cap-drop=ALL",
        "no-new-privileges:true",
        "--network=none",
        ":ro",
        "--proto '=https' --proto-redir '=https' --tlsv1.2",
    )
    for marker in required_markers:
        if marker not in raw:
            errors.append(f"scripts/release-local.sh missing required hardening marker: {marker!r}")

    img_match = re.search(r'(?m)^(?:readonly\s+)?CONTAINER_IMAGE="([^"]+)"\s*$', raw)
    if not img_match:
        errors.append('scripts/release-local.sh missing top-level CONTAINER_IMAGE="..." definition')
        return
    local_img = img_match.group(1)
    if not re.fullmatch(r"[^@]+@sha256:[0-9a-f]{64}", local_img):
        errors.append(f"scripts/release-local.sh CONTAINER_IMAGE is not digest-pinned: {local_img}")
        return

    wf_path = root / ".github/workflows/release.yml"
    if not wf_path.is_symlink() and wf_path.is_file():
        wf_raw = wf_path.read_text(encoding="utf-8")
        matrix_match = re.search(r"MATRIX_JSON='([^']+)'", wf_raw)
        if matrix_match:
            try:
                matrix_entries = json.loads(matrix_match.group(1))
            except json.JSONDecodeError:
                matrix_entries = []
            wf_imgs = {
                str(entry["container_image"])
                for entry in matrix_entries
                if isinstance(entry, dict) and entry.get("container_image")
            }
            if wf_imgs and local_img not in wf_imgs:
                errors.append(
                    f"scripts/release-local.sh CONTAINER_IMAGE ({local_img}) does not match release.yml ({sorted(wf_imgs)})"
                )


def scan_text_hygiene(label: str, text: str, *, is_markdown: bool, check_ansi: bool, errors: list[str]) -> None:
    for pattern, desc in DISALLOWED_PUBLIC_PATTERNS:
        if pattern.search(text):
            errors.append(f"{label}: contains disallowed {desc}")
    for pattern, desc in DISALLOWED_CAMPAIGN_PATTERNS:
        if pattern.search(text):
            errors.append(f"{label}: contains disallowed {desc}")
    if check_ansi and ANSI_ESCAPE_RE.search(text):
        errors.append(f"{label}: contains raw ANSI escape sequences")
    if is_markdown:
        prose = strip_fenced_blocks(text)
        for pattern, desc in DISALLOWED_MARKDOWN_MONEY_PATTERNS:
            if pattern.search(prose):
                errors.append(f"{label}: contains disallowed {desc}")


def check_policy_hygiene(root: Path, errors: list[str]) -> None:
    checked_set: list[Path] = [
        root / "README.md",
        root / "CHANGELOG.md",
        root / "CONTRACT.md",
        root / "Cargo.toml",
        root / "plugin/manifest.json",
        root / "install.sh",
    ]
    for subdir, pattern in (("docs", "*.md"), ("drafts", "*.md")):
        d = root / subdir
        if d.is_dir():
            checked_set.extend(sorted(p for p in d.glob(pattern) if p.is_file() and not p.is_symlink()))
    scripts_dir = root / "scripts"
    if scripts_dir.is_dir():
        for p in sorted(scripts_dir.iterdir()):
            if p.name == "check-release-integrity.py":
                continue
            if p.is_file() and not p.is_symlink():
                checked_set.append(p)

    seen: set[Path] = set()
    for path in checked_set:
        if not path.is_file() or path.is_symlink():
            continue
        resolved = path.resolve()
        if resolved in seen:
            continue
        seen.add(resolved)
        text = path.read_text(encoding="utf-8")
        rel = str(path.relative_to(root))
        scan_text_hygiene(
            rel,
            text,
            is_markdown=(path.suffix == ".md"),
            check_ansi=False,
            errors=errors,
        )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", default=".", help="Repository root directory")
    parser.add_argument("--expected-tag", default=None, help="Optional release tag (e.g. v0.1.2)")
    parser.add_argument(
        "--check-text",
        action="append",
        default=[],
        help="Scan a standalone text/Markdown file for policy hygiene and ANSI escapes",
    )
    args = parser.parse_args(argv)

    errors: list[str] = []
    if args.check_text:
        for raw_path in args.check_text:
            p = Path(raw_path)
            if p.is_symlink() or not p.is_file():
                errors.append(f"{raw_path}: missing or symlinked text file")
                continue
            text = p.read_text(encoding="utf-8")
            scan_text_hygiene(
                raw_path,
                text,
                is_markdown=True,
                check_ansi=True,
                errors=errors,
            )
        if errors:
            for err in errors:
                sys.stderr.write(f"FAIL: {err}\n")
            return 1
        print(f"PASS: text hygiene checks passed ({len(args.check_text)} file(s))")
        return 0

    if not args.root:
        sys.stderr.write("FAIL: --root must not be empty\n")
        return 1
    root_arg = Path(args.root)
    if root_arg.is_symlink() or not root_arg.is_dir():
        sys.stderr.write(f"FAIL: --root must be an existing non-symlink directory: {args.root}\n")
        return 1
    root = root_arg.resolve()

    version = check_versions(root, args.expected_tag, errors)
    check_plugin_manifest(root, errors)
    check_markdown_docs(root, errors)
    check_workflow(root, errors)
    check_local_release_script(root, errors)
    check_policy_hygiene(root, errors)

    if errors:
        for err in errors:
            sys.stderr.write(f"FAIL: {err}\n")
        return 1

    print(f"PASS: release integrity checks passed (version {version})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
