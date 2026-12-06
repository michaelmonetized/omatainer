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
    (re.compile(r"\bAUR\b"), "AUR reference"),
    (re.compile(r"\bPKGBUILD\b"), "PKGBUILD reference"),
    (re.compile(r"\b(?:yay|paru)\b"), "AUR helper reference"),
    (re.compile(r"\b(?:Stripe|MRR|ARR|revenue|pricing)\b", re.IGNORECASE), "billing/revenue term"),
)

DISALLOWED_MARKDOWN_MONEY_PATTERNS = (
    (re.compile(r"\$\d"), "dollar/money figure"),
)

DISALLOWED_CAMPAIGN_PATTERNS = (
    (re.compile(r"\bhemiuno\b", re.IGNORECASE), "internal venture name"),
    (re.compile(r"\bneon/"), "internal branch name"),
)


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
    text = cargo_toml.read_text(encoding="utf-8")
    if tomllib is not None:
        data = tomllib.loads(text)
        return str(data["package"]["version"])
    m = re.search(r'(?m)^version\s*=\s*"([^"]+)"', text)
    if not m:
        raise ValueError("could not parse version from Cargo.toml")
    return m.group(1)


def read_lock_version(cargo_lock: Path, pkg_name: str = "omatainer") -> str:
    text = cargo_lock.read_text(encoding="utf-8")
    m = re.search(
        rf'\[\[package\]\]\s*\nname\s*=\s*"{re.escape(pkg_name)}"\s*\nversion\s*=\s*"([^"]+)"',
        text,
    )
    if not m:
        raise ValueError(f"could not find {pkg_name} version in Cargo.lock")
    return m.group(1)


def check_versions(root: Path, expected_tag: str | None, errors: list[str]) -> str:
    cargo_ver = read_cargo_version(root / "Cargo.toml")
    lock_ver = read_lock_version(root / "Cargo.lock")
    manifest = json.loads((root / "plugin/manifest.json").read_text(encoding="utf-8"))
    plugin_ver = str(manifest.get("version", ""))

    if lock_ver != cargo_ver:
        errors.append(f"Cargo.lock version ({lock_ver}) != Cargo.toml ({cargo_ver})")
    if plugin_ver != cargo_ver:
        errors.append(f"plugin/manifest.json version ({plugin_ver}) != Cargo.toml ({cargo_ver})")

    changelog_text = (root / "CHANGELOG.md").read_text(encoding="utf-8")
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
    plugin_root = (root / "plugin").resolve()
    manifest_path = root / "plugin/manifest.json"
    if manifest_path.is_symlink() or not manifest_path.is_file():
        errors.append("plugin/manifest.json missing or symlinked")
        return
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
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
            target = root / "plugin" / filename
            if target.is_symlink() or not target.is_file():
                errors.append(
                    f"plugin/manifest.json entryPoint '{role}' missing or symlinked: {target}"
                )
                continue
            if not target.resolve().is_relative_to(plugin_root):
                errors.append(
                    f"plugin/manifest.json entryPoint '{role}' escapes plugin/: {filename!r}"
                )


