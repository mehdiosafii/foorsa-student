#!/usr/bin/env python3
"""Turns this checkout of Foorsa Student into the public app, Foorsa: Study in China.

  python3 public-app/apply.py

The two apps are one source: the same shell around the same portal. This gives the checkout the
public app's identity (name, bundle id, icon, version, what it says when it asks for a permission)
and takes out what it does not have (push notifications and calls that ring a closed phone: it is not
registered with Firebase), and lets it sign in with Apple and, through the phone's browser, with
Google. Run by the release workflows on their own checkout, or on a copy to try
it; never commit what it changes (`git checkout .` puts it back).

Every place it changes must be there exactly as expected, or it stops: a file that moved on must not
quietly ship an app with the other one's name.
"""
import json
import plistlib
import re
import shutil
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
NAME = 'Foorsa'
STUDENT_NAME = 'Foorsa Student'
BUNDLE_ID = 'ma.foorsa.studyinchina'
STUDENT_BUNDLE_ID = 'ma.foorsa.foorsaStudent'
STUDENT_PACKAGE = 'ma.foorsa'
# What the phone's browser comes back on after Google's page: `signInScheme` in social_sign_in.dart.
SIGN_IN_SCHEME = 'foorsastudy'
VERSION = re.compile(r'^version: (\d+\.\d+\.\d+\+\d+)$', re.M)


SIGN_IN_ACTIVITY = f'''        <!-- The phone's browser comes back here from Google's sign-in (lib/src/social_sign_in.dart). -->
        <activity
            android:name="com.linusu.flutter_web_auth_2.CallbackActivity"
            android:exported="true"
            android:taskAffinity="">
            <intent-filter android:label="flutter_web_auth_2">
                <action android:name="android.intent.action.VIEW"/>
                <category android:name="android.intent.category.DEFAULT"/>
                <category android:name="android.intent.category.BROWSABLE"/>
                <data android:scheme="{SIGN_IN_SCHEME}"/>
            </intent-filter>
        </activity>
'''


# What this app collects, linked to the person and for what: Apple's privacy manifest, and the same
# answers in App Store Connect (README, "App Privacy"). A person who signs up may be contacted by
# Foorsa about studying in China, which Apple counts as marketing. Never for tracking.
WORKS, CONTACTS = 'AppFunctionality', 'DeveloperAdvertising'
COLLECTED = {
    'Name': (True, [WORKS, CONTACTS]),
    'EmailAddress': (True, [WORKS, CONTACTS]),
    'PhoneNumber': (True, [CONTACTS]),  # Only from somebody who leaves it to be called.
    'CoarseLocation': (True, [WORKS, CONTACTS]),  # The country of the connection, nothing nearer.
    'UserID': (True, [WORKS]),
    'ProductInteraction': (True, [WORKS]),
    'OtherUserContent': (True, [WORKS]),  # The HSK tutor of a Foorsa student, with the next one.
    'AudioData': (True, [WORKS]),
    'CrashData': (False, [WORKS]),
}


class Unexpected(SystemExit):
    pass


def replace(path, old, new, times):
    text = path.read_text(encoding='utf-8')
    found = text.count(old)
    if found != times:
        raise Unexpected(f'{path}: expected {old!r} {times} time(s), found {found}. Bring public-app/apply.py up to date.')
    path.write_text(text.replace(old, new), encoding='utf-8')


def version():
    match = VERSION.search((HERE / 'version.yaml').read_text(encoding='utf-8'))
    if not match:
        raise Unexpected('public-app/version.yaml must say version: 1.0.0+1')
    return match.group(1)


def words(language):
    return json.loads((HERE / 'ios' / f'{language}.json').read_text(encoding='utf-8'))


def shared(root):
    pubspec = root / 'pubspec.yaml'
    text, count = VERSION.subn(f'version: {version()}', pubspec.read_text(encoding='utf-8'))
    if count != 1:
        raise Unexpected(f'{pubspec}: expected one version line, found {count}')
    pubspec.write_text(text, encoding='utf-8')
    replace(root / 'lib/src/config.dart', "bool.fromEnvironment('FOORSA_PUBLIC_APP', defaultValue: false)",
            "bool.fromEnvironment('FOORSA_PUBLIC_APP', defaultValue: true)", 1)


