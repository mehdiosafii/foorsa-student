// Packages the Foorsa desktop app (desktop/) for the Mac App Store and TestFlight:
// Electron's Mac App Store build for Apple silicon and Intel, merged into one universal
// Foorsa.app, with the notifications helper inside. Signing and upload are the workflow's
// (.github/workflows/desktop-testflight.yml): this only builds the bundle.
//
//   node package-mas.mjs <outDir> <buildNumber> <notifierBinary>
import { packager } from '@electron/packager';
import { flipFuses, FuseVersion, FuseV1Options } from '@electron/fuses';
import { makeUniversalApp } from '@electron/universal';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const APP = path.resolve(here, '..');
const [out, buildNumber, notifier] = process.argv.slice(2);
if (!out || !/^\d+$/.test(buildNumber || '') || !notifier) throw new Error('usage: package-mas.mjs <outDir> <buildNumber> <notifierBinary>');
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
    ignore: [/^\/node_modules/, /\.map$/, /^\/test/, /^\/mas/, /^\/native/],
    usageDescription: {
      Microphone: 'Foorsa uses the microphone for voice and video calls.',
      Camera: 'Foorsa uses the camera for video calls.'
    },
    extendInfo: {
      NSLocationUsageDescription: 'Foorsa uses this Mac’s location when a feature needs it.',
      NSLocationWhenInUseUsageDescription: 'Foorsa uses this Mac’s location when a feature needs it.',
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
  addNotifier(app, version, buildNumber);
  return app;
}

// "Foorsa Notifications" (desktop/native/notifier.swift): Foorsa's notifications and the trackpad's
// three-finger hold. Built universal by the workflow; the same binary goes into both architectures.
function addNotifier(app, version, build) {
  const helper = path.join(app, 'Contents', 'Frameworks', 'Foorsa Notifications.app');
  fs.rmSync(helper, { recursive: true, force: true });
  fs.mkdirSync(path.join(helper, 'Contents', 'MacOS'), { recursive: true });
  fs.mkdirSync(path.join(helper, 'Contents', 'Resources'), { recursive: true });
  const bin = path.join(helper, 'Contents', 'MacOS', 'Foorsa Notifications');
  fs.copyFileSync(notifier, bin);
  fs.chmodSync(bin, 0o755);
  fs.copyFileSync(path.join(here, 'Foorsa.icns'), path.join(helper, 'Contents', 'Resources', 'icon.icns'));
  fs.writeFileSync(path.join(helper, 'Contents', 'Info.plist'), `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>${BUNDLE}.notifications</string>
<key>CFBundleName</key><string>Foorsa</string>
<key>CFBundleDisplayName</key><string>Foorsa</string>
<key>CFBundleExecutable</key><string>Foorsa Notifications</string>
<key>CFBundleIconFile</key><string>icon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>${version}</string>
<key>CFBundleVersion</key><string>${build}</string>
<key>LSUIElement</key><true/>
<key>LSMinimumSystemVersion</key><string>12.0</string>
<key>NSUserNotificationAlertStyle</key><string>banner</string>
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
  // The notifier is already universal: the same file in both copies.
  x64ArchFiles: 'Contents/Frameworks/Foorsa Notifications.app/Contents/MacOS/Foorsa Notifications'
});
console.log(universal);
