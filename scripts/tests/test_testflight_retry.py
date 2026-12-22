"""scripts/testflight_retry.sh: only a release that never got a Mac is asked again."""
import os
import pathlib
import subprocess
import tempfile
import textwrap
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
SCRIPT = ROOT / 'scripts' / 'testflight_retry.sh'

FAKE_GH = textwrap.dedent('''\
    #!/usr/bin/env bash
    if [ "$2" = -X ]; then echo "$4" >> "$CALLS"; exit 0; fi
    case "$2" in
      */contents/pubspec.yaml?ref=main) printf 'version: %s\\n' "$MAIN_VERSION" | base64 ;;
      */contents/pubspec.yaml?ref=*) printf 'version: %s\\n' "$RUN_VERSION" | base64 ;;
      */jobs?*) echo "$JOB" ;;
      *) echo "$RUN" ;;
    esac
''')


class TestFlightRetry(unittest.TestCase):
    def ask(self, job='7 completed cancelled 0 0', run='.github/workflows/testflight.yml main push 1 abc',
            run_version='1.2.45+77', main_version='1.2.45+77'):
        with tempfile.TemporaryDirectory() as folder:
            gh = pathlib.Path(folder) / 'gh'
            gh.write_text(FAKE_GH)
            gh.chmod(0o755)
            calls = pathlib.Path(folder) / 'calls'
            calls.touch()
            result = subprocess.run(['bash', str(SCRIPT)], capture_output=True, text=True, env={
                'PATH': f"{folder}:{os.environ['PATH']}", 'GITHUB_REPOSITORY': 'foorsa/app', 'RUN_ID': '42',
                'CALLS': str(calls), 'JOB': job, 'RUN': run,
                'RUN_VERSION': run_version, 'MAIN_VERSION': main_version})
            return result, calls.read_text().split()

    def test_a_job_that_never_got_a_machine_is_asked_again(self):
        result, calls = self.ask()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(calls, ['repos/foorsa/app/actions/jobs/7/rerun'])

    def test_a_real_failure_a_success_and_a_running_job_are_left_alone(self):
        for job in ('7 completed failure 9 12', '7 completed cancelled 9 3', '7 completed success 9 20',
                    '7 completed skipped 0 0', '7 in_progress none 9 2', '7 queued none 0 0'):
            with self.subTest(job=job):
                result, calls = self.ask(job=job)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(calls, [])

    def test_a_version_main_has_moved_past_is_left_alone(self):
        result, calls = self.ask(main_version='1.2.46+78')
        self.assertEqual((result.returncode, calls), (0, []))

    def test_it_stops_before_githubs_limit(self):
        result, calls = self.ask(run='.github/workflows/testflight.yml main push 45 abc')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(calls, [])

    def test_another_workflow_or_branch_is_refused(self):
        for run in ('.github/workflows/google-play.yml main push 1 abc',
                    '.github/workflows/testflight.yml feature push 1 abc',
                    '.github/workflows/testflight.yml main pull_request 1 abc'):
            with self.subTest(run=run):
                result, calls = self.ask(run=run)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(calls, [])


if __name__ == '__main__':
    unittest.main()
