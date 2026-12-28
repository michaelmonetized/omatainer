#!/usr/bin/env python3
"""Offline unit tests for Omatainer release, integrity, notes, config-patcher, and packaging scripts."""

from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
import contextlib
import hashlib
import importlib.util
import io
import json
import os
import stat
import subprocess
import sys
import tarfile
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCRIPTS_DIR = ROOT / "scripts"
CHECK_INTEGRITY = SCRIPTS_DIR / "check-release-integrity.py"
RENDER_NOTES = SCRIPTS_DIR / "render-release-notes.py"
PATCH_CONFIGS = SCRIPTS_DIR / "patch-omarchy-configs.py"
GEN_LICENSES = SCRIPTS_DIR / "generate-third-party-licenses.py"
PACKAGE_RELEASE = SCRIPTS_DIR / "package-release.sh"

PINNED_IMAGE = (
    "public.ecr.aws/ubuntu/ubuntu:22.04@sha256:"
    "b682e31336cc8e0a73ed91ab32b7a95e32591c5ff09994490a20accf9b3600f9"
)
PINNED_ACTION = "actions/checkout@" + ("a" * 40)
PINNED_DL_ACTION = "actions/download-artifact@" + ("b" * 40)


_MOD_CACHE: dict[str, object] = {}


def load_module(name: str, path: Path):
    cached = _MOD_CACHE.get(name)
    if cached is not None:
        return cached
    spec = importlib.util.spec_from_file_location(name, path)
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    _MOD_CACHE[name] = mod
    return mod


def run_py(script: Path, *args: str, cwd: Path | None = None) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [sys.executable, "-I", "-B", str(script), *args],
        cwd=str(cwd) if cwd else None,
        capture_output=True,
        text=True,
    )


def call_main(name: str, script: Path, *args: str, pass_argv0: bool = False) -> subprocess.CompletedProcess[str]:
    mod = load_module(name, script)
    out = io.StringIO()
    err = io.StringIO()
    orig_cwd = os.getcwd()
    orig_env = dict(os.environ)
    rc: int
    try:
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            try:
                argv = [str(script), *args] if pass_argv0 else list(args)
                raw_rc = mod.main(argv)
            except SystemExit as exc:
                if exc.code is None:
                    rc = 0
                elif isinstance(exc.code, int) and not isinstance(exc.code, bool):
                    rc = exc.code
                else:
                    err.write(f"{exc.code}\n")
                    rc = 1
            else:
                if not isinstance(raw_rc, int) or isinstance(raw_rc, bool):
                    raise AssertionError(f"{name}.main returned non-int exit code: {raw_rc!r}")
                rc = raw_rc
    finally:
        cwd_changed = os.getcwd() != orig_cwd
        env_changed = dict(os.environ) != orig_env
        if cwd_changed:
            os.chdir(orig_cwd)
        if env_changed:
            os.environ.clear()
            os.environ.update(orig_env)
        if cwd_changed or env_changed:
            raise AssertionError(
                f"{name}.main leaked process state (cwd_changed={cwd_changed}, env_changed={env_changed})"
            )
    return subprocess.CompletedProcess([str(script), *args], rc, out.getvalue(), err.getvalue())


