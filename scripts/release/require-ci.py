#!/usr/bin/env python3
"""Require successful main CI and, for publication, one complete CI run."""

import argparse
import json
import os
import subprocess


JOBS = {"quick", "native", "brand", "plugin", "artifact-transfer", "test"}


def api(path, *fields):
    endpoint = f"repos/{os.environ['GITHUB_REPOSITORY']}/actions/{path}"
    return json.loads(subprocess.check_output(["gh", "api", "--method", "GET", endpoint, *fields]))


def latest_run(event):
    sha = os.environ["GITHUB_SHA"]
    runs = api("workflows/ci.yml/runs", "-f", "branch=main", "-f", f"head_sha={sha}",
               "-f", f"event={event}", "-f", "per_page=1")["workflow_runs"]
    expected = {"event": event, "head_branch": "main", "head_sha": sha,
                "status": "completed", "conclusion": "success"}
    if not runs or any(runs[0].get(key) != value for key, value in expected.items()):
        if event == "workflow_dispatch":
            raise SystemExit(f"Run CI manually on main at {sha} and wait for it to succeed before publishing.")
        raise SystemExit(f"The latest push CI on main at {sha} must finish successfully.")
    return runs[0]


def all_jobs_passed(run):
    # Pin the attempt so a rerun cannot supply jobs for an earlier conclusion.
    response = api(f"runs/{run['id']}/attempts/{run['run_attempt']}/jobs")
    jobs = response["jobs"]
    if (response["total_count"] != len(JOBS) or len(jobs) != len(JOBS)
            or {job["name"] for job in jobs} != JOBS):
        raise SystemExit(f"Unexpected CI job list for run {run['id']}. Re-run all jobs and verify the six CI jobs.")
    for job in jobs:
        allowed = ("success",) if job["name"] in ("quick", "test") else ("success", "skipped")
        if (job["head_sha"] != run["head_sha"] or job["status"] != "completed"
                or job["conclusion"] not in allowed):
            raise SystemExit(f"Invalid CI result for {job['name']} in run {run['id']}.")
    return all(job["conclusion"] == "success" for job in jobs)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--verify-only", action="store_true", help="Verify an existing npm publication only")
    args = parser.parse_args()
    push = latest_run("push")
    if not args.verify_only and not all_jobs_passed(push):
        if not all_jobs_passed(latest_run("workflow_dispatch")):
            raise SystemExit("Manual CI must pass every job in a single run before publication.")


if __name__ == "__main__":
    main()
