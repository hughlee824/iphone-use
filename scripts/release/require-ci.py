#!/usr/bin/env python3
"""Require the exact main push and its path-aware CI gate before publication."""

import argparse
import json
import os
import subprocess


JOBS = {"quick", "native", "brand", "plugin", "artifact-transfer", "test"}


def api(path, *fields):
    endpoint = f"repos/{os.environ['GITHUB_REPOSITORY']}/actions/{path}"
    return json.loads(subprocess.check_output(["gh", "api", "--method", "GET", endpoint, *fields]))


def latest_push():
    sha = os.environ["GITHUB_SHA"]
    runs = api("workflows/ci.yml/runs", "-f", "branch=main", "-f", f"head_sha={sha}",
               "-f", "event=push", "-f", "per_page=1")["workflow_runs"]
    expected = {"event": "push", "head_branch": "main", "head_sha": sha,
                "status": "completed", "conclusion": "success"}
    if not runs or any(runs[0].get(key) != value for key, value in expected.items()):
        raise SystemExit(f"The latest push CI on main at {sha} must finish successfully.")
    return runs[0]


def require_push_jobs(run):
    # Pin the attempt so a rerun cannot supply jobs for an earlier conclusion.
    response = api(f"runs/{run['id']}/attempts/{run['run_attempt']}/jobs")
    jobs = response["jobs"]
    if (response["total_count"] != len(JOBS) or len(jobs) != len(JOBS)
            or {job["name"] for job in jobs} != JOBS):
        raise SystemExit(f"Unexpected CI job list for run {run['id']}. Re-run all jobs and verify the six CI jobs.")
    # The successful test job already checked each skip against this attempt's
    # scope. Recomputing it now could pick a different ancestor after another run finishes.
    for job in jobs:
        allowed = ("success",) if job["name"] in ("quick", "test") else ("success", "skipped")
        if (job["head_sha"] != run["head_sha"] or job["run_id"] != run["id"]
                or job["run_attempt"] != run["run_attempt"] or job["status"] != "completed"
                or job["conclusion"] not in allowed):
            raise SystemExit(f"Invalid CI result for {job['name']} in run {run['id']}.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--verify-only", action="store_true", help="Verify an existing npm publication only")
    args = parser.parse_args()
    push = latest_push()
    if not args.verify_only:
        require_push_jobs(push)


if __name__ == "__main__":
    main()
