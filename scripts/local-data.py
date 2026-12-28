#!/usr/bin/env python3
"""Manage new local experiments. No daemon, discovery of legacy evidence or device actions."""
import argparse
from contextlib import contextmanager
from datetime import datetime, timezone
import fcntl
import hashlib
import json
import math
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import zipfile
import zlib

ROOT = Path(__file__).resolve().parents[1]
LOCAL = ROOT / ".local"
RUNS = LOCAL / "experiments"
ARCHIVES = LOCAL / "archives"
GB = 10**9
BLOCK = 1024 * 1024
STATES = {"running", "finished", "archived", "restored"}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def now():
    return datetime.now(timezone.utc).isoformat()


def valid_id(name):
    require(re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_-]{0,95}", name), "Invalid experiment ID")
    return name


def directory(path, create=False):
    if create:
        path.mkdir(mode=0o700, exist_ok=True)
    require(path.is_dir() and not path.is_symlink(), f"Expected a real directory at {path}")
    return path


@contextmanager
def lock(path):
    fd = os.open(directory(path), os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ValueError(f"Busy experiment or maintenance operation at {path}") from None
        yield fd
    finally:
        os.close(fd)


def load(run):
    valid_id(run.name)
    path = directory(run) / "manifest.json"
    require(stat.S_ISREG(path.lstat().st_mode), "Invalid manifest")
    data = json.loads(path.read_text())
    require(isinstance(data, dict) and data.get("schema") == 1 and data.get("id") == run.name
            and data.get("state") in STATES, f"Unknown experiment state at {run}")
    return data


def save(run, data):
    with tempfile.NamedTemporaryFile(dir=run, mode="w", delete=False) as f:
        json.dump(data, f, indent=2)
        f.flush()
        os.fsync(f.fileno())
    os.replace(f.name, run / "manifest.json")
    sync_directory(run)


def sync_directory(path):
    fd = os.open(path, os.O_DIRECTORY | os.O_RDONLY | os.O_NOFOLLOW)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def states():
    result = {}
    for run in RUNS.iterdir():
        try:
            result[run] = load(run)["state"]
        except (OSError, ValueError, TypeError):
            result[run] = "unknown"
    return result


def busy(runs):
    return [p.name for p, state in runs.items() if state in ("running", "unknown")]


def open_local_files():
    """On the Mac host, also protect unregistered experiments with open files."""
    if sys.platform != "darwin":
        return False
    listing = subprocess.check_output(
        ["/usr/sbin/lsof", "-nP", "-Fpn", "-u", str(os.getuid())])
    prefix = b"n" + os.fsencode(LOCAL) + b"/"
    own = False
    for line in listing.splitlines():
        if line.startswith(b"p"):
            own = line == f"p{os.getpid()}".encode()
        elif not own and line.startswith(prefix):
            return True
    return False


def status():
    print(f"Free disk space {shutil.disk_usage(ROOT).free / GB:.2f} GB")
    if not LOCAL.exists():
        return
    runs = states() if RUNS.exists() else {}
    for path, state in sorted(runs.items()):
        print(path.name, state)
    if busy(runs) or open_local_files():
        print("Skipping disk scan during running, open or unknown experiments")
        return
    output = subprocess.check_output(["du", "-k", "-d", "1", "."], cwd=LOCAL, text=True)
    sizes = sorted(((int(n) * 1024, name) for n, name in
                    (row.split("\t", 1) for row in output.splitlines())), reverse=True)
    for size, name in sizes[:11]:
        print(f"{size / GB:9.2f} GB  {name}")
    total = next(size for size, name in sizes if name == ".")
    for limit, hint in [(100, "Review space budget before another large run"),
                        (80, "Review disposable tmp files"), (50, "Archive completed runs"),
                        (30, "Watch storage growth")]:
        if total >= limit * GB:
            print(hint)
            break


def start(run, expected):
    free = shutil.disk_usage(ROOT).free
    require(math.isfinite(expected) and 0 <= expected <= free / GB, "Invalid budget or insufficient disk space")
    print(f"Free {free / GB:.2f} GB. Estimated output {expected:g} GB.", flush=True)
    if expected >= 5:
        print("Large run. Bound sample counts and allow room for the archive.", flush=True)
    directory(LOCAL / "cache", create=True)
    require(not os.path.lexists(ARCHIVES / (run.name + ".zip")), "Archive ID already used")
    run.mkdir(mode=0o700)
    for name in ("evidence", "tmp", "scripts", "results"):
        (run / name).mkdir(mode=0o700)
    (run / "report.md").touch(mode=0o600)
    revision = subprocess.run(["git", "rev-parse", "HEAD"], cwd=ROOT, capture_output=True, text=True)
    save(run, {"schema": 1, "id": run.name, "state": "running", "started": now(),
               "head": revision.stdout.strip() or None, "expected_gb": expected})
    print(run, flush=True)


def snapshot(root, *, disposable=False):
    """Never follow links. Only disposable build trees may contain symlink leaves."""
    entries = {}

    def visit(path):
        for child in sorted(path.iterdir()):
            s = child.lstat()
            is_dir = stat.S_ISDIR(s.st_mode)
            allowed = is_dir or (stat.S_ISREG(s.st_mode) and s.st_nlink == 1)
            require(s.st_dev == device and (allowed or (disposable and stat.S_ISLNK(s.st_mode))),
                    f"Linked, mounted or special entry in {root}")
            entries[child.relative_to(root).as_posix()] = (
                is_dir, s.st_dev, s.st_ino, s.st_size, s.st_mtime_ns, s.st_ctime_ns)
            if is_dir:
                visit(child)

    device = directory(root).stat().st_dev
    visit(root)
    return entries


def sha(stream, output=None):
    digest = hashlib.sha256()
    for block in iter(lambda: stream.read(BLOCK), b""):
        digest.update(block)
        if output is not None:
            output.write(block)
    return digest.hexdigest()


def digest(path):
    with path.open("rb") as f:
        return sha(f)


def index_for(root, entries):
    return {name: None if s[0] else digest(root / name) for name, s in entries.items()}


def verify(path, manifest, destination=None):
    require(stat.S_ISREG(path.lstat().st_mode) and digest(path) == manifest.get("sha256"),
            "Archive checksum mismatch")
    with zipfile.ZipFile(path) as z:
        index = json.loads(z.read("index.json"))
        require(isinstance(index, dict), "Invalid file index")
        contents = set()
        for name, checksum in index.items():
            require(name and all(part not in ("", ".", "..") for part in name.split("/"))
                    and "\\" not in name and "\0" not in name, "Invalid archive path")
            if checksum is not None:
                require(isinstance(checksum, str) and re.fullmatch("[0-9a-f]{64}", checksum),
                        "Invalid content digest")
                contents.add(checksum)
        require(sorted(z.namelist()) == sorted(["index.json", *contents]), "Archive inventory mismatch")
        if destination is None:
            for checksum in contents:
                with z.open(checksum) as f:
                    require(sha(f) == checksum, "Archived file mismatch")
        else:
            for name, checksum in index.items():
                target = destination / name
                if checksum is None:
                    target.mkdir(parents=True, exist_ok=True)
                else:
                    target.parent.mkdir(parents=True, exist_ok=True)
                    with z.open(checksum) as f, target.open("xb") as out:
                        require(sha(f, out) == checksum, "Restored file mismatch")
        return index


def verify_candidate(path, index):
    # No manifest checksum yet. Every entry and payload must match the original evidence.
    require(stat.S_ISREG(path.lstat().st_mode), "Expected a regular archive")
    checksum = digest(path)
    require(verify(path, {"sha256": checksum}) == index, "Archive index mismatch")
    return checksum


def write_archive(path, root, index):
    # A sibling temporary file keeps publication atomic and never replaces an existing archive.
    with tempfile.NamedTemporaryFile(dir=ARCHIVES) as f:
        with zipfile.ZipFile(f, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=1) as z:
            z.writestr("index.json", json.dumps(index))
            written = set()
            for name, checksum in index.items():
                if checksum is not None and checksum not in written:
                    z.write(root / name, checksum)
                    written.add(checksum)
        f.flush()
        os.fsync(f.fileno())
        checksum = verify_candidate(Path(f.name), index)
        os.link(f.name, path)
    return checksum


def prune(root, entries, *, disposable=False):
    require(not open_local_files(), "Files in use. Cleanup deferred.")
    require(snapshot(root, disposable=disposable) == entries, "Files changed. Keeping originals.")
    for name, stamp in reversed(list(entries.items())):
        child = root / name
        if stamp[0]:
            child.rmdir()
        else:
            s = child.lstat()
            require((False, s.st_dev, s.st_ino, s.st_size, s.st_mtime_ns, s.st_ctime_ns) == stamp,
                    "File changed during cleanup")
            child.unlink()


def cleanup(run, data, apply, *, just_verified=False):
    require(data["state"] == "archived", "Cleanup requires a verified archived run")
    tmp = run / "tmp"
    entries = snapshot(tmp, disposable=True)
    size = sum(s[3] for s in entries.values() if not s[0])
    print(f"{run.name} tmp {size} bytes")
    if apply and entries:
        if not just_verified:
            verify(directory(ARCHIVES) / (run.name + ".zip"), data)
        prune(tmp, entries, disposable=True)


def archive(run, data):
    require(data["state"] in ("finished", "restored", "archived"), "Finish the run before archiving")
    root = run / "evidence"
    path = directory(ARCHIVES, create=True) / (run.name + ".zip")
    entries = snapshot(root)
    current = index_for(root, entries)
    if data["state"] in ("archived", "restored"):
        # A previous verified prune may have stopped partway through.
        index = verify(path, data)
        require(current.items() <= index.items() and (data["state"] == "archived" or current == index),
                "Evidence changed. Keep it in a new experiment.")
    else:
        # Publication can succeed before the directory sync or manifest save.
        if os.path.lexists(path):
            data["sha256"] = verify_candidate(path, current)
        else:
            data["sha256"] = write_archive(path, root, current)
        sync_directory(ARCHIVES)
        data["source_bytes"] = sum(s[3] for s in entries.values() if not s[0])
    require(digest(path) == data["sha256"] and snapshot(root) == entries,
            "Archive or original files changed. Keeping originals.")
    data.update(state="archived", archived=now(), archive=str(path.relative_to(LOCAL)),
                archive_bytes=path.stat().st_size)
    save(run, data)
    print(f"{path} verified. {data['source_bytes']} bytes to {data['archive_bytes']} bytes.", flush=True)
    prune(root, entries)
    cleanup(run, data, True, just_verified=True)


def restore(run, data):
    require(data["state"] == "archived", "Restore requires an archived run")
    root = directory(run / "evidence")
    require(not any(root.iterdir()), "Refusing to overwrite existing evidence")
    with tempfile.TemporaryDirectory(dir=run) as temp:
        stage = Path(temp) / "evidence"
        stage.mkdir()
        verify(ARCHIVES / (run.name + ".zip"), data, stage)
        os.replace(stage, root)
    data.update(state="restored", restored=now())
    save(run, data)
    print(root)


def finish(run, defer):
    data = load(run)
    require(data["state"] == "running", "Experiment already finished")
    data.update(state="finished", finished=now())
    save(run, data)
    if defer or busy(states()) or open_local_files():
        print(f"Finished. Archive later with python3 scripts/local-data.py archive {run.name}")
        return
    archive(run, data)


def dispatch(args):
    cmd = args.action
    for path in (LOCAL, RUNS, ARCHIVES):
        require(not path.is_symlink(), f"Refusing linked directory {path}")
    if cmd == "status":
        return status()
    creating = cmd in ("start", "run")
    if cmd == "cleanup" and not RUNS.exists() and not args.apply:
        print("No managed experiments")
        return
    directory(LOCAL, create=creating)
    directory(RUNS, create=creating)
    run = RUNS / valid_id(args.id) if args.id else None
    with lock(RUNS):
        if creating:
            start(run, args.expected_gb)
            if cmd == "start":
                return
        elif cmd == "finish":
            with lock(run):
                return finish(run, args.defer)
        else:
            runs = states()
            require(not busy(runs) and not open_local_files(),
                    "Running, open or unknown experiment. Maintenance deferred.")
            if cmd == "cleanup":
                for item in [run] if run else sorted(runs):
                    if run or runs[item] == "archived":
                        cleanup(item, load(item), args.apply)
                return
            if cmd == "verify":
                for item in [run] if run else sorted(runs):
                    if run or runs[item] in ("archived", "restored"):
                        verify(ARCHIVES / (item.name + ".zip"), load(item))
                        print(item.name, "verified")
                return
            return {"archive": archive, "restore": restore}[cmd](run, load(run))

    # No global lock or disk monitoring during measurement. Never retry the command.
    with lock(run) as fd:
        require(load(run)["state"] == "running", "Experiment closed before launch")
        env = dict(os.environ, EXPERIMENT_DIR=str(run), EXPERIMENT_CACHE=str(LOCAL / "cache"))
        result = subprocess.run(args.command, env=env, pass_fds=(fd,))
        if result.returncode:
            print("Command failed. Evidence retained and run protected until explicit finish.", file=sys.stderr)
            return result.returncode
        print("Command succeeded. Do not replay if maintenance fails.", flush=True)
        with lock(RUNS):
            finish(run, args.defer)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    commands.add_parser("status", help="Show disk use and managed run states")
    for action in ("start", "run", "finish", "archive", "restore", "verify", "cleanup"):
        p = commands.add_parser(action)
        if action in ("start", "run"):
            p.add_argument("--expected-gb", type=float, default=0)
        if action in ("finish", "run"):
            p.add_argument("--defer", action="store_true", help="Finish without archiving or cleaning")
        if action == "cleanup":
            mode = p.add_mutually_exclusive_group()
            mode.add_argument("--dry-run", action="store_true", help="List disposable tmp data (default)")
            mode.add_argument("--apply", action="store_true", help="Delete tmp for one archived ID")
        p.add_argument("id", nargs="?" if action in ("verify", "cleanup") else None)
        if action == "run":
            p.add_argument("command", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    if args.action == "run" and not args.command:
        parser.error("run requires a command after the experiment ID")
    if args.action == "cleanup" and args.apply and not args.id:
        parser.error("--apply requires one experiment ID")
    os.umask(0o077)
    try:
        return dispatch(args)
    except (OSError, ValueError, KeyError, TypeError, RuntimeError, subprocess.SubprocessError, zlib.error,
            zipfile.BadZipFile, zipfile.LargeZipFile) as error:
        parser.exit(1, f"local-data: {error}\n")


if __name__ == "__main__":
    sys.exit(main())
