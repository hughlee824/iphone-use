import hashlib
import importlib.util
import json
import os
import re
import subprocess
import tempfile
import unittest
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PLUGIN = ROOT / "plugins/iphone-use"
spec = importlib.util.spec_from_file_location("sync_plugin", ROOT / "scripts/plugin/sync-plugin.py")
sync_plugin = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sync_plugin)


class PluginPackageTests(unittest.TestCase):
    def test_focused_editor_examples_use_the_current_observation_without_rectangles(self):
        guide = (PLUGIN / "skills/iphone-use/references/native-text.md").read_text()
        focused = guide.partition("## Focused editor in portrait")[2].partition("\n## ")[0]
        self.assertIn("focused_native_editor", focused)
        examples = re.findall(r"`(type [^`\n]+)`", focused)
        modes = []
        for example in examples:
            args = example.split()
            self.assertEqual(args[:2], ["type", "oN"])
            self.assertIn("--mode", args)
            self.assertNotIn("--field-rect", example)
            self.assertNotIn("--caret-rect", example)
            modes.append(args[args.index("--mode") + 1])
        self.assertCountEqual(modes, ["insert", "replace", "replace", "append"])
        self.assertIn('type oN --mode replace --text "" --observe --agent-output', examples)
        for text in (focused, (PLUGIN / "skills/iphone-use/SKILL.md").read_text()):
            self.assertIn('mode="replace"', text)
            self.assertIn('text=""', text)
            self.assertIn("verify the field is empty", text.lower())

    def test_staged_clipboard_does_not_authorize_gestures_after_disconnect(self):
        skill = PLUGIN / "skills/iphone-use"
        summary = (skill / "SKILL.md").read_text().partition("- `prepared`")[2].splitlines()[0]
        guide = (skill / "references/touch-paste.md").read_text().partition("4. Long-press")[0]
        for text in (summary, guide):
            self.assertRegex(text, r"controlAvailable=false.*stop")
        self.assertIn("original session owner", guide)
        self.assertIn("Never reuse this transaction", guide)

    def test_editor_guidance_distinguishes_incomplete_ax_from_unknown_visibility(self):
        skill = PLUGIN / "skills/iphone-use"
        guide = (skill / "references/native-text.md").read_text()
        focused = guide.partition("## Focused editor in portrait")[2].partition("| Intent |")[0]
        for text in ((skill / "SKILL.md").read_text().partition("**Standard**")[2], focused):
            for flag in ("ax=partial", "ax=unavailable", "truncated=true", "refs=inspect_only"):
                self.assertIn(flag, text)
            self.assertRegex(text, r"focused_insert=eN.*unobstructed.*nonempty `insert` only.*inspect-only")
            self.assertIn("keyboard_focus_at_capture", text)
            self.assertIn("observe again", text)
        self.assertIn("switching fields, `append`, `replace`, clearing and Backspace", focused)
        self.assertIn("[eN?]", focused)
        self.assertIn("No separate `text-prepare`", focused)

    def test_visual_input_guidance_covers_first_registration_and_comparison_limits(self):
        guide = (PLUGIN / "skills/iphone-use/references/native-text.md").read_text()
        visual = guide.partition("## Other targets and visual checks")[2].partition("## Verify and finish")[0]
        self.assertRegex(visual, r"keyboard is unprepared.*`text-prepare`.*landscape.*focused AX frame")
        self.assertIn("less than 2", visual)
        self.assertIn("new observation", visual)
        self.assertIn("replaces live AX focus checks", visual)
        self.assertIn("pixel tolerance", visual)
        self.assertIn("unchanged text", visual)
        self.assertNotIn("If changes to the visible text must block input", guide)

    def test_marketplaces_resolve_the_same_self_contained_plugin(self):
        codex = json.loads((ROOT / ".agents/plugins/marketplace.json").read_text())
        claude = json.loads((ROOT / ".claude-plugin/marketplace.json").read_text())
        self.assertEqual(codex["name"], "iphone-use")
        self.assertEqual(codex["name"], claude["name"])
        self.assertEqual(codex["plugins"][0]["source"]["path"], "./plugins/iphone-use")
        self.assertEqual(claude["plugins"][0]["source"], "./plugins/iphone-use")
        policy = codex["plugins"][0]["policy"]
        self.assertEqual(policy, {"installation": "AVAILABLE", "authentication": "ON_INSTALL"})
        manifests = [json.loads((PLUGIN / directory / "plugin.json").read_text())
                     for directory in (".codex-plugin", ".claude-plugin")]
        self.assertEqual(manifests[0]["version"], manifests[1]["version"])
        deepseek = json.loads((PLUGIN / "package.json").read_text())
        self.assertEqual(deepseek["version"], manifests[0]["version"])
        for manifest in manifests:
            self.assertEqual(manifest["name"], PLUGIN.name)
            self.assertEqual(manifest["skills"], "./skills/")
            self.assertNotIn("hooks", manifest)
        self.assertEqual(manifests[0]["mcpServers"], "./codex/mcp.json")
        self.assertNotIn("mcpServers", manifests[1])
        self.assertFalse((PLUGIN / ".mcp.json").exists())
        self.assertIn(f'Workflow version: **{manifests[0]["version"]}**',
                      (PLUGIN / "skills/iphone-use/SKILL.md").read_text())
        sync_plugin.sync(check=True)
        sync_plugin.sync_repository_manifest(check=True)

    def test_repository_bundle_points_to_the_same_packaged_resources(self):
        manifest = json.loads((ROOT / "package.json").read_text())
        self.assertEqual(manifest, sync_plugin.repository_manifest())
        self.assertEqual(manifest["name"], "dsh-iphone-use")
        for reference in [manifest["main"], manifest["dsh"]["bundle"]["patch"],
                          manifest["exports"]["./icon"]]:
            resolved = (ROOT / reference).resolve()
            self.assertTrue(resolved.is_relative_to(PLUGIN))
            self.assertTrue(resolved.is_file())

    def test_archive_is_reproducible_and_usable_after_relocation(self):
        with tempfile.TemporaryDirectory() as temporary:
            output = Path(temporary)
            sync_plugin.archive(output)
            archive = next(output.glob("*.zip"))
            first = archive.read_bytes()
            sync_plugin.archive(output)
            self.assertEqual(first, archive.read_bytes())
            self.assertEqual(archive.with_suffix(".zip.sha256").read_text().split()[0],
                             hashlib.sha256(first).hexdigest())
            with zipfile.ZipFile(archive) as bundle:
                self.assertIsNone(bundle.testzip())
                for entry in bundle.infolist():
                    self.assertNotIn("..", Path(entry.filename).parts)
                    self.assertTrue(entry.filename.startswith("iphone-use/"))
                    self.assertNotEqual((entry.external_attr >> 16) & 0o170000, 0o120000)
                bundle.extractall(output / "relocated")
            relocated = (output / "relocated/iphone-use").resolve()
            self.assertTrue((relocated / "LICENSE").is_file())
            deepseek = json.loads((relocated / "package.json").read_text())
            self.assertEqual(deepseek["name"], "dsh-iphone-use")
            for relative in [deepseek["main"], deepseek["dsh"]["bundle"]["patch"],
                             deepseek["exports"]["./icon"], "locale/en.json", "locale/zh.json"]:
                self.assertTrue((relocated / relative).is_file(), relative)
            self.assertTrue((relocated / "skills/iphone-use/scripts/preflight.sh").is_file())
            manifest = json.loads((relocated / ".codex-plugin/plugin.json").read_text())
            config = json.loads((relocated / manifest["mcpServers"]).read_text())
            server = config["mcpServers"]["iphone-use"]
            self.assertTrue((relocated / server["cwd"] / server["args"][-1]).is_file())
            self.assertFalse((relocated / "codex/observation.html").exists())
            interface = json.loads((relocated / ".codex-plugin/plugin.json").read_text())["interface"]
            # Single-asset rows use the adaptive SVG; theme-aware rows can select the inverse.
            self.assertNotIn("composerIcon", interface)
            adaptive = (relocated / interface["logo"]).read_text()
            self.assertIn("prefers-color-scheme: dark", adaptive)
            self.assertEqual(re.sub(r"<style>.*?</style>", "", adaptive, flags=re.DOTALL),
                             (ROOT / "assets/brand/iphone-use-mark.svg").read_text())
            self.assertEqual((relocated / interface["logoDark"]).read_bytes(),
                             (ROOT / "assets/brand/iphone-use-mark-dark.svg").read_bytes())
            skill = relocated / "skills/iphone-use"
            metadata = (skill / "agents/openai.yaml").read_text()
            icons = re.findall(r'^\s+icon_(?:small|large): "([^"]+)"$', metadata, re.MULTILINE)
            self.assertEqual(len(icons), 2)
            for reference in icons:
                icon = (skill / reference).resolve()
                self.assertTrue(icon.is_relative_to(skill))
                self.assertEqual(icon.read_bytes(), (ROOT / "assets/brand" / icon.name).read_bytes())
            for document in relocated.rglob("*.md"):
                for link in re.findall(r"\[[^\]]+\]\(([^)]+)\)", document.read_text()):
                    if link.startswith(("https://", "#")):
                        continue
                    path = (document.parent / link.split("#")[0]).resolve()
                    self.assertTrue(path.is_relative_to(relocated), f"External checkout reference: {link}")
                    self.assertTrue(path.is_file(), f"Missing packaged reference: {link}")

    def test_check_rejects_missing_and_changed_bundle_files(self):
        with tempfile.TemporaryDirectory() as temporary:
            original = sync_plugin.PLUGIN
            try:
                sync_plugin.PLUGIN = Path(temporary) / "iphone-use"
                with self.assertRaisesRegex(ValueError, "stale"):
                    sync_plugin.sync(check=True)
                sync_plugin.sync()
                sync_plugin.sync(check=True)
                target = sync_plugin.PLUGIN / "skills/iphone-use/references/claude-code.md"
                target.write_text("Old cached instructions")
                with self.assertRaisesRegex(ValueError, "stale"):
                    sync_plugin.sync(check=True)
            finally:
                sync_plugin.PLUGIN = original


class PluginPreflightTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.xcode = self.root / "Xcode.app/Contents/Developer"
        (self.xcode / "Platforms/iPhoneOS.platform").mkdir(parents=True)
        self.write_command("uname", "printf 'Darwin\\n'")
        self.write_command("xcode-select", f"printf '%s\\n' '{self.xcode}'")
        self.write_cli("0.4.0")

    def write_command(self, name, body):
        path = self.bin / name
        path.write_text("#!/bin/sh\n" + body + "\n")
        path.chmod(0o755)

    def write_cli(self, version, observe=True):
        help_text = "--observe --agent-output" if observe else "tap REF"
        self.write_command("iphone-use", f"case \"$1\" in --version) printf '%s\\n' '{version}';; tap) printf '%s\\n' '{help_text}';; connect) printf '%s\\n' '--mode';; *) exit 99;; esac")

    def run_check(self, *args, override=""):
        return subprocess.run(["/bin/sh", str(ROOT / "skills/iphone-use/scripts/preflight.sh"), *args],
                              env={**os.environ, "HOME": str(self.root), "IPHONE_USE_CLI": override,
                                   "PATH": f"{self.bin}:/usr/bin:/bin"},
                              text=True, capture_output=True)

    def test_valid_package_and_optional_observe_capability(self):
        result = self.run_check()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Action --observe: available", result.stdout)
        self.assertIn("Live preview: unavailable", result.stdout)
        self.write_cli("1.0.0", observe=False)
        result = self.run_check()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Use separate action", result.stdout)

    def test_native_evidence_is_advertised_only_when_both_commands_support_it(self):
        for tap, connect, available in [(True, True, True), (True, False, False), (False, True, False)]:
            self.write_command("iphone-use", f"""case "$1" in
--version) echo '0.6.4';;
tap) echo '--observe {"--evidence-dir" if tap else ""}';;
connect) echo '--mode {"--evidence-dir" if connect else ""}';;
*) exit 99;;
esac""")
            result = self.run_check()
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual("Native evidence: available" in result.stdout, available)

    def test_explicit_candidate_path_with_spaces_and_capabilities(self):
        self.write_cli("0.1.0-dev.firstuse.6")
        candidate = self.root / "candidate with spaces"
        (self.bin / "iphone-use").rename(candidate)
        env = {**os.environ, "PATH": f"{self.bin}:/usr/bin:/bin", "IPHONE_USE_CLI": str(candidate)}
        command = ["/bin/sh", str(ROOT / "skills/iphone-use/scripts/preflight.sh")]
        rejected = subprocess.run(command, env=env, text=True, capture_output=True)
        self.assertNotEqual(rejected.returncode, 0)
        result = subprocess.run(command + ["--candidate"], env=env, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(str(candidate), result.stdout)
        self.assertIn("Agent output: available", result.stdout)
        self.assertIn("Control modes: available", result.stdout)

    def test_preview_capability_is_optional_and_help_only(self):
        log = self.root / "calls"
        original = (self.bin / "iphone-use").read_text().split("\n", 1)[1]
        for help_text, success, available in [
            ("--no-open --stop", True, True),
            ("--no-open", True, False),
            ("--stop", True, False),
            ("--no-open --stop", False, False),
        ]:
            with self.subTest(help=help_text, success=success):
                log.write_text("")
                self.write_command("iphone-use", f"""
if [ "$1" = preview ]; then
  printf '%s\\n' "$*" >> '{log}'
  [ "$#" -eq 2 ] && [ "$2" = --help ] || exit 98
  printf '%s\\n' '{help_text}'
  exit {0 if success else 1}
fi
{original}
""")
                result = self.run_check()
                self.assertEqual(result.returncode, 0, result.stderr)
                expected = "available" if available else "unavailable"
                self.assertIn(f"Live preview: {expected}.", result.stdout)
                self.assertEqual(log.read_text(), "preview --help\n")

    def test_reuse_and_prewarm_capabilities_are_help_only_and_optional(self):
        original = (self.bin / "iphone-use").read_text().split("\n", 1)[1]
        legacy = self.run_check().stdout
        self.assertNotIn("Session reuse: available", legacy)
        self.assertNotIn("Background preview: available", legacy)
        self.write_command("iphone-use", '''
if [ "$1" = connect ]; then
  [ "$#" -eq 2 ] && [ "$2" = --help ] || exit 98
  printf '%s\\n' '--mode --reuse --prewarm-preview --no-prewarm-preview'
  exit 0
fi
''' + original)
        result = self.run_check()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Session reuse: available", result.stdout)
        self.assertIn("Background preview: available", result.stdout)
        self.assertIn("--no-prewarm-preview", result.stdout)
        self.assertIn("Borrowed sessions and their preview remain running", result.stdout)

    def test_native_viewer_requires_both_connect_flags_without_opening_a_window(self):
        original = (self.bin / "iphone-use").read_text().split("\n", 1)[1]
        for flags, supported in [("--viewer", False), ("--no-viewer", False),
                                 ("--viewer/--no-viewer", True)]:
            with self.subTest(flags=flags):
                self.write_command("iphone-use", f'''
if [ "$1" = connect ]; then
  [ "$#" -eq 2 ] && [ "$2" = --help ] || exit 98
  printf '%s\\n' '{flags}'
  exit 0
fi
if [ "$1" = viewer ]; then touch "$HOME/unexpected-viewer"; fi
''' + original)
                result = self.run_check()
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual("Native viewer: available" in result.stdout, supported)
                prefix = "IPHONE_USE_CODEX_INTERACTIVE=0 IPHONE_USE_MANAGED_VIEWER=0"
                self.assertEqual(prefix in result.stdout, supported)
                if supported:
                    for adapter in ("claude-code", "deepseek-harness", "generic-agent"):
                        source = ROOT / "skills/iphone-use/references" / (adapter + ".md")
                        self.assertIn(prefix, source.read_text())
                self.assertFalse((self.root / "unexpected-viewer").exists())

    def test_managed_runner_requires_setup_and_connect_viewer_support(self):
        original = (self.bin / "iphone-use").read_text().split("\n", 1)[1]
        for setup, connect, supported in [
            ("--viewer", "--viewer --no-viewer", False),
            ("--viewer --no-viewer", "--viewer", False),
            ("--viewer --no-viewer", "--viewer --no-viewer", True),
        ]:
            with self.subTest(setup=setup, connect=connect):
                self.write_command("iphone-use", f"""
case "$1" in
  setup|connect)
    [ "$#" -eq 2 ] && [ "$2" = --help ] || exit 98
    if [ "$1" = setup ]; then echo '--progress --preview {setup}'; else echo '{connect}'; fi
    exit 0;;
esac
""" + original)
                result = self.run_check()
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual("Managed modes: standard and runner" in result.stdout, supported)
                prefix = "IPHONE_USE_CODEX_INTERACTIVE=1 IPHONE_USE_MANAGED_VIEWER=1"
                self.assertEqual(prefix in result.stdout, supported)
                if supported:
                    self.assertNotIn("Codex standard only", result.stdout)
                    for adapter in ("claude-code", "deepseek-harness", "generic-agent", "codex-calls"):
                        source = ROOT / "skills/iphone-use/references" / (adapter + ".md")
                        self.assertIn(prefix, source.read_text())

    def test_missing_cli_and_unsupported_versions_fail_with_next_step(self):
        (self.bin / "iphone-use").unlink()
        result = self.run_check()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("https://iphone-use.com/install.sh", result.stderr)
        for version in ("0.0.9", "0.3.9", "0.1.0-rc.1", "bad", "0.1", "1.0.0\nmalformed"):
            self.write_cli(version)
            result = self.run_check()
            self.assertNotEqual(result.returncode, 0, version)
            self.assertIn("Unsupported CLI version", result.stderr)

    def test_curl_entry_outside_path_respects_existing_selections(self):
        curl_cli = self.root / ".local/bin/iphone-use"
        curl_cli.parent.mkdir(parents=True)
        (self.bin / "iphone-use").rename(curl_cli)
        result = self.run_check()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f"CLI path: {curl_cli}\n", result.stdout)
        self.assertNotEqual(self.run_check(override=str(self.root / "missing")).returncode, 0)
        self.write_cli("0.3.0")
        self.assertIn("Unsupported CLI version: 0.3.0", self.run_check().stderr)
        self.assertEqual(self.run_check(override=str(curl_cli)).returncode, 0)

    def test_command_line_tools_and_non_mac_are_not_ready(self):
        (self.xcode / "Platforms/iPhoneOS.platform").rmdir()
        result = self.run_check()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Select full Xcode", result.stderr)
        self.write_command("uname", "printf 'Linux\\n'")
        result = self.run_check()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("requires a Mac", result.stderr)

    def test_development_cli_requires_an_explicit_source_workflow(self):
        self.write_cli("development")
        self.assertNotEqual(self.run_check().returncode, 0)
        result = self.run_check("--source")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("standard needs no Runner", result.stdout)
        self.assertNotEqual(self.run_check("--unknown").returncode, 0)


if __name__ == "__main__":
    unittest.main()
