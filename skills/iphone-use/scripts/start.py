"""One approved startup through the installed CLI. Never sends UI input or retries."""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys


# Managed preview links grant access to a local stream. Only filter delivery copies.
PREVIEW_LINK = re.compile(
    r"http:(?:\\?/){2}127\.0\.0\.1:\d+\\?/v\\?/"
    r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}(?![a-z0-9_-])(?:\\?/)?", re.IGNORECASE,
)


def connection_environment(args):
    prewarm = args.get("prewarm", True)
    return {**os.environ, "IPHONE_USE_CODEX_INTERACTIVE": "1" if prewarm else "0",
            "IPHONE_USE_MANAGED_VIEWER": "1" if prewarm and args.get("viewer", True) else "0"}


def resolve_cli(expected=None):
    override = os.getenv("IPHONE_USE_CLI")
    configured = shutil.which(override or "iphone-use")
    if not configured and not override and os.getenv("HOME"):
        configured = shutil.which(str(Path(os.environ["HOME"]) / ".local/bin/iphone-use"))
    if not configured or not os.path.isabs(configured):
        raise ValueError("Supply an absolute IPHONE_USE_CLI or install iphone-use on PATH or in ~/.local/bin")
    executable = Path(configured).resolve()
    if expected is not None and (not os.path.isabs(expected) or executable != Path(expected).resolve()):
        raise ValueError("Server CLI differs from preflight. Configure the same CLI before starting.")
    return str(executable)


