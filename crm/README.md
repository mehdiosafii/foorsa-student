# Foorsa CRM

The Foorsa team's app: the CRM at https://home.foorsa.ma in a native shell, on iPhone, iPad,
Apple-silicon Macs (the iPad app) and Android. Windows and Intel Macs install the same CRM as a web
app ("Foorsa CRM", from the browser, or the Microsoft Store package made from it).

| Platform | Identifier | Channel |
|---|---|---|
| iPhone, iPad, Apple-silicon Mac | `ma.foorsa.crm` | TestFlight, internal group "Foorsa team" (no App Review) |
| Android | `com.foorsa.app` | Google Play internal testing |

It is its own Flutter project inside this repository so it can use the same Apple and Google
credentials, the patched Android web view (`../third_party/flutter_inappwebview_android`) and the
iPhone touch fix (`lib/src/web_view_touch.dart`, a copy of the student app's: change both together).

## What the shell does

- Loads home.foorsa.ma with `FoorsaApp FoorsaCrmApp` in its User-Agent. Foorsa addresses stay in the
  app; anything else (WhatsApp, maps, Google Meet, a phone number) opens in its own app.
- `FoorsaBridge` (the CRM's `src/lib/nativeBridge.ts`):
  - `appInfo`: platform, version, build.
  - `getPushToken`: Apple's device token as `apns:<hex>` on iPhone and iPad, the Firebase token on
    Android. The CRM files it with `POST /api/push/register-device` and sends staff pushes to it.
  - `signInInBrowser {method}`: Google and passkeys, which a web view cannot do, in
    ASWebAuthenticationSession or a Custom Tab. The browser hands a one-time code back on
    `foorsacrm://signed-in`, and the web view redeems it with a secret only the app holds (RFC 7636
    S256; the CRM's `server/routes/native-sign-in.routes.ts`).
  - `saveFile`, `print`, `openExternal`: files the page makes (blob and `data:` downloads, Excel and PDF
    exports) are saved to the app's Downloads folder and opened; `window.print` prints the page.
- `FoorsaShellTheme`: the status bar follows the CRM's header colour.
- Camera, microphone and location for Foorsa pages only (calls, scans, attendance).
  - `getCallToken`, `callState` (iPhone, 1.0.9): team calls ring on the phone's own call screen, locked or
    closed (`ios/Runner/StaffCalls.swift`, PushKit and CallKit). The whole call is held in Swift, because the
    page does not run on a locked phone; the page asks `callState` so that it does not ring as well.
- Colleagues and clients sound different: `team_message.wav` for the team (Android: its own channel).
- The iPhone's previous / next / done bar never shows above the keyboard (`disableInputAccessoryView`, 1.0.10).
- A notification tap opens its route in the app.
- **Three widgets** show attendance, My achievements and MFC · My Inbox. The attendance one is drawn
  as the CRM's own attendance card (`phone.css` in foorsa-reward): the dot, the day's times with their checks, one button.
  My achievements shows this month's recruited and succeeded above six monthly pairs ending this month.
  The whole card opens the signed-in dashboard, even when cached figures have expired.
  MFC shows the open count and update time for Mine in the default workspace. Tapping opens that filtered list
  via CRM sign-in. A fresh Chats view starts with Mine and Open, without a selected thread or saved filters.
  Both destinations wait for the CRM's widgetSession signal through sign-in. No names or previews are included. The count expires after one hour and clears on logout.
  Release the Conversation OS inbox-count migration and route, then the CRM server and web app, before the mobile apps.
  - How they look is `ios/AttendanceWidget/WidgetFaces.swift` and `WidgetDay.kt`, `AttendanceWidget.kt`,
    `AchievementsWidget.kt` and `InboxWidget.kt`. A pull request draws the iPhone's to a picture (the `crm-widget-pictures` artifact): look at it.
  - A tinted or clear home screen draws one colour, so there a shape differs from its words only by how see-through it is.
- **The attendance widget**: the day as the CRM has it, and a tap that opens the app on the check-in camera. It records
  nothing itself.
  - The page hands over the day and a read-only key with the bridge action `attendanceWidget` (`data: null` when signed
    out); the widget reads it again every half hour with that key. Every word on it comes from the CRM
    (`shared/attendanceWidget.ts`, `shared/achievementsWidget.ts` in foorsa-reward), so those change with no release here.
  - Its mark is tinted, so the picture must be see-through round the arrow (1.0.13): with white behind it, it drew as a disc.
  - The check-in it opens ends with the bridge action `leaveApp` (1.0.12): the app steps back to the phone's home
    screen. On the iPhone that is not a public way: fine for TestFlight, to be removed before any App Store release.
  - On the iPhone the app and the widget share a keychain group, not an App Group, which only Apple's website can create.
    The widget is signed with its own entitlements (`scripts/sign_archive_entitlements.sh`).
- **The CEO's widget, Foorsa CRM Pulse** (1.0.18; iPhone, iOS 17 or later; `CeoWidget.swift`, `CeoFace.swift`, `CeoStore.swift`): leads by channel, visits,
  signed, fees, reply times and absences on today, yesterday, 7 or 30 days, picked on the widget, or dates of his own in Edit Widget; and a recap of the last four months
  (Months), with the students recruited for March, for September and the old ones. The phone reads
  `/api/ceo-widget` by itself about every half hour, with the same key as the attendance widget. The CRM answers his account alone; on anybody
  else's phone it says so and keeps nothing. White, black or the phone's own glass: no Foorsa navy (the owner). Its words come from `shared/ceoWidget.ts` in foorsa-reward.
- Offline and crashed-web-view screens recover by themselves.

## Releases

Bump `version:` in `crm/pubspec.yaml` on `main`:

- `crm-testflight.yml` builds the iPhone and iPad app on the `xcode-27` runner, signs it in the cloud
  with the App Store Connect API key, uploads it to TestFlight and gives the "Foorsa team" internal
  group access. Pull requests build and sign without uploading. Until the App Store Connect app
  record exists, an upload run stops after signing with a warning; once it exists, start the first
  upload with Run workflow in the Actions tab.
- `google-play.yml` (`crm-version`, `crm-publish`) builds the Android bundle with the release keystore
  and sends it to the internal testing track. Google's Workload Identity trusts only that workflow.
  Until the Play Console app exists, the run saves the bundle and ends with a warning. A change of
  `.github/crm-play-request.txt` sends the version as it is, for one Play did not take the first time.

TestFlight builds expire after 90 days: bump the version at least every two months.

### One-time store setup

1. App Store Connect: create the app "Foorsa CRM" for bundle `ma.foorsa.crm` (the workflow creates the
   bundle id and its Push and Associated Domains capabilities; Apple's API cannot create the app
   record). Invite the team as App Store Connect users and add them to "Foorsa team".
2. Play Console: the app exists since 27 Dec 2026 (app 4974840949422078692, on code@foorsa.ma). The publisher
   `play-publisher@foorsa-play-publishing.iam.gserviceaccount.com` must be allowed to release it (Users and
   permissions). A never-published app takes a release as a draft: roll it out on the internal testing page. The
   testers are an email list there.
3. Windows: in Partner Center (free company account), package https://home.foorsa.ma with PWABuilder.

## Develop

```bash
cd crm
flutter pub get
flutter analyze && flutter test
flutter run --dart-define=FOORSA_CRM_URL=https://home.foorsa.ma
```

`tool/make_icons.py` makes every icon from `store/app-icon-1024.png`.

## The tab bar and the two pages (1.0.8)

The app keeps two web views open, the CRM and MFC (Chats), and draws one tab bar over them
(`lib/src/native_tabs.dart`). The CRM reports the tabs, their counts and which one is open; each page says when a
sheet, a call or a conversation covers the bar's place, and the bar steps away (`src/lib/nativeTabs.ts` in
foorsa-reward, `lib/native-tabs.ts` in conversation-os). Until a page has said so, no bar is drawn: an older MFC keeps
its own bar and its Back to Foorsa button. A tap reaches the page as the `foorsa:native-tab` event. MFC addresses
always open in Chats and CRM addresses in the CRM (`belongsInOtherView`). Signing out closes Chats.