def check_markdown_docs(root: Path, errors: list[str]) -> None:
    docs = [root / "README.md", root / "CHANGELOG.md"]
    for extra in (
        root / "drafts/pr-consolidation-plan.md",
        root / "drafts/README.md",
        root / "drafts/triage-issues-and-prs.md",
    ):
        if extra.is_file():
            docs.append(extra)

    slug_cache: dict[Path, set[str]] = {}
    for doc in docs:
        text = doc.read_text(encoding="utf-8")
        headings, slugs = parse_headings(text)
        slug_cache[doc.resolve()] = slugs

        if doc.name in ("README.md", "pr-consolidation-plan.md"):
            h1_count = sum(1 for lvl, _ in headings if lvl == 1)
            if h1_count != 1:
                errors.append(f"{doc.relative_to(root)} must have exactly 1 H1 (found {h1_count})")
            prev_lvl = 0
            for lvl, title in headings:
                if prev_lvl and lvl > prev_lvl + 1:
                    errors.append(
                        f"{doc.relative_to(root)} skips heading level H{prev_lvl} -> H{lvl} at '{title}'"
                    )
                prev_lvl = lvl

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
            target = (doc.parent / path_part).resolve()
            if not target.exists():
                errors.append(f"{rel_doc}: broken relative link '{link}'")
                continue
            if anchor and target.is_file() and target.suffix == ".md":
                if target not in slug_cache:
                    _, slug_cache[target] = parse_headings(target.read_text(encoding="utf-8"))
                if anchor not in slug_cache[target]:
                    errors.append(f"{rel_doc}: broken cross-file anchor '{link}'")

    readme_text = (root / "README.md").read_text(encoding="utf-8")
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
    if not wf_path.is_file():
        errors.append(".github/workflows/release.yml does not exist")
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
        doc = yaml.safe_load(raw)
        if not isinstance(doc, dict):
            errors.append("release.yml did not parse as a YAML mapping")
            return
        triggers = doc.get("on", doc.get(True))
        if not isinstance(triggers, dict) or "push" not in triggers or "workflow_dispatch" not in triggers:
            errors.append("release.yml must define both push and workflow_dispatch triggers")
        if doc.get("permissions") != {}:
            errors.append("release.yml top-level permissions must be {}")
        jobs = doc.get("jobs", {})
        for req_job in ("resolve", "test", "build", "publish-release"):
            if req_job not in jobs:
                errors.append(f"release.yml missing required job: {req_job}")
        pub = jobs.get("publish-release", {})
        if "is_dry_run == 'false'" not in str(pub.get("if", "")):
            errors.append("publish-release must be gated by is_dry_run == 'false'")
        if pub.get("permissions") != {"contents": "write"}:
            errors.append("publish-release must declare permissions: {contents: write}")
        for step in pub.get("steps", []):
            uses_str = str(step.get("uses", ""))
            if uses_str.startswith("actions/checkout"):
                errors.append("publish-release must not run actions/checkout")
            if uses_str.startswith("actions/download-artifact"):
                if step.get("with", {}).get("digest-mismatch") != "error":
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


def check_policy_hygiene(root: Path, errors: list[str]) -> None:
    checked_files = [
        root / "README.md",
        root / "CHANGELOG.md",
        root / "install.sh",
        root / "scripts/render-release-notes.py",
        root / "drafts/README.md",
        root / "drafts/pr-consolidation-plan.md",
        root / "drafts/triage-issues-and-prs.md",
    ]

    for path in checked_files:
        if not path.is_file():
            continue
        text = path.read_text(encoding="utf-8")
        rel = path.relative_to(root)
        for pattern, label in DISALLOWED_PUBLIC_PATTERNS:
            if pattern.search(text):
                errors.append(f"{rel}: contains disallowed {label}")
        for pattern, label in DISALLOWED_CAMPAIGN_PATTERNS:
            if pattern.search(text):
                errors.append(f"{rel}: contains disallowed {label}")
        if path.suffix == ".md":
            # Strip fenced code blocks so shell/awk positional vars like $0/$1 do not false-positive.
            prose_lines: list[str] = []
            in_fence = False
            for line in text.splitlines():
                if line.strip().startswith("```"):
                    in_fence = not in_fence
                    continue
                if not in_fence:
                    prose_lines.append(line)
            prose = "\n".join(prose_lines)
            for pattern, label in DISALLOWED_MARKDOWN_MONEY_PATTERNS:
                if pattern.search(prose):
                    errors.append(f"{rel}: contains disallowed {label}")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", default=".", help="Repository root directory")
    parser.add_argument("--expected-tag", default=None, help="Optional release tag (e.g. v0.1.2)")
    args = parser.parse_args()

    root = Path(args.root).resolve()
    errors: list[str] = []

    version = check_versions(root, args.expected_tag, errors)
    check_plugin_manifest(root, errors)
    check_markdown_docs(root, errors)
    check_workflow(root, errors)
    check_policy_hygiene(root, errors)

    if errors:
        for err in errors:
            sys.stderr.write(f"FAIL: {err}\n")
        return 1

    print(f"PASS: release integrity checks passed (version {version})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