def read_only(launch, argv, env=None):
    with launch(argv, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as process:
        stdout, stderr = process.communicate()
        if process.returncode:
            raise ValueError((stderr or stdout).decode(errors="replace").strip() or "Startup check failed")
        return stdout.decode()


def select_device(inventory, requested):
    result = inventory.get("result") if isinstance(inventory, dict) else None
    rows = result.get("devices") if isinstance(result, dict) else None
    if not isinstance(rows, list) or inventory.get("ok") is not True:
        raise ValueError("Missing device inventory. Inspect the devices command.")
    seen, eligible = set(), []
    for row in rows:
        udid = row.get("id") if isinstance(row, dict) else None
        if not isinstance(udid, str) or not udid or udid.lower() in seen:
            raise ValueError("Missing or duplicate device identity. Inspect the devices command.")
        seen.add(udid.lower())
        connection = row.get("connection")
        # Discovery also lists simulators, local destinations and historical devices.
        if (row.get("platform") == "iOS" and row.get("deviceType") == "iPhone"
                and isinstance(connection, dict) and connection.get("transport") == "wired"
                and connection.get("tunnelState") == "connected" and connection.get("pairingState") == "paired"):
            if not re.fullmatch(r"(?:[0-9a-fA-F]{8}-[0-9a-fA-F]{16}|[0-9a-fA-F]{40})", udid):
                raise ValueError("Missing physical iPhone UDID. Inspect the devices command.")
            eligible.append(udid)
    if requested is not None:
        if requested not in eligible:
            raise ValueError("The requested UDID is not a connected, paired USB iPhone. Check devices.")
        return requested
    if len(eligible) != 1:
        raise ValueError("Expected one connected, paired USB iPhone. Check devices and specify the authorized UDID.")
    return eligible[0]


def prepare(cli, args, launch, *, local=False):
    script = Path(__file__).with_name("preflight.sh")
    # Only an explicitly pinned local binary can opt into a source build.
    flags = ["--source"] if local and args.get("cli_path") else []
    version, markers = read_only(launch, ["/bin/sh", str(script), *flags, "--capabilities"],
                                 env={**os.environ, "IPHONE_USE_CLI": cli}).splitlines()
    flags = set(markers.split())
    required = {"tap:--observe", "tap:--agent-output", "connect:--reuse", "connect:--progress",
                "connect:--mode", "connect:--viewer", "connect:--no-viewer", "setup:--viewer", "setup:--no-viewer"}
    if args.get("prewarm") is False:
        required.add("connect:--no-prewarm-preview")
    if local:
        required.update({"start-local:--device", "start-local:--stdin", "start-local:--include-history",
                         "start-local:--agent-output", "start-local:--evidence-dir",
                         "run-local:--include-history", "resume-local:--include-history"})
        if args.get("prewarm") is False:
            required.add("start-local:--no-prewarm-preview")
    evidence = {"tap:--evidence-dir", "connect:--evidence-dir"} <= flags
    if not required <= flags or ("evidence_dir" in args and not evidence):
        raise ValueError("This CLI needs separate startup steps. Follow the skill's compatibility instructions.")
    device = select_device(json.loads(read_only(launch, [cli, "devices"])), args.get("device"))
    return {"cli_path": cli, "version": version, "device": device, "managedViewer": True,
            "continuous": all(op + ":" + flag in flags for op in ("run-local", "resume-local")
                              for flag in ("--stdin", "--observe", "--agent-output", "--include-history")),
            "codexDelegation": {"delegate-codex:--stdin", "delegate-codex:--observe",
                                "delegate-codex:--agent-output"} <= flags,
            "task": {"task:--stdin", "task:--observe", "task:--agent-output"} <= flags,
            "nativeEvidence": evidence, "batch": {"batch:--stdin", "batch:--observe", "batch:--agent-output"} <= flags}


def read_connection(process, progress):
    """Drain one connect to its final receipt, keeping progress out of the result."""
    lines = []
    count = 0
    for line in process.stdout:
        try:
            event = json.loads(line)
        except ValueError:
            event = None
        if isinstance(event, dict) and event.get("event") == "connection_progress":
            count += 1
            progress(count, event, line)
        else:
            lines.append(line)
    return process.wait(), b"".join(lines)


def verified_connection(receipt, device):
    if not isinstance(receipt, dict) or receipt.get("ok") is not True or receipt.get("device") != device:
        raise ValueError("Missing matching device connection receipt")
    session, reused, lifecycle = receipt.get("session"), receipt.get("reused"), receipt.get("lifecycle")
    created = reused is False
    if (not isinstance(session, str) or not re.fullmatch(r"s[0-9a-f]{32}", session)
            or type(reused) is not bool or not isinstance(lifecycle, dict)
            or lifecycle.get("ownership") != ("created" if created else "borrowed")
            or lifecycle.get("disconnectOnFinish") is not created
            or receipt.get("mode") not in ("standard", "runner")):
        raise ValueError("Missing consistent session identity, mode or ownership")
    return receipt


def release_created(cli, connection):
    if connection is None or connection["reused"]:
        return
    session = connection["session"]
    try:
        result = subprocess.run([cli, "disconnect", "--session=" + session], stdin=subprocess.DEVNULL,
                                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        ack = json.loads(result.stdout)
        if (result.returncode == 0 and isinstance(ack, dict) and ack.get("ok") is True
                and ack.get("session") == session):
            return
    except (OSError, ValueError, KeyboardInterrupt):
        pass
    print(f"Cleanup unconfirmed for {session}. No retry.", file=sys.stderr)


def deliver(data):
    print(PREVIEW_LINK.sub("[local preview]", data.decode(errors="replace").rstrip("\n")), flush=True)


def start(cli, info, args, evidence):
    print(json.dumps(info), flush=True)
    argv = [cli, "connect", "--device=" + info["device"], "--reuse", "--progress", *evidence]
    if not args["prewarm"]:
        argv.append("--no-prewarm-preview")
    closed = False
    interrupted = False

    def interrupt(_signum, _frame):
        nonlocal interrupted
        interrupted = True

    def progress(_count, _event, line):
        nonlocal closed
        if not closed and not interrupted:
            try:
                deliver(line)
            except BrokenPipeError:
                closed = True

    # The host may already have been handed off. A signal during connect
    # must leave the pipe readable until we know who owns that session.
    connection = None
    try:
        handlers = {sig: signal.signal(sig, interrupt) for sig in (signal.SIGINT, signal.SIGTERM)}
        try:
            if interrupted:
                raise KeyboardInterrupt
            with subprocess.Popen(argv, env=connection_environment(args), stdin=subprocess.DEVNULL,
                                  stdout=subprocess.PIPE) as process:
                code, raw = read_connection(process, progress)
            if code == 0:
                try:
                    connection = verified_connection(json.loads(raw), info["device"])
                except ValueError as error:
                    print(f"Initial observation skipped. {error}. Inspect this connection before continuing.",
                          file=sys.stderr)
                    code = 1
        finally:
            for sig, handler in handlers.items():
                signal.signal(sig, handler)
        if closed:
            raise BrokenPipeError
        if interrupted:
            raise KeyboardInterrupt
        deliver(raw)
        if code:
            return code
        # Forward the observation ourselves so a closed consumer is distinguishable
        # from a normal capture failure, which leaves the session available for recovery.
        result = subprocess.run([cli, "observe", "--session=" + connection["session"], *evidence],
                                stdin=subprocess.DEVNULL, stdout=subprocess.PIPE)
        sys.stdout.buffer.write(result.stdout)
        sys.stdout.buffer.flush()
        return result.returncode
    except (BrokenPipeError, KeyboardInterrupt):
        release_created(cli, connection)
        raise


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--device")
    parser.add_argument("--evidence-dir", help="Absolute private directory, only if archival was requested")
    parser.add_argument("--no-viewer", action="store_true")
    parser.add_argument("--no-prewarm-preview", action="store_true")
    options = parser.parse_args()
    evidence = []
    args = {"device": options.device, "prewarm": not options.no_prewarm_preview, "viewer": not options.no_viewer}
    if options.evidence_dir is not None:
        if not os.path.isabs(options.evidence_dir):
            parser.error("--evidence-dir must be absolute")
        evidence = ["--evidence-dir=" + options.evidence_dir]
        args["evidence_dir"] = options.evidence_dir
    try:
        cli = resolve_cli()
        info = prepare(cli, args, subprocess.Popen)
    except (ValueError, OSError) as error:
        print(f"No connection attempted. {error}", file=sys.stderr)
        return 1
    try:
        return start(cli, info, args, evidence)
    except KeyboardInterrupt:
        return 130
    except BrokenPipeError:
        # Avoid retrying the same buffered write during interpreter shutdown.
        with open(os.devnull, "wb") as sink:
            os.dup2(sink.fileno(), sys.stdout.fileno())
        return 1


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, signal.default_int_handler)
    sys.exit(main())
