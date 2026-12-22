"""public-app/apply.py on a copy of the files it changes: every identity of Foorsa Student is gone, and
nothing of what the public app does not have is left.

  python3 -m unittest discover -s public-app/tests
"""
import importlib.util
import json
import plistlib
import re
import shutil
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PUBLIC = ROOT / 'public-app'
spec = importlib.util.spec_from_file_location('apply', PUBLIC / 'apply.py')
apply = importlib.util.module_from_spec(spec)
spec.loader.exec_module(apply)

COPIED = ['pubspec.yaml', 'lib', 'ios/Runner', 'ios/Runner.xcodeproj', 'android/app', 'android/play-release-notes']


def png(path):
    head = path.read_bytes()[:26]
    return int.from_bytes(head[16:20], 'big'), int.from_bytes(head[20:24], 'big'), head[25]


class Applied(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory()
        cls.root = Path(cls.temp.name)
        for name in COPIED:
            source, target = ROOT / name, cls.root / name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copytree(source, target) if source.is_dir() else shutil.copyfile(source, target)
        apply.main(cls.root)

    @classmethod
    def tearDownClass(cls):
        cls.temp.cleanup()

    def text(self, name):
        return (self.root / name).read_text(encoding='utf-8')

    def test_no_identity_of_foorsa_student_is_left(self):
        for path in self.root.rglob('*'):
            # The Firebase file is still a resource of the Xcode project and is never read: the app
            # does not start Firebase.
            if path.suffix not in ('.swift', '.plist', '.strings', '.xml', '.gradle', '.pbxproj', '.entitlements') or path.name == 'GoogleService-Info.plist':
                continue
            with self.subTest(path.relative_to(self.root).as_posix()):
                lines = [line.strip() for line in path.read_text(encoding='utf-8').splitlines()
                         if 'ma.foorsa.foorsaStudent' in line or 'Foorsa Student' in line]
                self.assertEqual(lines, [])

    def test_the_app_knows_it_is_the_public_one(self):
        self.assertIn("bool.fromEnvironment('FOORSA_PUBLIC_APP', defaultValue: true)", self.text('lib/src/config.dart'))
        self.assertIn('FoorsaStudyApp', self.text('lib/src/config.dart'))
        # Every place that names the app reads the one constant.
        for path in (self.root / 'lib').rglob('*.dart'):
            for line in path.read_text(encoding='utf-8').splitlines():
                if 'Foorsa Student' in line and not line.strip().startswith('//'):
                    self.assertIn('publicApp ?', line, f'{path.name}: {line.strip()}')

    def test_iphone(self):
        info = plistlib.loads((self.root / 'ios/Runner/Info.plist').read_bytes())
        self.assertEqual(info['CFBundleDisplayName'], 'Foorsa')
        self.assertNotIn('UIBackgroundModes', info)
        self.assertEqual(self.text('ios/Runner.xcodeproj/project.pbxproj').count('= ma.foorsa.studyinchina;'), 3)
        entitlements = plistlib.loads((self.root / 'ios/Runner/Runner.entitlements').read_bytes())
        self.assertNotIn('aps-environment', entitlements)
        self.assertEqual(entitlements['com.apple.developer.associated-domains'], ['webcredentials:student.foorsa.ma'])
        for language in ('fr', 'ar'):
            strings = dict(re.findall(r'^"(\w+)" = "(.*)";$', self.text(f'ios/Runner/{language}.lproj/InfoPlist.strings'), re.M))
            self.assertEqual(set(strings), {key for key in info if key.endswith('UsageDescription')})
        icons = self.root / 'ios/Runner/Assets.xcassets/AppIcon.appiconset'
        for image in json.loads((icons / 'Contents.json').read_text())['images']:
            # Colour type 2: no transparency, which Apple refuses in an icon.
            self.assertEqual(png(icons / image['filename']), (1024, 1024, 2))

    def test_android(self):
        gradle = self.text('android/app/build.gradle')
        self.assertIn('applicationId = "ma.foorsa.studyinchina"', gradle)
        # The code keeps its package: the manifest's .MainActivity is found through it.
        self.assertIn('namespace = "ma.foorsa.student"', gradle)
        self.assertFalse((self.root / 'android/app/google-services.json').exists())
        self.assertIn('android:label="Foorsa"', self.text('android/app/src/main/AndroidManifest.xml'))

    def test_the_version_is_its_own(self):
        self.assertRegex(self.text('pubspec.yaml'), rf'(?m)^version: {re.escape(apply.version())}$')

    def test_a_file_that_moved_on_stops_it(self):
        with self.assertRaises(SystemExit):
            apply.main(self.root)  # applied already: nothing is where it was


class Store(unittest.TestCase):
    """The words for the two stores, within what each takes."""

    def files(self, store):
        folders = sorted(path for path in (PUBLIC / 'store' / store).iterdir() if path.is_dir())
        self.assertTrue(folders)
        return folders

    def test_app_store(self):
        limits = {'name': 30, 'subtitle': 30, 'promotional-text': 170, 'keywords': 100, 'description': 4000}
        for folder in self.files('app-store'):
            for name, limit in limits.items():
                with self.subTest(f'{folder.name}/{name}'):
                    text = (folder / f'{name}.txt').read_text(encoding='utf-8').strip()
                    self.assertTrue(0 < len(text) <= limit, len(text))
                    # App Review refuses App Store text that names another platform.
                    self.assertNotRegex(text, r'(?i)android|google play')
            keywords = (folder / 'keywords.txt').read_text(encoding='utf-8').strip()
            self.assertNotIn(', ', keywords)
        self.assertLessEqual(len((PUBLIC / 'store/app-store/review-notes.txt').read_text(encoding='utf-8')), 4000)

    def test_google_play(self):
        limits = {'title': 30, 'short-description': 80, 'full-description': 4000}
        for folder in self.files('google-play'):
            for name, limit in limits.items():
                with self.subTest(f'{folder.name}/{name}'):
                    text = (folder / f'{name}.txt').read_text(encoding='utf-8').strip()
                    self.assertTrue(0 < len(text) <= limit, len(text))
                    self.assertNotRegex(text, r'(?i)iphone|app store')
        for notes in (PUBLIC / 'play-release-notes').glob('*.txt'):
            self.assertLessEqual(len(notes.read_text(encoding='utf-8').strip()), 500)

    def test_every_listing_says_foorsa_is_no_government_office(self):
        # "Study in China" is also what China's own scholarship office calls its site.
        said = {'en': 'not affiliated with', 'fr': 'pas affilié', 'ar': 'لا يتبع'}
        for store, name in (('app-store', 'description'), ('google-play', 'full-description')):
            for folder in self.files(store):
                self.assertIn(said[folder.name[:2]], (folder / f'{name}.txt').read_text(encoding='utf-8'), f'{store}/{folder.name}')


if __name__ == '__main__':
    unittest.main()
