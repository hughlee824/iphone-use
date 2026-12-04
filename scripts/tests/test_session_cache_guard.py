"""Exercise host-death cache cleanup with local descriptors and no device."""
import fcntl
import json
import os
from pathlib import Path
import socket
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
CLI = Path(os.environ.get('IPHONE_USE_TEST_CLI', ROOT / '.build/debug/iphone-use'))


@unittest.skipUnless(CLI.is_file(), 'Build the CLI first')
class SessionCacheGuardTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix='iu-cache-', dir='/private/tmp')
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.session = 's' + 'a' * 32
        self.folder = self.root / self.session
        self.folder.mkdir(mode=0o700)
        self.cache = self.folder / 'observations'
        self.config = self.folder / 'config.json'
        self.config.write_text(json.dumps(dict(session=self.session, device='fixture',
                                              xctestrun='', idleTimeoutSeconds=60, startupHandoff=True)))
        self.endpoint = self.folder / 'ipc.sock'

    def launch(self, folder=None):
        descriptor = os.open(folder or self.folder, os.O_RDONLY | os.O_DIRECTORY)
        try:
            proc = subprocess.Popen([CLI, '_session-cache-guard', '--owner-session', self.session,
                                     '--cache-inode', str(((folder or self.folder) / 'observations').lstat().st_ino)],
                                    stdin=descriptor, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                    env={**os.environ, 'IPHONE_USE_STATE_DIR': str(self.root)})
        finally:
            os.close(descriptor)
        self.addCleanup(self.finish, proc)
        return proc

    @staticmethod
    def finish(proc):
        if proc.poll() is None:
            proc.kill()
        proc.communicate(timeout=5)

    def test_clean_only_after_kernel_releases_host_lock(self):
        self.cache.mkdir(mode=0o700)
        (self.cache / 'screen.png').write_bytes(b'fixture')
        (self.folder / 'recovery.json').write_text('keep')
        with socket.socket(socket.AF_UNIX) as server:
            server.bind(str(self.endpoint))
        holder = os.open(self.folder, os.O_RDONLY | os.O_DIRECTORY)
        try:
            fcntl.flock(holder, fcntl.LOCK_EX)
            proc = self.launch()
            with self.assertRaises(subprocess.TimeoutExpired):
                proc.wait(timeout=0.2)
            self.assertTrue(self.endpoint.is_socket())
            self.assertTrue(self.cache.exists())
        finally:
            os.close(holder)
        _, error = proc.communicate(timeout=5)
        self.assertEqual(proc.returncode, 0, error)
        self.assertFalse(self.endpoint.exists())
        self.assertFalse(self.cache.exists())
        self.assertTrue(self.config.is_file())
        self.assertTrue((self.folder / 'recovery.json').exists())
        self.assertFalse((self.folder / 'exit.json').exists())

    def test_refuses_unrelated_directory_and_mismatched_session(self):
        other = self.root / 'other'
        other.mkdir(mode=0o700)
        (other / 'config.json').write_bytes(self.config.read_bytes())
        (other / 'observations').mkdir(mode=0o700)
        self.assertNotEqual(self.launch(other).wait(timeout=5), 0)
        self.assertTrue((other / 'observations').is_dir())
        self.cache.mkdir(mode=0o700)
        self.config.write_text(self.config.read_text().replace(self.session, 's' + 'b' * 32))
        self.assertNotEqual(self.launch().wait(timeout=5), 0)
        self.assertTrue(self.cache.exists())

    def test_replacement_directory_at_the_same_path_is_untouched(self):
        self.cache.mkdir(mode=0o700)
        holder = os.open(self.folder, os.O_RDONLY | os.O_DIRECTORY)
        try:
            fcntl.flock(holder, fcntl.LOCK_EX)
            proc = self.launch()
            self.cache.rename(self.folder / 'original')
            self.cache.mkdir(mode=0o700)
            (self.cache / 'keep').touch()
        finally:
            os.close(holder)
        self.assertEqual(proc.wait(timeout=5), 0)
        self.assertTrue((self.cache / 'keep').exists())

    def test_replacement_files_and_symlinks_are_untouched(self):
        other = self.root / 'other'
        other.mkdir(mode=0o700)
        (other / 'keep').touch()
        self.cache.symlink_to(other)
        self.endpoint.write_text('not a socket')
        self.assertEqual(self.launch().wait(timeout=5), 0)
        self.assertEqual(self.endpoint.read_text(), 'not a socket')
        self.assertTrue(self.cache.is_symlink())
        self.assertTrue((other / 'keep').exists())
