'use strict';
// Automatic updates. Foorsa asks Foorsa's download space which version is current, at start and every few
// hours. A newer one is downloaded in the background and checked against its SHA-256; then Foorsa says it
// is ready (a notification and the menu's "Restart to update"), and it is installed when the person
// restarts or quits Foorsa. A Mac copies the new Foorsa.app out of the DMG in place of this one; Windows
// runs the installer silently. Calls are never cut: nothing restarts by itself.
const { app, net } = require('electron');
const path = require('node:path');
const fs = require('node:fs');
const crypto = require('node:crypto');
const { spawn } = require('node:child_process');

const FEED = 'https://home.foorsa.ma/downloads/desktop/latest.json';
const FIRST_CHECK_MS = 60 * 1000;
const EVERY_MS = 6 * 60 * 60 * 1000;

function newer(a, b) {
  const pa = String(a).split('.').map(n => parseInt(n, 10) || 0), pb = String(b).split('.').map(n => parseInt(n, 10) || 0);
  for (let i = 0; i < Math.max(pa.length, pb.length); i++) { const d = (pa[i] || 0) - (pb[i] || 0); if (d) return d > 0; }
  return false;
}

// Which file of the feed this copy of Foorsa installs.
function pick(feed, platform, arch) {
  const f = platform === 'darwin' ? feed && feed.mac && feed.mac[arch === 'arm64' ? 'arm64' : 'x64'] : platform === 'win32' ? feed && feed.win : null;
  if (!f || typeof f.url !== 'string' || !/^[0-9a-f]{64}$/.test(String(f.sha256)) || !(Number(f.size) > 0)) return null;
  const url = new URL(f.url, FEED);
  if (url.protocol !== 'https:' || !['home.foorsa.ma', 'student.foorsa.ma'].includes(url.hostname)) return null;
  return { url: url.href, sha256: f.sha256, size: Number(f.size) };
}

function create({ version, platform, feedURL = FEED, dir, onReady, log = () => {} }) {
  const state = { ready: null, busy: false, timer: null };
  const folder = dir || path.join(app.getPath('userData'), 'updates');

  async function fetchJSON(url) {
    const response = await net.fetch(url, { cache: 'no-store' });
    if (!response.ok) throw new Error(`feed ${response.status}`);
    return response.json();
  }
  async function download(file, target) {
    const response = await net.fetch(file.url);
    if (!response.ok || !response.body) throw new Error(`download ${response.status}`);
    const hash = crypto.createHash('sha256');
    const part = target + '.part';
    const out = fs.createWriteStream(part);
    let got = 0;
    const reader = response.body.getReader();
    try {
      for (;;) {
        const { done, value } = await reader.read();
        if (done) break;
        got += value.length;
        if (got > file.size) throw new Error('download larger than announced');
        hash.update(value);
        if (!out.write(Buffer.from(value))) await new Promise(r => out.once('drain', r));
      }
    } finally { await new Promise(r => out.end(r)); }
    if (got !== file.size || hash.digest('hex') !== file.sha256) { fs.rmSync(part, { force: true }); throw new Error('download does not match'); }
    fs.renameSync(part, target);
  }

  async function check() {
    if (state.busy || state.ready) return state.ready;
    state.busy = true;
    try {
      const feed = await fetchJSON(feedURL);
      if (!feed || typeof feed.version !== 'string' || !newer(feed.version, version)) return null;
      const file = pick(feed, platform, process.arch);
      if (!file) return null;
      fs.mkdirSync(folder, { recursive: true });
      for (const old of fs.readdirSync(folder)) if (!old.includes(feed.version)) fs.rmSync(path.join(folder, old), { recursive: true, force: true });
      const target = path.join(folder, `Foorsa-${feed.version}${platform === 'darwin' ? '.dmg' : '.exe'}`);
      const have = fs.existsSync(target) && crypto.createHash('sha256').update(fs.readFileSync(target)).digest('hex') === file.sha256;
      if (!have) await download(file, target);
      state.ready = { version: feed.version, file: target, notes: typeof feed.notes === 'string' ? feed.notes.slice(0, 300) : '' };
      log('update ready', feed.version);
      if (onReady) onReady(state.ready);
      return state.ready;
    } catch (error) {
      log('update check failed', String(error && error.message || error));
      return null;
    } finally { state.busy = false; }
  }

  function start() {
    if (state.timer) return;
    setTimeout(() => { check(); }, FIRST_CHECK_MS).unref?.();
    state.timer = setInterval(() => { check(); }, EVERY_MS);
    state.timer.unref?.();
  }

  // The script that installs the downloaded version once this Foorsa has quit, then opens it again.
  function installScript(relaunch) {
    const ready = state.ready;
    if (!ready) return null;
    if (platform === 'darwin') {
      const appPath = path.resolve(process.execPath, '..', '..', '..'); // …/Foorsa.app
      const q = s => `'${String(s).replace(/'/g, `'\\''`)}'`;
      return { cmd: '/bin/bash', args: ['-c', [
        `while kill -0 ${process.pid} 2>/dev/null; do sleep 0.3; done`,
        `MP=$(mktemp -d /tmp/foorsa-update.XXXXXX)`,
        `hdiutil attach -nobrowse -noverify -readonly -mountpoint "$MP" ${q(ready.file)} >/dev/null || exit 1`,
        `if [ -d "$MP/Foorsa.app" ]; then`,
        `  NEW=${q(appPath + '.new')}; rm -rf "$NEW"`,
        `  ditto "$MP/Foorsa.app" "$NEW" && xattr -cr "$NEW" && rm -rf ${q(appPath + '.old')} && mv ${q(appPath)} ${q(appPath + '.old')} && mv "$NEW" ${q(appPath)} && rm -rf ${q(appPath + '.old')}`,
        `fi`,
        `hdiutil detach "$MP" -force >/dev/null 2>&1; rmdir "$MP" 2>/dev/null`,
        `rm -f ${q(ready.file)}`,
        relaunch ? `open ${q(appPath)}` : ':'
      ].join('\n')] };
    }
    if (platform === 'win32') {
      const exe = process.execPath;
      // The installer closes any Foorsa still open, replaces the files and leaves the settings.
      const lines = [`timeout /t 2 /nobreak >nul`, `"${ready.file}" /S`, `del /q "${ready.file}"`];
      if (relaunch) lines.push(`start "" "${exe}"`);
      return { cmd: process.env.ComSpec || "cmd.exe", args: ["/d", "/s", "/c", `"${lines.join(" & ")}"`] };
    }
    return null;
  }
  function install(relaunch) {
    const script = installScript(relaunch);
    if (!script) return false;
    try {
      const child = spawn(script.cmd, script.args, { detached: true, stdio: 'ignore', windowsHide: true, windowsVerbatimArguments: platform === 'win32' });
      child.unref();
      state.ready = null;
      return true;
    } catch { return false; }
  }

  return { check, start, install, installScript, get ready() { return state.ready; } };
}

module.exports = { create, newer, pick, FEED };
