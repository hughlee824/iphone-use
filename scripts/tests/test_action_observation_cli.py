import json
import os
from pathlib import Path
import socket
import shutil
import signal
import subprocess
import tempfile
import threading
import time
import unittest


CLI = Path(os.environ.get("IPHONE_USE_TEST_CLI", Path(__file__).resolve().parents[2] / ".build/debug/iphone-use"))


@unittest.skipUnless(CLI.is_file(), "Run swift build or swift test before CLI integration tests")
class ActionObservationCLITests(unittest.TestCase):
    def test_delegate_drains_the_initial_read_on_cancel_or_timeout(self):
        for interruption in (signal.SIGTERM, signal.SIGINT, None):
            with self.subTest(interruption=interruption):
                self.interrupted_delegate(interruption)

    def interrupted_delegate(self, interruption):
        with tempfile.TemporaryDirectory(prefix="task-", dir="/private/tmp") as root:
            session = "s" + "a" * 32
            directory = Path(root) / session
            directory.mkdir(mode=0o700)
            # No genuine planner, credentials or phone. Simulate a cold planner
            # which would outlive the task if its own wait ignored cancellation.
            fixture = Path(root) / "codex"
            fixture.write_text("#!/bin/sh\nexec /bin/sleep 15\n")
            fixture.chmod(0o700)
            env = {**os.environ, "IPHONE_USE_STATE_DIR": root, "PATH": root, "CODEX_HOME": root}
            goal = {"goal": "Read a chart", "timeoutSeconds": 10 if interruption else 0.6}
            source = Path(root) / "plan"
            source.write_text(json.dumps(goal))
            with socket.socket(socket.AF_UNIX) as server, source.open("rb") as plan:
                server.bind(str(directory / "ipc.sock"))
                server.listen()
                server.settimeout(4)
                command = [str(CLI), "--session", session, "delegate-codex", "o1", "--stdin"]
                with subprocess.Popen(command, stdin=plan, env=env, stdout=subprocess.PIPE,
                                      stderr=subprocess.PIPE) as child:
                    try:
                        with server.accept()[0] as connection, connection.makefile("rb") as stream:
                            connection.settimeout(3)
                            request = json.loads(stream.readline())
                            self.assertEqual(request["op"], "batch-inspect")
                            if interruption:
                                child.send_signal(interruption)
                            time.sleep(0.12 if interruption else 0.7)
                            self.assertIsNone(child.poll())
                            reply = {"id": request["id"], "session": session, "ok": False,
                                     "error": {"code": "fixture_end"}}
                            connection.sendall(json.dumps(reply).encode() + b"\n")
                            output, error = child.communicate(timeout=4)
                        self.assertTrue(output, error)
                        expected = "task_cancelled" if interruption else "task_timeout"
                        self.assertEqual(json.loads(output)["stopReason"], expected)
                    finally:
                        if child.poll() is None:
                            child.kill()
                            child.wait()

    def test_start_local_rejects_an_existing_session_in_either_position(self):
        existing = ["--session", "s" + "a" * 32]
        for args in (existing + ["start-local"], ["start-local"] + existing):
            with self.subTest(args=args):
                result = subprocess.run([str(CLI), *args, "--device", "fixture", "--stdin"],
                                        input="{}", text=True, capture_output=True, timeout=10)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("without --session", result.stderr)
                self.assertEqual(result.stdout, "")

    def run_cli(self, args, outcome="completed", refresh=None, capture_ok=True, stdin=None, lose_action=False,
                attached=None, details=None, action_error=None, replies=None):
        with tempfile.TemporaryDirectory(prefix="as-cli-", dir="/private/tmp") as root:
            session = "s" + "a" * 32
            directory = Path(root) / session
            directory.mkdir(mode=0o700)
            requests, failures = [], []
            stop = threading.Event()
            with socket.socket(socket.AF_UNIX) as server:
                server.bind(str(directory / "ipc.sock"))
                server.listen()
                server.settimeout(0.1)

                def serve():
                    try:
                        while not stop.is_set():
                            try:
                                connection, _ = server.accept()
                            except socket.timeout:
                                continue
                            with connection, connection.makefile("rb") as stream:
                                request = json.loads(stream.readline())
                                requests.append(request)
                                if lose_action and request["op"] != "observe":
                                    continue
                                response = {"id": request["id"], "session": session}
                                if replies is not None:
                                    response.update(replies[len(requests) - 1])
                                elif request["op"] == "observe":
                                    response.update(ok=capture_ok, result={"text": "observation=o2 refs=current", "screenshot": "/fixture/o2.png"})
                                    if not capture_ok:
                                        response["error"] = {"code": "capture_failed"}
                                else:
                                    response.update(ok=outcome in ("completed", "prepared"), outcome=outcome, result=details if details is not None else {"inputFact": "preserved"})
                                    if action_error is not None:
                                        response["error"] = action_error
                                    if attached is not None:
                                        response["observation"] = attached
                                    if refresh is not None:
                                        response["requiresObservation"] = refresh
                                connection.sendall(json.dumps(response).encode() + b"\n")
                                # Keep the fixture socket open until the client consumes
                                # its response; immediate close can race Network.framework
                                # delivery for larger diagnostic replies on macOS.
                                connection.settimeout(2)
                                try:
                                    connection.recv(1)
                                except socket.timeout:
                                    pass
                    except Exception as error:
                        failures.append(error)

                thread = threading.Thread(target=serve, daemon=True)
                thread.start()
                try:
                    result = subprocess.run([str(CLI), "--session", session, *args],
                        env={**os.environ, "IPHONE_USE_STATE_DIR": root}, input=stdin,
                        stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=5)
                finally:
                    stop.set()
                    thread.join(timeout=2)
                self.assertFalse(thread.is_alive())
                self.assertEqual(failures, [])
            self.assertTrue(result.stdout, f"CLI returned no JSON: exit={result.returncode}, stderr={result.stderr!r}, requests={requests!r}")
            return result.returncode, json.loads(result.stdout), requests

    def test_inspect_output_routes_once_and_rejects_unsupported_hosts(self):
        args = ["inspect", "o1", "--output", "t1", "--byte-offset", "32768"]
        code, response, requests = self.run_cli(args, details={"outputID": "t1", "content": "文😀", "text": "annotated segment"})
        self.assertEqual(code, 0)
        self.assertEqual([r["op"] for r in requests], ["inspect"])
        self.assertEqual(requests[0]["output"], "t1")
        self.assertEqual(requests[0]["byteOffset"], 32768)
        self.assertEqual(response["result"]["content"], "文😀")
        code, response, requests = self.run_cli(args, details={"text": "old host ignored output"})
        self.assertNotEqual(code, 0)
        self.assertEqual(response["error"]["code"], "inspect_output_unsupported")
        self.assertEqual(len(requests), 1)

    def test_invalid_inspect_output_options_do_not_reach_host(self):
        for args in [
            ["inspect", "o1:e1", "--output", "t1"],
            ["inspect", "o1", "--byte-offset", "1"],
            ["inspect", "o1", "--output", "t1", "--query", "name"],
            ["inspect", "o1", "--output", "t1", "--offset", "2"],
            ["inspect", "o1", "--output", "../file"],
        ]:
            code, response, requests = self.run_cli(args)
            self.assertNotEqual(code, 0)
            self.assertEqual(response["error"]["code"], "invalid_output_read")
            self.assertEqual(requests, [])

    def test_native_evidence_preserves_exit_and_never_replays_on_copy_failure(self):
        with tempfile.TemporaryDirectory() as evidence:
            for outcome in ("completed", "unknown", "not_dispatched", "prepared"):
                code, response, requests = self.run_cli(
                    ["tap", "o1:e2", "--observe", "--agent-output", "--evidence-dir", evidence],
                    outcome=outcome, refresh=True)
                self.assertEqual(code, 0 if outcome in ("completed", "prepared") else 1)
                self.assertEqual([r["op"] for r in requests], ["tap", "observe"])
                self.assertEqual(response["action"]["outcome"], outcome)
                self.assertTrue(response["archiveErrors"])  # Fixture capture path is absent.
                saved = json.loads(Path(response["artifacts"]["receipt"]).read_text())
                self.assertEqual(saved["action"]["outcome"], outcome)
                self.assertEqual(saved["observation"], response["observation"])

    def test_native_evidence_on_observe_returns_json_and_preserves_one_capture(self):
        with tempfile.TemporaryDirectory() as evidence:
            code, response, requests = self.run_cli(["observe", "--evidence-dir", evidence])
            self.assertEqual(code, 0)
            self.assertEqual([r["op"] for r in requests], ["observe"])
            self.assertEqual(response["result"]["text"], "observation=o2 refs=current")
            self.assertTrue(Path(response["artifacts"]["receipt"]).is_file())

    def test_type_help_describes_direct_keyboard_and_optional_comparison(self):
        output = subprocess.check_output([str(CLI), "type", "--help"], text=True, timeout=5)
        help_text = " ".join(output.split())
        self.assertIn("Standard takes oN only and types at the current focus, even with partial or missing AX", help_text)
        self.assertIn("Use tap to change focus, or batch for a tap followed by typing", help_text)
        self.assertIn("Touch-paste uses oN without rectangles", help_text)
        self.assertIn("Runner requires a focused oN:eN", help_text)
        field = help_text.rpartition("--field-rect <field-rect>")[2].partition("--caret-rect")[0]
        self.assertIn("Optional visual comparison", field)
        self.assertIn("visible field rectangle", field)
        self.assertIn("Omit to send directly, including in landscape", field)
        press = subprocess.check_output([str(CLI), "press", "--help"], text=True, timeout=5)
        press_field = " ".join(press.split()).rpartition("--field-rect <field-rect>")[2].partition("--caret-rect")[0]
        self.assertIn("current system keyboard using oN only", " ".join(press.split()))
        self.assertEqual(press_field, field)
        for stale in ("Omit to protect the whole screen", "refs=inspect_only", "requires oN with --field-rect"):
            self.assertNotIn(stale, help_text)

    def test_standard_clear_uses_one_empty_replacement(self):
        for command in ("type", "clear"):
            output = subprocess.check_output([str(CLI), command, "--help"], text=True, timeout=5)
            help_text = " ".join(output.split())
            self.assertIn('--mode replace --text ""', help_text)
            self.assertIn("permission", help_text)
            self.assertIn("Runner", help_text)
        code, _, requests = self.run_cli(["type", "o1", "--mode", "replace", "--text", "", "--observe"])
        self.assertEqual(code, 0)
        self.assertEqual([r["op"] for r in requests], ["type", "observe"])
        self.assertEqual(requests[0]["mode"], "replace")
        self.assertEqual(requests[0]["text"], "")

    def test_batch_tap_then_type_uses_one_cli_call_and_keeps_independent_delivery_facts(self):
        def frame(ref):
            return {"observation": ref, "elements": [], "context": "display", "stable": True,
                    "screen": {"x": 0, "y": 0, "width": 390, "height": 844}}

        def sent(source, after, **facts):
            return {"ok": False, "outcome": "unknown", "error": {"code": "native_input_unacknowledged"},
                    "result": {"sourceObservationID": source, "afterObservationID": after,
                               "transportStatus": "sent", **facts},
                    "batchFrame": frame(after), "observation": {"ok": True, "result": {"observation": after}}}

        replies = [{"ok": True, "frame": frame("o1"), "result": {"observation": "o1"}},
                   sent("o1", "o2", contactReleaseQueued=True),
                   sent("o2", "o3", keyboardReleaseQueued=True, charactersQueued=1)]
        steps = [{"op": "tap", "x": 55, "y": 30}, {"op": "type", "text": "木", "mode": "replace"}]
        code, result, requests = self.run_cli(["batch", "o1", "--stdin", "--observe", "--agent-output"],
                                              stdin=json.dumps(steps).encode(), replies=replies)
        self.assertEqual(code, 0, result)
        self.assertEqual([(r["op"], r["reference"]) for r in requests],
                         [("batch-inspect", "o1"), ("tap", "o1"), ("type", "o2")])
        self.assertEqual((requests[1]["x"], requests[1]["y"]), (55, 30))
        self.assertEqual((requests[2]["text"], requests[2]["mode"]), ("木", "replace"))
        self.assertNotIn("x", requests[2])
        self.assertNotIn("target", requests[2])
        self.assertEqual(result["completed"], 2)
        self.assertTrue(result["steps"][0]["contactReleaseQueued"])
        self.assertTrue(result["steps"][1]["keyboardReleaseQueued"])
        self.assertEqual(result["observation"]["result"]["observation"], "o3")

    def test_explicit_runner_input_primitives_use_new_protocol_once_without_hidden_steps(self):
        for args in (["focus", "o1:e2"], ["clear", "o1:e2"],
                     ["type", "o1:e2", "--text", "once"],
                     ["press", "o1:e2", "--key", "select-all"],
                     ["press", "o1:e2", "--key", "end"]):
            code, _, requests = self.run_cli(args)
            self.assertEqual(code, 0)
            self.assertEqual(len(requests), 1)
            self.assertEqual(requests[0]["version"], 2)
            self.assertEqual(requests[0]["reference"], "o1:e2")
            if args[0] == "type":
                self.assertEqual(requests[0]["mode"], "insert")

    def test_explicit_input_lost_reply_never_replays_or_adds_hidden_steps(self):
        for args in (["focus", "o1:e2"], ["clear", "o1:e2"],
                     ["type", "o1:e2", "--text", "once"],
                     ["press", "o1:e2", "--key", "select-all"],
                     ["press", "o1:e2", "--key", "end"]):
            with self.subTest(args=args):
                code, response, requests = self.run_cli([*args, "--observe"], lose_action=True)
                self.assertNotEqual(code, 0)
                self.assertEqual(response["action"]["outcome"], "unknown")
                self.assertTrue(response["observation"]["ok"])
                self.assertEqual([r["op"] for r in requests], [args[0], "observe"])
                self.assertEqual(requests[0]["version"], 2)

    def test_explicit_verification_and_capture_failure_preserve_acknowledgement(self):
        for operation in ("focus", "clear"):
            for verification in ("unconfirmed", "unavailable"):
                with self.subTest(operation=operation, verification=verification):
                    facts = {"eventAttempted": True, "eventAcknowledged": True,
                             "verification": verification, "automaticReplayAllowed": False}
                    details = {"kind": operation, "inputAction": facts,
                               "execution": {"started": True, "inputCompleted": True, "completed": True},
                               "observationError": "post_action_capture_unavailable"}
                    code, response, requests = self.run_cli(
                        [operation, "o1:e2", "--observe", "--agent-output"],
                        details=details, capture_ok=False)
                    try:
                        self.assertNotEqual(code, 0)
                        self.assertEqual(response["action"]["outcome"], "completed")
                        self.assertEqual(response["action"]["result"], details)
                        self.assertFalse(response["observation"]["ok"])
                        self.assertFalse(response["agentSummary"]["automaticReplayAllowed"])
                        self.assertEqual([r["op"] for r in requests], [operation, "observe"])
                    finally:
                        shutil.rmtree(Path(response["receipt"]).parent)

    def test_touch_paste_is_explicit_staging_and_keeps_prepared_receipt(self):
        details = {"phase": "awaiting_touch_paste", "textInserted": False, "inputReportsSent": 0,
                   "pasteboard": {"transactionID": "touch-token", "restorePending": True}}
        attached = {"ok": True, "result": {"observation": "o2", "screenshot": "/fixture/o2.png"}}
        code, response, requests = self.run_cli(
            ["type", "o1", "--mode", "insert", "--method", "touch-paste", "--stdin", "--observe", "--agent-output"],
            outcome="prepared", attached=attached, details=details, stdin="中文\r\nEnglish".encode())
        try:
            self.assertEqual(code, 0)
            self.assertEqual(len(requests), 1)
            self.assertEqual(requests[0]["op"], "type-with-method")
            self.assertEqual(requests[0]["textMethod"], "touch-paste")
            self.assertEqual(requests[0]["text"], "中文\r\nEnglish")
            self.assertEqual(response["action"]["outcome"], "prepared")
            self.assertFalse(response["agentSummary"]["textInserted"])
            self.assertEqual(response["agentSummary"]["nextStep"], "inspect_then_touch_paste_and_verify_before_text_finish")
        finally:
            if "receipt" in response:
                shutil.rmtree(Path(response["receipt"]).parent)

    def test_agent_output_keeps_attached_observations_without_another_host_call(self):
        attached = {"ok": True, "phase": "pre_input_rejection", "result": {
            "observation": "o2", "refs": "current", "screenshot": "/fixture/o2.png"}}
        checks = [{"stage": "before_clipboard", "attempt": n, "inTime": True,
                   "screenGuard": {"accepted": True, "fieldPixelsMatch": True, "fieldTemporalMatch": False},
                   "mediaPhaseSamples": ["diagnostics"] * 100} for n in range(1, 7)]
        details = {"preInputChecks": checks, "pasteboard": {"restorePending": True, "transactionID": "t1"}}
        for args in [["type", "o1", "--mode", "replace", "--text", "中文", "--observe"],
                     ["text-prepare"], ["text-finish", "o1", "--transaction", "t1"]]:
            for outcome in ["completed", "not_dispatched", "unknown"]:
                with self.subTest(command=args[0], outcome=outcome):
                    code, response, requests = self.run_cli([*args, "--agent-output"],
                        outcome=outcome, refresh=True, attached=attached, details=details)
                    receipt = Path(response["receipt"])
                    try:
                        full = json.loads(receipt.read_text())
                        self.assertEqual(code, 0 if outcome == "completed" else 1)
                        self.assertEqual([r["op"] for r in requests], [args[0]])
                        self.assertNotIn("agentOutput", requests[0])
                        self.assertEqual(response["observation"], attached)
                        action = response.get("action", response)
                        original = full.get("action", full)
                        self.assertEqual(action["outcome"], outcome)
                        self.assertEqual(original["result"], details)
                        self.assertEqual(action["result"]["pasteboard"], details["pasteboard"])
                        self.assertNotIn("preInputChecks", action["result"])
                        self.assertEqual(response["agentSummary"]["nextStep"], "inspect_attached_observation")
                        self.assertEqual(receipt.stat().st_mode & 0o777, 0o600)
                    finally:
                        shutil.rmtree(receipt.parent)

    def test_dynamic_tap_summary_and_raw_receipt_keep_distinct_formats(self):
        guard = {"accepted": True, "algorithm": "bounded-overlay-contrast-v1",
                 "validationScope": "explicit_target_and_anchor", "dynamicMatches": [True, True],
                 "screenChange": 0.265625, "maxScreenChange": 0.01, "regionChanges": []}
        attached = {"ok": True, "result": {"observation": "o2", "screenshot": "/fixture/o2.png"}}
        code, response, requests = self.run_cli(
            ["tap", "o1", "--x", "337", "--y", "793", "--dynamic-target", "321,778,31,31",
             "--dynamic-anchor", "58,656,84,26", "--observe", "--agent-output"],
            attached=attached, details={"screenGuard": guard})
        receipt = Path(response["receipt"])
        try:
            self.assertEqual(code, 0)
            self.assertEqual(len(requests), 1)
            self.assertEqual(response["action"]["outcome"], "completed")
            self.assertEqual(response["observation"], attached)
            self.assertEqual(response["agentSummary"]["comparison"]["mismatches"], [])
            self.assertEqual(response["agentSummary"]["comparison"]["dynamicMatches"], [True, True])
            raw = json.loads(receipt.read_text())
            self.assertNotIn("agentSummary", raw)
            self.assertEqual(raw["action"]["result"]["screenGuard"], guard)
        finally:
            shutil.rmtree(receipt.parent)

    def test_dynamic_baseline_failure_preserves_diagnostics_without_an_extra_action(self):
        for component in ("target", "anchor"):
            diagnostic = {"stage": "baseline_preparation", "component": component,
                          "reason": "insufficient_shape_features", "coordinateSpace": "screen_points",
                          "rect": {"x": 12, "y": 100, "width": 32, "height": 32}}
            attached = {"ok": True, "result": {"observation": "o2", "screenshot": "/fixture/o2.png"}}
            code, response, requests = self.run_cli(
                ["tap", "o1", "--x", "28", "--y", "116", "--dynamic-target", "12,100,32,32",
                 "--dynamic-anchor", "80,700,100,30", "--observe", "--agent-output"],
                outcome="not_dispatched", attached=attached,
                details={"screenGuardPreparation": diagnostic}, action_error={"code": f"dynamic_{component}_unusable"})
            receipt = Path(response["receipt"])
            try:
                self.assertNotEqual(code, 0)
                self.assertEqual(len(requests), 1)
                self.assertEqual(response["action"]["outcome"], "not_dispatched")
                self.assertEqual(response["observation"], attached)
                self.assertEqual(response["agentSummary"]["screenGuardPreparation"], diagnostic)
                self.assertNotIn("comparison", response["agentSummary"])
                self.assertIn("recoveryHint", response["agentSummary"])
                raw = json.loads(receipt.read_text())
                self.assertEqual(raw["action"]["result"]["screenGuardPreparation"], diagnostic)
                self.assertNotIn("agentSummary", raw)
            finally:
                shutil.rmtree(receipt.parent)

    def test_default_output_retains_all_diagnostics(self):
        details = {"preInputChecks": [{"mediaPhaseSamples": ["unchanged"]}]}
        code, response, requests = self.run_cli(["text-prepare"], details=details)
        self.assertEqual(code, 0)
        self.assertEqual(response["result"], details)
        self.assertNotIn("agentSummary", response)
        self.assertNotIn("receipt", response)
        self.assertEqual(len(requests), 1)

    def test_coordinate_video_exclusion_is_per_action_and_preserves_observation_flow(self):
        args = ["swipe", "o1", "--from-x", "315", "--from-y", "685", "--to-x", "315", "--to-y", "280",
                "--ignore-rect", "60,150,180,200", "--observe"]
        code, response, requests = self.run_cli(args, outcome="unknown", refresh=True)
        self.assertNotEqual(code, 0)
        self.assertEqual([r["op"] for r in requests], ["swipe", "observe"])
        self.assertEqual(requests[0]["ignoreRect"], "60,150,180,200")
        self.assertNotIn("maxScreenChange", requests[0])  # The host selects its backend default.
        self.assertNotIn("maxRegionChange", requests[0])
        self.assertNotIn("ignoreRect", requests[1])

    def test_default_swipe_keeps_the_default_distinct_from_an_explicit_strict_guard(self):
        args = ["swipe", "o1", "--from-x", "180", "--from-y", "600", "--to-x", "180", "--to-y", "200"]
        for extra in ([], ["--max-region-change", "0"], ["--velocity", "500"], ["--protect", "o1:e2"]):
            with self.subTest(extra=extra):
                code, _, requests = self.run_cli(args + extra)
                self.assertEqual(code, 0)
                self.assertEqual([request["op"] for request in requests], ["swipe"])
                if "--max-region-change" in extra:
                    self.assertEqual(requests[0]["maxRegionChange"], 0)
                else:
                    self.assertNotIn("maxRegionChange", requests[0])
                self.assertNotIn("maxScreenChange", requests[0])
                if "--velocity" in extra:
                    self.assertEqual(requests[0]["velocity"], 500)
                if "--protect" in extra:
                    self.assertEqual(requests[0]["protect"], ["o1:e2"])

    def test_app_lifecycle_commands_preserve_unknown_without_replay(self):
        for command in ["terminate", "relaunch"]:
            args = [command, "com.example.fixture", "--observe"]
            code, response, requests = self.run_cli(args)
            self.assertEqual(code, 0)
            self.assertEqual(requests[0]["bundleId"], "com.example.fixture")
            self.assertEqual([r["op"] for r in requests], [command, "observe"])
            code, response, requests = self.run_cli(args, lose_action=True)
            self.assertNotEqual(code, 0)
            self.assertEqual(response["action"]["outcome"], "unknown")
            self.assertEqual([r["op"] for r in requests], [command, "observe"])

    def test_recording_commands_do_not_replay_after_lost_reply(self):
        for args, operation in [(["record-start", "--duration", "5"], "record-start"),
                                (["record-stop", "00000000-0000-0000-0000-000000000001"], "record-stop")]:
            code, response, requests = self.run_cli(args)
            self.assertEqual(code, 0)
            self.assertEqual([r["op"] for r in requests], [operation])
            code, response, requests = self.run_cli(args, lose_action=True)
            self.assertNotEqual(code, 0)
            self.assertEqual(response["outcome"], "unknown")
            self.assertEqual([r["op"] for r in requests], [operation])

    def test_all_five_commands_use_existing_host_requests(self):
        for args in [["open", "com.example.fixture"], ["tap", "o1:e11"],
                     ["swipe", "o1:e11", "--direction", "up"],
                     ["type", "o1:e8", "--mode", "replace", "--text", "O'Brien 中文"],
                     ["press", "o1:e8", "--key", "return"]]:
            with self.subTest(command=args[0]):
                code, response, requests = self.run_cli([*args, "--observe"])
                self.assertEqual(code, 0, response)
                self.assertTrue(response["ok"])
                self.assertEqual(response["action"]["result"]["inputFact"], "preserved")
                self.assertEqual(response["observation"]["result"]["screenshot"], "/fixture/o2.png")
                self.assertEqual([request["op"] for request in requests], [args[0], "observe"])
                self.assertNotEqual(requests[0]["id"], requests[1]["id"])
                self.assertTrue(all(request["version"] == (1 if request["op"] in ("observe", "open") else 2) and "observe" not in request for request in requests))

    def test_native_home_and_long_press_never_replay_lost_input(self):
        for args in [["home", "o1"], ["long-press", "o1", "--x", "100", "--y", "200", "--duration", "1.2"]]:
            with self.subTest(command=args[0]):
                code, response, requests = self.run_cli([*args, "--observe"], lose_action=True)
                self.assertEqual(code, 1)
                self.assertEqual(response["action"]["outcome"], "unknown")
                self.assertEqual([r["op"] for r in requests], [args[0], "observe"])
                self.assertEqual(requests[0]["reference"], "o1")
                if args[0] == "long-press":
                    self.assertEqual(requests[0]["duration"], 1.2)
                    self.assertEqual((requests[0]["x"], requests[0]["y"]), (100, 200))

    def test_native_double_tap_lost_reply_is_not_two_cli_taps(self):
        code, response, requests = self.run_cli(
            ["double-tap", "o1", "--x", "100", "--y", "200", "--observe"], lose_action=True)
        self.assertEqual(code, 1)
        self.assertEqual(response["action"]["outcome"], "unknown")
        self.assertEqual([r["op"] for r in requests], ["double-tap", "observe"])
        self.assertEqual((requests[0]["x"], requests[0]["y"]), (100, 200))

    def test_native_pinch_lost_reply_preserves_geometry_without_replay(self):
        code, response, requests = self.run_cli(
            ["pinch", "o1", "--x", "195", "--y", "300", "--from-distance", "80",
             "--to-distance", "200", "--duration", "0.5", "--observe"], lose_action=True)
        self.assertEqual(code, 1)
        self.assertEqual(response["action"]["outcome"], "unknown")
        self.assertEqual([r["op"] for r in requests], ["pinch", "observe"])
        self.assertEqual([requests[0][key] for key in ["x", "y", "fromDistance", "toDistance", "duration"]],
                         [195, 300, 80, 200, 0.5])

    def test_without_flag_preserves_original_response(self):
        code, response, requests = self.run_cli(["tap", "o1:e11"])
        self.assertEqual(code, 0, response)
        self.assertEqual(response["outcome"], "completed")
        self.assertNotIn("action", response)
        self.assertEqual(len(requests), 1)

    def test_native_text_method_and_explicit_finish_are_forwarded_once(self):
        code, response, requests = self.run_cli(["type", "o1", "--mode", "insert", "--method", "paste", "--text", "A" * 100])
        self.assertEqual(code, 0, response)
        self.assertEqual(len(requests), 1)
        self.assertEqual(requests[0]["textMethod"], "paste")
        self.assertEqual(requests[0]["op"], "type-with-method")
        self.assertEqual(requests[0]["text"], "A" * 100)
        token = "2F1DC2FE-B72E-4F93-B2BD-54DB23D694DD"
        code, response, requests = self.run_cli(["text-finish", "o2", "--transaction", token], lose_action=True)
        self.assertEqual(code, 1, response)
        self.assertEqual(response["outcome"], "unknown")
        self.assertEqual(len(requests), 1)
        self.assertEqual(requests[0]["op"], "text-finish")
        self.assertEqual(requests[0]["transaction"], token)
        self.assertEqual(requests[0]["reference"], "o2")

    def test_native_editing_modes_are_forwarded_once_without_replay(self):
        for mode, text in [("replace", "替换🙂"), ("append", "追加"), ("replace", "")]:
            with self.subTest(mode=mode, text=text):
                code, response, requests = self.run_cli(
                    ["type", "o1", "--mode", mode, "--method", "paste", "--text", text], lose_action=True)
                self.assertEqual(code, 1, response)
                self.assertEqual(response["outcome"], "unknown")
                self.assertEqual(len(requests), 1)
                self.assertEqual(requests[0]["op"], "type-with-method")
                self.assertEqual(requests[0]["mode"], mode)
                self.assertEqual(requests[0]["text"], text)

    def test_scoped_preparation_uses_fail_closed_operation(self):
        code, response, requests = self.run_cli(["text-prepare", "--field-rect", "18,209,354,160", "--ignore-rect", "18,89,177,60"])
        self.assertEqual(code, 0, response)
        self.assertEqual(len(requests), 1)
        self.assertEqual(requests[0]["op"], "text-prepare-scoped")
        self.assertEqual(requests[0]["fieldRect"], "18,209,354,160")
        self.assertEqual(requests[0]["ignoreRect"], "18,89,177,60")
        code, response, requests = self.run_cli(["text-prepare", "--field-rect", "18,209,354,160"], lose_action=True)
        self.assertEqual(code, 1, response)
        self.assertEqual(response["outcome"], "unknown")
        self.assertEqual(len(requests), 1)

    def test_rsd_preparation_is_a_distinct_operation_and_never_replayed(self):
        code, response, requests = self.run_cli(
            ["text-prepare", "--rsd-keyboard", "--field-rect", "18,209,354,160"], lose_action=True)
        self.assertEqual(code, 1, response)
        self.assertEqual(response["outcome"], "unknown")
        self.assertEqual([request["op"] for request in requests], ["text-prepare-rsd"])
        self.assertEqual(requests[0]["fieldRect"], "18,209,354,160")

    def test_native_preparation_and_return_field_are_forwarded_once(self):
        code, response, requests = self.run_cli(["text-prepare"])
        self.assertEqual(code, 0, response)
        self.assertEqual([request["op"] for request in requests], ["text-prepare"])
        self.assertNotIn("reference", requests[0])
        code, response, requests = self.run_cli(["text-prepare"], lose_action=True)
        self.assertEqual(code, 1, response)
        self.assertEqual(response["outcome"], "unknown")
        self.assertEqual(len(requests), 1)
        code, response, requests = self.run_cli(
            ["press", "o2", "--key", "return", "--field-rect", "18,146,354,48"], lose_action=True)
        self.assertEqual(code, 1, response)
        self.assertEqual(response["outcome"], "unknown")
        self.assertEqual(len(requests), 1)
        self.assertEqual(requests[0]["key"], "return")
        self.assertEqual(requests[0]["fieldRect"], "18,146,354,48")

    def test_native_editing_keys_are_forwarded_once_after_lost_reply(self):
        for key in ["backspace", "left", "right", "up", "down", "tab", "shift-tab", "escape"]:
            with self.subTest(key=key):
                code, response, requests = self.run_cli(
                    ["press", "o2", "--key", key, "--field-rect", "60,78,724,82"], lose_action=True)
                self.assertEqual(code, 1, response)
                self.assertEqual(response["outcome"], "unknown")
                self.assertEqual(len(requests), 1)
                self.assertEqual(requests[0]["key"], key)
                self.assertEqual(requests[0]["fieldRect"], "60,78,724,82")

    def test_runner_editing_keys_keep_element_reference_without_replay(self):
        for key in ["backspace", "left", "right", "up", "down", "tab", "shift-tab"]:
            with self.subTest(key=key):
                code, response, requests = self.run_cli(
                    ["press", "o2:e8", "--key", key], lose_action=True)
                self.assertEqual(code, 1, response)
                self.assertEqual(response["outcome"], "unknown")
                self.assertEqual(len(requests), 1)
                self.assertEqual(requests[0]["key"], key)
                self.assertEqual(requests[0]["reference"], "o2:e8")
                self.assertNotIn("fieldRect", requests[0])

    def test_explicit_caret_uses_versioned_wire_operations_without_replay(self):
        for command, flags, operation in [("type", ["--mode", "insert", "--text", "中文", "--method", "paste"], "type-with-caret"),
                                          ("press", ["--key", "left"], "press-with-caret")]:
            with self.subTest(command=command):
                _, _, requests = self.run_cli([command, "o2", *flags, "--field-rect", "18,139,354,160",
                                              "--caret-rect", "49,149,4,22"], outcome="not_dispatched")
                self.assertEqual(len(requests), 1)
                self.assertEqual(requests[0]["op"], operation)
                self.assertEqual(requests[0]["reference"], "o2")
                self.assertEqual(requests[0]["caretRect"], "49,149,4,22")
                if command == "type":
                    self.assertEqual(requests[0]["textMethod"], "paste")

    def test_unknown_and_observation_failure_exit_nonzero_without_replay(self):
        for outcome, capture_ok in [("unknown", True), ("completed", False), ("unknown", False)]:
            with self.subTest(outcome=outcome, capture_ok=capture_ok):
                code, response, requests = self.run_cli(["tap", "o1:e11", "--observe"], outcome=outcome, capture_ok=capture_ok)
                self.assertEqual(code, 1)
                self.assertFalse(response["ok"])
                self.assertEqual(response["action"]["outcome"], outcome)
                self.assertEqual(response["observation"]["ok"], capture_ok)
                self.assertEqual([request["op"] for request in requests], ["tap", "observe"])

    def test_rejection_refresh_is_optional_for_older_hosts(self):
        for refresh in [None, False, True]:
            with self.subTest(refresh=refresh):
                code, response, requests = self.run_cli(["tap", "o1:e11", "--observe"], outcome="not_dispatched", refresh=refresh)
                self.assertEqual(code, 1)
                self.assertEqual(len(requests), 2 if refresh else 1)
                if not refresh:
                    self.assertEqual(response["observation"], {"skipped": "not_dispatched"})

    def test_lost_action_response_observes_without_replaying(self):
        code, response, requests = self.run_cli(["tap", "o1:e11", "--observe"], lose_action=True)
        self.assertEqual(code, 1)
        self.assertEqual(response["action"]["outcome"], "unknown")
        self.assertTrue(response["observation"]["ok"])
        self.assertEqual([request["op"] for request in requests], ["tap", "observe"])

    def test_invalid_stdin_fails_before_any_host_request(self):
        code, response, requests = self.run_cli(["type", "o1:e8", "--mode", "replace", "--stdin", "--observe"], stdin=b"\xff")
        self.assertEqual(code, 1)
        self.assertEqual(response["action"]["outcome"], "not_dispatched")
        self.assertEqual(response["observation"], {"skipped": "not_dispatched"})
        self.assertEqual(requests, [])


if __name__ == "__main__":
    unittest.main()
