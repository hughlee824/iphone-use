import importlib.util
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import textwrap
import unittest
from unittest.mock import patch

import yaml


ROOT = Path(__file__).resolve().parents[2]
WORKFLOWS = ROOT / '.github/workflows'
WORKFLOW = WORKFLOWS / 'publish-verified-release.yml'
CHECKS = [textwrap.dedent(block) for block in re.findall(
    r"python3 - <<'PY'\n(.*?)\n          PY", WORKFLOW.read_text(), re.S)]
SPEC = importlib.util.spec_from_file_location('require_ci', ROOT / 'scripts/release/require-ci.py')
ci = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(ci)


class PublicationCITests(unittest.TestCase):
    sha = 'a' * 40
    push = {'event': 'push', 'head_branch': 'main', 'head_sha': sha, 'status': 'completed',
            'conclusion': 'success', 'id': 17, 'run_attempt': 2}
    manual = {**push, 'event': 'workflow_dispatch', 'id': 21, 'run_attempt': 3}

    def jobs(self, **outcomes):
        return {'total_count': len(ci.JOBS), 'jobs': [
            {'name': name, 'head_sha': self.sha, 'status': 'completed', 'conclusion': outcomes.get(name, 'success')}
            for name in sorted(ci.JOBS)]}

    def check(self, *responses, verify_only=False):
        args = ['require-ci.py'] + (['--verify-only'] if verify_only else [])
        with patch.dict(os.environ, GITHUB_REPOSITORY='owner/repo', GITHUB_SHA=self.sha), \
                patch.object(sys, 'argv', args), \
                patch.object(subprocess, 'check_output', side_effect=map(json.dumps, responses)) as gh:
            ci.main()
        return [call.args[0] for call in gh.call_args_list]

    def test_full_push_or_one_full_manual_attempt_for_the_same_commit(self):
        push = {'workflow_runs': [self.push]}
        manual = {'workflow_runs': [self.manual]}
        get = ['gh', 'api', '--method', 'GET']
        base = 'repos/owner/repo/actions/'
        runs = [*get, base + 'workflows/ci.yml/runs', '-f', 'branch=main', '-f', f'head_sha={self.sha}']
        push_calls = [[*runs, '-f', 'event=push', '-f', 'per_page=1'],
                      [*get, base + 'runs/17/attempts/2/jobs']]
        self.assertEqual(self.check(push, verify_only=True), push_calls[:1])
        self.assertEqual(self.check(push, self.jobs()), push_calls)
        self.assertEqual(self.check(push, self.jobs(native='skipped'), manual, self.jobs()), [
            *push_calls, [*runs, '-f', 'event=workflow_dispatch', '-f', 'per_page=1'],
            [*get, base + 'runs/21/attempts/3/jobs']])

    def test_neither_an_older_success_nor_a_manual_run_can_bypass_a_bad_push(self):
        partial = [{'workflow_runs': [self.push]}, self.jobs(plugin='skipped')]
        for run, prefix, verify in [(self.push, [], False), (self.push, [], True), (self.manual, partial, False)]:
            for field, value in [('head_sha', 'c' * 40), ('head_branch', 'feature'), ('conclusion', 'failure'),
                                 ('status', 'in_progress'), ('event', 'pull_request')]:
                with self.subTest(run=run, field=field, verify=verify), self.assertRaises(SystemExit):
                    self.check(*prefix, {'workflow_runs': [{**run, field: value}, run]}, verify_only=verify)
            with self.assertRaises(SystemExit):
                self.check(*prefix, {'workflow_runs': []}, verify_only=verify)

    def test_rejects_incomplete_or_inconsistent_push_and_manual_jobs(self):
        push = {'workflow_runs': [self.push]}
        # A manual run missing a different job must not fill the gap by combining runs.
        manual = [push, self.jobs(native='skipped'), {'workflow_runs': [self.manual]}]
        for prefix in ([push], manual):
            for change in ({'name': 'test'}, {'head_sha': 'c' * 40}, {'status': 'queued'},
                           {'conclusion': 'failure'}, {'conclusion': 'cancelled'}):
                jobs = self.jobs()
                jobs['jobs'][0].update(change)
                with self.subTest(prefix=prefix, change=change), self.assertRaises(SystemExit):
                    self.check(*prefix, jobs)
            missing = self.jobs()
            missing['jobs'].pop()
            for jobs in [missing, self.jobs(quick='skipped'), self.jobs(test='skipped')]:
                with self.assertRaises(SystemExit):
                    self.check(*prefix, jobs)
        with self.assertRaises(SystemExit):
            self.check(*manual, self.jobs(plugin='skipped'))

    def test_all_publishers_require_ci_before_publishing(self):
        workflow = yaml.load((WORKFLOWS / 'ci.yml').read_text(), Loader=yaml.BaseLoader)
        self.assertEqual(set(workflow['jobs']), ci.JOBS)
        for name in ('skill', 'dsh', 'verified-release'):
            path = WORKFLOWS / f'publish-{name}.yml'
            workflow = yaml.load(path.read_text(), Loader=yaml.BaseLoader)
            self.assertEqual(set(workflow['on']), {'workflow_dispatch'})
            job = workflow['jobs']['publish']
            self.assertEqual(job['permissions']['actions'], 'read')
            steps = job['steps']
            guard, = [step for step in steps if 'require-ci.py' in step.get('run', '')]
            command = 'python3 scripts/release/require-ci.py'
            publish = 'gh release edit'
            if name != 'verified-release':
                command += " ${{ inputs.verify_only && '--verify-only' || '' }}"
                publish = 'npm publish'
            self.assertEqual(guard['run'], command)
            self.assertNotIn('if', guard)
            self.assertNotIn('continue-on-error', guard)
            release, = [step for step in steps if step.get('run', '').startswith(publish)]
            self.assertLess(steps.index(guard), steps.index(release))
            if name != 'verified-release':
                self.assertEqual(release['if'], '${{ !inputs.verify_only }}')


class VerifiedPublicationTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.sha = 'a' * 40
        self.env = dict(os.environ, RUNNER_TEMP=str(self.root), VERSION='0.3.8',
                        GITHUB_SHA=self.sha, ARCHIVE_SHA256='b' * 64,
                        ACCEPTANCE_SUMMARY='Runner and standard navigation verified; no submissions.')
        self.draft = {'isDraft': True, 'targetCommitish': self.sha,
                      'body': '## Changes\nGuard recovery fixed.\n\n## Local device acceptance — pending\nPending.\n\n## Installation\nInstructions.\n'}
        self.verified = {'version': '0.3.8', 'sourceCommit': self.sha, 'sha256': 'b' * 64}
        self.write('draft.json', self.draft)
        self.write('verified.json', self.verified)
        (self.root / 'tag-refs.txt').write_text('')

    def write(self, name, value):
        (self.root / name).write_text(json.dumps(value))

    def run_check(self, index, success=True, **env):
        result = subprocess.run([sys.executable, '-c', CHECKS[index]],
                                env={**self.env, **env}, capture_output=True, text=True)
        self.assertEqual(result.returncode == 0, success, result.stderr)
        return result

    def test_inputs_reject_unaccepted_or_unsafe_versions_and_digests(self):
        self.run_check(0)
        for values in [{'VERSION': '../0.3.8'}, {'VERSION': '0.3.8;echo bad'},
                       {'VERSION': '0.3.8-rc.1'}, {'ARCHIVE_SHA256': 'bad'},
                       {'ACCEPTANCE_SUMMARY': '  '}]:
            self.run_check(0, False, **values)

    def test_publication_requires_exact_successful_main_draft_and_matching_existing_tag(self):
        self.run_check(1)  # GitHub may create the tag only when the draft is published.
        for ref in [f'{self.sha}\trefs/tags/v0.3.8\n',
                    f'{"c" * 40}\trefs/tags/v0.3.8\n{self.sha}\trefs/tags/v0.3.8^{{}}\n']:
            (self.root / 'tag-refs.txt').write_text(ref)
            self.run_check(1)
        (self.root / 'tag-refs.txt').write_text(f'{"c" * 40}\trefs/tags/v0.3.8\n')
        self.run_check(1, False)
        (self.root / 'tag-refs.txt').write_text('')
        for field, value in [('isDraft', False), ('targetCommitish', 'main')]:
            self.write('draft.json', {**self.draft, field: value})
            self.run_check(1, False)

    def test_archive_identity_and_acceptance_notes_are_bound_to_verified_artifact(self):
        self.run_check(2)
        notes = (self.root / 'notes.md').read_text()
        self.assertIn(self.env['ARCHIVE_SHA256'], notes)
        self.assertIn(self.env['ACCEPTANCE_SUMMARY'], notes)
        self.assertIn('## Local device acceptance — passed', notes)
        self.assertTrue(notes.endswith('## Installation\nInstructions.\n'))
        for field in ['version', 'sourceCommit', 'sha256']:
            self.write('verified.json', {**self.verified, field: 'mismatch'})
            self.run_check(2, False)

    def test_acceptance_states_replace_only_the_acceptance_section(self):
        prefix = ('## Changes\nKeep changes.\n\n### Installation and Runner\nKeep upgrade advice.\n\n')
        suffix = ('## Limitations\nKeep limitations.\n\n## Installation\nKeep instructions.\n')
        for state in ['pending', 'passed', 'passed within the tested scope', 'pending device checks']:
            with self.subTest(state=state):
                body = prefix + f'## Local device acceptance — {state}\nOld acceptance.\n\n' + suffix
                self.write('draft.json', {**self.draft, 'body': body})
                self.run_check(2)
                notes = (self.root / 'notes.md').read_text()
                expected = ('## Local device acceptance — passed\n\n'
                            + self.env['ACCEPTANCE_SUMMARY'] + '\n\n'
                            + f"Accepted archive SHA-256: `{self.env['ARCHIVE_SHA256']}`. Published without rebuilding.\n\n")
                self.assertEqual(notes, prefix + expected + suffix)

    def test_missing_duplicate_or_invalid_sections_fail_without_notes(self):
        acceptance = '## Local device acceptance — passed\nAccepted.\n\n'
        installation = '## Installation\nInstructions.\n'
        cases = {
            'missing acceptance': installation,
            'missing installation': acceptance,
            'duplicate acceptance': acceptance + acceptance + installation,
            'mixed duplicate acceptance': self.draft['body'] + acceptance,
            'scoped duplicate acceptance': acceptance + '## Local device acceptance — passed within scope\n' + installation,
            'duplicate installation': acceptance + installation + installation,
            'installation before acceptance': installation + acceptance,
            'installation prefix only': acceptance + '## Installation and Runner\nNot the installation section.\n',
            'nested acceptance only': '#' + acceptance + installation,
            'unknown status': '## Local device acceptance — failed\n' + installation,
            'status prefix only': '## Local device acceptance — passedness\n' + installation,
        }
        for name, body in cases.items():
            with self.subTest(case=name):
                self.write('draft.json', {**self.draft, 'body': body})
                result = self.run_check(2, False)
                self.assertNotIn('Traceback', result.stderr)
                self.assertFalse((self.root / 'notes.md').exists())


if __name__ == '__main__':
    unittest.main()
