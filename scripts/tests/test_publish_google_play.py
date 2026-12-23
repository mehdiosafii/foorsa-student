"""publish_google_play.py against a stand-in for Google Play. Run: python3 -m unittest discover -s scripts/tests"""
import contextlib
import importlib.util
import io
import os
from pathlib import Path
import sys
import tempfile
import types
import unittest
from unittest import mock

SCRIPT = Path(__file__).resolve().parents[1] / 'publish_google_play.py'
DRAFT_ONLY = b'{"error": {"message": "Only releases with status draft may be created on draft app."}}'
HELD = b'{"error": {"message": "Set the query parameter changesNotSentForReview to true."}}'


class HttpError(Exception):
    def __init__(self, status, content=b''):
        super().__init__(content)
        self.resp = types.SimpleNamespace(status=status)
        self.content = content


class Call:
    def __init__(self, answer):
        self.answer = answer

    def execute(self):
        answer = self.answer() if callable(self.answer) else self.answer
        if isinstance(answer, Exception):
            raise answer
        return answer


class Play:
    """Just what the publisher asks of the edits API."""

    def __init__(self, app=True, refuse=None, refuse_when=lambda release, held: False):
        self.app, self.refuse, self.refuse_when = app, refuse, refuse_when
        self.track, self.log = None, []

    def edits(self):
        return self

    def insert(self, packageName, body):
        self.log.append(f'insert {packageName}')
        return Call({'id': 'e1'} if self.app else HttpError(404))

    def tracks(self):
        return self

    def bundles(self):
        return self

    def get(self, **_):
        return Call({'releases': []})

    def upload(self, **_):
        self.log.append('upload')
        return Call({'versionCode': 2})

    def update(self, body, **_):
        self.track = {**body['releases'][0]}
        self.log.append(f"track {self.track['status']}")
        return Call({})

    def validate(self, **_):
        return Call({})

    def commit(self, changesNotSentForReview=False, **_):
        if self.refuse_when(self.track, changesNotSentForReview):
            self.log.append('refused')
            return Call(HttpError(400, self.refuse))
        self.log.append('commit held' if changesNotSentForReview else 'commit')
        return Call({})

    def delete(self, **_):
        self.log.append('delete')
        return Call({})


class Publish(unittest.TestCase):
    def publish(self, play):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        (root / 'pubspec.yaml').write_text('name: foorsa\nversion: 1.0.0+2\n')
        summary = root / 'summary.md'
        google = types.ModuleType('google')
        auth = types.ModuleType('google.auth')
        auth.default = lambda scopes: (None, None)
        google.auth = auth
        modules = {'google': google, 'google.auth': auth}
        for name, parts in {
            'googleapiclient': {},
            'googleapiclient.discovery': {'build': lambda *_, **__: play},
            'googleapiclient.errors': {'HttpError': HttpError},
            'googleapiclient.http': {'MediaFileUpload': lambda *_, **__: None},
        }.items():
            modules[name] = types.ModuleType(name)
            vars(modules[name]).update(parts)
        env = {'PLAY_PACKAGE': 'ma.foorsa.studyinchina', 'PLAY_PROJECT_DIR': str(root), 'PLAY_TRACK': 'internal',
               'GITHUB_STEP_SUMMARY': str(summary), 'GITHUB_SHA': 'abc', 'PLAY_PROMOTE': '', 'PLAY_PROMOTE_VERSION': ''}
        out = io.StringIO()
        with mock.patch.dict(sys.modules, modules), mock.patch.dict(os.environ, env), \
                mock.patch('socket.setdefaulttimeout'), contextlib.redirect_stdout(out):
            spec = importlib.util.spec_from_file_location('publish_google_play_under_test', SCRIPT)
            module = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(module)
            module.main()
        return out.getvalue(), summary.read_text() if summary.exists() else ''

    def test_a_published_app_gets_a_finished_release(self):
        play = Play()
        out, summary = self.publish(play)
        self.assertEqual(play.log, ['insert ma.foorsa.studyinchina', 'upload', 'track completed', 'commit'])
        self.assertNotIn('draft', out + summary)

    def test_an_app_never_published_gets_the_same_bundle_as_a_draft(self):
        play = Play(refuse=DRAFT_ONLY, refuse_when=lambda release, held: release['status'] != 'draft')
        out, summary = self.publish(play)
        self.assertEqual(play.log, ['insert ma.foorsa.studyinchina', 'upload', 'track completed', 'refused',
                                    'track draft', 'commit'])
        self.assertIn('as a draft on the internal track', out)
        self.assertIn('**draft**', summary)

    def test_changes_waiting_in_play_console_hold_the_release_back(self):
        play = Play(refuse=HELD, refuse_when=lambda release, held: not held)
        out, _ = self.publish(play)
        self.assertEqual(play.log[-2:], ['refused', 'commit held'])
        self.assertIn('Send it for review there', out)

    def test_an_app_that_is_not_in_play_console_is_named_and_nothing_fails(self):
        play = Play(app=False)
        out, _ = self.publish(play)
        self.assertEqual(play.log, ['insert ma.foorsa.studyinchina'])
        self.assertIn('no app for ma.foorsa.studyinchina yet', out)

    def test_any_other_refusal_fails_and_throws_the_edit_away(self):
        play = Play(refuse=b'{"error": {"message": "Something else"}}', refuse_when=lambda release, held: True)
        with self.assertRaises(HttpError):
            self.publish(play)
        self.assertEqual(play.log[-1], 'delete')


if __name__ == '__main__':
    unittest.main()
