# Foorsa: Study in China, the public app

The app anybody can find and use. It is Foorsa Student's source with another identity: the same shell
around the same portal (student.foorsa.ma), which offers a free account when it is opened from this
app. Foorsa Student stays as it is: unlisted, for Foorsa's own students.

| | |
|---|---|
| Name in the stores | Foorsa: Study in China |
| Name under the icon | Foorsa |
| iPhone bundle id | `ma.foorsa.studyinchina` |
| Android package | `ma.foorsa.studyinchina` |
| Version | `public-app/version.yaml`, its own |

What a free account opens, what is locked and who is a Foorsa member are decided by the portal
(foorsa-reward, CLAUDE.md, "Foorsa: Study in China, the public app"), so they change without a release
here. The portal knows this app by `FoorsaStudyApp` in the User-Agent (`AppConfig.userAgentProduct`).

## How it is made

`apply.py` changes a checkout before it is built: name, bundle id, package, version, icon, what it
says when it asks for a permission, release notes, and `AppConfig.publicApp`. The release workflows run
it on their own checkout; **never commit what it changes**. It stops when a file is not as it expects,
so an app never ships half renamed: when it does, bring it up to date with the file that moved.

What this app does not have, on purpose:

- **Push notifications, and calls that ring a closed phone.** It is not registered with Firebase or
  with Apple's push. A member's adviser call rings while the app is open. The adhan and the calendar's
  reminders are the phone's own notifications and work.
- **The onboarding and the permissions reminder.** The first screen is the portal's sign-up; each tool
  asks for what it needs when it is used.

Try it on a phone or simulator without changing anything:
`flutter run --dart-define=FOORSA_PUBLIC_APP=true` (it keeps Foorsa Student's id and icon).

Checks:

```bash
python3 -m unittest discover -s public-app/tests
flutter test --dart-define=FOORSA_PUBLIC_APP=true public-app/tests
```

`make_icons.py` makes every icon from Foorsa Student's artwork.

## Releases

Raise `version:` in `public-app/version.yaml` on `main`, and only that:

- `public-testflight.yml` builds the iPhone app, signs it in the cloud, uploads it to TestFlight and
  gives the "Foorsa team" group access. Until the App Store Connect record exists it builds, signs and
  ends with a warning; after creating the record, start it with Run workflow in the Actions tab. When
  GitHub has no Mac free, `testflight-retry.yml` asks again until it gets one.
- `google-play.yml` (`public-version`, `public-publish`) builds the Android bundle and sends it to
  internal testing. Until the Play Console app exists it saves the bundle and ends with a warning.
  From internal testing, a release is sent to production in Play Console.

A change to the shared source reaches this app only when its own version is raised. Never raise it only
to follow Foorsa Student: raise it when something changed for the people who use this one.

## One-time store setup

Only an account holder can do these; Apple's and Google's APIs cannot.

**App Store Connect**

1. Apps, +, New App: iOS, name "Foorsa: Study in China", language English (U.S.), bundle id
   `ma.foorsa.studyinchina` (the workflow registers it on its first upload run), SKU `foorsa-study-in-china`.
2. Actions, Public app TestFlight, Run workflow, for the first build.
3. The words are in `store/app-store/` (English, French, Arabic); the review notes in
   `store/app-store/review-notes.txt`; the icon is in the build.
4. Sign-in information for review: the same demo member as Foorsa Student (Sam Demo).
5. Privacy: the same answers as Foorsa Student, without push tokens. Privacy policy:
   https://student.foorsa.ma/privacy-policy.html. Category: Education, then Travel.
6. **Availability: leave out China mainland.** Its storefront refuses an app that carries CallKit, and
   asks for an ICP filing. Students already in China keep the app from their own country's store.
7. Distribution: Public.

**Play Console**

1. Create app: "Foorsa: Study in China", English (United States), App, Free.
2. Users and permissions: give `play-publisher@foorsa-play-publishing.iam.gserviceaccount.com` release
   access to it.
3. Internal testing: upload by hand the first bundle, the `foorsa-study-in-china-google-play-<commit>`
   artifact of `google-play.yml`. Google takes an app's first bundle no other way.
4. The words are in `store/google-play/`; the icon is `store/app-icon-512.png`.
5. App access: the demo member, and that a free account needs no password. Account deletion:
   https://student.foorsa.ma/delete-account.html.

Both listings say that Foorsa is a private company and not affiliated with the Chinese government: keep
that line. "Study in China" is also the name of official Chinese sites.

## Adding push later

Register `ma.foorsa.studyinchina` in the Firebase project for iPhone and Android, keep the two files
here, let `apply.py` put them in place instead of removing push, sign with `aps-environment`, and turn
`StudentPush.remote` and `push` in `shellCapabilities` back on. foorsa-reward sends to the bundle id of
Foorsa Student only (`STUDENT_APNS_BUNDLE_ID`): it must learn which app a phone registered from.
