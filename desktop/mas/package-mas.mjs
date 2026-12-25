// Packages the Foorsa desktop app (desktop/) for the Mac App Store and TestFlight:
// Electron's Mac App Store build for Apple silicon and Intel, merged into one universal
// Foorsa.app, with its two helpers inside: notifications, and voice cleaning. Signing and upload are the workflow's
// (.github/workflows/desktop-testflight.yml): this only builds the bundle.
//
//   node package-mas.mjs <outDir> <buildNumber> <notifierBinary> <voiceBinary> <ONNX Runtime dylib>
import { packager } from '@electron/packager';
import { flipFuses, FuseVersion, FuseV1Options } from '@electron/fuses';
import { makeUniversalApp } from '@electron/universal';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const APP = path.resolve(here, '..');
const [out, buildNumber, notifier, voice, runtime] = process.argv.slice(2);
if (!out || !/^\d+$/.test(buildNumber || '') || !notifier || !voice || !runtime) throw new Error('usage: package-mas.mjs <outDir> <buildNumber> <notifierBinary> <voiceBinary> <ONNX Runtime dylib>');
const version = JSON.parse(fs.readFileSync(path.join(APP, 'package.json'), 'utf8')).version;
const BUNDLE = 'ma.foorsa.home.desktop';

async function one(arch) {
  const [appPath] = await packager({
    dir: APP, out: path.join(out, arch), overwrite: true, platform: 'mas', arch,
    electronVersion: '45.3.3',
    name: 'Foorsa', executableName: 'Foorsa', appVersion: version, buildVersion: buildNumber,
    appBundleId: BUNDLE, helperBundleId: `${BUNDLE}.helper`,
    appCategoryType: 'public.app-category.business', appCopyright: '© 2026 Foorsa',
    icon: path.join(here, 'Foorsa.icns'), darwinDarkModeSupport: true,
    asar: true, prune: false, derefSymlinks: true,
    // The browser hands a confirmed sign-in back to the app through foorsa-desktop://.
    protocols: [{ name: 'Foorsa', schemes: ['foorsa-desktop'] }],
    ignore: [/^\/node_modules/, /\.map$/, /^\/test/, /^\/mas/, /^\/win/, /^\/native/, /^\/voice\/(?!NOTICE\.md$)/],
    usageDescription: {
      Microphone: 'Foorsa uses the microphone for voice and video calls.',
      Camera: 'Foorsa uses the camera for video calls.'
    },
    extendInfo: {
      NSLocationUsageDescription: 'Foorsa uses this Mac’s location when a feature needs it.',
      NSLocationWhenInUseUsageDescription: 'Foorsa uses this Mac’s location when a feature needs it.',
      // macOS 15 and later ask before a call may reach an address in the office itself.
      NSLocalNetworkUsageDescription: 'Foorsa connects calls through the office’s phone system.',
      LSMinimumSystemVersion: '12.0',
      NSHumanReadableCopyright: '© 2026 Foorsa',
      // Foorsa uses only the system's HTTPS: no export compliance documents (App Store Connect asks otherwise).
      ITSAppUsesNonExemptEncryption: false,
      // Mac App Store Electron names its Mach ports "<team>.<bundle id>…"; the sandbox only lets it
      // register names under its application group, so without this it is refused and quits at launch.
      ElectronTeamID: 'G865J7CMBG',
    }
  });
  const app = path.join(appPath, 'Foorsa.app');
  await flipFuses(app, {
    version: FuseVersion.V1,
    [FuseV1Options.RunAsNode]: false,
    [FuseV1Options.EnableNodeOptionsEnvironmentVariable]: false,
    [FuseV1Options.EnableNodeCliInspectArguments]: false,
    [FuseV1Options.EnableEmbeddedAsarIntegrityValidation]: true,
    [FuseV1Options.OnlyLoadAppFromAsar]: true,
    [FuseV1Options.GrantFileProtocolExtraPrivileges]: false
  });
  addHelper(app, 'Foorsa Notifications', 'notifications', notifier, buildNumber, '<key>LSUIElement</key><true/>\n<key>NSUserNotificationAlertStyle</key><string>banner</string>');
  addHelper(app, 'Foorsa Voice', 'voice', voice, buildNumber, '<key>LSBackgroundOnly</key><true/>');
  fs.copyFileSync(runtime, path.join(app, 'Contents', 'Frameworks', path.basename(runtime)));
  return app;
}

// "Foorsa Notifications" (desktop/native/notifier.swift): Foorsa's notifications and the trackpad's
// three-finger hold. "Foorsa Voice" (desktop/voice/foorsa-voice.cc, with ONNX Runtime beside it in Frameworks):
// colleagues' voices taken out of calls and voice notes. Both are built universal by the workflow; the same
// binary goes into both architectures.
function addHelper(app, name, id, binary, build, keys) {
  const helper = path.join(app, 'Contents', 'Frameworks', `${name}.app`);
  fs.rmSync(helper, { recursive: true, force: true });
  fs.mkdirSync(path.join(helper, 'Contents', 'MacOS'), { recursive: true });
  fs.mkdirSync(path.join(helper, 'Contents', 'Resources'), { recursive: true });
  const bin = path.join(helper, 'Contents', 'MacOS', name);
  fs.copyFileSync(binary, bin);
  fs.chmodSync(bin, 0o755);
  fs.copyFileSync(path.join(here, 'Foorsa.icns'), path.join(helper, 'Contents', 'Resources', 'icon.icns'));
  fs.writeFileSync(path.join(helper, 'Contents', 'Info.plist'), `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>${BUNDLE}.${id}</string>
<key>CFBundleName</key><string>Foorsa</string>
<key>CFBundleDisplayName</key><string>Foorsa</string>
<key>CFBundleExecutable</key><string>${name}</string>
<key>CFBundleIconFile</key><string>icon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>${version}</string>
<key>CFBundleVersion</key><string>${build}</string>
<key>LSMinimumSystemVersion</key><string>12.0</string>
${keys}
</dict></plist>
`);
}

// Electron's own signatures differ between the two architectures' copies, and the merge wants every
// non-binary file identical. Everything is signed again afterwards (sign-adhoc.sh, then Apple), so
// the old signature folders go first.
function dropSignatureFolders(dir) {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const p = path.join(dir, entry.name);
    if (!entry.isDirectory() || entry.isSymbolicLink()) continue;
    if (entry.name === '_CodeSignature') fs.rmSync(p, { recursive: true, force: true });
    else dropSignatureFolders(p);
  }
}

const arm64 = await one('arm64');
const x64 = await one('x64');
dropSignatureFolders(arm64);
dropSignatureFolders(x64);
const universal = path.join(out, 'Foorsa.app');
fs.rmSync(universal, { recursive: true, force: true });
await makeUniversalApp({
  x64AppPath: x64, arm64AppPath: arm64, outAppPath: universal, force: true,
  // The helpers and ONNX Runtime are already universal: the same files in both copies.
  x64ArchFiles: 'Contents/Frameworks/{Foorsa Notifications.app/Contents/MacOS/Foorsa Notifications,Foorsa Voice.app/Contents/MacOS/Foorsa Voice,libonnxruntime.*.dylib}'
});
console.log(universal);
