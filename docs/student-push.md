# How a phone registers for push notifications, and why it would not

The owner, 31 Oct 2026, testing from TestFlight: "i am not receiving
notifications in support". `student_push_devices` in foorsa-reward was empty:
no phone was registered (its id sequence had been used twice, so a phone or
two had once registered and later gone, a sign-out or a token Firebase no
longer knew). Nothing anywhere said why, because every step that could stop a
registration answered the portal with a status the page dropped. By 1 Nov one
Android phone had registered (31 Oct, 23:30 UTC) and still no iPhone, which
points at the iPhone's half of the chain: Apple's token, the push entitlement
and the three-second wait for it (below).

## The chain

1. The portal (`src/portal/studentPush.ts` in foorsa-reward, only in the app)
   asks the shell for its session (`FoorsaShellScannerSession`, which
   publishes `window.__foorsaScannerNonce` into the main frame), then calls
   `FoorsaBridge { action: 'getPushToken', nonce }`.
2. The shell (`_handleBridgeCall`, `shell_page.dart`) checks the trusted
   origin and the session. A call made before the page had the session is
   answered `{ status: 'pending', reason: 'session' }`, the session is handed
   over again, and the page is told (`foorsa-shell-session`), so it asks at
   once rather than after a fixed wait.
3. `StudentPush.token()` (`student_push.dart`) runs `PushRegistration`
   (`push_registration.dart`): Firebase, the permission (the phone's prompt
   the first time), `setAutoInitEnabled(true)` (which registers with APNs on
   iOS), the APNs token (waited for up to 10 s), the FCM token, the PushKit
   token for adviser calls. Each refusal is named:

   | Answer | Crash board (once a day per reason and phone) |
   |---|---|
   | `unconfigured`, `reason: <error type>` | `push: Firebase not configured: <error type>` |
   | `denied` | `push: permission denied` |
   | `pending`, `reason: 'apns'`, `apnsError` | `push: APNs token never arrived[: <Apple's refusal>]` |
   | `error`, `reason: 'token: <code>'` | `push: token failed: <code>` |

   Only the reason is sent (`CrashReports`, `POST /api/portal/client-error`,
   `source: 'shell'`), never a token or an id. The day's reasons are kept in
   `push_problems.json` in the app's support directory.
   **In mainland China** (from 1.2.40, 6 Nov 2026) Google's servers do not
   answer, so the FCM token never comes: the app waits for it at most
   `fcmWait` (20 s), and an iPhone that has Apple's token registers it as
   `apns:<hex>` with its PushKit token instead (`push: token failed: <code>
   (registered with Apple)` on the crash board). foorsa-reward then sends that
   phone's chat, update and test pushes straight to Apple (`apnsPush.service.ts`),
   shaped as Firebase shapes them (`gcm.message_id`), so the taps open the same
   screens; adviser calls ring through PushKit as before. Before, the PushKit
   token was sent only with an FCM token, so a phone installed in China got
   neither. An iPhone with an FCM token also sends `apnsToken`, so the server
   drops its `apns:` row once it reaches Google again. Android has no such way:
   FCM is its only push, and it needs Google. Sign-out's `deleteToken()` waits
   at most 10 s, so nothing queued behind it (the calendar, the adhan) waits on
   Google either.
4. The portal POSTs `/api/portal/push/register`. A refusal is reported from
   the page (`push: register failed <status>`), and for an app build that
   does not report its own reasons (no `push` in `FoorsaShellCapabilities`),
   the page reports what that build answered, marked `(older app build)`.

`FoorsaShellCapabilities` answers `push: 2` (named reasons, `pushStatus`,
`openNotificationSettings`) and, from this build, `appVersion` and `appBuild`,
which Admin Portal › Student App reads to show which build a student runs.

## What was wrong, and what changed

- **A tapped notification opened Home, not the chat, on an iPhone whose app was
  closed** (22 Dec 2026: 3 of 35 openings within 90 s of an alert reached the
  chat; Android 13 of 19). The scene connects before the plugins are
  registered, so `getInitialMessage()` has nothing, and the tap that follows
  went out on `onMessageOpenedApp` before anyone listened. The app delegate now
  keeps the tap (`takeNotificationTap` on `ma.foorsa.student/push`) and the app
  takes it once it runs (`notification_taps.dart`); on iPhones Firebase's own
  two ways are no longer used, so a tap opens one page once. A page asked for
  while the web view starts is asked for again if another one finishes instead
  (`PendingPage`). The portal's own fallback (foorsa-reward
  `chatFromNotification.ts`) stays for older builds.
- **A Firebase that failed once was written off for the app's life**, and a
  local notifications plugin that failed kept Firebase from starting at all
  (one `try` around both). Now each starts on its own, and Firebase is tried
  again by the next registration (at most every 30 s).
- **A registration waited on `getInitialMessage()`**, which the plugin
  resolves only once it has decided whether a notification opened the app. It
  now runs on its own with a 10 s limit; a registration never waits on it.
- **Apple's token was waited for 3 s**, then `pending`, and the page gave up
  after five of those (fifteen seconds in all). The shell waits 10 s, the page
  keeps trying for about five minutes and again on every foreground.
