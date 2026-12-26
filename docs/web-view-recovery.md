# When the portal's page dies or a load fails

The owner, 31 Oct 2026: "after uploading one file or two the app is a bit
sluggish make sure it's functioning smoothly across all your interactions and
upload without sudden crashes or freezing or going back to home screen".

Until 1.2.30 (61) three things in the shell sent a student back to Home or out
of the app:

- **Android**: a web view whose render process was killed for memory took the
  whole app down, because the shell did not handle `onRenderProcessGone`
  (`useOnRenderProcessGone` was off, so WebView's default killed the app).
- **iPhone**: when iOS ended the page's web content process (memory, most often
  after big uploads), the web view stayed blank (no
  `onWebContentProcessDidTerminate`).
- **Both**: any main-frame load the app or the page stopped on purpose (a file
  download taken by `onDownloadStartRequest`, a link handed to another app, a
  newer navigation) reached `onReceivedError` and read as being offline; the
  offline screen's retry then loaded `AppConfig.baseUrl`, which is Home.

Now (`lib/src/web_view_recovery.dart`, wired in `shell_page.dart`):

- The shell remembers the last portal page the student was on
  (`onUpdateVisitedHistory`, `onLoadStop`; never another site, never a one-time
  link's `token`), and every reload and retry goes there, not Home.
- iPhone: a terminated content process reloads that page. Android: a gone
  render process rebuilds the web view (`_webViewGeneration`) on that page.
  After three deaths in two minutes the offline screen and its retry take over
  instead of a reload loop.
- `isLoadFailure()` ignores iOS -999, WebKit 102 and 204, and Android's
  `net::ERR_ABORTED`; only a real failure shows the offline screen.
- Each death is reported to the crash board (Admin Portal › Student App in
  foorsa-reward) as `Web view stopped: …` with the page's first two path
  segments, the build and the iOS version (`lib/src/crash_reports.dart`,
  `POST /api/portal/client-error`, `source: 'shell'`), and uncaught Dart errors
  are reported the same way. Nothing about the student is sent; the server
  cleans the text again. Before 1.2.30 the shell reported nothing.

`test/web_view_recovery_test.dart` and `test/crash_reports_test.dart` pin it.
What the page itself holds in memory during uploads is the portal's side
(foorsa-reward, `src/portal/`).

## A web view that could not be created (1.2.34, 65)

The owner, 1 Nov 2026: "in android the app still freezes". The crash board held
22 Android reports that day, on every build from 1.2.30 to 1.2.33, all one
line: `PlatformException(error, android.webkit.WebSettingsWrapper cannot be cast
to com.android.webview.chromium.ContentSettingsAdapter …)`. On those phones the
installed Android System WebView refuses every `androidx.webkit` settings call,
and the web view plugin makes such calls while the web view is created, so it
was never created: the app stayed on its loader, and nothing on screen said why.
There were only 4 Android sessions that week.

- The app now builds the plugin from a copy whose settings calls are guarded
  (`third_party/flutter_inappwebview_android`, `third_party/README.md`).
- A web view that still has not said it was created after
  `webViewStartLimit` (15 s) hands over to the offline screen, whose retry makes
  a new one, and reports `Web view stopped: not created in time`
  (`_watchWebViewStart` in `shell_page.dart`).
- Reports from Android now carry the system (`Android 16`) and, where a report
  names no place of its own, the WebView's version (`WebView 142.0…`), from the
  `foorsa/system` channel (`MainActivity.kt`, `CrashReports.describeAndroid`).
- `offscreenPreRaster` is off: it kept every tile of the page in view rastered
  on top of what the page holds, in a web view the phone closes when it grows
  too large.
- A file for the portal (a photo picked, a scan) is turned into its data URL
  off the UI isolate (`bridge_files.dart`): ten photos from the library at a
  time held the app's frames while each was encoded.

## A slow load is not offline (1.2.40)

On the offline screen the retry ticks every 6 s, and each tick loaded the page
again, cancelling the load before it. On a connection where the portal's first
load takes longer than that (from mainland China it was 2 to 10 s, 6 Nov 2026),
no load ever finished and the student sat on "No internet connection" with a
network that worked. `_retry()` now leaves a load under way alone for
`retryLoadPatience` (45 s, `shouldRetryLoad`), counted from `onLoadStart` and
cleared by `onLoadStop` or a main-frame error.

## The stress test of 11 Nov 2026

The owner, 11 Nov 2026: "stress test the app, so we can detect all the
crashes, and all possible failures". What it found in the shell's own part,
each pinned by a test that fails on the code as it was:

- **The start watch counted time the app could not draw.** The fifteen
  seconds of `webViewStartLimit` ran whatever the app was doing. An app started
  without being shown, or left in its first seconds, draws no frame, so no web
  view is even asked for; the watch still ended, reported `Web view stopped:
  not created in time` and put "No internet connection" up for a student who
  had one. The crash board's thirteen such reports of 1 to 8 Nov (every build
  from 1.2.34 to 1.2.40, in pairs seconds apart, none with an error beside it)
  have that shape: a device farm starting each new build unseen. Now
  `WebViewStartWatch` (`web_view_recovery.dart`) counts only while the app is
  on screen (`appCanDraw`), starts again when it comes back, and does not
  believe a watch that ended late by the phone's clock (the app was
  suspended).
