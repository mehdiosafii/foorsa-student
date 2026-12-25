// Packages the Foorsa desktop app (desktop/) for Windows: Electron's Windows build as Foorsa.exe, with the voice
// program beside it in resources\voice (desktop/voice/build-windows.ps1). foorsa.nsi makes the installer of it.
//
//   node package-win.mjs <outDir> <folder named "voice">
import { packager } from '@electron/packager';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const APP = path.resolve(here, '..');
const [out, voice] = process.argv.slice(2);
if (!out || !voice || path.basename(path.resolve(voice)) !== 'voice') throw new Error('usage: package-win.mjs <outDir> <folder named "voice">');
for (const file of ['foorsa-voice.exe', 'onnxruntime.dll', 'msvcp140.dll', 'msvcp140_1.dll', 'vcruntime140.dll', 'vcruntime140_1.dll']) {
  if (!fs.existsSync(path.join(voice, file))) throw new Error(`${file} is missing from ${voice}`);
}
const version = JSON.parse(fs.readFileSync(path.join(APP, 'package.json'), 'utf8')).version;

const [appPath] = await packager({
  dir: APP, out, overwrite: true, platform: 'win32', arch: 'x64',
  electronVersion: '45.3.3',
  name: 'Foorsa', executableName: 'Foorsa', appVersion: version, buildVersion: version,
  appCopyright: '© 2026 Foorsa', icon: path.join(here, 'foorsa.ico'),
  win32metadata: { CompanyName: 'Foorsa', FileDescription: 'Foorsa', InternalName: 'Foorsa', OriginalFilename: 'Foorsa.exe', ProductName: 'Foorsa' },
  asar: true, prune: false, derefSymlinks: true,
  extraResource: [path.resolve(voice)],
  ignore: [/^\/node_modules/, /\.map$/, /^\/test/, /^\/mas/, /^\/win/, /^\/native/, /^\/voice\/(?!NOTICE\.md$)/]
});
console.log(appPath);
