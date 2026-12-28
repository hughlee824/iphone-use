"""Exercise the screenshot worker with simulated device I/O and real JSON commands."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
import uuid

ROOT = Path(__file__).resolve().parents[2]


@unittest.skipUnless(sys.platform == "darwin", "native Foundation worker")
class InputStateWorkerTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        temporary = tempfile.TemporaryDirectory(prefix="iphone-use-state-worker-")
        cls.addClassCleanup(temporary.cleanup)
        cls.worker = Path(temporary.name) / "worker"
        src = ROOT / "Sources/AppleNativeBridge"
        subprocess.run([
            "xcrun", "clang", "-fobjc-arc", "-Ddlopen=TestDlopen", "-Ddlsym=TestDlsym",
            "-framework", "Foundation", "-I" + str(src / "include"), "-I" + str(src / "Observation"),
            "-I" + str(src / "Transport"), str(src / "Transport/DeviceLockdown.m"),
            str(src / "Observation/InputStateReader.m"), str(src / "Observation/ObservationWorker.m"),
            str(src / "AXP/AXPReader.m"), str(src / "AXP/AXPCollection.m"), str(src / "AXP/AXPushCache.m"),
            str(src / "AXP/AXPArchive.m"), str(src / "AXP/AXPReceiveQueue.m"),
            str(src / "Observation/AXObservationService.m"),
            str(src / "Observation/ScreenshotObservationService.m"),
            str(ROOT / "Tests/NativeTransport/InputStateWorkerTests.m"), "-o", str(cls.worker),
        ], check=True, text=True)

    def invoke(self, mode, *operations, success=True):
        generation = str(uuid.uuid4())
        commands = [dict({"id": str(uuid.uuid4()), "generation": generation},
                         **({"op": op} if isinstance(op, str) else op)) for op in operations]
        run = subprocess.run([self.worker, mode, generation], text=True, capture_output=True,
                             input="".join(json.dumps(c) + "\n" for c in commands), timeout=5)
        self.assertEqual(run.returncode, 0 if success else 1, run)
        events = list(map(json.loads, run.stdout.splitlines()))
        self.assertEqual([e["event"] for e in events], ["ready"] + ["result"] * (len(events) - 2) + ["closed"])
        self.assertTrue(all(e["generation"] == generation for e in events))
        for event, command in zip(events[1:-1], commands):
            self.assertEqual(event["id"], command["id"])
        return events[0], [e["value"] for e in events[1:-1]], events[-1], tuple(map(int, run.stderr.split()))

    def test_home_ax_handshake_defers_subscription_until_capture(self):
        ordinary = self.invoke("ax", "close")[2]["cleanup"]
        self.assertIs(ordinary["subscriptionStopAcknowledged"], True)
        idle = self.invoke("ax-handshake", "close")[2]["cleanup"]
        self.assertNotIn("subscriptionStopAcknowledged", idle)
        self.assertIs(idle["connectionClosed"], True)
        self.assertIs(idle["tunnelClosed"], True)
        # The stub checks subscription at the first display read, then raises.
        reading = self.invoke("ax-handshake", "capture", success=False)[2]
        self.assertEqual(reading["axFailure"]["stage"], "ax.display_before")
        self.assertIs(reading["cleanup"]["subscriptionStopAcknowledged"], True)

    def test_failed_prewarm_reports_only_resources_that_needed_cleanup(self):
        for kind in ("ax", "screenshot"):
            for mode, released in [("no-usb", True), ("discovery-lost", False),
                                   ("no-service", True), ("no-service,tunnel-lost", False)]:
                with self.subTest(kind=kind, mode=mode):
                    run = subprocess.run([self.worker, kind + "," + mode, str(uuid.uuid4())],
                                         text=True, capture_output=True, input="", timeout=5)
                    self.assertEqual(run.returncode, 1, run)
                    event = json.loads(run.stdout)
                    self.assertEqual(event["event"], "closed")
                    facts = event["cleanup"]
                    self.assertIs(facts["connectionClosed"], True)
                    self.assertIs(facts["tunnelClosed"], released)
                    self.assertNotIn("screenshotTransportClosed", facts)
                    self.assertNotIn("subscriptionStopAcknowledged", facts)

    def test_failed_prewarm_after_dtx_handoff_requires_disconnect(self):
        for mode, released in [("no-info", True), ("no-info,transport-lost", False)]:
            with self.subTest(mode=mode):
                run = subprocess.run([self.worker, mode, str(uuid.uuid4())],
                                     text=True, capture_output=True, input="", timeout=5)
                self.assertEqual(run.returncode, 1, run)
                facts = json.loads(run.stdout)["cleanup"]
                self.assertIs(facts["connectionClosed"], released)
                self.assertIs(facts["screenshotTransportClosed"], released)
                self.assertIs(facts["tunnelClosed"], True)

    def test_fresh_reads_share_connection_and_do_not_consume_screenshots(self):
        ready, values, closed, counts = self.invoke("normal", "inputState", "capture", "inputState", "close")
        self.assertIs(ready["inputStateAvailable"], True)
        first, capture, last = values
        self.assertIs(first["passcodeRequired"], False)
        self.assertIs(last["passcodeRequired"], True)
        self.assertEqual(first["lockdownGeneration"], last["lockdownGeneration"])
        self.assertTrue(uuid.UUID(first["lockdownGeneration"]))
        for sequence, sample in enumerate((first, last), 1):
            self.assertEqual(set(sample), {"deviceID", "display", "passcodeRequired", "lockdownGeneration",
                                           "lockReadSequence"})
            self.assertIs(type(sample["lockReadSequence"]), int)
            self.assertEqual(sample["lockReadSequence"], sequence)
        self.assertIn("png", capture)
        self.assertEqual(counts, (2, 1, 1))
        self.assertIs(closed["cleanup"]["lockdownClosed"], True)

    def test_optional_session_unavailable_still_allows_normal_capture(self):
        for mode, expected in [("wireless", (0, 0, 0)), ("unpaired", (0, 0, 1)),
                               ("start-failed", (0, 0, 1)), ("missing-symbol", (0, 1, 1))]:
            with self.subTest(mode=mode):
                ready, values, closed, counts = self.invoke(mode, "capture", "close")
                self.assertIs(ready["inputStateAvailable"], False)
                self.assertIn("png", values[0])
                self.assertIs(closed["cleanup"]["connectionClosed"], True)
                self.assertEqual(counts, expected)
                self.assertEqual(self.invoke(mode, "inputState", success=False)[1], [])

    def test_cleanup_cannot_hide_failed_disconnect_or_missing_transport_ack(self):
        ready, values, closed, counts = self.invoke("start-failed,disconnect-failed", "capture", success=False)
        self.assertIs(ready["inputStateAvailable"], False)
        self.assertIn("png", values[0])
        self.assertEqual(counts, (0, 0, 1))
        facts = closed["cleanup"]
        self.assertIs(facts["lockdownSessionStarted"], False)
        self.assertNotIn("lockdownSessionStopped", facts)
        self.assertIs(facts["lockdownDisconnected"], False)
        self.assertIs(facts["connectionClosed"], False)
        _, _, closed, _ = self.invoke("transport-lost", "close")
        self.assertIs(closed["cleanup"]["lockdownClosed"], True)
        self.assertIs(closed["cleanup"]["screenshotTransportClosed"], False)
        self.assertIs(closed["cleanup"]["connectionClosed"], False)

    def test_rejects_malformed_commands_and_state_reads_on_ax(self):
        for mode, op in [("ax", "inputState"), ("normal", {"op": "inputState", "focusPoint": {"x": 1, "y": 2}}),
                         ("normal", {"op": "inputState", "screenshotStartDeadline": 1}),
                         ("normal", {"op": "inputState", "generation": str(uuid.uuid4())})]:
            with self.subTest(mode=mode, op=op):
                _, values, _, counts = self.invoke(mode, op, success=False)
                self.assertEqual(values, [])
                self.assertEqual(counts[0], 0)

    def test_tap_point_only_accepts_an_explicit_point_on_ax(self):
        point = {"x": 12.5, "y": 34}
        valid = {"op": "tapPoint", "point": point}
        # This fake AX transport stops at display_before on an accepted request.
        self.assertEqual(self.invoke("ax", valid, success=False)[2]["axFailure"]["stage"], "ax.display_before")
        for command in ({"op": "tapPoint"}, dict(valid, point={"x": True, "y": 34}),
                        dict(valid, focusFrame=True), dict(valid, focusPoint=point),
                        dict(valid, screenshotStartDeadline=1)):
            with self.subTest(command=command):
                rejected = self.invoke("ax", command, success=False)[2]
                self.assertEqual(rejected["axFailure"]["stage"], "ax.capture")
        self.assertEqual(self.invoke("normal", valid, success=False)[1], [])

    def test_invalid_lock_state_never_falls_back_after_ready(self):
        for mode in ("numeric", "unavailable", "read-error"):
            with self.subTest(mode=mode):
                ready, values, closed, counts = self.invoke(mode, "inputState", "capture", success=False)
                self.assertIs(ready["inputStateAvailable"], True)
                self.assertEqual(values, [])
                self.assertEqual(closed["error"], "Invalid USB lock state")
                self.assertEqual(counts, (1, 1, 1))

    def test_cleanup_preserves_original_error_and_reports_each_outcome(self):
        for threw in (False, True):
            for stop in (False, True):
                for disconnect in (False, True):
                    mode = ",".join(k for k, v in [("read-throws", threw), ("stop-failed", not stop),
                                                   ("disconnect-failed", not disconnect)] if v)
                    with self.subTest(mode=mode):
                        _, _, closed, counts = self.invoke(mode, "inputState", success=not threw and stop and disconnect)
                        self.assertEqual(counts, (0 if threw else 1, 1, 1))
                        facts = closed["cleanup"]
                        self.assertIs(facts["lockdownSessionStopped"], stop)
                        self.assertIs(facts["lockdownDisconnected"], disconnect)
                        self.assertIs(facts["lockdownClosed"], stop and disconnect)
                        self.assertIs(facts["screenshotTransportClosed"], True)
                        self.assertIs(facts["connectionClosed"], stop and disconnect)
                        if threw:
                            self.assertEqual(closed["error"], "Original display failure")
                            self.assertEqual(closed["errorKind"], "connection")