- **The retry made a new web view every six seconds while there was none.**
  One that needed longer than that was thrown away before it finished, each
  time. `_retry()` now leaves a web view being made its fifteen seconds
  (`WebViewStartWatch.mayRebuild`), as `shouldRetryLoad` does for a page, and
  makes none while the app is away.
- **A download or a preview had no time limit.** `shell_page.dart` fetched
  the file with a bare `HttpClient`: on a connection that stalls mid-file the
  loader stayed over the app for good, and an iPhone has no back button.
  `fetchToFile` (`file_fetch.dart`) gives the server 15 s to connect and 30 s
  without a byte, closes the connection whatever happens and removes a
  half-written file. The portal already falls back to the phone's browser
  when the app does not answer `{ ok: true }`.
- **The loader was taken away with `Navigator.pop()`.** On Android a student
  who pressed back while it showed had closed it already; when the file
  arrived the pop took the app's own page and left a blank app. `ShellSpinner`
  removes its own route and no other. The "Set up your device" reminder had
  the same fault (`device_access.dart`): Allow's answer and the resume after
  the system prompt both found every access granted and both popped. It now
  closes once, its Continue is never off, and a system prompt that never
  answers (Android, when one is interrupted) no longer leaves its buttons
  dead.

`test/web_view_recovery_test.dart`, `test/file_fetch_test.dart`,
`test/shell_spinner_test.dart` and `test/device_access_test.dart` pin them.
What only a phone can confirm: that a real slow phone's first web view now
finishes, and the loader and the reminder under the phone's own back button
and prompts.

### The same day, every control tapped

A second pass tapped every control of the portal's screens (40 screens, 535
taps, the sheets and unfolded sections included; by the next morning ten such
passes, 3,784 taps, with other students, French and Arabic, the dark theme and
phones from 320 to 412 points wide, none of which crashed a screen) and found
two faults that are the app's own, not the page's:

- **Android's back button left the screen instead of closing the sheet.**
  Back was always the web view's history (`_handleBack`). With a sheet open
  (the upload chooser, a paper's help, "Share with parents", a city list, the
  privacy notice) it took the student off the screen under the sheet, sheet
  and all; on a screen with nothing behind it the sheet stayed while the app
  said "Press back again to exit". All 33 sheets tried behaved so. The
  portal's layers already close on Escape, the topmost first, so the press is
  now offered to the page as that key before the history is touched
  (`web_back.dart`): `webLayerAsk` finds the topmost layer on screen and
  presses Escape in it, `webLayerAnswered` says whether it went. A native
  `<dialog>` (the calendar's event, a recipe's video, the journey's player,
  the admission letter) is deaf to a scripted key and is told by a `cancel`
  event, as the browser tells it; one that takes the `cancel` has taken the
  press, even when it closes over a second or two. A layer that does not
  answer (the contract to sign is locked on purpose) leaves back as it was.
  A second press while the first is being answered is the same press.
  Run against the live portal: twelve kinds of sheet and two native dialogs
  close and stay on their screen; the locked contract falls through.
- **"Tap the sample to view it full size" replaced the whole app with a
  picture.** Every paper's help shows Foorsa's sample as a link that opens in
  a new window. `onCreateWindow` loaded any address of the portal's own into
  the web view itself, so the app became a bare image with nothing to close
  it, and an iPhone has no back button (only the edge swipe, if the student
  knows it). A picture or a PDF of the portal's own now opens in the app's
  viewer (`previewableFile`, `embedded_navigation.dart`, then `_previewFile`);
  a page of the portal still loads in the web view, and another site's
  address still leaves the app.

