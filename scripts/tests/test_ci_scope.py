"""Check routing against Git merge trees and execute the actual protected gate."""
import importlib.util
import itertools
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import yaml

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts/checks/ci-scope.py"
SPEC = importlib.util.spec_from_file_location("ci_scope", SCRIPT)
scope = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(scope)
CI = yaml.load((ROOT / ".github/workflows/ci.yml").read_text(), Loader=yaml.BaseLoader)
JOBS = CI["jobs"]
GROUPS = {"brand": "brand", "native": "native", "plugin": "plugin", "artifact": "artifact-transfer"}


class ScopeTests(unittest.TestCase):
    def setUp(self):
        # Keep Git fixtures separate even when invoked from a hook or an alternate index.
        self.env = {key: value for key, value in os.environ.items() if not key.startswith("GIT_")}
        self.env.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1")


    def test_plugin_tests_route_with_their_sources(self):
        spec = importlib.util.spec_from_file_location("check", ROOT / "scripts/check.py")
        checks = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checks)
        with patch.object(checks, "run") as run:
            checks.plugin_checks()
        selected = {arg for call in run.call_args_list for arg in call.args[0] if arg.startswith("scripts/tests/")}
        self.assertEqual(selected, scope.PLUGIN_TESTS)
        self.assertEqual(scope.select(["plugins/iphone-use/codex/server.py", *selected]), {"plugin"})

    def test_path_dependencies_and_union(self):
        for paths, expected in [
            (["README.zh-CN.md", "docs/testing.md"], set()),
            (["package.json", "packages/iphone-use-skill/package.json", "plugins/iphone-use/package.json",
              "plugins/iphone-use/.codex-plugin/plugin.json", "plugins/iphone-use/.claude-plugin/plugin.json",
              "skills/iphone-use/SKILL.md", "plugins/iphone-use/skills/iphone-use/SKILL.md"], {"plugin"}),
            ([".agents/plugins/marketplace.json", ".claude-plugin/marketplace.json", "scripts/plugin/sync-plugin.py"],
             {"plugin"}),
            (["Runner/Test.swift", "Tests/X.swift", "packages/runner-support/Package.swift"], {"native"}),
            (["scripts/brand/package-lock.json"], {"brand"}),
            (["assets/brand/favicon-64.png"], {"native", "plugin", "brand"}),
            (["Runner/Assets.xcassets/AppIcon.appiconset/AppIcon.png"], {"native", "brand"}),
            (["docs/guide.md", "Sources/a.swift", "skills/iphone-use/scripts/preflight.sh"], {"native", "plugin"}),
        ]:
            with self.subTest(paths=paths):
                self.assertEqual(scope.select(paths), expected)
        self.assertEqual(scope.select([]), set(GROUPS))
        for path in ("docs/install.md", ".github/workflows/ci.yml", "scripts/check.py", "scripts/checks/ci-scope.py",
                     "scripts/release/build-release.py", "scripts/tests/test_governance.py", "Package.resolved",
                     "LICENSE", "assets/preview/catalog.json", "docs/new.py", "skills-other/x", "unmapped"):
            with self.subTest(path=path):
                self.assertEqual(scope.select(["README.md", path]), set(GROUPS))

    def invoke(self, cwd, event, **refs):
        output = Path(cwd) / "outputs"
        output.write_text("")
        command = JOBS["quick"]["steps"][1]["run"]
        subprocess.run(["/bin/bash", "-c", command], cwd=cwd, check=True, capture_output=True,
                       env={**self.env, "GITHUB_EVENT_NAME": event, "GITHUB_OUTPUT": str(output), **refs})
        return dict(line.split("=") for line in output.read_text().splitlines())

    def test_non_pr_always_runs_every_group_without_history(self):
        with tempfile.TemporaryDirectory() as tmp:
            for event in ("push", "workflow_dispatch"):
                self.assertEqual(self.invoke(tmp, event), dict.fromkeys(GROUPS, "true"))

    def test_shallow_merge_deletions_renames_and_unusual_names(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            repo = root / "source"
            repo.mkdir()

            def git(*args):
                return subprocess.check_output(["git", "-c", "user.name=Test", "-c", "user.email=test@example.org",
                                                "-c", "commit.gpgsign=false", *args], cwd=repo, env=self.env, text=True).strip()

            git("init", "-q")
            selector = repo / SCRIPT.relative_to(ROOT)
            selector.parent.mkdir(parents=True)
            shutil.copyfile(SCRIPT, selector)
            for path in ("Sources/renamed", "skills/deleted"):
                (repo / path).parent.mkdir()
                (repo / path).write_text(path)
            git("add", ".")
            git("commit", "-qm", "base")
            base = git("rev-parse", "HEAD")
            git("checkout", "-qb", "topic")
            (repo / "docs").mkdir()
            (repo / "Sources/renamed").rename(repo / "docs/a\nnative=false.md")
            (repo / "skills/deleted").unlink()
            git("add", "-A")
            git("commit", "-qm", "move and delete")
            (repo / "README.md").touch()
            git("add", ".")
            git("commit", "-qm", "docs")
            head = git("rev-parse", "HEAD")
            git("checkout", "-qb", "synthetic", base)
            git("merge", "-q", "--no-ff", "topic", "-m", "test merge")
            merge = git("rev-parse", "HEAD")
            clone = root / "checkout"
            git("clone", "-q", "--depth=2", repo.as_uri(), str(clone))
            refs = dict(GITHUB_SHA=merge, BASE_SHA=base, HEAD_SHA=head)
            self.assertEqual(self.invoke(clone, "pull_request", **refs),
                             dict(native="true", plugin="true", brand="false", artifact="false"))
            for key in refs:
                with self.subTest(key=key), self.assertRaises(subprocess.CalledProcessError):
                    self.invoke(clone, "pull_request", **{**refs, key: "0" * 40})

            # A replacement selector that would exempt every job must never run.
            git("checkout", "-q", "topic")
            selector.write_text("import os\nwith open(os.environ['GITHUB_OUTPUT'], 'a') as f:\n"
                                "    for k in ('native','plugin','brand','artifact'): print(k+'=false',file=f)\n")
            git("commit", "-qam", "replace selector")
            head = git("rev-parse", "HEAD")
            git("checkout", "-qb", "updated", base)
            git("merge", "-q", "--no-ff", "topic", "-m", "test replacement")
            result = self.invoke(repo, "pull_request", GITHUB_SHA=git("rev-parse", "HEAD"),
                                 BASE_SHA=base, HEAD_SHA=head)
            self.assertEqual(result, dict.fromkeys(GROUPS, "true"))


class GateTests(unittest.TestCase):
    def test_workflow_wires_each_output_and_result_to_its_own_job(self):
        quick = JOBS["quick"]
        self.assertNotIn("if", quick)
        self.assertEqual(quick["steps"][0]["with"]["fetch-depth"], "2")
        self.assertEqual(quick["steps"][1]["id"], "scope")
        self.assertEqual(quick["steps"][1]["shell"], "bash")
        self.assertEqual(quick["steps"][1]["env"], {
            "BASE_SHA": "${{ github.event.pull_request.base.sha }}",
            "HEAD_SHA": "${{ github.event.pull_request.head.sha }}",
        })
        self.assertEqual(CI["permissions"], {"contents": "read"})
        self.assertEqual(CI["on"]["push"]["branches"], ["main"])
        self.assertEqual(set(CI["on"]["push"]), {"branches"})
        self.assertIn("workflow_dispatch", CI["on"])
        self.assertNotIn("paths", CI["on"]["pull_request"])
        self.assertNotIn("paths-ignore", CI["on"]["pull_request"])
        gate = JOBS["test"]
        self.assertEqual(gate["if"], "always()")
        self.assertEqual(set(gate["needs"]), {"quick", *GROUPS.values()})
        step, = gate["steps"]
        self.assertNotIn("if", step)
        self.assertEqual(step["env"]["QUICK_RESULT"], "${{ needs.quick.result }}")
        for key, job in GROUPS.items():
            self.assertEqual(quick["outputs"][key], "${{ steps.scope.outputs." + key + " }}")
            self.assertEqual(JOBS[job]["needs"], "quick")
            self.assertEqual(JOBS[job]["if"], f"needs.quick.outputs.{key} == 'true'")
            self.assertEqual(step["env"][key.upper() + "_REQUIRED"], "${{ needs.quick.outputs." + key + " }}")
            self.assertEqual(step["env"][key.upper() + "_RESULT"], "${{ needs." + job + ".result }}")
        for key in ("native", "plugin", "brand", "artifact-transfer"):
            for check in JOBS[key]["steps"]:
                self.assertNotIn("if", check)
        for job in JOBS.values():
            for entry in [job, *job["steps"]]:
                self.assertEqual(entry.get("continue-on-error", "false"), "false")

    def gate(self, **env):
        return subprocess.run(["/bin/bash", "-e", "-c", JOBS["test"]["steps"][0]["run"]],
                              capture_output=True, env=env).returncode == 0

    def test_only_explicitly_unneeded_pr_jobs_can_skip(self):
        for flags in itertools.product((True, False), repeat=len(GROUPS)):
            env = dict(GITHUB_EVENT_NAME="pull_request", QUICK_RESULT="success")
            for key, required in zip(GROUPS, flags):
                env[key.upper() + "_REQUIRED"] = str(required).lower()
                env[key.upper() + "_RESULT"] = "success" if required else "skipped"
            self.assertTrue(self.gate(**env))
            for event in ("push", "workflow_dispatch"):
                self.assertEqual(self.gate(**{**env, "GITHUB_EVENT_NAME": event}), all(flags))
            for key, expected in env.items():
                if key == "GITHUB_EVENT_NAME":
                    continue
                invalid = ("", "invalid") if key.endswith("_REQUIRED") else ("failure", "cancelled", "skipped", "success")
                for value in invalid:
                    if value != expected:
                        with self.subTest(flags=flags, key=key, value=value):
                            self.assertFalse(self.gate(**{**env, key: value}))
