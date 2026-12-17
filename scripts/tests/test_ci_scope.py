"""Exercise the CI selector and the protected gate with real Git trees."""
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
        self.env = {key: value for key, value in os.environ.items() if not key.startswith(("GIT_", "GITHUB_"))}
        self.env.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1")

    def git(self, repo, *args):
        return subprocess.check_output(["git", "-c", "user.name=Test", "-c", "user.email=test@example.org",
                                        "-c", "commit.gpgsign=false", *args], cwd=repo, env=self.env, text=True).strip()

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
            (["Sources/AppleNativeBridge/AXP/AXPCollection.m", "Tests/NativeTransport/AXPCollectionTests.m",
              "docs/standard-ax.md"], {"native"}),
            (["scripts/brand/package-lock.json"], {"brand"}),
            (["assets/brand/favicon-64.png"], {"native", "plugin", "brand"}),
            (["Runner/Assets.xcassets/AppIcon.appiconset/AppIcon.png"], {"native", "brand"}),
            (["Runner/AppIcon.icon/icon.json", "plugins/iphone-use/codex/server.py"], {"brand", "native", "plugin"}),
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

    def test_manual_dispatch_always_runs_every_group_without_history(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.assertEqual(self.invoke(tmp, "workflow_dispatch", GITHUB_REF="refs/heads/main"),
                             dict.fromkeys(GROUPS, "true"))

    def test_main_push_uses_the_entire_range_and_verifies_the_checkout(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp)

            def commit(path, content="fixture"):
                file = repo / path
                file.parent.mkdir(parents=True, exist_ok=True)
                file.write_text(content)
                self.git(repo, "add", "--", path)
                self.git(repo, "commit", "-qm", "fixture")
                return self.git(repo, "rev-parse", "HEAD")

            def push(before, **overrides):
                head = self.git(repo, "rev-parse", "HEAD")
                refs = dict(GITHUB_REF="refs/heads/main", GITHUB_SHA=head, PUSH_AFTER=head,
                            PUSH_BEFORE=before, PUSH_FORCED="false")
                return self.invoke(repo, "push", **{**refs, **overrides})

            self.git(repo, "init", "-q")
            selector = SCRIPT.relative_to(ROOT)
            base = commit(selector, SCRIPT.read_text())
            native = commit("Sources/Editor.swift")
            self.assertEqual(push(base), dict(native="true", plugin="false", brand="false", artifact="false"))
            plugin = commit("skills/iphone-use/SKILL.md")
            docs = commit("docs/testing.md")
            self.assertEqual(push(plugin), dict.fromkeys(GROUPS, "false"))
            self.assertEqual(push(native), dict(native="false", plugin="true", brand="false", artifact="false"))
            self.assertEqual(push(base), dict(native="true", plugin="true", brand="false", artifact="false"))

            full = dict.fromkeys(GROUPS, "true")
            for before in ("", "0" * 40, "a" * 40, "HEAD^", docs):
                with self.subTest(before=before):
                    self.assertEqual(push(before), full)
            self.assertEqual(push(plugin, PUSH_FORCED="true"), full)
            self.assertEqual(push(plugin, GITHUB_REF="refs/heads/other"), full)
            for override in (dict(PUSH_AFTER=plugin), dict(PUSH_AFTER=plugin, GITHUB_SHA=plugin)):
                with self.assertRaises(subprocess.CalledProcessError):
                    push(plugin, **override)

            self.git(repo, "checkout", "-qb", "other", base)
            other = commit("docs/other.md")
            self.assertEqual(push(docs), full)  # The prior tip exists but is not an ancestor.
            commit(selector, "raise SystemExit('must not run')\n")
            commit("README.md")
            self.assertEqual(push(other), full)

    def test_shallow_merge_deletions_renames_and_unusual_names(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            repo = root / "source"
            repo.mkdir()

            def git(*args):
                return self.git(repo, *args)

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
            expected = dict(native="true", plugin="true", brand="false", artifact="false")
            self.assertEqual(self.invoke(clone, "pull_request", **refs), expected)
            self.assertEqual(self.invoke(repo, "push", GITHUB_REF="refs/heads/main", GITHUB_SHA=merge,
                                         PUSH_AFTER=merge, PUSH_BEFORE=base, PUSH_FORCED="false"), expected)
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
        self.assertEqual(quick["steps"][0]["with"]["fetch-depth"],
                         "${{ github.event_name == 'push' && '0' || '2' }}")
        self.assertEqual(CI["concurrency"]["group"],
                         "ci-${{ github.event_name == 'pull_request' && github.ref || github.run_id }}")
        self.assertEqual(quick["steps"][1]["id"], "scope")
        self.assertEqual(quick["steps"][1]["shell"], "bash")
        self.assertEqual(quick["steps"][1]["env"], {
            "BASE_SHA": "${{ github.event.pull_request.base.sha }}",
            "HEAD_SHA": "${{ github.event.pull_request.head.sha }}",
            "PUSH_BEFORE": "${{ github.event.before }}",
            "PUSH_AFTER": "${{ github.event.after }}",
            "PUSH_FORCED": "${{ toJSON(github.event.forced) }}",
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

    def test_only_explicit_exclusions_on_pr_and_main_push_can_skip(self):
        for flags in itertools.product((True, False), repeat=len(GROUPS)):
            env = dict(QUICK_RESULT="success")
            for key, required in zip(GROUPS, flags):
                env[key.upper() + "_REQUIRED"] = str(required).lower()
                env[key.upper() + "_RESULT"] = "success" if required else "skipped"
            for event, ref in (("push", "refs/heads/other"), ("workflow_dispatch", "refs/heads/main")):
                self.assertEqual(self.gate(GITHUB_EVENT_NAME=event, GITHUB_REF=ref, **env), all(flags))
            for event, ref in (("pull_request", "refs/pull/1/merge"), ("push", "refs/heads/main")):
                context = dict(GITHUB_EVENT_NAME=event, GITHUB_REF=ref)
                self.assertTrue(self.gate(**context, **env))
                for key, expected in env.items():
                    invalid = (("", "invalid") if key.endswith("_REQUIRED")
                               else ("", "failure", "cancelled", "abandoned", "skipped", "success"))
                    for value in invalid:
                        if value != expected:
                            with self.subTest(event=event, flags=flags, key=key, value=value):
                                self.assertFalse(self.gate(**context, **{**env, key: value}))