`test/web_back_test.dart`, `test/web_back_test.cjs` (the two scripts against a
page with layers, run by the Android workflow beside the biometric script's
test) and `test/embedded_navigation_test.dart` pin them. Not done, and why: on
an iPhone the edge swipe is the web view's own back gesture
(`allowsBackForwardNavigationGestures`) and never reaches `_handleBack`, so a
swipe with a sheet open still leaves the screen. Closing the sheet there needs
the page to tell the app that a layer is open, which is a change in both
repositories. What only a phone can confirm: the back button itself over each
kind of sheet, and the viewer opening a sample.

### The next day, the app's own screens on every phone

The screens that are not the portal's page (no connection, the loader, "Set up
your device", the Face ID question, a call, the guided camera, the onboarding)
had been laid out on an upright phone, the onboarding also on the smallest one
and with text a third larger. The app rotates (`Info.plist` allows both
landscapes, the Android manifest locks nothing), and a student may set the
phone's text much larger. So each was drawn on seven phones (320 x 568 to a
tablet, two of them on their side), at the phone's text x1, x1.3 and x2, in
English, French and Arabic, with the fonts a phone draws with. Four of them did
not fit:

- **No connection** was a column as tall as what it says, with no way to
  scroll. On a phone on its side it was cut off at both ends at ordinary text
  (62 points on a 568 x 320 phone), "Try again" included; the same at x1.3 on
  a 320-point phone and at x2 on most. It scrolls now, and on a screen under
  480 points high it is the card alone, drawn closer, so "Try again" is on the
  screen as it opens. Upright, with room, not a pixel has moved
  (`shell_screens.dart`).
- **A call** was one column of fixed heights. On its side it ran 85 to 134
  points past the bottom, taking Mute, Speaker and End with it; a long name
  did the same on a small phone at x1.3, and at x2 the French labels ran off
  the side. The three controls now keep the foot of the screen whatever the
  room; what is above them gives up its gaps and the size of its circle on a
  short screen and scrolls if that is not enough; a long name takes two lines
  (`_CallScreen`, `student_calls.dart`).
- **The guided camera.** The row under the guidance (Auto, the shutter, and
  "Camera app" when the camera will not open) ran off the side in French on a
  360-point phone at ordinary text, and "Appli Appareil photo", the only way
  on when the camera cannot open, was the part cut off; at x1.3 it did on
  every phone up to 412 points. The two sides now wrap. And the words at the
  top were a layer of their own over the guidance: on its side at x2 (or with
  a long instruction from the portal, which may be 200 characters) they ran 45
  to 85 points into the guidance panel. The screen is one column now: the
  instruction has the room between the title and the guidance and fades out
  at its foot when that is not enough, and at the largest text on a short
  screen the footnote under the shutter gives way (`guided_scan_page.dart`).
- **The Face ID question on Android** did not fit a small phone at x2; it
  scrolls (`quick_sign_in_offer.dart`). The iPhone's is the system's alert and
  always did.

"Set up your device", the loader and every step of the onboarding fit
everywhere they were drawn.

`test/native_layout_sweep_test.dart`, `test/scanner_layout_sweep_test.dart`
and `test/onboarding_layout_sweep_test.dart` are the sweep: they fail when
Flutter reports that something does not fit, when the control a screen exists
for is not wholly on it, or when the scanner's instruction is given room over
its guidance. They load Roboto from the SDK's cache and an Arabic face from its
source tree, because the test framework's stand-in font draws every letter as
a square about twice as wide as text is and calls most of these screens too
narrow; where the SDK has no such fonts they are skipped, Arabic alone where
only its face is missing. What only a phone can confirm: the screens as the
phone itself draws them when it is turned, and iOS's own largest text sizes,
which go past x2.

## The scanner took the page with it (1.2.45)

The owner, 22 Dec 2026: "many crashes are happening". The crash board held 181
iPhone and 90 Android `Web view stopped` reports since 9 Dec, on every iOS from
15.8 to 27.3 and every Android from 12 to 16, so no one system was at fault.
Read against the sessions of the same minutes (a report names no student), they
were two different things:

