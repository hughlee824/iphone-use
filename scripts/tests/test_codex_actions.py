"""Exercise the installed stdio contract with a device-free CLI and synthetic image."""
import base64
import json
import os
from pathlib import Path
import runpy
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
PLUGIN = ROOT / "plugins/iphone-use"
SESSION = "s" + "a" * 32
UDID = "00000001-0123456789ABCDEF"
PHONE = {"id": UDID, "platform": "iOS", "deviceType": "iPhone",
         "connection": {"transport": "wired", "tunnelState": "connected", "pairingState": "paired"}}
RECORDING = "00000000-1234-4567-89ab-000000000001"
PNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aM9sAAAAASUVORK5CYII="
CLI = """import json, os, sys, time
from pathlib import Path
root = Path(os.environ["IPHONE_USE_STATE_DIR"])
command = sys.argv[1]
with (root / "calls").open("a") as stream:
    print(json.dumps([sys.argv[1:], sys.stdin.read()]), file=stream)
if (root / "inventory").exists():
    if command == "--version":
        print("0.6.4")
        sys.exit(0)
    if sys.argv[2:] == ["--help"]:
        print({"tap": "--observe --agent-output --evidence-dir", "setup": "--viewer --no-viewer",
               "connect": "--progress --reuse --no-viewer --viewer --mode --no-prewarm-preview --evidence-dir",
               "batch": "--stdin --observe --agent-output",
               "start-local": "--device --stdin --agent-output --include-history --evidence-dir --no-prewarm-preview",
               "run-local": "--stdin --observe --agent-output --include-history",
               "resume-local": "--stdin --observe --agent-output --include-history",
               "delegate-codex": "--stdin --observe --agent-output",
               "task": "--stdin --observe --agent-output"}.get(command, ""))
        sys.exit(0)
    if command == "devices":
        print((root / "inventory").read_text())
        sys.exit(0)
if command == "connect":
    (root / "prewarm").write_text(os.environ["IPHONE_USE_CODEX_INTERACTIVE"])
    (root / "viewer").write_text(os.environ["IPHONE_USE_MANAGED_VIEWER"])
    event = json.loads((root / "progress").read_text()) if (root / "progress").exists() else {}
    print(json.dumps({"event": "connection_progress", "requiresUserAction": True, **event}), flush=True)
if (root / "stderr").exists():
    print((root / "stderr").read_text(), file=sys.stderr)
if command in ("batch", "delegate-codex") and (root / ("pause-" + command)).exists():
    import signal
    def stop(*args):
        (root / "started-cancellation").touch()
        if (root / "stop-on-term").exists():
            sys.exit(1)
    signal.signal(signal.SIGTERM, stop)
if command == "connect" or (root / ("pause-" + command)).exists():
    (root / ("started-" + command)).touch()
    for _ in range(1000):
        if (root / "continue").exists() or (root / ("release-" + command)).exists():
            break
        time.sleep(0.01)
if command in ("disconnect", "record-stop") and (root / "cleanup-reply").exists():
    print((root / "cleanup-reply").read_text())
    sys.exit(0)
if command == "observe" and (root / "initial").exists():
    print((root / "initial").read_text())
    sys.exit(1 if (root / "observation-error").exists() else 0)
print((root / "stdout").read_text(), end="")
sys.exit(int((root / "exit").read_text()))
"""


class CodexCliResolutionTests(unittest.TestCase):
    def test_curl_install_matches_preflight_with_original_server_path(self):
        server = runpy.run_path(str(PLUGIN / "codex/server.py"))
        with tempfile.TemporaryDirectory() as home, patch.dict(os.environ, {"HOME": home, "PATH": "/usr/bin:/bin",
                                                                            "IPHONE_USE_CLI": ""}):
            cli = Path(home) / ".local/bin/iphone-use"
            cli.parent.mkdir(parents=True)
            cli.symlink_to(sys.executable)
            args = {"session": SESSION, "cli_path": str(cli)}
            self.assertEqual(server["validate"]("observe", args), str(cli.resolve()))
            with self.assertRaises(server["NotDispatched"]):
                server["validate"]("observe", {**args, "cli_path": "/bin/sh"})
            with patch.dict(os.environ, {"IPHONE_USE_CLI": str(Path(home) / "missing")}):
                with self.assertRaises(server["NotDispatched"]):
                    server["validate"]("observe", args)


class CodexActionTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.cli = self.root / "test cli"
        self.cli.write_text("#!" + sys.executable + "\n" + CLI)
        self.cli.chmod(0o700)
        self.env = {**os.environ, "IPHONE_USE_CLI": str(self.cli), "IPHONE_USE_STATE_DIR": str(self.root),
                    "PATH": str(self.root / "bin") + os.pathsep + os.environ["PATH"]}
        self.image = self.root / SESSION / "observations/o2/screen.png"
        self.image.parent.mkdir(parents=True)
        self.image.write_bytes(base64.b64decode(PNG))
        self.set_reply({"ok": True, "observation": {"ok": True, "result": {"observation": "o2"}}})
        config = json.loads((PLUGIN / "codex/mcp.json").read_text())["mcpServers"]["iphone-use"]
        self.server = subprocess.Popen([sys.executable, *config["args"]], cwd=PLUGIN / config["cwd"],
                                       stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                                       env=self.env)
        self.addCleanup(self.close_server)
        self.seq = 0
        init = self.rpc("initialize", {"protocolVersion": "2025-06-18"})
        self.assertEqual(init["protocolVersion"], "2025-06-18")

    def close_server(self):
        (self.root / "continue").touch()
        self.server.stdin.close()
        try:
            self.server.wait(timeout=5)
        finally:
            self.server.kill()
            self.server.wait()
            self.server.stdout.close()
            self.server.stderr.close()

    def set_reply(self, message, code=0):
        (self.root / "stdout").write_text(message if isinstance(message, str) else json.dumps(message))
        (self.root / "exit").write_text(str(code))

    def send(self, method, params):
        self.seq += 1
        self.server.stdin.write(json.dumps({"jsonrpc": "2.0", "method": method, "id": self.seq, "params": params}) + "\n")
        self.server.stdin.flush()

    def read(self):
        return json.loads(self.server.stdout.readline())

    def rpc(self, method, params):
        self.send(method, params)
        reply = self.read()
        self.assertEqual(reply["id"], self.seq, reply)
        return reply["result"]

    def call(self, name, **args):
        return self.rpc("tools/call", {"name": name, "arguments": {"session": SESSION, "cli_path": str(self.cli), **args}})

    def calls(self):
        return [json.loads(line) for line in (self.root / "calls").read_text().splitlines()]

    def prepare_start(self, *, rows=None, reused=False):
        (self.root / "bin").mkdir(exist_ok=True)
        (self.root / "Platforms/iPhoneOS.platform").mkdir(parents=True, exist_ok=True)
        for name, output in (("uname", "Darwin"), ("xcode-select", str(self.root))):
            path = self.root / "bin" / name
            path.write_text("#!/bin/sh\necho '" + output + "'\n")
            path.chmod(0o700)
        inventory = {"ok": True, "result": {"devices": [PHONE] if rows is None else rows}}
        (self.root / "inventory").write_text(json.dumps(inventory))
        (self.root / "initial").write_text("obs=o2\n  [e1] Search")
        (self.root / "release-connect").touch()
        receipt = {"ok": True, "session": SESSION, "device": UDID, "mode": "standard",
                   "modeSource": "saved", "reused": reused, "result": {"controlAvailable": True},
                   "lifecycle": {"ownership": "borrowed" if reused else "created", "disconnectOnFinish": not reused}}
        self.set_reply(receipt)
        return receipt

    def start_request(self, **args):
        self.send("tools/call", {"name": "start", "arguments": args, "_meta": {"progressToken": "start"}})

    def startup_commands(self):
        return [args for args, _ in self.calls() if args[0] != "--version" and args[1:] != ["--help"]]

    def local_start(self, *, borrowed=False, wrong_device=False):
        receipt = self.prepare_start(reused=borrowed)
        receipt["result"].update(backend="apple-native", deviceID="other" if wrong_device else UDID,
                                 runnerStarted=False, sessionGeneration="new")
        packet = {"ok": True, "session": SESSION, "execution": "start-local", "plannerTurns": 0,
                  "provider": "agent", "completed": [{"observation": "o2"}], "remaining": [],
                  "connection": receipt, "next": "review_evidence", "inputUnresolved": False,
                  "observation": {"ok": True, "result": {"observation": "o2"}}}
        self.set_reply(packet)
        cleanup = {"shutdownAcknowledged": True, "connectionsClosed": True, "releaseUncertain": False}
        (self.root / "cleanup-reply").write_text(json.dumps({"ok": True, "session": SESSION,
                                                            "result": {"cleanup": cleanup}}))
        return packet

    def start_route(self, **args):
        return self.rpc("tools/call", {"name": "start_local", "arguments": {
            "cli_path": str(self.cli), "app": "Catalog", "goal": "Find a guide", **args}})

    def test_local_start_discovery_current_evidence_and_single_owned_release(self):
        packet = self.local_start()
        packet["evidence"] = [{"observation": "o1"}]
        packet["earlierScreens"] = [{"observation": "o1", "png": PNG}]
        self.set_reply(packet)
        result = self.start_route(route=["Guides"], from_home=True, idle_search=True,
                                  scope_title="Collections", viewer=False, prewarm=False, evidence_dir=str(self.root))
        self.assertFalse(result["isError"], result)
        self.assertEqual([n["data"] for n in result["content"] if n["type"] == "image"], [PNG, PNG])
        facts = json.loads(result["content"][0]["text"])
        self.assertEqual(facts["connection"], packet["connection"])
        self.assertEqual(facts["disconnect"]["session"], SESSION)
        self.assertNotIn("earlierScreens", facts)
        commands = self.startup_commands()
        self.assertEqual([x[0] for x in commands], ["devices", "start-local", "disconnect"])
        self.assertIn("--no-prewarm-preview", commands[1])
        self.assertIn("--device=" + UDID, commands[1])
        self.assertIn("--session=" + SESSION, commands[-1])
        self.assertTrue(all("--evidence-dir=" + str(self.root) in cmd for cmd in commands[1:]))
        body, = [json.loads(data) for a, data in self.calls() if a[0] == "start-local" and data]
        self.assertEqual(body, {"app": "Catalog", "goal": "Find a guide", "route": ["Guides"], "fromHome": True,
                                "idleSearch": True, "scopeTitle": "Collections"})

    def test_local_start_keeps_review_handoff_and_incomplete_reads_live(self):
        packet = self.local_start()
        self.assertFalse(self.start_route(keep_open=True)["isError"])
        for addition in [{"completed": []}, {"inputUnresolved": True}, {"ticket": "one", "next": "need_decision"},
                         {"archiveErrors": ["copy"]}, {"remaining": [{"op": "read"}]}]:
            self.set_reply({**packet, **addition})
            result = self.start_route()
            self.assertNotIn("disconnect", json.loads(result["content"][0]["text"]))
        self.image.unlink()
        self.set_reply(packet)
        self.assertTrue(self.start_route()["isError"])
        self.assertNotIn("disconnect", [op[0] for op in self.startup_commands()])

    def test_local_inspection_reports_keyboard_without_dispatch_or_disconnect(self):
        context = {"inspectionOnly": True, "keyboardVisible": True, "idleSearch": True,
                   "home": True, "origin": "o1", "destination": "o2", "titleChecked": False}
        self.set_reply({**self.local_start(), "completed": [], "initialContext": context})
        result = self.start_route(idle_search=True, from_home=True)
        self.assertFalse(result["isError"], result)
        facts = json.loads(result["content"][0]["text"])
        self.assertEqual(facts["initialContext"], context)
        self.assertNotIn("disconnect", facts)
        self.assertEqual([cmd[0] for cmd in self.startup_commands()], ["devices", "start-local"])

    def test_local_start_never_closes_borrowed_or_mismatched_connections(self):
        for args in ({"borrowed": True}, {"wrong_device": True}):
            self.local_start(**args)
            result = self.start_route()
            self.assertTrue(result["isError"])
            self.assertFalse(any(item["type"] == "image" for item in result["content"]))
        self.assertNotIn("disconnect", [op[0] for op in self.startup_commands()])

    def test_local_start_rejects_extra_authority_and_invalid_arguments_before_cli(self):
        for extra in [{"session": SESSION}, {"reference": "o1"}, {"provider": "codex"}, {"idle_search": 1},
                      {"from_home": "yes"}, {"scope_title": ""}, {"steps": []}, {"goal": "\n"}]:
            self.assertTrue(self.start_route(**extra)["isError"])
        self.assertFalse((self.root / "calls").exists())

    def test_local_start_failed_release_preserves_task_and_never_replays(self):
        self.local_start()
        (self.root / "cleanup-reply").write_text("invalid")
        result = self.start_route()
        self.assertTrue(result["isError"])
        receipt = json.loads(result["content"][0]["text"])
        self.assertTrue(receipt["ok"])
        self.assertTrue(receipt["cleanupUnconfirmed"])
        self.assertEqual([x[0] for x in self.startup_commands()], ["devices", "start-local", "disconnect"])

    def test_cancelled_local_start_requires_the_created_session_receipt_even_on_handoff(self):
        server = runpy.run_path(str(PLUGIN / "codex/server.py"))
        cleanup = server["release_cancelled_start"]
        packet = self.local_start()
        with patch.dict(os.environ, self.env):
            cleanup(str(self.cli), "start_local", {"device": UDID}, 1, json.dumps({**packet, "ok": False}))
            cleanup(str(self.cli), "start_local", {"device": UDID}, 1, json.dumps({**packet, "disconnect": {}}))
            with self.assertRaises(ValueError):
                cleanup(str(self.cli), "start_local", {"device": "bad"}, 0, json.dumps(packet))
        self.assertEqual(self.startup_commands(), [["disconnect", "--session", SESSION]])

    def test_start_uses_one_matching_connection_and_observation(self):
        receipt = self.prepare_start(rows=[PHONE, {**PHONE, "id": "local", "connection": {
            **PHONE["connection"], "transport": "sameMachine"}}], reused=True)
        self.start_request(viewer=False)
        self.assertEqual(self.read()["method"], "notifications/progress")
        result = self.read()["result"]
        self.assertFalse(result["isError"], result)
        info, connection, observation, image = result["content"]
        profile = json.loads(info["text"])
        self.assertEqual(profile["cli_path"], str(self.cli.resolve()))
        self.assertTrue(profile["batch"])
        self.assertTrue(profile["task"])
        self.assertTrue(profile["continuous"])
        self.assertTrue(profile["codexDelegation"])
        self.assertEqual(json.loads(connection["text"]), receipt)
        self.assertIn("obs=o2", observation["text"])
        self.assertEqual(image["data"], PNG)
        self.assertEqual((self.root / "viewer").read_text(), "0")
        self.assertEqual(self.startup_commands(), [["devices"], ["connect", "--device=" + UDID, "--reuse", "--progress"],
                                                  ["observe", "--session=" + SESSION]])

    def test_start_requires_progress_and_keeps_explicit_cli_identity(self):
        self.prepare_start()
        result = self.rpc("tools/call", {"name": "start", "arguments": {}})
        self.assertTrue(result["isError"])
        self.start_request(cli_path="/bin/sh")
        self.assertTrue(self.read()["result"]["isError"])
        self.assertFalse((self.root / "calls").exists())

    def test_start_never_delivers_private_runner_links_even_without_viewer_marker(self):
        receipt = self.prepare_start(reused=True)
        link = "http://127.0.0.1:8765/v/" + RECORDING
        (self.root / "progress").write_text(json.dumps({"mode": "runner", "previewURL": link}))
        self.set_reply({**receipt, "mode": "runner", "previewURL": link})
        self.start_request()
        progress = json.loads(self.read()["params"]["message"])
        self.assertTrue(progress["requiresUserAction"])
        self.assertEqual(progress["previewURL"], "[local preview]")
        result = self.read()["result"]
        self.assertFalse(result["isError"], result)
        self.assertNotIn(link, str(result))

    def test_start_prohibits_ambiguous_unavailable_and_substituted_devices(self):
        other = {**PHONE, "id": "a" * 40}
        for rows, args in [([], {}), ([PHONE, other], {}), ([PHONE, PHONE], {"device": UDID}),
                           ([other], {"device": UDID}), ([{**PHONE, "platform": "macOS"}], {}),
                           ([{**PHONE, "deviceType": "iPad"}], {}), ([{**PHONE, "id": "core-device"}], {}),
                           *[([{**PHONE, "connection": {**PHONE["connection"], field: value}}], {})
                             for field, value in (("transport", "wireless"), ("tunnelState", "disconnected"),
                                                  ("pairingState", "unpaired"))]]:
            with self.subTest(rows=rows, args=args):
                self.prepare_start(rows=rows)
                self.start_request(**args)
                self.assertTrue(self.read()["result"]["isError"])
        self.assertTrue(all(args == ["devices"] for args in self.startup_commands()))

    def test_mismatched_start_receipt_never_observes(self):
        receipt = self.prepare_start()
        for mismatch in ({"session": "../x"}, {"device": "b" * 40}, {"reused": True}, {"mode": "unconfirmed"}):
            self.set_reply({**receipt, **mismatch})
            self.start_request()
            self.assertEqual(self.read()["method"], "notifications/progress")
            result = self.read()["result"]
            self.assertTrue(result["isError"])
            self.assertEqual(json.loads(result["content"][1]["text"]), {**receipt, **mismatch})
        self.assertEqual([args[0] for args in self.startup_commands()], ["devices", "connect"] * 4)

    def test_observation_failure_keeps_connection_and_does_not_repeat(self):
        receipt = self.prepare_start(rows=[PHONE, {**PHONE, "id": "a" * 40}])
        (self.root / "initial").write_text('{"ok":false,"error":"capture failed"}')
        (self.root / "observation-error").touch()
        self.start_request(device=UDID, evidence_dir=str(self.root))
        self.assertEqual(self.read()["method"], "notifications/progress")
        result = self.read()["result"]
        self.assertTrue(result["isError"])
        self.assertEqual(json.loads(result["content"][1]["text"]), receipt)
        commands = self.startup_commands()
        self.assertEqual([args[0] for args in commands], ["devices", "connect", "observe"])
        for args in commands[1:]:
            self.assertIn("--evidence-dir=" + str(self.root), args)

    def test_cancel_during_initial_observation_uses_only_created_connection_receipt(self):
        self.prepare_start()
        (self.root / "cleanup-reply").write_text(json.dumps({"ok": True, "session": SESSION}))
        (self.root / "pause-observe").touch()
        self.start_request()
        self.assertEqual(self.read()["method"], "notifications/progress")
        self.wait_started("observe")
        self.server.stdin.write(json.dumps({"jsonrpc": "2.0", "method": "notifications/cancelled",
                                            "params": {"requestId": self.seq}}) + "\n")
        self.assertTrue(self.call("tap", reference="o1:e1")["isError"])
        (self.root / "release-observe").touch()
        self.drain_server()
        commands = self.startup_commands()
        self.assertEqual([args[0] for args in commands], ["devices", "connect", "observe", "disconnect"])
        self.assertEqual(commands[-1], ["disconnect", "--session", SESSION])

    def test_shell_start_forwards_progress_ownership_and_initial_png_path(self):
        receipt = self.prepare_start(reused=True)
        (self.root / "initial").write_text('obs=o2\nscreenshot="/example/screen.png"')
        helper = PLUGIN / "skills/iphone-use/scripts/start.py"
        result = subprocess.run([sys.executable, "-I", "-B", str(helper), "--no-prewarm-preview"],
                                env=self.env, capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 0, result.stderr)
        profile, progress, connection, header, screenshot = result.stdout.splitlines()
        self.assertEqual(json.loads(profile)["cli_path"], str(self.cli.resolve()))
        self.assertTrue(json.loads(progress)["requiresUserAction"])
        self.assertEqual(json.loads(connection), receipt)
        self.assertEqual((header, screenshot), ("obs=o2", 'screenshot="/example/screen.png"'))
        self.assertEqual((self.root / "prewarm").read_text(), "0")
        self.assertEqual((self.root / "viewer").read_text(), "0")
        self.assertEqual([args[0] for args in self.startup_commands()], ["devices", "connect", "observe"])

    def test_local_route_and_correction_have_separate_stdin_from_delegation(self):
        ticket = "94ede708-85d9-43b3-bdf3-53d3604910cb"
        catalog = {item["name"]: item for item in self.rpc("tools/list", {})["tools"]}
        fields = catalog["run_local"]["inputSchema"]["properties"]
        self.assertNotIn("model", fields)
        self.assertNotIn("provider", fields)
        self.assertNotIn("maximum", fields["limit"])
        self.set_reply({"ok": True, "session": SESSION, "next": "review_evidence",
                        "observation": {"ok": True, "result": {"observation": "o2"}}})
        for name, body in [
            ("run_local", {"goal": "Read", "route": ["Catalog"], "queries": ["One", "Two"], "target": "Title",
                           "qualifiers": ["Author"], "reading": "document", "terms": ["End"], "limit": 10}),
            ("resume_local", {"ticket": ticket, "steps": [{"op": "navigate", "text": "Topic"}], "replace": "first"}),
            ("resume_local", {"ticket": ticket, "steps": [{"op": "query", "text": "Trail", "before": ""}]}),
            ("resume_local", {"ticket": ticket, "steps": [{"op": "select", "text": "o1:e9"}]}),
            ("resume_local", {"ticket": ticket, "steps": [{"op": "select", "text": "o1:e9"}, {"op": "read"}]}),
            ("resume_local", {"ticket": ticket, "steps": [{"op": "point", "text": "New", "x": 9.5, "y": 110}]}),
            ("resume_local", {"ticket": ticket, "steps": [{"op": "refresh"}]}),
            ("resume_local", {"ticket": ticket, "steps": [{"op": "point", "x": 24, "y": 80},
                                                            {"op": "refresh"},
                                                            {"op": "point", "x": 24, "y": 80, "text": ""},
                                                            {"op": "select", "text": "o1:e3"}]}),
            ("run_local", {"goal": "Read", "limit": 19, "minimum": 9, "terms": ["label"]}),
            ("run_local", {"goal": "Read", "terms": ["a"] * 15, "require": ["b"] * 9}),
            ("resume_local", {"ticket": ticket, "steps": [{"op": "read", "limit": 11, "terms": ["Oak"], "minimum": 2}]}),
            ("resume_local", {"ticket": ticket, "steps": [{"op": "read", "terms": ["Hours"], "section": True}]}),
            ("delegate_codex", {"goal": "Find $HOME\nKeep evidence", "app": "Library", "model": "example",
                                "effort": "low", "bounds": "Public only\nNo purchases"})
        ]:
            result = self.call(name, reference="o1", **body)
            self.assertFalse(result["isError"])
            self.assertEqual(result["content"][-1]["data"], PNG)
            args, encoded = self.calls()[-1]
            history = [] if name == "delegate_codex" else ["--include-history"]
            self.assertEqual(args, [name.replace("_", "-"), "o1", "--session=" + SESSION,
                                    "--stdin", *history, "--observe", "--agent-output"])
            self.assertEqual(json.loads(encoded), body)

    def test_read_only_routes_can_extend_past_old_step_limits(self):
        self.set_reply({"ok": True, "session": SESSION, "next": "review_evidence",
                        "observation": {"ok": True, "result": {"observation": "o2"}}})
        labels = [f"Chapter {i}" for i in range(32)] + ["  内容" * 80]
        steps = [{"op": "navigate", "text": label} for label in labels]
        steps.extend([{"op": "point", "x": 7, "y": 32}, {"op": "refresh"}, {"op": "select", "text": "o1:e2"}])
        plans = {"task": {"goal": "Read", "steps": steps},
                 "run_local": {"goal": "Read", "route": labels, "queries": labels},
                 "resume_local": {"ticket": "94ede708-85d9-43b3-bdf3-53d3604910cb", "steps": steps}}
        catalog = {t["name"]: t["inputSchema"]["properties"] for t in self.rpc("tools/list", {})["tools"]}
        for name, body in plans.items():
            for key in {"steps", "route", "queries"}.intersection(body):
                self.assertNotIn("maxItems", catalog[name][key])
            result = self.call(name, reference="o1", **body)
            self.assertFalse(result["isError"])
            self.assertEqual(json.loads(self.calls()[-1][1]), body)

    def test_task_timeout_travels_in_the_private_request(self):
        self.set_reply({"ok": True, "session": SESSION, "next": "review_evidence",
                        "observation": {"ok": True, "result": {"observation": "o2"}}})
        for name, options in (("delegate_codex", {}), ("task", {"provider": "codex"}), ("run_local", {})):
            for seconds in (True, 0, -1, "30"):
                result = self.call(name, reference="o1", goal="Find", timeout_seconds=seconds, **options)
                self.assertTrue(result["isError"])
            result = self.call(name, reference="o1", goal="Find", timeout_seconds=450.5, **options)
            self.assertFalse(result["isError"], result)
            args, encoded = self.calls()[-1]
            self.assertNotIn("--timeout-seconds=450.5", args)
            self.assertEqual(json.loads(encoded), {"goal": "Find", "timeoutSeconds": 450.5, **options})

        args = {"ticket": "94ede708-85d9-43b3-bdf3-53d3604910cb", "steps": [{"op": "refresh"}]}
        self.assertFalse(self.call("resume_local", reference="o1", timeout_seconds=22, **args)["isError"])
        self.assertEqual(json.loads(self.calls()[-1][1]), {"timeoutSeconds": 22, **args})

    def test_empty_search_before_is_an_initial_query_not_a_rewrite(self):
        catalog = {item["name"]: item for item in self.rpc("tools/list", {})["tools"]}
        steps = catalog["resume_local"]["inputSchema"]["properties"]["steps"]
        query = next(s["properties"] for s in steps["items"]["anyOf"] if "before" in s["properties"])
        self.assertEqual(query["before"], {"type": "string"})
        self.assertGreater(query["text"]["minLength"], 0)
        self.set_reply({"ok": True, "session": SESSION, "next": "review_evidence",
                        "observation": {"ok": True, "result": {"observation": "o2"}}})
        fields = {"goal": "Find", "queries": ["Trail"]}
        reply = self.call("run_local", reference="o1", before="", **fields)
        self.assertFalse(reply["isError"])
        self.assertEqual(json.loads(self.calls()[-1][1]), {**fields, "before": ""})
        for value in (" ", None, False):
            self.assertTrue(self.call("run_local", reference="o1", before=value, **fields)["isError"])

    def test_local_images_are_inline_read_only_and_the_live_screen_is_last(self):
        valid = {"observation": "o1", "png": PNG}
        for pictures, expected in [([valid], 2), ([valid, valid], 1), ([dict(valid, observation="o2")], 1),
                                   ([dict(valid, png="/tmp/no-paths")], 1), ([dict(valid, png="@@")], 1)]:
            self.set_reply({"ok": True, "session": SESSION, "evidence": [{"observation": "o1"}],
                            "observation": {"ok": True, "result": {"observation": "o2"}},
                            "earlierScreens": pictures})
            result = self.call("run_local", reference="o1", goal="Read", terms=["Entry"], minimum=2)
            self.assertFalse(result["isError"])
            blocks = result["content"]
            self.assertNotIn("earlierScreens", json.loads(blocks[0]["text"]))
            self.assertEqual(sum(block["type"] == "image" for block in blocks), expected)
            self.assertEqual(blocks[-1]["data"], PNG)
            if expected == 2:
                self.assertIn("Earlier o1", blocks[1]["text"])
                self.assertIn("Current observation o2", blocks[-2]["text"])

    def test_local_entry_cannot_delegate_even_on_error(self):
        for extra in [{"provider": "codex"}, {"model": "custom"}, {"effort": "high"}, {"allow_codex": True},
                      {"reading": "unsafe"}, {"route": ["bad\nlabel"]}, {"queries": [None]}, {"limit": True},
                      {"limit": 0}, {"first": True}, {"before": "old"}, {"require": [""]},
                      {"minimum": 3}, {"minimum": 0, "terms": ["one"]}, {"minimum": 2, "terms": ["a", "b"]}]:
            result = self.call("run_local", reference="o1", goal="Read", **extra)
            self.assertTrue(result["isError"])
            self.assertEqual(result["structuredContent"]["outcome"], "not_dispatched")
            self.assertFalse(result["structuredContent"]["automaticReplayAllowed"])
            self.assertEqual(json.loads(result["content"][0]["text"])["session"], SESSION)
        for extra in [{"ticket": "x", "steps": [{"op": "read"}]},
                      {"ticket": "94ede708-85d9-43b3-bdf3-53d3604910cb",
                       "steps": [{"op": "read", "limit": -1}]},
                      {"ticket": "94ede708-85d9-43b3-bdf3-53d3604910cb",
                       "steps": [{"op": "read", "terms": ["Oak", "Pine"], "minimum": 2}]},
                      {"ticket": "94ede708-85d9-43b3-bdf3-53d3604910cb",
                       "steps": [{"op": "read", "terms": ["Oak"], "minimum": 2, "section": True}]},
                      {"ticket": "94ede708-85d9-43b3-bdf3-53d3604910cb",
                       "steps": [{"op": "select", "text": "o2:e8"}]},
                      {"ticket": "94ede708-85d9-43b3-bdf3-53d3604910cb",
                       "steps": [{"op": "read"}, {"op": "point", "text": "Title", "x": 24}]},
                      {"ticket": "94ede708-85d9-43b3-bdf3-53d3604910cb", "steps": []}]:
            self.assertTrue(self.call("resume_local", reference="o1", **extra)["isError"])
        self.assertTrue(self.call("delegate_codex", reference="o1", goal="Find", model="-config")["isError"])
        self.assertFalse((self.root / "calls").exists())

    def test_local_task_uses_stdin_and_returns_progress_with_matching_image(self):
        catalog = {item["name"]: item for item in self.rpc("tools/list", {})["tools"]}
        schema = catalog["task"]["inputSchema"]
        self.assertCountEqual(schema["required"], ["cli_path", "session", "reference", "goal"])
        self.assertNotIn("maxItems", schema["properties"]["steps"])
        steps = [{"op": "query", "text": "literal $HOME"}, {"op": "read", "limit": 3, "terms": ["end"]}]
        self.set_reply({"ok": False, "session": SESSION, "stopReason": "task_ambiguous", "remaining": steps[1:],
                        "observation": {"ok": True, "result": {"observation": "o2"}}})
        result = self.call("task", reference="o1", goal="Look up", app="Catalog", steps=steps)
        self.assertTrue(result["isError"])
        self.assertIn("task_ambiguous", result["content"][0]["text"])
        self.assertEqual(result["content"][-1]["data"], PNG)
        [(args, body)] = self.calls()
        self.assertEqual(args, ["task", "o1", "--session=" + SESSION, "--stdin", "--observe", "--agent-output"])
        self.assertEqual(json.loads(body), {"goal": "Look up", "steps": steps, "app": "Catalog"})

    def test_task_rejects_unknown_steps_and_implicit_delegation(self):
        for extra in [{}, {"steps": [{"op": "navigate"}]}, {"steps": [{"op": "query", "text": "a\nb"}]},
                      {"steps": [{"op": "read", "limit": True}]}, {"steps": [{"op": "read", "x": 1}]},
                      {"provider": "unknown"}, {"provider": "agent", "allow_codex": True},
                      {"steps": [{"op": "choose", "text": "a", "terms": [None]}]},
                      {"steps": [{"op": "read"}] * 5000}, {"steps": [{"op": "shell"}]}]:
            result = self.call("task", reference="o1", goal="Read", **extra)
            self.assertTrue(result["isError"])
        self.assertFalse((self.root / "calls").exists())

    def test_delegate_needs_explicit_request(self):
        self.set_reply({"ok": True, "session": SESSION, "observation": {"ok": True, "result": {"observation": "o2"}}})
        for options in [{"allow_codex": True}, {"provider": "codex"}]:
            result = self.call("task", reference="o1", goal="Read", **options)
            self.assertFalse(result["isError"])
        self.assertEqual([json.loads(payload) for _, payload in self.calls()],
                         [{"goal": "Read", "allowCodex": True}, {"goal": "Read", "provider": "codex"}])

    def test_batch_exposes_authorized_steps_and_uses_literal_stdin_once(self):
        catalog = {item["name"]: item for item in self.rpc("tools/list", {})["tools"]}
        for name in ("start", "batch"):
            self.assertFalse(catalog[name]["annotations"]["readOnlyHint"])
            self.assertFalse(catalog[name]["annotations"]["idempotentHint"])
        schema = catalog["batch"]["inputSchema"]
        self.assertCountEqual(schema["required"], ["cli_path", "session", "reference", "actions"])
        self.assertNotIn("maxItems", schema["properties"]["actions"])
        variants = schema["properties"]["actions"]["items"]["anyOf"]
        forms = {(item["properties"]["op"]["enum"][0], tuple(sorted(item["required"]))) for item in variants}
        self.assertIn(("tap", ("op", "target")), forms)
        self.assertIn(("tap", ("op", "x", "y")), forms)
        edit_schema = next(item for item in variants if item["properties"]["op"]["enum"] == ["type"])
        self.assertCountEqual(edit_schema["properties"], ["op", "text", "mode"])
        self.assertCountEqual(edit_schema["required"], ["op", "text"])
        self.assertCountEqual(edit_schema["properties"]["mode"]["enum"], ["insert", "replace", "append"])
        tap = {"op": "tap", "target": "e1"}
        edit = {"op": "type", "text": "中文🙂 $HOME"}
        wait = {"op": "wait", "label": "Next"}
        groups = [[tap, edit], [edit], [wait] * 13,
                  [tap, edit, {**tap, "target": "e2"}, {**edit, "mode": "replace"}],
                  [{**tap, "until": "Next"}, {**edit, "mode": "insert"}, wait, {**edit, "mode": "append"},
                   {**edit, "mode": "replace", "text": ""}],
                  [{**edit, "text": "a\nb\tc\u2028d\re"}, {**edit, "text": "文" * 1365}],
                  [{"op": "tap", "x": 1, "y": 8}] * 2 + [wait, edit],
                  [{"op": "tap", "x": 10.25, "y": 30, "until": "General"}, wait],
                  [{"op": "find", "container": "e2", "label": "General"}]]
        self.set_reply({"ok": True, "session": SESSION, "steps": [{"outcome": "completed"}],
                        "observation": {"ok": True, "result": {"observation": "o2"}}})
        for actions in groups:
            result = self.call("batch", reference="o1", actions=actions)
            self.assertFalse(result["isError"], result)
            self.assertEqual(result["content"][-1]["data"], PNG)
        self.assertEqual(len(self.calls()), len(groups))
        for (args, payload), actions in zip(self.calls(), groups):
            self.assertEqual(args, ["batch", "o1", "--session=" + SESSION, "--stdin", "--observe", "--agent-output"])
            self.assertEqual(json.loads(payload), actions)

    def test_batch_rejects_bad_plans_before_dispatch(self):
        edit = {"op": "type", "text": "sample"}
        wait = {"op": "wait", "label": "Next"}
        tap = {"op": "tap", "x": 10, "y": 30, "until": "Next"}
        invalid = [[], [None], [{"op": "send"}], [{**tap, "x": True}], [{**tap, "x": 10 ** 500}],
                   [{**tap, "until": ""}], [{**tap, "unsafe": True}], [{"op": "tap", "x": 0}],
                   [{"op": "tap", "target": "o1:e1"}], [{**tap, "target": "e1"}],
                   [{**edit, "field": "e1", "before": ""}], [{**edit, "mode": "other"}],
                   [{**edit, "target": "e1"}], [{**edit, "text": "\ud800"}],
                   [{**edit, "before": None}], [{**wait, "label": "\0"}], [{**tap, "until": "  "}],
                   [{**wait, "label": "文" * 21846}]]
        for actions in invalid:
            result = self.call("batch", reference="o1", actions=actions)
            self.assertTrue(result["isError"])
            self.assertIn("Not dispatched", result["content"][0]["text"])
        self.assertTrue(self.call("batch", reference="o1:e1", actions=[edit])["isError"])
        self.assertFalse((self.root / "calls").exists())

    def test_keyboard_and_in_app_gestures_match_in_batch_task_and_resume(self):
        shared = [{"op": "type", "mode": "replace", "text": "新\nword 🙂"}, {"op": "press", "key": "return"},
                  {"op": "double-tap", "x": 53, "y": 142},
                  {"op": "long-press", "x": 61, "y": 90, "duration": 0.75},
                  {"op": "swipe", "fromX": 150, "fromY": 501, "toX": 150, "toY": 95, "holdDuration": 0.1},
                  {"op": "pinch", "x": 180, "y": 316, "fromDistance": 180, "toDistance": 65}]
        catalog = {item["name"]: item for item in self.rpc("tools/list", {})["tools"]}
        self.set_reply({"ok": True, "session": SESSION, "observation": {"ok": True, "result": {"observation": "o2"}}})
        variants = []
        for name, args in [("batch", {"actions": [*shared, {"op": "observe"}]}),
                           ("task", {"steps": shared, "goal": "Search"}),
                           ("resume_local", {"steps": shared, "ticket": "94ede708-85d9-43b3-bdf3-53d3604910cb"})]:
            field = "actions" if name == "batch" else "steps"
            choices = catalog[name]["inputSchema"]["properties"][field]["items"]["anyOf"]
            variants.append([choice for choice in choices if choice["properties"]["op"]["enum"][0]
                             in {step["op"] for step in shared}])
            result = self.call(name, reference="o1", **args)
            self.assertFalse(result["isError"], result)
            body = json.loads(self.calls()[-1][1])
            self.assertEqual(body if name == "batch" else body["steps"], args[field])
        self.assertEqual(len(variants[0]), len(shared))
        self.assertEqual(variants, [variants[0]] * 3)

    def begin_paused_batch(self):
        (self.root / "pause-batch").touch()
        args = {"session": SESSION, "cli_path": str(self.cli), "reference": "o1",
                "actions": [{"op": "tap", "target": "e1"}, {"op": "type", "text": "sample"}]}
        self.send("tools/call", {"name": "batch", "arguments": args})
        self.wait_started("batch")

    def test_cancelled_batch_stops_future_steps_and_drains_the_running_command(self):
        self.begin_paused_batch()
        request = self.seq
        for target in [request + 1, request]:
            self.server.stdin.write(json.dumps({"jsonrpc": "2.0", "method": "notifications/cancelled",
                                                "params": {"requestId": target}}) + "\n")
            self.server.stdin.flush()
            if target == request:
                self.wait_started("cancellation")
            self.assertTrue(self.call("tap", reference="o1:e1")["isError"])
            if target != request:
                self.assertFalse((self.root / "started-cancellation").exists())
        self.set_reply("obs=o2")
        (self.root / "release-batch").touch()
        self.wait_for_admission()
        self.assertEqual([args[0] for args, _ in self.calls()], ["batch", "observe"])

    def test_cancelled_delegate_stops_planning_and_drains_without_replay(self):
        (self.root / "pause-delegate-codex").touch()
        args = {"session": SESSION, "cli_path": str(self.cli), "reference": "o1", "goal": "Read"}
        self.send("tools/call", {"name": "delegate_codex", "arguments": args})
        self.wait_started("delegate-codex")
        self.server.stdin.write(json.dumps({"jsonrpc": "2.0", "method": "notifications/cancelled",
                                            "params": {"requestId": self.seq}}) + "\n")
        self.server.stdin.flush()
        self.wait_started("cancellation")
        self.assertTrue(self.call("tap", reference="o1:e1")["isError"])
        self.set_reply("obs=o2")
        (self.root / "release-delegate-codex").touch()
        self.wait_for_admission()
        self.assertEqual([args[0] for args, _ in self.calls()], ["delegate-codex", "observe"])

    def test_closed_transport_cancels_batch_without_replaying(self):
        (self.root / "stop-on-term").touch()
        self.begin_paused_batch()
        self.drain_server()
        self.assertTrue((self.root / "started-cancellation").exists())
        self.assertEqual([args[0] for args, _ in self.calls()], ["batch"])

    def test_server_termination_cancels_batch_and_drains_before_exit(self):
        self.begin_paused_batch()
        # A supervisor may signal just the server PID and keep stdin open.
        self.server.terminate()
        self.wait_started("cancellation")
        self.assertIsNone(self.server.poll())
        (self.root / "release-batch").touch()
        self.assertEqual(self.server.wait(timeout=5), 0)
        self.assertEqual(self.server.stdout.read(), "")
        self.assertEqual([args[0] for args, _ in self.calls()], ["batch"])

    def test_interrupt_during_partial_request_cancels_batch(self):
        (self.root / "stop-on-term").touch()
        self.begin_paused_batch()
        self.server.stdin.write('{"jsonrpc":"2.0",')
        self.server.stdin.flush()
        self.server.send_signal(signal.SIGINT)
        self.assertEqual(self.server.wait(timeout=5), 0)
        self.assertTrue((self.root / "started-cancellation").exists())
        self.assertEqual([args[0] for args, _ in self.calls()], ["batch"])

    def test_split_and_buffered_requests_keep_their_order(self):
        ping = {"jsonrpc": "2.0", "method": "ping"}
        requests = [{**ping, "id": 20, "params": {"padding": "x" * 65536}}, {**ping, "id": 21}]
        self.server.stdin.write("".join(json.dumps(request) + "\n" for request in requests))
        self.server.stdin.flush()
        self.assertEqual([self.read(), self.read()], [{"jsonrpc": "2.0", "id": i, "result": {}} for i in (20, 21)])
        self.assertFalse((self.root / "calls").exists())

    def test_partial_batch_keeps_original_steps_and_observation_without_retry(self):
        reply = {"ok": False, "session": SESSION, "stopReason": "uncertain",
                 "steps": [{"outcome": "completed"}, {"outcome": "unknown"}],
                 "observation": {"ok": True, "result": {"observation": "o2"}}}
        self.set_reply(reply, 1)
        edits = [{"op": "tap", "target": "e1"}, {"op": "type", "text": "value"}]
        result = self.call("batch", reference="o1", actions=edits)
        self.assertTrue(result["isError"])
        self.assertEqual(json.loads(result["content"][0]["text"]), reply)
        self.assertEqual(result["content"][-1]["data"], PNG)
        self.assertEqual([args[0] for args, _ in self.calls()], ["batch"])

    def test_missing_batch_identity_does_not_attach_an_image(self):
        self.set_reply({"ok": True, "observation": {"ok": True, "result": {"observation": "o2"}}})
        result = self.call("batch", reference="o1", actions=[{"op": "wait", "label": "Search"}])
        self.assertTrue(result["isError"])
        self.assertTrue(all(item["type"] == "text" for item in result["content"]))

    def test_catalog_and_compact_observations(self):
        tools = {t["name"]: t for t in self.rpc("tools/list", {})["tools"]}
        self.assertTrue({"observe", "open", "type", "tap", "swipe", "press", "clear"} <= tools.keys())
        self.assertNotEqual(tools["type"]["title"], tools["tap"]["title"])
        self.assertTrue(tools["observe"]["annotations"]["readOnlyHint"])
        self.assertFalse(tools["tap"]["annotations"]["readOnlyHint"])
        self.assertNotIn("ui", tools["observe"].get("_meta", {}))
        for prefix in ("obs=", "observation="):
            ax = prefix + 'o2 refs=current\nscreenshot="/untrusted.png"\n  [e1] search_field "Search"\n'
            self.set_reply(ax)
            result = self.call("observe")
            self.assertEqual(result, {"content": [{"type": "text", "text": ax},
                                                  {"type": "image", "mimeType": "image/png", "data": PNG}],
                                      "isError": False})
        self.assertEqual([argv[0] for argv, _ in self.calls()], ["observe", "observe"])

    def test_home_uses_session_observation_without_an_extra_observe(self):
        tools = {t["name"]: t for t in self.rpc("tools/list", {})["tools"]}
        reference = tools["home"]["inputSchema"]["properties"]["reference"]["description"]
        self.assertIn("Current observation ID (oN)", reference)
        self.assertNotIn("oN:eN", reference)
        result = self.call("home", reference="o8")
        self.assertFalse(result["isError"])
        calls = self.calls()
        self.assertEqual([args[:2] for args, _ in calls], [["home", "o8"]])
        self.assertIn("--observe", calls[0][0])

    def test_type_distinguishes_focused_replacement_from_explicit_visual_checks(self):
        tools = {t["name"]: t for t in self.rpc("tools/list", {})["tools"]}
        self.assertIn("automatic", tools["type"]["description"])
        self.assertIn("batch", tools["type"]["description"])
        self.assertIn("without a tap", tools["press"]["description"])
        self.assertIn("Runner only", tools["focus"]["description"])
        self.assertIn("tap then type", tools["focus"]["description"])
        fields = tools["type"]["inputSchema"]["properties"]
        reference = fields["reference"]["description"]
        self.assertIn("directly to the system keyboard even without AX", reference)
        self.assertIn("Standard uses oN only", reference)
        self.assertIn("Runner requires a focused oN:eN", reference)
        self.assertIn("explicit tap", reference)
        self.assertEqual(reference.removesuffix(" Touch-paste uses oN in either mode."),
                         tools["press"]["inputSchema"]["properties"]["reference"]["description"])
        field = fields["field_rect"]["description"]
        self.assertIn("Optional Standard image comparison", field)
        self.assertIn("Omit to send directly", field)
        self.assertIn("touch-paste", field)
        self.assertIn("field_rect", fields["caret_rect"]["description"])
        self.assertIn("replace", fields["mode"]["description"])

        text = "改写通知"
        visual = {"field_rect": "0,0,390,844", "caret_rect": "57.3,159.7,2.2,24.1"}
        for options in ({}, visual):
            result = self.call("type", reference="o8", mode="replace", text=text, **options)
            self.assertFalse(result["isError"])
        calls = self.calls()
        self.assertEqual(len(calls), 2)
        for (args, stdin), options in zip(calls, ({}, visual)):
            self.assertEqual(args[:2], ["type", "o8"])
            self.assertIn("--mode=replace", args)
            self.assertEqual(stdin, text)
            self.assertCountEqual([arg for arg in args if "-rect" in arg],
                                  [f"--{key.replace('_', '-')}={value}" for key, value in options.items()])

    def test_standard_clear_forwards_explicit_empty_text_once(self):
        tools = {t["name"]: t for t in self.rpc("tools/list", {})["tools"]}
        fields = tools["type"]["inputSchema"]["properties"]
        self.assertIn("text", tools["type"]["inputSchema"]["required"])
        for description in (tools["type"]["description"], fields["mode"]["description"],
                            tools["clear"]["description"]):
            self.assertIn('mode="replace"', description)
            self.assertIn('text=""', description)
            self.assertIn("permission", description)
        self.assertIn("Runner only", tools["clear"]["description"])
        self.assertIn('text=""', fields["text"]["description"])
        self.assertFalse(self.call("type", reference="o8", mode="replace", text="")["isError"])
        (args, stdin), = self.calls()
        self.assertEqual(args[:2], ["type", "o8"])
        self.assertIn("--mode=replace", args)
        self.assertIn("--stdin", args)
        self.assertEqual(stdin, "")

    def test_invalid_replace_text_never_starts_cli_with_empty_stdin(self):
        for invalid in ("\ud800", "private\udfff"):
            with self.subTest(text_length=len(invalid)):
                result = self.call("type", reference="o8", mode="replace", text=invalid)
                self.assertTrue(result["isError"])
                self.assertFalse((self.root / "calls").exists())
                self.assertEqual(result["content"][0]["text"], "Not dispatched: Text must be valid UTF-8")
        # A valid surrogate pair in JSON must still reach the CLI exactly once.
        self.assertFalse(self.call("type", reference="o8", mode="replace", text="中文😀")["isError"])
        self.assertEqual([stdin for _, stdin in self.calls()], ["中文😀"])

    def test_unknown_input_preserves_receipt_and_picture_once(self):
        receipt = {"ok": False, "action": {"ok": False, "outcome": "unknown"},
                   "observation": {"ok": True, "result": {"observation": "o2"}}}
        self.set_reply(receipt, 1)
        literal = "--help\n$HOME 中文"
        result = self.call("type", reference="o1:e2", text=literal)
        self.assertTrue(result["isError"])
        self.assertEqual(json.loads(result["content"][0]["text"]), receipt)
        self.assertEqual(result["content"][-1]["data"], PNG)
        [(argv, stdin)] = self.calls()
        self.assertEqual(stdin, literal)
        self.assertNotIn(literal, argv)
        self.assertIn("--stdin", argv)
        self.assertEqual(argv.count("--observe"), 1)

    def test_deferred_ax_uses_the_same_cache_for_plain_and_json_results(self):
        ax = '  [e1] text "测试🍎"\n' * 12000
        size = len(ax.encode())
        (self.image.parent / "ax-output-t3.txt").write_bytes(ax.encode())
        summary = (f'observation=o2 refs=current\nsource_missing=true\noutput_deferred=true total_bytes={size}; '
                   'AX content retained in full, not truncated\nfull_text="/untrusted"\n'
                   'more: inspect o2 --output t3 --byte-offset 0 (same cached snapshot)\n')
        details = {"observation": "o2", "text": summary, "outputDeferred": True, "outputID": "t3",
                   "totalBytes": size, "fullText": "/untrusted"}
        observation = {"ok": True, "session": SESSION, "result": details}
        for name, reply, args in [
            ("observe", summary, {}),
            ("observe", observation, {"evidence_dir": str(self.root)}),
            ("tap", {"ok": True, "observation": observation}, {"reference": "o1:e1"}),
        ]:
            self.set_reply(reply)
            result = self.call(name, **args)
            self.assertFalse(result["isError"])
            first, text, image = result["content"]
            self.assertEqual(first["text"] if isinstance(reply, str) else json.loads(first["text"]), reply)
            self.assertEqual(text, {"type": "text", "text": ax})
            self.assertEqual(image["data"], PNG)
        self.assertEqual([a[0] for a, _ in self.calls()], ["observe", "observe", "tap"])

    def test_deferred_ax_failures_preserve_png_and_receipt(self):
        cached = self.image.parent / "ax-output-t1.txt"
        cached.symlink_to(self.cli)
        details = {"observation": "o2", "outputID": "t1", "totalBytes": self.cli.stat().st_size,
                   "outputDeferred": True}
        for error in ("symlink", "missing", "short", "invalid_utf8", "invalid_token", "wrong_observation"):
            with self.subTest(error=error):
                if error == "missing":
                    cached.unlink()
                if error == "short":
                    cached.write_bytes(b"a")
                if error == "invalid_utf8":
                    details["totalBytes"] = 1
                    cached.write_bytes(b"\xff")
                if error == "invalid_token":
                    details["outputID"] = "../t1"
                self.set_reply({"ok": True, "result": details} if error != "wrong_observation" else
                               "observation=o2 refs=current\noutput_deferred=true total_bytes=1\n"
                               "more: inspect o3 --output t1 --byte-offset 0 (same cached snapshot)")
                result = self.call("observe")
                self.assertTrue(result["isError"])
                self.assertIn("Compact AX delivery failed", result["content"][1]["text"])
                self.assertEqual(result["content"][2]["data"], PNG)
        self.assertEqual(len(self.calls()), 6)

    def test_missing_observe_png_is_an_error_with_the_original_ax(self):
        self.set_reply("obs=o2\n  [e1] text")
        self.image.unlink()
        result = self.call("observe")
        self.assertTrue(result["isError"])
        self.assertEqual(result["content"][0]["text"], "obs=o2\n  [e1] text")
        self.assertIn("Image delivery failed", result["content"][1]["text"])
        self.assertEqual([argv[0] for argv, _ in self.calls()], ["observe"])

    def test_failed_image_read_and_partial_output_do_not_replay(self):
        self.image.unlink()
        self.image.symlink_to(self.cli)
        result = self.call("tap", reference="o1", x=10, y=20)
        self.assertTrue(result["isError"])
        self.assertIn("Image delivery failed", result["content"][-1]["text"])
        self.assertIn('"ok": true', result["content"][0]["text"])
        self.set_reply('{"incomplete":', 0)
        result = self.call("press", reference="o1:e2", key="return")
        self.assertTrue(result["isError"])
        self.assertIn("uncertain", result["content"][-1]["text"])
        self.assertEqual([args[0] for args, _ in self.calls()], ["tap", "press"])

    def test_mismatched_session_cannot_attach_a_cached_frame(self):
        self.set_reply({"ok": True, "session": "s" + "b" * 32, "action": {"outcome": "completed"},
                        "observation": {"ok": True, "result": {"observation": "o2"}}})
        result = self.call("tap", reference="o1:e1")
        self.assertTrue(result["isError"])
        self.assertIn("Missing matching observation identity", result["content"][-1]["text"])
        self.assertTrue(all(block["type"] == "text" for block in result["content"]))
        self.assertEqual(len(self.calls()), 1)

    def wait_started(self, command):
        deadline = time.monotonic() + 4
        while not (self.root / ("started-" + command)).exists():
            self.assertLess(time.monotonic(), deadline, command)
            time.sleep(0.01)

    def cancel_start(self, name, receipt, *, code=0):
        self.set_reply(receipt, code)
        operation = name.replace("_", "-")
        (self.root / ("pause-" + operation)).touch()
        args = {"device": "fixture"} if name == "connect" else {"session": SESSION}
        self.send("tools/call", {"name": name, "arguments": {"cli_path": str(self.cli), **args},
                                 "_meta": {"progressToken": "start"}})
        if name == "connect":
            self.assertEqual(self.read()["method"], "notifications/progress")
        self.wait_started(operation)
        self.server.stdin.write(json.dumps({"jsonrpc": "2.0", "method": "notifications/cancelled",
                                            "params": {"requestId": self.seq}}) + "\n")
        self.assertTrue(self.call("tap", reference="o1:e1")["isError"])
        (self.root / ("release-" + operation)).touch()

    def drain_server(self):
        self.server.stdin.close()
        self.server.wait(timeout=5)
        self.assertEqual(self.server.stdout.read(), "")

    def wait_for_admission(self):
        deadline = time.monotonic() + 4
        while True:
            reply = self.call("observe")
            if "still running" not in reply["content"][0]["text"]:
                self.assertFalse(reply["isError"], reply)
                return
            self.assertLess(time.monotonic(), deadline, "cleanup did not release admission")
            time.sleep(0.01)

    def test_cancelled_created_connection_is_disconnected_once(self):
        (self.root / "cleanup-reply").write_text(json.dumps({"ok": True, "session": SESSION}))
        self.cancel_start("connect", {"ok": True, "session": SESSION, "device": "fixture", "reused": False,
                                      "lifecycle": {"ownership": "created", "disconnectOnFinish": True}})
        self.drain_server()
        self.assertEqual([argv for argv, _ in self.calls()][1:], [["disconnect", "--session", SESSION]])

    def test_cancelled_borrowed_connection_stays_connected(self):
        self.cancel_start("connect", {"ok": True, "session": SESSION, "device": "fixture", "reused": True,
                                      "lifecycle": {"ownership": "borrowed", "disconnectOnFinish": False}})
        self.drain_server()
        self.assertEqual([args[0] for args, _ in self.calls()], ["connect"])

    def test_cancelled_connect_with_conflicting_ownership_does_not_disconnect(self):
        self.cancel_start("connect", {"ok": True, "session": SESSION, "device": "fixture", "reused": False,
                                      "lifecycle": {"ownership": "borrowed", "disconnectOnFinish": False}})
        self.drain_server()
        self.assertEqual([args[0] for args, _ in self.calls()], ["connect"])
        self.assertIn("not confirmed", self.server.stderr.read())

    def test_cancelled_recording_stops_only_that_id_and_blocks_input_during_cleanup(self):
        (self.root / "pause-record-stop").touch()
        (self.root / "cleanup-reply").write_text(json.dumps({"ok": False, "session": SESSION}))
        self.cancel_start("record_start", {"ok": True, "session": SESSION, "result": {"recordingID": RECORDING}})
        self.wait_started("record-stop")
        self.assertTrue(self.call("tap", reference="o1:e1")["isError"])
        (self.root / "release-record-stop").touch()
        self.drain_server()
        self.assertEqual([argv for argv, _ in self.calls()],
                         [["record-start", "--session=" + SESSION], ["record-stop", RECORDING, "--session", SESSION]])
        self.assertIn("Cleanup unconfirmed", self.server.stderr.read())

    def test_cancelled_recording_rejects_wrong_session(self):
        self.cancel_start("record_start", {"ok": True, "session": "s" + "b" * 32, "result": {"recordingID": RECORDING}})
        self.drain_server()
        self.assertEqual([args[0] for args, _ in self.calls()], ["record-start"])

    def test_cancelled_recording_finishes_cleanup_with_transport_still_open(self):
        receipt = {"ok": True, "session": SESSION, "result": {"recordingID": RECORDING}}
        (self.root / "cleanup-reply").write_text(json.dumps(receipt))
        (self.root / "pause-record-stop").touch()
        self.cancel_start("record_start", receipt)
        self.wait_started("record-stop")
        self.set_reply("obs=o2")
        (self.root / "release-record-stop").touch()
        self.wait_for_admission()
        self.assertEqual([args[0] for args, _ in self.calls()], ["record-start", "record-stop", "observe"])
        self.drain_server()
        self.assertEqual(self.server.stderr.read(), "")

    def test_cancelled_failed_recording_with_id_does_not_stop_existing_recording(self):
        self.cancel_start("record_start", {"ok": False, "session": SESSION, "result": {"recordingID": RECORDING}}, code=1)
        self.drain_server()
        self.assertEqual([args[0] for args, _ in self.calls()], ["record-start"])

    def test_rejects_wrong_cli_invalid_target_and_unmapped_options_before_dispatch(self):
        for args in ({"reference": "--help"}, {"reference": "o1", "cli_path": "/bin/sh"},
                     {"reference": "o1", "argv": ["--help"]}, {"reference": "o1", "session": "../other"}):
            result = self.call("tap", **args)
            self.assertTrue(result["isError"])
            self.assertIn("Not dispatched", result["content"][0]["text"])
        self.assertFalse((self.root / "calls").exists())

    def test_text_task_keeps_default_preview(self):
        (self.root / "continue").touch()
        self.set_reply({"ok": True, "session": SESSION, "result": {
            "keyboard": {"serviceSource": "rsd_registered", "requiresMediaStream": False},
            "tapPreviewWarmup": {"state": "starting"},
        }})
        self.send("tools/call", {"name": "connect", "arguments": {"cli_path": str(self.cli), "device": "fixture"},
                                 "_meta": {"progressToken": "connect"}})
        self.assertEqual(self.read()["method"], "notifications/progress")
        self.assertFalse(self.read()["result"]["isError"])
        self.assertEqual((self.root / "prewarm").read_text(), "1")
        self.assertEqual((self.root / "viewer").read_text(), "1")
        self.set_reply({"ok": True, "observation": {"ok": True, "result": {"observation": "o2"}}})
        self.assertFalse(self.call("text_prepare")["isError"])
        self.assertFalse(self.call("type", reference="o2", text="abc")["isError"])
        self.assertEqual([args[0] for args, _ in self.calls()], ["connect", "text-prepare", "type"])

    def test_connect_preview_opt_out(self):
        (self.root / "continue").touch()
        self.send("tools/call", {"name": "connect", "arguments": {"cli_path": str(self.cli), "device": "fixture",
                                                                   "prewarm": False}, "_meta": {"progressToken": 1}})
        self.read()
        self.read()
        self.assertEqual((self.root / "prewarm").read_text(), "0")
        self.assertEqual((self.root / "viewer").read_text(), "0")

    def test_viewer_opt_out_keeps_warmup_and_legacy_arguments(self):
        (self.root / "continue").touch()
        args = {"cli_path": str(self.cli), "device": "fixture", "viewer": False}
        self.send("tools/call", {"name": "connect", "arguments": args, "_meta": {"progressToken": 1}})
        self.assertEqual(self.read()["method"], "notifications/progress")
        self.assertFalse(self.read()["result"]["isError"])
        self.assertEqual((self.root / "prewarm").read_text(), "1")
        self.assertEqual((self.root / "viewer").read_text(), "0")
        for invalid in ({"viewer": "false"}, {"viewer": True, "prewarm": False}):
            result = self.rpc("tools/call", {"name": "connect", "arguments": {**args, **invalid},
                                             "_meta": {"progressToken": 1}})
            self.assertIn("Not dispatched", result["content"][0]["text"])
        self.assertEqual(self.calls(), [[["connect", "--device=fixture", "--reuse", "--progress"], ""]])

    def test_standard_preview_links_stay_local_including_cleanup_and_partial_errors(self):
        (self.root / "continue").touch()
        link = "http://127.0.0.1:8765/v/" + RECORDING + "/"
        (self.root / "progress").write_text(json.dumps({"previewURL": link, "message": "Keep unlocked"}))
        (self.root / "stderr").write_text("Local preview " + link)
        receipt = {"ok": True, "mode": "standard", "session": SESSION, "lifecycle": {"ownership": "created"},
                   "result": {"cleanup": [{"url": link, "released": True}], "help": "https://example.org/"}}
        self.set_reply(json.dumps(receipt).replace("/", "\\/"))
        self.send("tools/call", {"name": "connect", "arguments": {"cli_path": str(self.cli), "device": "fixture"},
                                 "_meta": {"progressToken": 1}})
        progress = json.loads(self.read()["params"]["message"])
        self.assertEqual(progress["message"], "Keep unlocked")
        self.assertNotIn(RECORDING, str(progress))
        for result in (self.read()["result"], self.call("disconnect")):
            self.assertFalse(result["isError"])
            self.assertNotIn(RECORDING, str(result))
            receipt["result"]["cleanup"][0]["url"] = "[local preview]"
            self.assertEqual(json.loads(result["content"][0]["text"]), receipt)
        self.set_reply('{"message": "' + link, 1)
        result = self.call("disconnect")
        self.assertTrue(result["isError"])
        self.assertNotIn(RECORDING, str(result))
        self.assertIn("uncertain", result["content"][-1]["text"])

    def test_preview_filter_preserves_ordinary_ax_links(self):
        base = "http://127.0.0.1:8000/v/"
        ordinary = [base + "promo/test", base + RECORDING + "-details/", base + "1234/"]
        ax = "obs=o2 refs=current\n" + "\n".join(ordinary) + "\n"
        self.set_reply(ax + base + RECORDING.upper() + "/\n" + base + RECORDING)
        result = self.call("observe")
        self.assertFalse(result["isError"])
        self.assertEqual(result["content"][0]["text"], ax + "[local preview]\n[local preview]")

    def test_managed_runner_filters_links_but_delivers_auth_and_preserves_hidden_prewarm(self):
        (self.root / "continue").touch()
        link = "http://127.0.0.1:8765/v/" + RECORDING + "/"
        event = {"viewerManaged": True, "previewURL": link, "authorization": "required",
                 "reason": "ui_automation_authorization_required", "evidence": "device_log_exact_runner_pid"}
        (self.root / "progress").write_text(json.dumps(event))
        reply = {"ok": True, "mode": "runner", "session": SESSION, "viewerManaged": True, "reused": True,
                 "result": {"preview": {"url": link}, "connection": event}}
        self.set_reply(reply)
        args = {"cli_path": str(self.cli), "device": "fixture", "viewer": False}
        self.send("tools/call", {"name": "connect", "arguments": args, "_meta": {"progressToken": 1}})
        progress = json.loads(self.read()["params"]["message"])
        self.assertTrue(progress["requiresUserAction"])
        self.assertEqual(progress["evidence"], event["evidence"])
        self.assertEqual(progress["reason"], event["reason"])
        self.assertEqual(progress["previewURL"], "[local preview]")
        self.assertNotIn(link, self.read()["result"]["content"][0]["text"])
        self.assertEqual((self.root / "prewarm").read_text(), "1")
        self.assertEqual((self.root / "viewer").read_text(), "0")
        self.set_reply({**reply, "result": {"cleanup": {"preview": {"url": link}, "shutdownAcknowledged": True}}})
        receipt = json.loads(self.call("disconnect")["content"][0]["text"])
        self.assertTrue(receipt["result"]["cleanup"]["shutdownAcknowledged"])
        self.assertNotIn(link, json.dumps(receipt))

    def test_runner_opt_out_hides_borrowed_preview_without_losing_authorization(self):
        (self.root / "continue").touch()
        link = "http://127.0.0.1:8765/v/" + RECORDING + "/"
        event = {"previewURL": link, "authorization": "required", "reason": "ui_automation_authorization_required"}
        (self.root / "progress").write_text(json.dumps(event))
        self.set_reply({"ok": True, "mode": "runner", "reused": True, "session": SESSION,
                        "result": {"preview": {"url": link}}})
        for option in ("prewarm", "viewer"):
            args = {"cli_path": str(self.cli), "device": "fixture", option: False}
            self.send("tools/call", {"name": "connect", "arguments": args, "_meta": {"progressToken": 1}})
            progress = json.loads(self.read()["params"]["message"])
            self.assertTrue(progress["requiresUserAction"])
            self.assertNotIn(link, json.dumps(progress))
            self.assertNotIn(link, self.read()["result"]["content"][0]["text"])
        self.assertNotIn(link, self.call("disconnect")["content"][0]["text"])

    def test_default_runner_reuse_keeps_independent_links_private_without_a_managed_window(self):
        (self.root / "continue").touch()
        link = "http://127.0.0.1:8765/v/" + RECORDING + "/"
        event = {"viewerManaged": False, "previewURL": link, "authorization": "required",
                 "reason": "ui_automation_authorization_required"}
        (self.root / "progress").write_text(json.dumps(event))
        reply = {"ok": True, "mode": "runner", "session": SESSION, "reused": True,
                 "result": {"preview": {"url": link, "state": "streaming"}, "connection": event}}
        self.set_reply(reply)
        self.send("tools/call", {"name": "connect", "arguments": {"cli_path": str(self.cli), "device": "fixture"},
                                 "_meta": {"progressToken": 1}})
        progress = json.loads(self.read()["params"]["message"])
        self.assertTrue(progress["requiresUserAction"])
        self.assertEqual(progress["reason"], event["reason"])
        self.assertEqual(progress["previewURL"], "[local preview]")
        delivered = json.loads(self.read()["result"]["content"][0]["text"])
        self.assertTrue(delivered["reused"])
        self.assertFalse(delivered["result"]["connection"]["viewerManaged"])
        self.assertEqual(delivered["result"]["preview"]["state"], "streaming")
        self.assertNotIn(RECORDING, str(delivered))

    def test_runner_authorization_can_still_deliver_early_preview(self):
        (self.root / "continue").touch()
        link = "http://127.0.0.1:8765/v/" + RECORDING + "/"
        event = {"previewURL": link, "authorization": "required", "reason": "ui_automation_authorization_required"}
        (self.root / "progress").write_text(json.dumps(event))
        self.set_reply({"ok": True, "mode": "runner", "session": SESSION, "result": {"preview": {"url": link}}})
        self.send("tools/call", {"name": "connect", "arguments": {"cli_path": str(self.cli), "device": "fixture"},
                                 "_meta": {"progressToken": 1}})
        progress = json.loads(self.read()["params"]["message"])
        self.assertEqual(progress["previewURL"], link)
        self.assertTrue(progress["requiresUserAction"])
        self.assertIn(link, self.read()["result"]["content"][0]["text"])

    def test_connect_progress_and_overlapping_calls(self):
        self.set_reply({"ok": True, "session": SESSION})
        self.send("tools/call", {"name": "connect", "arguments": {"cli_path": str(self.cli), "device": "fixture"},
                                 "_meta": {"progressToken": "connect"}})
        connect_id = self.seq
        event = self.read()
        self.assertEqual(event["method"], "notifications/progress")
        self.assertTrue(json.loads(event["params"]["message"])["requiresUserAction"])
        self.assertTrue(self.call("tap", reference="o1:e1")["isError"])
        (self.root / "continue").touch()
        self.assertEqual(self.read()["id"], connect_id)
        self.assertEqual((self.root / "prewarm").read_text(), "1")
        self.assertEqual([args[0] for args, _ in self.calls()], ["connect"])
