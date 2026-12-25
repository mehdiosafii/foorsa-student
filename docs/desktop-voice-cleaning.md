# Voice cleaning in the desktop app

Colleagues talking and laughing near somebody on a call are taken out of what the client hears, and out of voice notes.
It is done on the person's own computer, by a small program beside the app. Nothing is paid for, no sound is sent
anywhere for it, and nothing about a voice is written down: the app remembers it in memory from one call to the next,
until it is closed.

## The parts

| Where | What |
| --- | --- |
| `desktop/voice/foorsa-voice.cc` | "Foorsa Voice", the program: reads sound on its standard input, answers on its standard output. ONNX Runtime 1.23.2 beside it. |
| `desktop/src/voice.js` | Gets the models (104 MB, once, each held to its SHA-256), starts and restarts the program, measures how fast this computer is (one that looks too slow for calls may only have been busy: it is measured again through the day), connects pages to it. |
| `desktop/src/voice-engine.js` | The program's own language: a kind, a number, a length, then sound or text. |
| `foorsaDesktop.voice('state' \| 'prepare')` | What a page of home.foorsa.ma may ask. For sound it posts `foorsa:voice-port` with a `MessagePort` to the top window. |
| `foorsa-reward/public/voice/*.js` | Every rule: when a call is cleaned, what is given back, when it is switched off. Served by home.foorsa.ma to the CRM and MFC, so the rules change without a new app. |

What it is made of and under which licences: [`desktop/voice/NOTICE.md`](../desktop/voice/NOTICE.md).

## What may not break

- **Without it, everything goes on.** A Mac older than macOS 13.4 (ONNX Runtime needs it), a computer that is too slow, a
  download that does not arrive, a program that dies in the middle of a call: the plain microphone goes out.
- **A page released today meets the apps already installed.** New message kinds are added, the ones there keep their meaning.
- The program is never told whose voice it is, and the app never writes a voice to the disk.
- **The Mac app keeps `com.apple.security.network.server`** (`desktop/mas/entitlements.plist`). The sound of a call comes
  over UDP, and without that line the App Store's sandbox opens no port for it: in the check every call was silent,
  cleaned or not. It was missing until 1.5.0, and nothing else in the app shows it.

## Building it

- Mac: `desktop/voice/build-mac.sh <outDir>` (Apple and Intel in one file), then `desktop/mas/package-mas.mjs`. The
  TestFlight workflow does both.
- Windows: `desktop\voice\build-windows.ps1 <outDir>`, then `desktop\win\make-installer.ps1 <that folder, named voice> <outDir>`.
  The installer is not signed.
- **Raising the version on main releases it to the Windows laptops** (`.github/workflows/desktop-release.yml`): the
  installer is made and checked there, then offered at <https://home.foorsa.ma/desktop> and to every Foorsa already
  installed, which updates itself. A version that is out is never replaced: a fix is a new version.

## Checking it

`.github/workflows/desktop-checks.yml` runs all of this on an Apple Mac, an Intel Mac and Windows for every pull request
that touches the app:

- `node --test desktop/test/*.test.js`: the app's side, with a stand-in for the program.
- `node desktop/test/engine-check.cjs <program> <ONNX Runtime>`: the real program with the real models. It is compared with
  what it gave where it was measured, then everything is done to it that should not be.
- `node desktop/test/app-check/check.cjs`: the real app, on a Mac also in the App Store's sandbox. A plain call first, to
  see that calls carry sound there at all, then two cleaned calls, two voice notes, mute, hanging up, and the program
  killed in the middle of a call, with a microphone that plays `desktop/test/two-voices.wav`. It measures what the other
  end heard. The pages' files come from home.foorsa.ma, so a change there is released first. On a computer too slow for
  calls it checks that the plain microphone went on instead.
- `desktop\test\installer-check.ps1`: the installer. Do not run it on a computer where somebody uses Foorsa.
