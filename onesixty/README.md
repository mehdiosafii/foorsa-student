# OneSixty for iPhone and iPad

[OneSixty](https://onesixty-prep.vercel.app) prepares for the Duolingo English Test. Its pages, tasks and lessons live in the private repository `mehdiosafii/onesixty`. This app shows those pages and adds what a page cannot do by itself on an iPhone, so nearly every change is made there and needs no new version here.

| What the app adds | Where |
| --- | --- |
| Words and sound at the same time. In Safari a learner gets only one of the two. From iOS 26 on the iPhone understands by itself and no server hears the learner; before that, and until English has been loaded, Apple's older service helps out | `Listener.swift`, `Scribe.swift` |
| "Same time tomorrow?" as a real notification, silent on a day that is done | `Reminders.swift` |
| A second copy of the learner's progress, put back when iOS has cleared the page's own storage, and part of the iCloud backup | `Vault.swift` |
| Vibration, sharing, saving a copy as a file, WhatsApp in its own app, a screen that stays on | `Bridge.swift`, `WebController.swift` |
| Its own icon, a launch without a white flash, pages that open without internet after the first time | `Cover.swift`, `Info.plist` |

The door between page and app is `Bridge.swift` here and `src/lib/native.ts` there. The names of the messages must match. The app hands over raw values; what they mean is decided by the page. A message this version does not know is answered with nothing, and the page goes on without it.

## Things that are easy to break

- `WKAppBoundDomains` in `Info.plist` and `Site.hosts` in `App.swift` name the addresses of the site. Without the first one the pages have no offline copy. A new address has to be in an app that people already have before the site moves; `onesixty.foorsa.ma` is in there for that day.
- The microphone's block runs on a thread of the audio system, so it is written in a place that does not belong to the main thread (`Listener.tap`). `Catch` turns an exception of the audio system into an error.
- After every answer the app gives back the sound setting it had before (`Listener.close`). As long as an app looks like a recorder, its pages sound much quieter: https://github.com/Cap-go/capacitor-camera-preview/issues/442
- `ONESIXTY_START`, `ONESIXTY_SEED` and `ONESIXTY_VOICE` exist in test builds only (`#if DEBUG`).

## A new version

Change the `version:` line in `version.yaml` (`1.0.1+2`: the second number has to be new every time) in a pull request. The pull request runs the app on a simulated iPhone and iPad, also without internet, and keeps the pictures (`onesixty-iPhone-…`, `onesixty-iPad-…`). When it is merged, `.github/workflows/onesixty-testflight.yml` builds, signs and uploads the version, and the group "Foorsa team" gets it.

The first upload needs the app record in App Store Connect, which only a person can make: Apps, +, New App, iOS, name OneSixty, bundle ID `ma.foorsa.onesixty`, SKU `onesixty`, Full Access. Then run the workflow from the Actions tab.

## Before the App Store

A simulator has no microphone and no vibration: speaking has to be tried on a real iPhone, with iOS 26 or later and with an older one. The store also asks for the privacy answers (nothing is collected), screenshots and a support address. "Duolingo" may be used only to name the test: not in the app's name, and no owl.
