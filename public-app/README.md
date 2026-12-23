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

- **Anything of a student's file.** A Foorsa student who signs in here has every lesson and recipe, and
  nothing else: documents, contract, payments, chat and calls stay in Foorsa Student. Apple refused
  Foorsa Student twice as an app for one organisation only (guideline 3.2).
- **Push notifications.** It is not registered with Firebase or with Apple's push. The adhan is the
  phone's own notification and works.
- **The onboarding and the permissions reminder.** The first screen is the portal's sign-up; each tool
  asks for what it needs when it is used.

What it has and Foorsa Student does not: **Continue with Google and Continue with Apple**
(`lib/src/social_sign_in.dart`). Google opens in the phone's browser and comes back on `foorsastudy://`
(`apply.py` adds the activity on Android); Apple's own sheet, on an iPhone or iPad only, is
`ios/Runner/AppleSignIn.swift`, with the entitlement `apply.py` adds and the capability the release
workflow turns on for the bundle id. The app only hands the page a one-time code: the server reads it, and a
button shows only while the server has that way switched on (foorsa-reward, `STUDY_GOOGLE_CLIENT_ID` and
`STUDY_APPLE_SIGN_IN`).

Try it on a phone or simulator without changing anything:
`flutter run --dart-define=FOORSA_PUBLIC_APP=true` (it keeps Foorsa Student's id and icon, so neither
Google nor Apple can bring the sign-in back to it).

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

1. Done on 23 Dec 2026 (app 6851230038). Apps, +, New App: iOS, name "Foorsa: Study in China", language English (U.S.), bundle id
   `ma.foorsa.studyinchina` (the workflow registers it on its first upload run), SKU `foorsa-study-in-china`.
2. Actions, Public app TestFlight, Run workflow, for the first build.
3. The listing is written from this repository: `.github/workflows/public-app-listing.yml`, action `fill`
   (or a push to `main` that changes `.github/public-app-listing-request.txt`) sends the words, the
   pictures, the categories, the notes and the contact for App Review, and puts the newest build on the
   version. It can be asked for again, and never submits anything. `submit`, asked for the same way once
   everything below is done, sends the version to App Review.
   The words are in `store/app-store/` (English, French, Arabic), with the screenshots in
   `screenshots/<language>/` (`6.9` and `6.3`, the two iPhone displays asked for; made from the real screens by
   foorsa-reward's `scripts/app-store/public-app-screenshots.mjs`); the icon is in the build. Support URL: https://student.foorsa.ma/support.
   Category: Education, then Travel.
4. **App Review information.** `fill` sends `store/app-store/review-notes.txt` with the version and the
   build. Type the sign-in information by hand: the made-up student kept in Foorsa's CRM for the reviewers of this
   app (an address that signs in at once, never written here because it opens the account) and "not needed" as
   its password. The free account is in the notes and needs no password either. Attach the video (below) and
   add to the notes: "An iPhone recording is attached."
5. **App Privacy.** Privacy policy: https://student.foorsa.ma/privacy-policy.html. Collected, linked to the
   person, never for tracking (the same list as `COLLECTED` in `apply.py`):
   - App Functionality **and** Developer's Advertising or Marketing: Name, Email Address, Coarse Location (the
     country of the connection, nothing nearer). Whoever signs up is on Foorsa's list and may be written to
     about studying in China.
   - Developer's Advertising or Marketing: Phone Number, only from somebody who leaves it to be called.
   - App Functionality: User ID, Product Interaction (lessons done), and, for a Foorsa student who uses the
     Chinese tutor, Other User Content and Audio Data.

   Collected, not linked: Crash Data. The phone's own position, what is typed in Translate and what is said in
   its conversations stay on the phone and are not collected.
6. **Age rating.** No to everything that is asked, with two answers to read twice: the app has no
   unrestricted web access and no messages between users; the HSK tutor of a Foorsa student is an AI
   assistant, which the newer questions ask about.
7. **Availability: leave out China mainland.** Its storefront refuses an app that carries CallKit, and
   asks for an ICP filing. Students already in China keep the app from their own country's store.
8. Distribution: Public. The licence agreement must be accepted by the Account Holder before anything
   can be sent.

### The video Apple asks for