def build_valid_repo_fixture(repo: Path, version: str = "0.2.0") -> None:
    """Create a minimal synthetic repo tree satisfying check-release-integrity.py."""
    for rel in (
        "plugin",
        "docs/screenshots",
        "drafts",
        ".github/workflows",
        "scripts",
    ):
        (repo / rel).mkdir(parents=True, exist_ok=True)

    (repo / "Cargo.toml").write_text(
        f'[package]\nname = "omatainer"\nversion = "{version}"\nedition = "2021"\n',
        encoding="utf-8",
    )
    (repo / "Cargo.lock").write_text(
        f'version = 4\n\n[[package]]\nname = "omatainer"\nversion = "{version}"\n',
        encoding="utf-8",
    )
    (repo / "plugin/manifest.json").write_text(
        json.dumps(
            {
                "schemaVersion": 1,
                "id": "omatainer",
                "name": "Omatainer",
                "version": version,
                "entryPoints": {
                    "barWidget": "BarWidget.qml",
                    "service": "Service.qml",
                },
            },
            indent=2,
        )
        + "\n",
        encoding="utf-8",
    )
    (repo / "plugin/BarWidget.qml").write_text("import QtQuick\nItem {}\n", encoding="utf-8")
    (repo / "plugin/Service.qml").write_text("import QtQuick\nItem {}\n", encoding="utf-8")
    for img in ("omatainer-main.png", "omatainer-fx.png", "omatainer-bar-widget.png"):
        (repo / "docs/screenshots" / img).write_bytes(b"\x89PNG\r\n\x1a\n")

    (repo / "README.md").write_text(
        "\n".join(
            [
                "# Omatainer",
                "",
                "![Main](docs/screenshots/omatainer-main.png)",
                "![FX](docs/screenshots/omatainer-fx.png)",
                "![Widget](docs/screenshots/omatainer-bar-widget.png)",
                "",
                "## Shortcuts",
                "",
                "SPACE 1–8 Q P F1 Ctrl+M Ctrl+F Shift+F ESC",
                "https://github.com/michaelmonetized/omatainer/releases/latest/download/install.sh",
                "See [Shortcuts](#shortcuts) and [Releasing](docs/RELEASING.md#quick-release).",
                "",
            ]
        ),
        encoding="utf-8",
    )
    (repo / "CHANGELOG.md").write_text(
        "\n".join(
            [
                "# Changelog",
                "",
                f"## [{version}] - 2026-12-19",
                "",
                "Prebuilt Linux `x86_64` releases and a no-Rust installer.",
                "",
                "### Added",
                "- Release verification.",
                "",
                f"[{version}]: https://github.com/michaelmonetized/omatainer/releases/tag/v{version}",
                "",
            ]
        ),
        encoding="utf-8",
    )
    (repo / "docs/RELEASING.md").write_text(
        "# Releasing Omatainer\n\n## Quick Release\n\nRun local release tooling.\n",
        encoding="utf-8",
    )
    (repo / "CONTRACT.md").write_text("# Contract\n", encoding="utf-8")
    (repo / "install.sh").write_text("#!/usr/bin/env bash\nexit 0\n", encoding="utf-8")

    matrix_json = json.dumps(
        [
            {
                "target": "x86_64-unknown-linux-gnu",
                "runs_on": "ubuntu-22.04",
                "container_image": PINNED_IMAGE,
            }
        ],
        separators=(",", ":"),
    )
    (repo / ".github/workflows/release.yml").write_text(
        "\n".join(
            [
                "name: Release",
                "on:",
                "  push:",
                "    tags: ['v*']",
                "  workflow_dispatch: {}",
                "permissions: {}",
                "jobs:",
                "  resolve:",
                "    runs-on: ubuntu-latest",
                "    steps:",
                f"      - uses: {PINNED_ACTION}",
                f"      - run: MATRIX_JSON='{matrix_json}'",
                "  test:",
                "    runs-on: ubuntu-latest",
                "    steps:",
                f"      - uses: {PINNED_ACTION}",
                "  build:",
                "    runs-on: ubuntu-latest",
                "    steps:",
                f"      - uses: {PINNED_ACTION}",
                "  publish-release:",
                "    if: needs.resolve.outputs.is_dry_run == 'false'",
                "    permissions:",
                "      contents: write",
                "    runs-on: ubuntu-latest",
                "    steps:",
                f"      - uses: {PINNED_DL_ACTION}",
                "        with:",
                "          digest-mismatch: error",
                "",
            ]
        ),
        encoding="utf-8",
    )
    (repo / "scripts/release-local.sh").write_text(
        "\n".join(
            [
                "#!/usr/bin/env bash",
                f'readonly CONTAINER_IMAGE="{PINNED_IMAGE}"',
                "# --locked --cap-drop=ALL no-new-privileges:true --network=none :ro",
                "# --proto '=https' --proto-redir '=https' --tlsv1.2",
                "exit 0",
                "",
            ]
        ),
        encoding="utf-8",
    )


