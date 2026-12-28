import hashlib
import importlib.util
import json
import os
import re
import signal
import subprocess
import sys
import tempfile
import time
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
        standard = (skill / "SKILL.md").read_text().partition("**Standard**")[2]
        targeted = next(line for line in standard.splitlines() if "`type oN:eN`" in line)
        for constraint in ("portrait", "native_editor_reference", "AX is complete", "visible",
                           "entire field unobstructed", "without rectangles", "confirms focus"):
            self.assertIn(constraint, targeted)
        for text in (standard, focused):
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
            self.assertTrue((relocated / "skills/iphone-use/scripts/start.py").is_file())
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

    def test_read_only_probes_overlap_and_keep_capabilities_separate(self):
        # Neither required probe can finish until both have started.
        self.write_command("iphone-use", r'''
printf '%s\n' "$*" >> "$HOME/calls"
if [ "$1" = --version ]; then echo 0.6.4; exit 0; fi
[ "$#" -eq 2 ] && [ "$2" = --help ] || exit 98
case "$1" in
  tap|connect)
    : > "$HOME/$1"
    count=0
    until [ -f "$HOME/tap" ] && [ -f "$HOME/connect" ]; do
      count=$((count+1))
      [ "$count" -lt 100 ] || exit 97
      sleep 0.02
    done
    if [ "$1" = tap ]; then echo '--observe --reuse'; else echo '--viewer/--no-viewer'; fi;;
  setup) echo '--viewer/--no-viewer --preview --progress'; exit 99;;
  focus|clear) exit 0;;
  *) exit 99;;
esac
''')
        result = self.run_check()
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = (self.root / "calls").read_text().splitlines()
        self.assertEqual(calls[0], "--version")
        probes = ("tap", "connect", "setup", "preview", "text-prepare", "focus", "clear", "batch", "task",
                  "start-local", "run-local", "resume-local", "delegate-codex")
        self.assertCountEqual(calls[1:], [f"{name} --help" for name in probes])
        self.assertIn("Action --observe: available", result.stdout)
        self.assertIn("Explicit Runner actions: available", result.stdout)
        self.assertIn("Managed mode: Codex standard only", result.stdout)
        self.assertNotIn("Session reuse: available", result.stdout)
        self.assertNotIn("Setup preview: available", result.stdout)
        self.assertNotIn("Standard batch: available", result.stdout)
        self.assertNotIn("Standard task: available", result.stdout)

    def test_batch_capability_requires_all_supported_flags_on_one_command(self):
        original = (self.bin / "iphone-use").read_text().split("\n", 1)[1]
        for flags, supported in [("--stdin --observe --agent-output", True),
                                 ("--stdin --observe", False), ("--stdin --agent-output", False)]:
            with self.subTest(flags=flags):
                self.write_command("iphone-use", f'''
if [ "$1" = batch ]; then
  [ "$#" -eq 2 ] && [ "$2" = --help ] || exit 98
  echo '{flags}'
  exit 0
fi
''' + original)
                result = self.run_check()
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual("Standard batch: available" in result.stdout, supported)

    def test_required_help_failures_reject_even_with_output(self):
        for failed in ("tap", "connect"):
            with self.subTest(failed=failed):
                self.write_command("iphone-use", f'''
case "$1" in
  --version) echo 0.6.4;;
  {failed}) echo '--observe --reuse'; exit 99;;
  *) echo ' tap connect ';;
esac
''')
                result = self.run_check()
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(f"{failed} --help", result.stderr)
                self.assertNotIn("Next:", result.stdout)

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

    def interrupted_start(self, *, observe=False, interrupt=None, reused=False, mismatch=False, progress_only=False,
                          connect_exit=0, cleanup_ok=True):
        device, session = "a" * 40, "s" + "b" * 32
        inventory = {"ok": True, "result": {"devices": [{"id": device, "platform": "iOS", "deviceType": "iPhone",
            "connection": {"transport": "wired", "pairingState": "paired", "tunnelState": "connected"}}]}}
        receipt = {"ok": True, "session": session, "device": "c" * 40 if mismatch else device, "mode": "standard",
                   "reused": reused, "lifecycle": {"ownership": "borrowed" if reused else "created",
                                                  "disconnectOnFinish": not reused}}
        progress = {**receipt, "device": device, "event": "connection_progress"}
        ack = {"ok": cleanup_ok, "session": session}
        self.write_command("iphone-use", f'''
case "$1:$2" in
  --version:) echo 0.6.4; exit 0;;
  tap:--help) echo '--observe --agent-output'; exit 0;;
  setup:--help) echo '--viewer --no-viewer'; exit 0;;
  connect:--help) echo '--reuse --progress --mode --viewer --no-viewer'; exit 0;;
  *:--help) exit 1;;
  devices:) echo '{json.dumps(inventory)}'; exit 0;;
esac
echo "$*" >> "$HOME/calls"
case "$1" in
  connect)
    echo '{json.dumps(progress)}'
    for i in $(seq 1 150); do [ -f "$HOME/release" ] && break; sleep 0.02; done
    echo '{"" if progress_only else json.dumps(receipt)}'
    exit {connect_exit};;
  observe) touch "$HOME/observing"; exec sleep 5;;
  disconnect) echo '{json.dumps(ack)}';;
esac
''')
        release = self.root / "release"
        if observe:
            release.touch()
        env = {**os.environ, "HOME": str(self.root), "PATH": f"{self.bin}:/usr/bin:/bin",
               "IPHONE_USE_CLI": str(self.bin / "iphone-use")}
        helper = PLUGIN / "skills/iphone-use/scripts/start.py"
        with subprocess.Popen([sys.executable, "-I", "-B", str(helper)], env=env, text=True,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE) as process:
            self.assertEqual(json.loads(process.stdout.readline())["device"], device)
            self.assertEqual(json.loads(process.stdout.readline()), progress)
            if observe:
                self.assertEqual(json.loads(process.stdout.readline()), receipt)
                deadline = time.monotonic() + 4
                while not (self.root / "observing").exists():
                    self.assertLess(time.monotonic(), deadline)
                    time.sleep(0.01)
                process.send_signal(signal.SIGINT)
            else:
                if interrupt is not None:
                    process.send_signal(interrupt)
                else:
                    process.stdout.close()
                release.touch()
            self.assertNotEqual(process.wait(timeout=5), 0)
            if interrupt is not None:
                self.assertEqual(process.returncode, 130)
                self.assertEqual(process.stdout.read(), "")
            errors = process.stderr.read()
        calls = (self.root / "calls").read_text().splitlines()
        expected = ["connect"] + (["observe"] if observe else [])
        if not (reused or mismatch or progress_only or connect_exit):
            expected.append("disconnect")
            self.assertIn(session, calls[-1])
            if not cleanup_ok:
                self.assertIn("unconfirmed", errors.lower())
        self.assertEqual([call.split()[0] for call in calls], expected)
        self.assertNotIn("Traceback", errors)

    def test_closed_output_during_final_receipt_releases_created_session(self):
        self.interrupted_start()

    def test_signal_during_connect_drains_receipt_and_releases_only_created_session(self):
        self.interrupted_start(interrupt=signal.SIGTERM, cleanup_ok=False)

    def test_interrupt_during_connect_does_not_release_borrowed_session(self):
        self.interrupted_start(interrupt=signal.SIGINT, reused=True)

    def test_signal_during_connect_does_not_use_progress_as_ownership(self):
        self.interrupted_start(interrupt=signal.SIGTERM, progress_only=True)

    def test_cancelled_observe_releases_created_session_only_once_on_cleanup_error(self):
        self.interrupted_start(observe=True, cleanup_ok=False)

    def test_cancelled_observe_preserves_borrowed_session(self):
        self.interrupted_start(observe=True, reused=True)

    def test_closed_output_ignores_progress_without_final_receipt(self):
        self.interrupted_start(progress_only=True)

    def test_closed_output_ignores_mismatched_device(self):
        self.interrupted_start(mismatch=True)

    def test_closed_output_ignores_unsuccessful_connection(self):
        self.interrupted_start(connect_exit=1)


if __name__ == "__main__":
    unittest.main()