On 4 Oct 2026 App Review asked for a recording made on a real iPhone, on the newest iOS, before it looked
at Foorsa Student. Send one with the first submission: Control Centre, Screen Recording, one take of two
or three minutes, notifications off.

1. Open the app from the Home Screen. Show "Continue with Apple" and "Continue with Google", then tap
   "Look around first".
2. Conversion, then Weather, then Qibla (Allow the location), then Adhan: turn on the call to prayer and
   allow notifications. Explore China: fly to one city.
3. Learn, CSCA: the app asks for an account. Create one with a first name and an email of your own, type
   the code. "Would you like to study in China?" opens: tap Skip.
4. Open HSK, do two cards. Tap a locked level: the sheet opens; tap Not now.
5. Profile, Delete my account, confirm.
6. "Sign in" as the made-up student (his address, "Send me a link"): the locked level is open.

### What App Review asked for before

| Asked | Where it is answered |
|---|---|
| 3.2, is it for one organisation only? (15 Oct, 2 Nov) | The app is usable by anybody with no account; a member only gets more lessons; notes, "Who can use it" |
| 2.1(a), a demo account for every kind of user (15 Oct) | Guest, `app-review@foorsa.test`, the made-up student; notes, "Three ways in" |
| 2.3.3, screenshots of the app in use (15 Oct) | `screenshots/`: tools and lessons, no sign-in or loading screen |
| 2.1, a recording on a real iPhone (4 Oct) | The video above |
| 2.1, purpose, services used, regions, content of others (4 Oct) | Notes |
| 3.1.1, is anything digital sold outside the app? (4 Oct) | Notes; on iPhone a lock leads only to signing in |
| 5.1.1, is every detail asked for needed? (a rule, not asked yet) | The phone number is optional: Skip is on the screen that asks; notes, "Data kept" |
| 5.1.2(i), permission before an AI service | The HSK tutor asks, naming OpenAI; the privacy notice says it |
| 4.8, another sign-in beside Google's (a rule, not asked yet) | "Continue with Apple" stands above it |
| 1.5, a support page that opens (Quiet) | https://student.foorsa.ma/support |

**Play Console**

1. Done on 23 Dec 2026 (app 4972452476002811608): "Foorsa: Study in China", English
   (United States), App, Free.
2. Done. Users and permissions: `play-publisher@foorsa-play-publishing.iam.gserviceaccount.com` may release this
   app.
3. Done. The first bundle went to internal testing through `google-play.yml`, as a draft that Play Console then
   released (no upload by hand was needed). Its testers are an email list in Play Console.
4. Done, saved and not sent for review: the store page in English, French and Arabic. The words are in
   `store/google-play/<language>/`, the icon is `store/app-icon-512.png`, and the banner and the eight phone pictures
   are in `store/google-play/screenshots/<language>/`, made from the App Store's real screens by
   `store/google-play/make_pictures.py`. "AI elements" is answered "do not label": the pictures are screens of the
   app in a drawn frame, and no image generator made them. Category Education, contact@foorsa.ma, foorsa.ma, every
   country. To upload pictures in order, send them one at a time: several at once land in any order.
5. **To do, by a person.** App access ("Informations de connexion"): the demo member (its password is typed by hand)
   and the free account `app-review@foorsa.test`, which needs no password or code. Then Target audience, which waits
   for it, and Content rating, whose IARC terms somebody at Foorsa must accept. Account deletion:
   https://student.foorsa.ma/delete-account.html.
6. Data safety, filled in and saved; it can be sent once Target audience is answered. Encrypted in transit, can be
   deleted on request, nothing shared or sold. Collected: name, email address, approximate location (the country) for app functionality and for marketing; phone number, optional, for
   marketing; user IDs and app interactions for app functionality; crash logs; and, optional, for a Foorsa student
   who uses the Chinese tutor, other in-app messages and voice recordings.

Both listings say that Foorsa is a private company and not affiliated with the Chinese government: keep
that line. "Study in China" is also the name of official Chinese sites.

## Adding push later

Register `ma.foorsa.studyinchina` in the Firebase project for iPhone and Android, keep the two files
here, let `apply.py` put them in place instead of removing push, sign with `aps-environment`, and turn
`StudentPush.remote` and `push` in `shellCapabilities` back on. foorsa-reward sends to the bundle id of
Foorsa Student only (`STUDENT_APNS_BUNDLE_ID`): it must learn which app a phone registered from.