def ios(root):
    runner = root / 'ios/Runner'
    # Three configurations of the app and three of its tests.
    project = root / 'ios/Runner.xcodeproj/project.pbxproj'
    replace(project, STUDENT_BUNDLE_ID, BUNDLE_ID, 6)
    # Foorsa Student's release signs with its own profile. This one is signed by Apple in the cloud
    # (public-testflight.yml), as the Foorsa CRM app is.
    for setting in ('"CODE_SIGN_STYLE[sdk=iphoneos*]" = Manual;',
                    '"CODE_SIGN_IDENTITY[sdk=iphoneos*]" = "Apple Distribution";',
                    '"PROVISIONING_PROFILE_SPECIFIER[sdk=iphoneos*]" = "Foorsa Student App Store";'):
        replace(project, f'\t\t\t\t{setting}\n', '', 1)

    info_path = runner / 'Info.plist'
    info = plistlib.loads(info_path.read_bytes())
    if info.get('CFBundleDisplayName') != STUDENT_NAME:
        raise Unexpected('Info.plist: the display name is not Foorsa Student')
    info['CFBundleDisplayName'] = NAME
    # The short name too: iOS's own questions for "Continue with Apple" and "Continue with Google" name
    # the app by it, and asked for "foorsa_student" in build 2.
    info['CFBundleName'] = NAME
    # No push and no call that rings a closed phone, so nothing runs in the background. The app
    # delegate starts PushKit only where `voip` is listed.
    info.pop('UIBackgroundModes')
    english = words('en')
    asked = {key for key in info if key.endswith('UsageDescription')}
    if asked != set(english):
        raise Unexpected(f'Info.plist asks for {sorted(asked ^ set(english))}, which public-app/ios/*.json does not match')
    info.update(english)
    left = [key for key, value in info.items() if isinstance(value, str) and STUDENT_NAME in value]
    if left:
        raise Unexpected(f'Info.plist still says {STUDENT_NAME} in {left}')
    info_path.write_bytes(plistlib.dumps(info, sort_keys=False))
    for language in ('fr', 'ar'):
        translated = words(language)
        if set(translated) != asked:
            raise Unexpected(f'public-app/ios/{language}.json does not say what en.json says')
        lines = ''.join(f'"{key}" = {json.dumps(value, ensure_ascii=False)};\n\n' for key, value in translated.items())
        (runner / f'{language}.lproj/InfoPlist.strings').write_text(lines, encoding='utf-8')

    entitlements_path = runner / 'Runner.entitlements'
    entitlements = plistlib.loads(entitlements_path.read_bytes())
    entitlements.pop('aps-environment')
    # "Continue with Apple" (AppleSignIn.swift). The bundle id carries the same capability
    # (public-testflight.yml).
    entitlements['com.apple.developer.applesignin'] = ['Default']
    entitlements_path.write_bytes(plistlib.dumps(entitlements, sort_keys=False))

    privacy_path = runner / 'PrivacyInfo.xcprivacy'
    privacy = plistlib.loads(privacy_path.read_bytes())
    if privacy['NSPrivacyTracking']:
        raise Unexpected('PrivacyInfo.xcprivacy says the app tracks people')
    prefix = 'NSPrivacyCollectedDataType'
    privacy[f'{prefix}s'] = [
        {prefix: f'{prefix}{kind}', f'{prefix}Linked': linked, f'{prefix}Tracking': False,
         f'{prefix}Purposes': [f'{prefix}Purpose{purpose}' for purpose in purposes]}
        for kind, (linked, purposes) in COLLECTED.items()]
    privacy_path.write_bytes(plistlib.dumps(privacy, sort_keys=False))

    # The document camera's own words, a table keyed by its English: both files together.
    replace(runner / 'DocumentScanner.swift', STUDENT_NAME, NAME, 2)
    replace(runner / 'ScannerGeometry.swift', STUDENT_NAME, NAME, 3)

    icons = runner / 'Assets.xcassets/AppIcon.appiconset'
    shutil.rmtree(icons)
    shutil.copytree(HERE / 'icons/AppIcon.appiconset', icons)


def android(root):
    app = root / 'android/app'
    replace(app / 'build.gradle', f'applicationId = "{STUDENT_PACKAGE}"', f'applicationId = "{BUNDLE_ID}"', 1)
    replace(app / 'src/main/AndroidManifest.xml', f'android:label="{STUDENT_NAME}"', f'android:label="{NAME}"', 1)
    manifest = app / 'src/main/AndroidManifest.xml'
    # Google's sign-in opens over the app in a browser tab, and somebody may leave it for the code in
    # their mail. With Foorsa Student's singleTask, coming back by the app's icon would close the tab.
    replace(manifest, 'android:launchMode="singleTask"', 'android:launchMode="singleTop"', 1)
    replace(manifest, '    </application>\n', SIGN_IN_ACTIVITY + '    </application>\n', 1)
    # Firebase's file names the apps it knows, and the build stops on one it does not. Without the
    # file the Firebase plugin is left out (the last line of build.gradle).
    (app / 'google-services.json').unlink()
    res = app / 'src/main/res'
    for picture in sorted((HERE / 'icons/android').glob('*/*.png')):
        target = res / picture.relative_to(HERE / 'icons/android')
        if not target.exists():
            raise Unexpected(f'{target} is not in Foorsa Student: its icon is made another way now')
        shutil.copyfile(picture, target)
    replace(res / 'values/colors.xml', '<color name="ic_launcher_background">#FFFFFF</color>',
            '<color name="ic_launcher_background">#112945</color>', 1)
    notes = root / 'android/play-release-notes'
    shutil.rmtree(notes)
    shutil.copytree(HERE / 'play-release-notes', notes)


def main(root):
    shared(root)
    ios(root)
    android(root)
    print(f'This checkout is now {NAME} ({BUNDLE_ID}) {version()}.')


if __name__ == '__main__':
    main(Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else HERE.parent)