- **Nobody heard Apple refuse the app.** `AppDelegate.swift` now records
  `didFailToRegisterForRemoteNotificationsWithError` and answers it on the
  `ma.foorsa.student/push` channel (`apnsState`), and the shell reports it.
  The likeliest refusal is a build signed without `aps-environment`; see
  below.
- **The iPhone's banners while the app is open never showed, and their taps
  did nothing.** With no delegate of its own, firebase_messaging made itself
  the notification centre's delegate and answered for every notification,
  local ones included, with no banner (its foreground options are off). The
  app delegate is now the delegate, set in `didFinishLaunchingWithOptions`
  before `super` as Apple requires, and Flutter hands each callback to
  firebase_messaging and flutter_local_notifications alike: the "General
  setup" step of flutter_local_notifications' iOS instructions, which the app
  had skipped, as its own example app does it with a UIScene app delegate. The app's own
  banners also set `presentBanner` and `presentList`: since iOS 14
  `presentAlert` alone shows nothing.
- **A test**: `type: 'student_test'` pushes (Profile › Settings › Send me a
  test notification, `POST /api/portal/push/test`) show their fixed sentence
  as a banner even with the app open.

## The push entitlement in TestFlight builds

The App Store build is archived **unsigned** and signed by Apple at export
(cloud signing, README "iOS release build"). Apple's export signs an app with
the entitlements its archived binary carries, kept to what the profile
allows, and an archive that was never signed carries none. The pull request
run of 1 Nov 2026 settled it: the unsigned archive's export had no
`aps-environment`. So every TestFlight build signed this way, from 1.2.18 (48)
to 1.2.30 (61), was an app APNs refuses ("no valid aps-environment entitlement
string found for application"): the APNs token never comes and no iPhone can
register, the failure this document began with. Its Associated Domains
(`webcredentials:student.foorsa.ma`, the saved password) were missing for the
same reason. Android was never affected.

The cloud path now ships the first export whose `aps-environment` is
`production`, trying in order:

1. The archived app signed **ad hoc** with the Release entitlements
   (`scripts/sign_archive_entitlements.sh`). That needs no certificate, no
   profile and nothing from Apple; the export replaces the signature with
   Apple's own.
2. The same with the push entitlement alone, in case the profile refuses
   another one.
3. A development-signed archive: automatic signing through the key, so Xcode
   makes a development certificate (the clean-up step revokes it) and a
   development profile (which needs a device registered to the team). Its
   settings go in an xcconfig: on xcodebuild's command line a
   `[sdk=iphoneos*]` condition is read as part of the value, which failed the
   first attempt ("provisioning profile iphoneos*]= has been manually
   specified").
4. The unsigned archive as it is.

The run's summary says which one shipped and lists the exported app's
entitlements (`scripts/push_entitlement.sh`, which says on the log when it
cannot read a signature rather than reading it as none). A build whose
`aps-environment` is not `production` is marked with an error in the run and
its summary and still uploaded: holding it back would hold back every other
fix it carries, and push on it is no worse than on the build before.

## What waits on what (the stress test of 11 Nov 2026)

- **A registration no longer holds the queue.** `getPushToken` can wait on
  the student (the notification prompt), on Apple (ten seconds) and on Google
  (twenty, and every time in mainland China). It ran inside the one queue that
  also serves the adhan, the calendar, the Settings row and sign-out, so each
  of them answered twenty seconds late, at every return to the app.
  Registrations now wait on one another only (`StudentPush.token`).
- **A Google that did not answer is not waited for again** for ten minutes
  (`PushRegistration.fcmQuiet`): the next calls answer at once (an iPhone with
  Apple's token, an Android phone with `token: timeout`). One request stays
  out meanwhile; when it is answered the next call waits for the token, and
  Firebase's own `onTokenRefresh` tells the portal to register.
- **The calendar cancelled sixty notifications on every call** for a student
  with no reminders (the cleared state has no owner, and "no owner" read as
  "another student"); on Android each cancel rewrites the phone's whole
  schedule, the adhan's included. Only another student's reminders are
  cleared now, and turning reminders off clears once, not twice.
- **One reminder or adhan call the phone refuses** (its time came while the
  others were being written) no longer stops the rest, and a calendar sync no
  longer keeps "off" on disk in between, which left the reminders off for good
  when the sync was cut short.

`test/student_push_queue_test.dart` runs the service as a phone that cannot
reach Google.

Still open: on Android, a prayer missed while the phone was off sounds when it
is switched on (the notifications plugin re-arms past alarms at boot); it
needs a receiver of the app's own, and a phone to check it on.

## What only a real phone can confirm

- Apple's answer to the registration: the crash board shows `push: APNs
  token never arrived: …` with Apple's words if it refuses.
- FCM accepting a push for that token: Send me a test notification answers
  with FCM's code when it refuses (`THIRD_PARTY_AUTH_ERROR` means the APNs key
  is missing from the Firebase project's Cloud Messaging settings).
- The banner while the app is open, the banner in the background and on the
  lock screen, and a tap on each opening the right screen.
- After sign-out and sign-in, and after reinstalling, a new token registered.

`test/push_registration_test.dart` and `test/student_push_test.dart` pin the
logic, the iPhone delegate, the banner flags and the workflow's check.
