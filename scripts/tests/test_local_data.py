"""Exercise local-data only in disposable repositories with synthetic evidence."""
import importlib.util
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile


class LocalDataTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.script = self.root / "scripts/local-data.py"
        self.script.parent.mkdir()
        shutil.copyfile(Path(__file__).resolve().parents[1] / "local-data.py", self.script)
        spec = importlib.util.spec_from_file_location("local_data", self.script)
        self.tool = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.tool)
        self.local = self.root / ".local"
        self.run_dir = self.local / "experiments/test"
        self.archive = self.local / "archives/test.zip"

    def cli(self, *args, code=0):
        result = subprocess.run([sys.executable, "-B", self.script, *args], cwd=self.root,
                                capture_output=True, text=True)
        self.assertEqual(result.returncode, code, result.stdout + result.stderr)
        return result.stdout + result.stderr

    def state(self):
        return self.tool.load(self.run_dir)["state"]

    def start(self):
        self.cli("start", "test")
        self.raw = self.run_dir / "evidence/sample.raw"
        self.raw.write_bytes(b"a" * 1024)
        self.temp = self.run_dir / "tmp/rebuild"
        self.temp.write_bytes(b"cache")

    def test_status_and_preview_are_read_only_and_warn_about_space(self):
        self.cli("status")
        self.cli("cleanup", "--dry-run")
        self.assertFalse(self.local.exists())
        self.local.mkdir()
        legacy = self.local / "legacy"
        legacy.mkdir()
        (legacy / "untouched").write_text("old")
        with patch.object(self.tool, "open_local_files", return_value=False), \
                patch.object(self.tool.subprocess, "check_output", return_value="100000000\t.\n"), \
                patch("builtins.print") as output:
            self.tool.status()
            output.assert_called_with("Review space budget before another large run")
        self.cli("cleanup", "--apply", code=2)
        self.cli("start", "--expected-gb", "nan", "test", code=1)
        self.cli("start", "../legacy", code=1)
        self.assertEqual((legacy / "untouched").read_text(), "old")
        self.assertFalse(self.run_dir.exists())

    def test_round_trip_deduplicates_content_retains_results_and_preserves_archive(self):
        self.start()
        self.cli("start", "test", code=1)
        (self.raw.parent / "nested").mkdir()
        (self.raw.parent / "empty").mkdir()
        other = self.raw.parent / "nested/同一帧.png"
        other.write_bytes(self.raw.read_bytes())
        report = self.run_dir / "report.md"
        report.write_text("summary")
        self.cli("finish", "test")
        self.assertEqual(self.state(), "archived")
        self.assertFalse(self.raw.exists())
        self.assertFalse(self.temp.exists())
        self.assertEqual(report.read_text(), "summary")
        original = self.archive.read_bytes()
        with zipfile.ZipFile(self.archive) as z:
            self.assertEqual(len(z.namelist()), 2)
        self.cli("verify")
        self.raw.write_bytes(b"new")
        self.cli("restore", "test", code=1)
        self.assertEqual(self.raw.read_bytes(), b"new")
        self.raw.unlink()
        self.cli("restore", "test")
        self.assertEqual(self.state(), "restored")
        self.assertEqual(self.raw.read_bytes(), b"a" * 1024)
        self.assertEqual(other.read_bytes(), self.raw.read_bytes())
        self.assertTrue((self.raw.parent / "empty").is_dir())
        other.write_bytes(b"changed")
        self.cli("archive", "test", code=1)
        self.assertEqual(other.read_bytes(), b"changed")
        other.write_bytes(self.raw.read_bytes())
        self.cli("archive", "test")
        self.assertEqual(self.archive.read_bytes(), original)
        self.assertFalse(other.exists())

    def test_other_running_and_unknown_runs_block_maintenance(self):
        self.start()
        self.cli("start", "other")
        self.cli("finish", "test")
        self.assertEqual(self.state(), "finished")
        self.cli("archive", "test", code=1)
        self.cli("cleanup", "--apply", "test", code=1)
        self.assertIn("Skipping disk scan", self.cli("status"))
        (self.run_dir.parent / "other/manifest.json").write_text("invalid")
        self.cli("archive", "test", code=1)
        self.assertTrue(self.raw.exists() and self.temp.exists())

    def test_run_passes_workspace_and_does_not_retry_a_failed_command(self):
        program = ("import os, pathlib, sys\n"
                   "root = pathlib.Path(os.environ['EXPERIMENT_DIR'])\n"
                   "with (root / 'evidence/receipt').open('a') as f: f.write('once')\n"
                   "sys.exit(int(sys.argv[1]))")
        self.cli("run", "test", "--", sys.executable, "-c", program, "7", code=7)
        self.assertEqual(self.state(), "running")
        self.cli("archive", "test", code=1)
        self.assertEqual((self.run_dir / "evidence/receipt").read_text(), "once")
        self.cli("finish", "--defer", "test")
        self.cli("run", "good", "--", sys.executable, "-c", program, "0")
        self.assertTrue((self.archive.parent / "good.zip").exists())
        self.assertFalse(self.archive.exists())

    def test_lock_prevents_external_finish(self):
        self.start()
        with self.tool.lock(self.run_dir):
            self.cli("finish", "test", code=1)
        self.assertEqual(self.state(), "running")
        self.assertTrue(self.raw.exists())

    @unittest.skipUnless(sys.platform == "darwin", "host open-file guard")
    def test_open_legacy_writer_defers_automatic_archival(self):
        self.start()
        with (self.local / "legacy.log").open("w"):
            self.cli("finish", "test")
            self.assertEqual(self.state(), "finished")
            self.cli("archive", "test", code=1)
        self.assertTrue(self.raw.exists() and self.temp.exists())

    def test_cleanup_is_explicit_and_corruption_blocks_cleanup_and_restore(self):
        self.start()
        target = self.run_dir / "results/retained"
        target.write_bytes(b"keep")
        (self.temp.parent / "build-link").symlink_to(target.parent)
        self.cli("finish", "test")
        self.assertEqual(target.read_bytes(), b"keep")
        self.assertFalse((self.temp.parent / "build-link").is_symlink())
        self.temp.write_bytes(b"cache")
        self.assertIn("5 bytes", self.cli("cleanup", "--dry-run"))
        self.assertTrue(self.temp.exists())
        self.cli("cleanup", "--apply", "test")
        self.assertFalse(self.temp.exists())
        self.temp.write_bytes(b"again")
        self.archive.write_bytes(b"broken")
        self.cli("verify", "test", code=1)
        self.cli("cleanup", "--apply", "test", code=1)
        self.cli("restore", "test", code=1)
        self.assertTrue(self.temp.exists())
        self.assertFalse(self.raw.exists())

    def interrupt_manifest_save(self):
        self.start()
        self.cli("finish", "--defer", "test")
        with patch.object(self.tool, "save", side_effect=OSError("manifest write failed")):
            with self.assertRaisesRegex(OSError, "manifest write failed"):
                self.tool.archive(self.run_dir, self.tool.load(self.run_dir))
        data = self.tool.load(self.run_dir)
        self.assertEqual(data["state"], "finished")
        self.assertNotIn("sha256", data)
        self.assertTrue(self.archive.is_file() and self.raw.exists() and self.temp.exists())

    def test_archive_resumes_after_publication_without_replacing_zip(self):
        self.interrupt_manifest_save()
        original = self.archive.stat()
        checksum = self.tool.digest(self.archive)
        self.cli("archive", "test")
        self.assertEqual(self.archive.stat().st_ino, original.st_ino)
        self.assertEqual(self.tool.digest(self.archive), checksum)
        data = self.tool.load(self.run_dir)
        self.assertEqual(data["state"], "archived")
        self.assertEqual(data["sha256"], checksum)
        self.assertEqual(data["source_bytes"], 1024)
        self.assertEqual(data["archive_bytes"], original.st_size)
        self.assertFalse(self.raw.exists() or self.temp.exists())
        self.cli("verify", "test")
        self.cli("restore", "test")
        self.assertEqual(self.raw.read_bytes(), b"a" * 1024)

    def test_archive_retries_directory_sync_before_saving_manifest(self):
        self.start()
        self.cli("finish", "--defer", "test")
        for attempt in ("publish", "recover"):
            with self.subTest(attempt=attempt), patch.object(
                    self.tool, "sync_directory", side_effect=OSError("sync failed")) as sync:
                with self.assertRaisesRegex(OSError, "sync failed"):
                    self.tool.archive(self.run_dir, self.tool.load(self.run_dir))
                sync.assert_called_once_with(self.tool.ARCHIVES)
                self.assertEqual(self.state(), "finished")
                self.assertTrue(self.archive.is_file() and self.raw.exists() and self.temp.exists())
        self.cli("archive", "test")
        self.cli("verify", "test")

    def test_unrecorded_archive_requires_an_exact_match_with_all_originals(self):
        self.interrupt_manifest_save()
        original = self.archive.read_bytes()
        for content in (b"b" * 1024, None):
            with self.subTest(content_missing=content is None):
                if content is None:
                    self.raw.unlink()
                else:
                    self.raw.write_bytes(content)
                self.cli("archive", "test", code=1)
                self.assertEqual(self.state(), "finished")
                self.assertEqual(self.archive.read_bytes(), original)
                self.assertEqual(self.raw.read_bytes() if self.raw.exists() else None, content)
                self.assertTrue(self.temp.exists())

    def test_unrecorded_archive_rejects_link_and_mismatched_payload(self):
        self.interrupt_manifest_save()
        original = self.archive.rename(self.root / "original.zip")
        self.archive.symlink_to(original)
        self.cli("archive", "test", code=1)
        self.assertTrue(self.archive.is_symlink())
        self.archive.unlink()
        checksum = self.tool.digest(self.raw)
        with zipfile.ZipFile(self.archive, "w") as z:
            z.writestr("index.json", json.dumps({self.raw.name: checksum}))
            z.writestr(checksum, b"wrong bytes")
        damaged = self.archive.read_bytes()
        self.assertIn("Archived file mismatch", self.cli("archive", "test", code=1))
        self.assertEqual(self.archive.read_bytes(), damaged)
        self.assertEqual(self.state(), "finished")
        self.assertEqual(self.raw.read_bytes(), b"a" * 1024)
        self.assertTrue(self.temp.exists())

    def test_interrupted_prune_can_resume_only_for_verified_files(self):
        self.start()
        self.cli("finish", "--defer", "test")
        with patch.object(self.tool, "prune", side_effect=OSError("interrupted")):
            with self.assertRaisesRegex(OSError, "interrupted"):
                self.tool.archive(self.run_dir, self.tool.load(self.run_dir))
        self.assertEqual(self.state(), "archived")
        self.assertTrue(self.temp.exists() and self.raw.exists())
        self.raw.write_bytes(b"new")
        self.cli("archive", "test", code=1)
        self.assertEqual(self.raw.read_bytes(), b"new")
        self.raw.write_bytes(b"a" * 1024)
        self.cli("archive", "test")
        self.assertFalse(self.temp.exists() or self.raw.exists())
        self.cli("verify", "test")

    def test_failed_verification_and_changed_source_keep_originals(self):
        self.start()
        self.cli("finish", "--defer", "test")
        with patch.object(self.tool, "verify", side_effect=ValueError("bad archive")):
            with self.assertRaisesRegex(ValueError, "bad archive"):
                self.tool.archive(self.run_dir, self.tool.load(self.run_dir))
        self.assertFalse(self.archive.exists())
        self.assertTrue(self.raw.exists() and self.temp.exists())
        real_write = self.tool.write_archive

        def race(*args):
            checksum = real_write(*args)
            self.raw.write_bytes(b"changed")
            return checksum

        with patch.object(self.tool, "write_archive", side_effect=race):
            with self.assertRaisesRegex(ValueError, "changed"):
                self.tool.archive(self.run_dir, self.tool.load(self.run_dir))
        self.assertEqual(self.raw.read_bytes(), b"changed")
        self.assertTrue(self.temp.exists())
        self.assertEqual(self.state(), "finished")

    def test_linked_evidence_and_invalid_archive_paths_are_rejected(self):
        self.start()
        victim = self.root / "victim"
        victim.write_text("private")
        (self.raw.parent / "external").symlink_to(victim)
        self.cli("finish", "test", code=1)
        self.assertTrue(self.raw.exists() and self.temp.exists())
        self.assertEqual(victim.read_text(), "private")
        self.archive.parent.mkdir(exist_ok=True)
        with zipfile.ZipFile(self.archive, "w") as z:
            z.writestr("index.json", json.dumps({"../escape": None}))
        with self.assertRaisesRegex(ValueError, "Invalid archive path"):
            self.tool.verify(self.archive, {"sha256": self.tool.digest(self.archive)}, self.run_dir)
        self.assertFalse((self.run_dir.parent / "escape").exists())


if __name__ == "__main__":
    unittest.main()