class TestCheckReleaseIntegrity(unittest.TestCase):
    def test_valid_fixture_passes(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            repo = Path(td) / "repo"
            build_valid_repo_fixture(repo, "0.2.0")
            res = run_py(CHECK_INTEGRITY, "--root", str(repo), "--expected-tag", "v0.2.0")
            self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
            self.assertIn("PASS: release integrity checks passed (version 0.2.0)", res.stdout)

    def test_version_mismatches_and_bad_root_fail_cleanly(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            base = Path(td)
            repo = base / "repo"
            build_valid_repo_fixture(repo, "0.2.0")

            # Empty --root and symlinked --root fail cleanly with no traceback
            empty_res = call_main("check_release_integrity", CHECK_INTEGRITY, "--root", "")
            self.assertEqual(empty_res.returncode, 1)
            self.assertNotIn("Traceback", empty_res.stderr)

            link_root = base / "repo-link"
            link_root.symlink_to(repo)
            link_res = call_main("check_release_integrity", CHECK_INTEGRITY, "--root", str(link_root))
            self.assertEqual(link_res.returncode, 1)
            self.assertNotIn("Traceback", link_res.stderr)

            # Wrong expected tag
            tag_res = call_main(
                "check_release_integrity", CHECK_INTEGRITY, "--root", str(repo), "--expected-tag", "v0.3.0"
            )
            self.assertEqual(tag_res.returncode, 1)
            self.assertIn("expected tag", tag_res.stderr)

            # Cargo.lock mismatch (parsed via tomllib even with extra keys)
            (repo / "Cargo.lock").write_text(
                'version = 4\n\n[[package]]\nversion = "0.1.9"\nname = "omatainer"\n',
                encoding="utf-8",
            )
            lock_res = call_main("check_release_integrity", CHECK_INTEGRITY, "--root", str(repo))
            self.assertEqual(lock_res.returncode, 1)
            self.assertIn("Cargo.lock version", lock_res.stderr)
            self.assertNotIn("Traceback", lock_res.stderr)

            # Missing Cargo.lock fails without traceback
            (repo / "Cargo.lock").unlink()
            miss_res = call_main("check_release_integrity", CHECK_INTEGRITY, "--root", str(repo))
            self.assertEqual(miss_res.returncode, 1)
            self.assertIn("Cargo.lock invalid", miss_res.stderr)
            self.assertNotIn("Traceback", miss_res.stderr)

    def test_escaping_links_symlinks_and_policy_hygiene(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            base = Path(td)
            repo = base / "repo"
            build_valid_repo_fixture(repo, "0.2.0")

            # Escaping relative link in README.md (even to nonexistent file)
            readme = repo / "README.md"
            orig_readme = readme.read_text(encoding="utf-8")
            readme.write_text(orig_readme + "\nSee [out](../../nonexistent.md).\n", encoding="utf-8")
            res = call_main("check_release_integrity", CHECK_INTEGRITY, "--root", str(repo))
            self.assertEqual(res.returncode, 1)
            self.assertIn("escapes repository root", res.stderr)
            readme.write_text(orig_readme, encoding="utf-8")

            # Symlinked drafts/*.md rejected
            outside = base / "outside.md"
            outside.write_text("# Outside\n", encoding="utf-8")
            (repo / "drafts/README.md").symlink_to(outside)
            sym_res = call_main("check_release_integrity", CHECK_INTEGRITY, "--root", str(repo))
            self.assertEqual(sym_res.returncode, 1)
            self.assertIn("must not be a symlink", sym_res.stderr)
            (repo / "drafts/README.md").unlink()

            # Policy hygiene catches dynamically constructed banned tokens
            for label, bad_text in [
                ("pkg-ref", "Install via " + "A" + "UR helper."),
                ("host-ref", "Built on " + "hpelite" + "client."),
                ("home-ref", "Path " + "/home/" + "michael/file"),
                ("curr-ref", "Cost is 42 " + "US" + "D."),
                ("dollar-ref", "Only " + "$" + "19 today."),
                ("ansi-ref", "Color \x1b[31mred\x1b[0m text."),
            ]:
                txt = base / f"{label}.md"
                txt.write_text(bad_text + "\n", encoding="utf-8")
                chk = call_main("check_release_integrity", CHECK_INTEGRITY, "--check-text", str(txt))
                self.assertEqual(chk.returncode, 1, f"{label} should fail hygiene")

            # CLI subprocess boundary check for --check-text (verifies argv=None path)
            clean_txt = base / "clean-cli.md"
            clean_txt.write_text("# Clean release notes\n\nAll good.\n", encoding="utf-8")
            cli_ok = run_py(CHECK_INTEGRITY, "--check-text", str(clean_txt))
            self.assertEqual(cli_ok.returncode, 0, cli_ok.stdout + cli_ok.stderr)
            self.assertIn("PASS: text hygiene checks passed", cli_ok.stdout)

            bad_cli_txt = base / "bad-cli.md"
            bad_cli_txt.write_text("Color \x1b[31mred\x1b[0m text.\n", encoding="utf-8")
            cli_bad = run_py(CHECK_INTEGRITY, "--check-text", str(bad_cli_txt))
            self.assertEqual(cli_bad.returncode, 1)
            self.assertIn("ANSI", cli_bad.stderr)

            # call_main preserves SystemExit(0) on --help without mutating cwd/env
            help_res = call_main("check_release_integrity", CHECK_INTEGRITY, "--help")
            self.assertEqual(help_res.returncode, 0)
            self.assertIn("--check-text", help_res.stdout)


class TestRenderReleaseNotes(unittest.TestCase):
    def test_self_test_and_fenced_changelog_and_override_blank_lines(self) -> None:
        res = run_py(RENDER_NOTES, "--self-test")
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)

        mod = load_module("render_release_notes", RENDER_NOTES)
        changelog = "\n".join(
            [
                "# Changelog",
                "",
                "## [0.2.0] - 2026-12-19",
                "",
                "Deterministic release verification.",
                "",
                "```markdown",
                "## [0.0.1] - Example inside fence",
                "```",
                "",
                "### Fixed",
                "- Kept content after fenced heading.",
                "",
                "## [0.1.2] - 2026-12-06",
                "",
                "Older release.",
                "",
            ]
        )
        title, body = mod.render_from_changelog("v0.2.0", changelog)
        mod.validate_rendered(title, body)
        self.assertIn("Kept content after fenced heading.", body)
        self.assertNotIn("Older release.", body)
        self.assertIn("compare/v0.1.2...v0.2.0", body)

        # Override with leading blank lines before H1 strips first H1 cleanly
        override_ok = "\n\n# Omatainer v0.2.0 — Clean Override\n\nSummary body.\n\n---\n\n## Maintainer Checklist\nSecret\n"
        otitle, obody = mod.render_from_override("v0.2.0", override_ok)
        mod.validate_rendered(otitle, obody)
        self.assertEqual(otitle, "Omatainer v0.2.0 — Clean Override")
        self.assertNotIn("Maintainer Checklist", obody)

        # Duplicate H1 in override must still fail validation
        override_dup = "\n# Title One\n# Title Two\nBody\n"
        dtitle, dbody = mod.render_from_override("v0.2.0", override_dup)
        with self.assertRaises(ValueError):
            mod.validate_rendered(dtitle, dbody)

    def test_symlink_and_bad_output_rejected_before_write(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            base = Path(td)
            changelog = base / "CHANGELOG.md"
            changelog.write_text("## [0.2.0] - 2026-12-19\n\nRelease text.\n", encoding="utf-8")
            drafts = base / "drafts"
            drafts.mkdir()
            decoy = base / "decoy.txt"
            decoy.write_text("original", encoding="utf-8")

            # Symlinked override file fails closed
            (drafts / "release-notes-v0.2.0.md").symlink_to(decoy)
            r1 = run_py(
                RENDER_NOTES,
                "--tag",
                "v0.2.0",
                "--changelog",
                str(changelog),
                "--drafts-dir",
                str(drafts),
            )
            self.assertEqual(r1.returncode, 1)
            (drafts / "release-notes-v0.2.0.md").unlink()

            # Symlinked output-body fails BEFORE writing output-title
            title_out = base / "title.txt"
            body_link = base / "body-link.md"
            body_link.symlink_to(decoy)
            r2 = run_py(
                RENDER_NOTES,
                "--tag",
                "v0.2.0",
                "--changelog",
                str(changelog),
                "--drafts-dir",
                str(drafts),
                "--output-title",
                str(title_out),
                "--output-body",
                str(body_link),
            )
            self.assertEqual(r2.returncode, 1)
            self.assertFalse(title_out.exists(), "output-title must not be written when output-body is invalid")
            self.assertEqual(decoy.read_text(encoding="utf-8"), "original")


class TestPatchOmarchyConfigs(unittest.TestCase):
    def test_patchers_dry_run_idempotency_comments_and_symlink_preserve(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            base = Path(td)

            # hyprland.lua with commented-out require should still patch after synchro
            hypr = base / "hyprland.lua"
            hypr.write_text(
                '-- require("hypr.apps.omatainer")\n'
                '--[[ require("hypr.apps.omatainer") ]]\n'
                'require("hypr.apps.synchro")\n',
                encoding="utf-8",
            )
            before = hypr.read_text(encoding="utf-8")
            dry = run_py(PATCH_CONFIGS, "--dry-run", "hyprland", str(hypr))
            self.assertEqual(dry.returncode, 0, dry.stderr)
            self.assertEqual(hypr.read_text(encoding="utf-8"), before)

            p1 = call_main("patch_omarchy_configs", PATCH_CONFIGS, "hyprland", str(hypr), pass_argv0=True)
            self.assertEqual(p1.returncode, 0, p1.stderr)
            after1 = hypr.read_text(encoding="utf-8")
            self.assertIn('require("hypr.apps.synchro")\nrequire("hypr.apps.omatainer")\n', after1)
            p2 = call_main("patch_omarchy_configs", PATCH_CONFIGS, "hyprland", str(hypr), pass_argv0=True)
            self.assertEqual(p2.returncode, 0, p2.stderr)
            self.assertEqual(hypr.read_text(encoding="utf-8"), after1)

            # bindings.lua through a symlink preserves symlink & mode
            real_bind = base / "real-bindings.lua"
            real_bind.write_text('o.bind("SUPER + RETURN", "Term", "foot")\n', encoding="utf-8")
            real_bind.chmod(0o640)
            link_bind = base / "bindings.lua"
            link_bind.symlink_to(real_bind)
            b1 = call_main("patch_omarchy_configs", PATCH_CONFIGS, "bindings", str(link_bind), pass_argv0=True)
            self.assertEqual(b1.returncode, 0, b1.stderr)
            self.assertTrue(link_bind.is_symlink())
            self.assertEqual(stat.S_IMODE(real_bind.stat().st_mode), 0o640)
            b_text = real_bind.read_text(encoding="utf-8")
            self.assertIn("org.omarchy.omatainer", b_text)
            self.assertIn("omatainer ctl togglePlay", b_text)
            b2 = call_main("patch_omarchy_configs", PATCH_CONFIGS, "bindings", str(link_bind), pass_argv0=True)
            self.assertEqual(b2.returncode, 0, b2.stderr)
            self.assertEqual(real_bind.read_text(encoding="utf-8"), b_text)

            # shell.json inserts next to omarchy.audio and is idempotent
            shell_cfg = base / "shell.json"
            shell_cfg.write_text(
                json.dumps(
                    {
                        "plugins": [{"id": "omarchy.audio"}],
                        "bar": {"layout": {"right": [{"id": "omarchy.audio"}, {"id": "clock"}]}},
                    }
                )
                + "\n",
                encoding="utf-8",
            )
            s1 = call_main("patch_omarchy_configs", PATCH_CONFIGS, "shell", str(shell_cfg), pass_argv0=True)
            self.assertEqual(s1.returncode, 0, s1.stderr)
            s_data = json.loads(shell_cfg.read_text(encoding="utf-8"))
            ids = [item["id"] for item in s_data["bar"]["layout"]["right"]]
            self.assertEqual(ids, ["omarchy.audio", "omatainer", "clock"])
            s_raw = shell_cfg.read_text(encoding="utf-8")
            s2 = call_main("patch_omarchy_configs", PATCH_CONFIGS, "shell", str(shell_cfg), pass_argv0=True)
            self.assertEqual(s2.returncode, 0, s2.stderr)
            self.assertEqual(shell_cfg.read_text(encoding="utf-8"), s_raw)

            # omarchy-menu.jsonc with comments & trailing commas + empty object
            menu = base / "omarchy-menu.jsonc"
            menu.write_text(
                "{\n  // comment\n  /* block */\n  \"apps.term\": {\"label\": \"Term\",},\n}\n",
                encoding="utf-8",
            )
            m1 = call_main("patch_omarchy_configs", PATCH_CONFIGS, "menu", str(menu), pass_argv0=True)
            self.assertEqual(m1.returncode, 0, m1.stderr)
            mod = load_module("patch_omarchy_configs", PATCH_CONFIGS)
            parsed = mod.parse_jsonc(menu.read_text(encoding="utf-8"))
            self.assertIn("apps.omatainer", parsed)
            m_raw = menu.read_text(encoding="utf-8")
            m2 = call_main("patch_omarchy_configs", PATCH_CONFIGS, "menu", str(menu), pass_argv0=True)
            self.assertEqual(m2.returncode, 0, m2.stderr)
            self.assertEqual(menu.read_text(encoding="utf-8"), m_raw)

            empty_menu = base / "empty-menu.jsonc"
            empty_menu.write_text("{}\n", encoding="utf-8")
            em1 = call_main("patch_omarchy_configs", PATCH_CONFIGS, "menu", str(empty_menu), pass_argv0=True)
            self.assertEqual(em1.returncode, 0, em1.stderr)
            parsed_empty = mod.parse_jsonc(empty_menu.read_text(encoding="utf-8"))
            self.assertIn("apps.omatainer", parsed_empty)


class TestPackageReleaseDeterminism(unittest.TestCase):
    def test_deterministic_tarball_and_input_guards(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            base = Path(td)
            fake_bin = base / "omatainer"
            fake_bin.write_text("#!/usr/bin/env bash\necho omatainer 0.2.0\n", encoding="utf-8")
            fake_bin.chmod(0o755)
            fake_lic = base / "THIRD_PARTY_LICENSES.txt"
            fake_lic.write_text("Synthetic third-party notices.\n", encoding="utf-8")

            out1 = base / "out1"
            out2 = base / "out2"
            env = dict(os.environ)
            env["SOURCE_DATE_EPOCH"] = "1700000000"
            env["TMPDIR"] = str(base)

            bad_env = dict(env)
            bad_env["SOURCE_DATE_EPOCH"] = "not-a-number"
            link_target = base / "link-target"
            link_target.mkdir()
            link_out = base / "out-link"
            link_out.symlink_to(link_target)

            def run_pkg(cmd: list[str], proc_env: dict[str, str]) -> subprocess.CompletedProcess[str]:
                return subprocess.run(cmd, env=proc_env, capture_output=True, text=True)

            with ThreadPoolExecutor(max_workers=4) as pool:
                f1 = pool.submit(
                    run_pkg,
                    [
                        "bash",
                        "--",
                        str(PACKAGE_RELEASE),
                        "--third-party-licenses",
                        str(fake_lic),
                        "v0.2.0",
                        "x86_64-unknown-linux-gnu",
                        str(fake_bin),
                        str(out1),
                    ],
                    env,
                )
                f2 = pool.submit(
                    run_pkg,
                    [
                        "bash",
                        "--",
                        str(PACKAGE_RELEASE),
                        "--third-party-licenses",
                        str(fake_lic),
                        "v0.2.0",
                        "x86_64-unknown-linux-gnu",
                        str(fake_bin),
                        str(out2),
                    ],
                    env,
                )
                f_bad = pool.submit(
                    run_pkg,
                    [
                        "bash",
                        "--",
                        str(PACKAGE_RELEASE),
                        "v0.2.0",
                        "x86_64-unknown-linux-gnu",
                        str(fake_bin),
                        str(base / "out-bad"),
                    ],
                    bad_env,
                )
                f_link = pool.submit(
                    run_pkg,
                    [
                        "bash",
                        "--",
                        str(PACKAGE_RELEASE),
                        "v0.2.0",
                        "x86_64-unknown-linux-gnu",
                        str(fake_bin),
                        f"{link_out}/",
                    ],
                    env,
                )
                r1, r2, r_bad_sde, r_link_out = f1.result(), f2.result(), f_bad.result(), f_link.result()

            self.assertEqual(r1.returncode, 0, r1.stdout + r1.stderr)
            self.assertEqual(r2.returncode, 0, r2.stdout + r2.stderr)

            tb1 = out1 / "omatainer-v0.2.0-x86_64-unknown-linux-gnu.tar.gz"
            tb2 = out2 / "omatainer-v0.2.0-x86_64-unknown-linux-gnu.tar.gz"
            self.assertEqual(stat.S_IMODE(tb1.stat().st_mode), 0o644)
            h1 = hashlib.sha256(tb1.read_bytes()).hexdigest()
            h2 = hashlib.sha256(tb2.read_bytes()).hexdigest()
            self.assertEqual(h1, h2, "tarball SHA-256 must be deterministic across identical runs")

            with tarfile.open(tb1, "r:gz") as tf:
                members = tf.getmembers()
                names = {m.name for m in members}
                prefix = "omatainer-v0.2.0-x86_64-unknown-linux-gnu"
                self.assertIn(f"{prefix}/omatainer", names)
                self.assertIn(f"{prefix}/install.sh", names)
                self.assertIn(f"{prefix}/LICENSE", names)
                self.assertIn(f"{prefix}/THIRD_PARTY_LICENSES.txt", names)
                for m in members:
                    self.assertTrue(m.isreg() or m.isdir(), f"unexpected non-reg/dir entry: {m.name}")
                    self.assertEqual(m.uid, 0)
                    self.assertEqual(m.gid, 0)
                    self.assertEqual(m.mtime, 1700000000)

            # Reject bad SOURCE_DATE_EPOCH
            self.assertNotEqual(r_bad_sde.returncode, 0)
            self.assertIn("SOURCE_DATE_EPOCH", r_bad_sde.stderr)
            self.assertFalse((base / "out-bad").exists(), "bad SOURCE_DATE_EPOCH must not create out-bad")

            # Reject symlinked OUT_DIR (including trailing slash)
            self.assertNotEqual(r_link_out.returncode, 0)
            self.assertIn("symlink", r_link_out.stderr)
            self.assertFalse(any(link_target.iterdir()), "symlinked OUT_DIR must not write into link target")


class TestGenerateThirdPartyLicenses(unittest.TestCase):
    def test_collect_notice_files_and_output_guards(self) -> None:
        mod = load_module("gen_licenses", GEN_LICENSES)
        with tempfile.TemporaryDirectory() as td:
            base = Path(td)
            outside = base / "outside-secret.txt"
            outside.write_text("outside", encoding="utf-8")

            crate = base / "crate"
            (crate / "fonts").mkdir(parents=True)
            (crate / "LICENSE-MIT").write_text("MIT\n", encoding="utf-8")
            (crate / "fonts/UFL.txt").write_text("UFL\n", encoding="utf-8")
            (crate / "NOTICE-LINK").symlink_to(outside)

            # Valid in-crate license_file with ./ prefix deduplicates cleanly
            collected = mod.collect_notice_files(crate, "./LICENSE-MIT")
            rels = [p.relative_to(crate.resolve()).as_posix() for p in collected]
            self.assertEqual(rels, ["LICENSE-MIT", "fonts/UFL.txt"])

            # Escaping ../ and absolute license_file are never collected
            esc = mod.collect_notice_files(crate, "../outside-secret.txt")
            self.assertNotIn(outside.resolve(), esc)
            abs_c = mod.collect_notice_files(crate, str(outside))
            self.assertNotIn(outside.resolve(), abs_c)

            # CLI refuses symlinked --output fail-fast
            out_link = base / "out-link.txt"
            out_link.symlink_to(outside)
            r_sym = run_py(GEN_LICENSES, "--output", str(out_link))
            self.assertEqual(r_sym.returncode, 1)
            self.assertIn("symlink", r_sym.stderr)
            self.assertEqual(outside.read_text(encoding="utf-8"), "outside")


if __name__ == "__main__":
    prog = unittest.main(verbosity=2, exit=False)
    if prog.result.testsRun == 0 or not prog.result.wasSuccessful():
        raise SystemExit(1)