- **About three in four of the iPhone's came as the student returned to the
  app**, most after ten minutes to several hours away; on Android 61 of 90 came
  with the app away. The phone had taken back the page of an app nobody was
  looking at, as phones do, and the page was loaded again on return. Nothing was
  lost. They are reported as `Web view reclaimed in the background: …` now
  (`AppPresence`, `pageGoneReport`), and the board lists them apart from crashes
  (`isRoutineReport`, `shared/studentAppAnalytics.ts` in foorsa-reward). Android
  says it with the app away; an iPhone hears of it only as the app comes back, so
  a page found gone within five seconds of coming back counts as gone meanwhile.
  A renderer that crashed by itself is a crash wherever the student was.
- **The iPhone's others were nearly all on Documents, 4 to 40 seconds after the
  page went out of sight, with the student still in the app.** That is the
  scanner. It was presented `.fullScreen`, which takes the presenter's view, and
  the web view in it, out of the window. WebKit then lets go of the page's
  foreground priority, iOS suspends its process, and the memory the camera and
  Vision ask for ends it. The student finished the scan and came back to a page
  that had been closed: the scan went to nobody (`callingNonce` no longer
  matched). The scanner is presented `.overFullScreen` now: it covers the same
  screen, and the page under it stays in the window, visible and in the
  foreground. (`.fullScreen` also told Flutter the app was `paused` for as long
  as the scanner was open.)

`tools/scanner_presentation_probe.swift` asks it of UIKit and WebKit on a
simulator (`scanner-native-checks.yml`): under a `.fullScreen` screen the web
view is out of the window and its page `hidden`; under the scanner it is in the
window and `visible`. A death with the scanner open says so
(`Web view stopped while scanning: …`), so the board shows whether any remain.

Android's scanner is a route of the app's own and its renderer keeps its
priority (WebView's default policy is important, not waived when hidden), so
nothing changed there but the words. When a page does go during a scan, on any
build, the portal says so and opens that paper's chooser again
(`src/portal/interruptedPick.ts` in foorsa-reward, driven by its
`scripts/verify-interrupted-pick.mjs`), and leaves `Scan interrupted: …` on the
board: with 1.2.45 on students' phones, that line and `Web view stopped while
scanning` are the two to watch.

## What was picked outlives the page (1.2.47)

The owner, 24 Dec 2026: "about 10 crashes from the foorsa app, find out why and
fix". One student's Android 17 phone had lost the page 31 times that day, 21 of
them on Documents, and only four papers got through in two hours. Android's photo
library, Files and camera app are other apps: ours is in the background behind
them, where a phone short of memory closes the page that holds most. The app
put the page back where it was, as it should, and said nothing was lost
(`Web view reclaimed in the background`); but the photos the student had just
chosen were the answer to a page that no longer existed.

- **The page holds less while a picker is open** (foorsa-reward): it started
  OpenCV the moment the photo library opened, 125 MB where it now holds 54.
- **The app keeps what was chosen until a page has it** (`kept_files.dart`). The
  portal gives each pick and each scan a tag of its own making, as the last
  argument of `FoorsaShellPickFile` and `FoorsaShellScanDocument`, and notes it on
  the phone. `FoorsaShellKeptFiles(tag, …)` then answers any page of the portal
  that knows it: `look` (`open`, `ready`, `cancelled`, `none`), `take` one file by
  its number, `scan`, `done`. So the page that takes the first one's place carries
  on by itself: the review opens with the student's photos in it.
- **Ten photos no longer cross at once.** With a tag the page is given the names,
  and takes each file on its own; all at once they were 25 MB of text in the app
  and again in the page. A portal that gives no tag is answered as before.
- **The whole app may go, not only its page.** While a picker is open on Android
  the pick is noted on the phone (`open-pick.json`: the tag, the kind, the page).
  An app started again within fifteen minutes opens on that page, and takes what
  was chosen from image_picker (`retrieveLostData`), which keeps it but not what
  it was for. The Files app has no such memory: there the portal says that
  nothing was added.
- **Nothing stays.** One pick at a time, fifteen minutes at most, and the copies
  the pickers make in the app's temporary folders are deleted once the page has
  them (they used to stay until the phone cleared them). A scan's pages are kept
  in memory only. The tag is the page's alone, and only the portal's own address
  is answered.

`test/kept_files_test.dart` pins it, the shell's own handlers included, with the
page closed while the library is open. What only a phone can confirm: Android
itself closing the page, and the whole app, behind its photo library
(Developer options › Don't keep activities does the second at will). On the
board, `Files lost: …` is a pick nobody got back: with 1.2.47 on students'
phones only the Files app should still leave one.
