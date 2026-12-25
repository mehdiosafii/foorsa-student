'use strict';
// The whole of voice cleaning in the real app, on the computer this runs on: two calls and two voice notes with a
// microphone that hears the same 11 s over and over (a quiet room, then two-voices.wav: the person, both, only the
// colleague), hanging up, muting, and the voice program killed in the middle of a call. home.foorsa.ma is a stand-in
// on this computer that serves the site's real voice files.
//
//   node desktop/test/app-check/check.cjs --app <Electron> --voice <folder>   the app in this folder, as a developer runs it
//   node desktop/test/app-check/check.cjs --app <Foorsa> --data <its data folder>   an installed one
//   --pages <folder or address>   where the site's /voice/ files are (https://home.foorsa.ma/voice/ unless it says)
//   --mic page                    the page plays the file itself (a Mac asks somebody before an app hears a microphone)
//   --keep <folder>               also writes down what was heard
const { spawn, execFileSync } = require('node:child_process');
const fs = require('node:fs');
const https = require('node:https');
const os = require('node:os');
const path = require('node:path');
const { MODELS } = require('../../src/voice');

const args = Object.fromEntries(process.argv.slice(2).join('\n').split(/\n?--/).filter(Boolean).map(a => a.split('\n')));
const { app, voice, keep, mic = 'file', pages = 'https://home.foorsa.ma/voice/' } = args;
if (!app || (!voice && !args.data)) { console.error("see the top of this file"); process.exit(2); }
const work = fs.mkdtempSync(path.join(os.tmpdir(), 'foorsa-app-check-')), data = args.data || path.join(work, 'data');
const PORT = 8443, LIMIT_MS = 15 * 60 * 1000, WIN = process.platform === 'win32';
const wait = ms => new Promise(r => { setTimeout(r, ms); });
// The rules home.foorsa.ma's own pages are held to.
const RULES = "default-src 'self'; script-src 'self' 'wasm-unsafe-eval' https://accounts.google.com; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob: https:; connect-src 'self' https://home.foorsa.ma; worker-src 'self' blob:; media-src 'self' data: blob: https:; object-src 'self' blob:; base-uri 'self'; form-action 'self'; frame-ancestors 'none'";
const TYPES = { '.js': 'text/javascript', '.html': 'text/html; charset=utf-8', '.wav': 'audio/wav' };

// The quiet room comes first: Chrome's own noise cleaning takes whatever never pauses for noise.
const VOICES = path.join(__dirname, '..', 'two-voices.wav'), QUIET = 200;   // times 10 ms
const MICROPHONE = (() => {
  const wav = fs.readFileSync(VOICES), quiet = Buffer.alloc(QUIET * 160 * 2);
  for (let i = 0, seed = 1; i < quiet.length; i += 2) { seed = (seed * 48271) % 2147483647; quiet.writeInt16LE(Math.round((seed / 2147483647 - 0.5) * 60), i); }
  const all = Buffer.concat([wav.subarray(0, 44), quiet, wav.subarray(44)]);
  all.writeUInt32LE(all.length - 8, 4); all.writeUInt32LE(all.length - 44, 40);
  return all;
})();

let failed = 0, slow = false;
const line = (ok, what, more = '') => { console.log(`${ok ? '  ok  ' : ' FAIL '} ${what}${more === '' ? '' : `: ${more}`}`); if (!ok) failed++; };
const said = new Map(), saved = new Map();
let finished = () => {};
const over = new Promise(resolve => { finished = resolve; });

// ---- the stand-in site ------------------------------------------------------------------------

/** The site's files as they are, but for a clock: how long after it was spoken each 8 ms came back cleaned. */
function timed(name, text) {
  const add = { 'live.js': ['this.cleanTo = step + 1;', "if (this.state === 'on') { const ago = this.time - 1 - step; (this.ages ??= new Array(100).fill(0))[Math.min(99, ago)]++; }"],
    'worklet.js': ['this.cleaner.process(plain, out);', 'if (this.steps % 250 === 0 && this.cleaner.ages) this.port.postMessage({ ages: this.cleaner.ages, delay: this.cleaner.delay });'],
    'clean.js': ['node.port.onmessage = ({ data }) => {', 'if (data.ages) { globalThis.foorsaAges = data; return; }'] }[name];
  return add ? text.replace(add[0], () => add.join(' ')) : text;
}

let taken = false, child;
// The voice program this app started, and no other.
const kill = () => { try { if (WIN) execFileSync('taskkill', ['/F', '/IM', 'foorsa-voice.exe'], { stdio: 'pipe' }); else execFileSync('pkill', ['-9', '-P', String(child.pid), '-if', 'foorsa.voice'], { stdio: 'pipe' }); return true; } catch (error) { return String(error.message).slice(0, 200); } };
async function site() {
  execFileSync('openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '2', '-subj', '/CN=home.foorsa.ma', '-keyout', path.join(work, 'key.pem'), '-out', path.join(work, 'cert.pem')], { stdio: 'pipe', env: { ...process.env, MSYS_NO_PATHCONV: '1', MSYS2_ARG_CONV_EXCL: '*' } });
  const voiceFile = async name => (/^https:/.test(pages) ? Buffer.from(await (await fetch(new URL(name, pages))).arrayBuffer()) : fs.readFileSync(path.join(pages, name)));
  const server = https.createServer({ key: fs.readFileSync(path.join(work, 'key.pem')), cert: fs.readFileSync(path.join(work, 'cert.pem')) }, async (request, response) => {
    const { pathname, searchParams } = new URL(request.url, 'https://home.foorsa.ma'), name = path.posix.basename(pathname);
    const answer = (body, type = 'application/json') => { response.writeHead(200, { 'Content-Type': type, 'Content-Security-Policy': RULES, 'Cache-Control': 'no-store' }); response.end(typeof body === 'string' || Buffer.isBuffer(body) ? body : JSON.stringify(body)); };
    const body = async () => { const parts = []; for await (const p of request) parts.push(p); return Buffer.concat(parts); };
    try {
      if (pathname === '/api/me/voice-cleaning') answer({ enabled: true });
      else if (pathname === '/check/turn') { await body(); answer({ yours: !taken, mic }); taken = true; }
      else if (pathname === '/check/kill') { await body(); answer(JSON.stringify(kill())); }
      else if (pathname === '/check/say') { const { what, ...more } = JSON.parse(await body()); said.set(what, more); console.log(`       ${what} ${JSON.stringify(more).slice(0, 400)}`); answer({}); if (what === 'done') finished('done'); }
      else if (pathname === '/check/save') { const b = await body(); saved.set(searchParams.get('name'), new Float32Array(b.buffer.slice(b.byteOffset, b.byteOffset + b.length - (b.length % 4)))); answer({}); }
      else if (pathname.startsWith('/voice/')) answer(timed(name, String(await voiceFile(name))), TYPES['.js']);
      else if (pathname === '/check/microphone.wav') answer(MICROPHONE, TYPES['.wav']);
      else if (pathname.startsWith('/check/')) answer(fs.readFileSync(path.join(__dirname, name)), TYPES[path.extname(name)]);
      else answer(fs.readFileSync(path.join(__dirname, 'page.html')), TYPES['.html']);
    } catch (error) { response.writeHead(500); response.end(String(error)); console.log(`       ${pathname}: ${error.message}`); }
  });
  await new Promise((resolve, reject) => { server.on('error', reject); server.listen(PORT, '127.0.0.1', resolve); });
  return server;
}

// ---- what was heard ---------------------------------------------------------------------------

const STEP = 160;                                         // 10 ms
const levels = x => { const out = []; for (let i = 0; i + STEP <= x.length; i += STEP) { let s = 0; for (let k = i; k < i + STEP; k++) s += x[k] * x[k]; out.push(Math.max(-75, 10 * Math.log10(s / STEP + 1e-9))); } return out; };
const middle = v => { const s = [...v].sort((a, b) => a - b); return s.length ? s[s.length >> 1] : NaN; };
const average = v => v.reduce((a, b) => a + b, 0) / (v.length || 1);
function alike(a, b) { const ma = average(a), mb = average(b); let ab = 0, aa = 0, bb = 0; for (let i = 0; i < a.length; i++) { const x = a[i] - ma, y = b[i] - mb; ab += x * y; aa += x * x; bb += y * y; } return ab / Math.sqrt(aa * bb + 1e-9); }
const soundOf = wav => { const b = wav.subarray(44); return Float32Array.from({ length: b.length >> 1 }, (_, i) => b.readInt16LE(i * 2) / 32768); };

const CLIP = levels(soundOf(MICROPHONE));
/**
 * before: what the microphone heard, after: what left. Both levels every 10 ms. Finds where in the clip each moment is
 * and how late the sound comes out, then tells the person's own three seconds from the colleague's.
 */
function heard(before, after, from = 0) {
  const n = CLIP.length, look = before.slice(from), at = Array.from({ length: n / 5 }, (_, k) => k * 5).map(o => [alike(look, look.map((_, t) => CLIP[(t + o) % n])), o]).sort((a, b) => b[0] - a[0])[0];
  let best = [-1, 0];
  for (let o = at[1] - 5; o <= at[1] + 5; o++) best = [[alike(look, look.map((_, t) => CLIP[(t + o + n) % n])), o], best].sort((a, b) => b[0] - a[0])[0];
  const phase = t => (t + best[1] - QUIET + 3 * n) % n, person = [], colleague = [];
  let late = [-1, 0];
  for (let lag = -20; lag <= 120; lag++) {
    const a = [], b = [];
    look.forEach((v, t) => { const f = after[from + t + lag]; if (f !== undefined && phase(t) < 300) { a.push(v); b.push(f); } });
    late = [[alike(a, b), lag], late].sort((x, y) => y[0] - x[0])[0];
  }
  const top = middle(look.filter((_, t) => phase(t) < 300 && CLIP[phase(t) + QUIET] > -35));
  look.forEach((v, t) => {
    const near = [-1, 0, 1].map(d => after[from + t + late[1] + d]).filter(x => x !== undefined), p = phase(t);
    if (near.length < 3) return;
    if (p >= 15 && p < 285 && v > top - 8) person.push(v - Math.max(...near));
    if (p >= 620 && p < 885 && v > -50) colleague.push(v - average(near));
  });
  return { sure: best[0], lateMs: late[1] * 10, lost: average(person), words: person.filter(v => v > 6).length / (person.length || 1), down: middle(colleague), still: colleague.filter(v => v < 10).length / (colleague.length || 1), of: [person.length, colleague.length] };
}
function judge(what, before, after, from, least) {
  const r = heard(levels(before), levels(after), from), pc = v => `${(v * 100).toFixed(1)}%`;
  // A microphone that heard nothing, or something else, measures as nonsense: say that instead.
  if (slow && r.sure <= 0.6) { console.log(`  --   ${what}: nothing to judge, this computer could not even play the clip (alike ${r.sure.toFixed(2)})`); return; }
  if (r.sure <= 0.6 || r.of[0] <= 60 || r.of[1] <= 60) return line(false, `${what}: the microphone heard the clip`, `${before.length} samples, ${Math.round(Math.max(...levels(before)))} dB at most, alike ${r.sure.toFixed(2)}, ${r.of.join(' and ')} moments to compare`);
  line(r.lost < 1.5 && r.words < 0.06, `${what}: the person is there`, `${r.lost.toFixed(1)} dB quieter, ${pc(r.words)} of their words lost${from === null ? '' : `, ${r.lateMs} ms later`}`);
  line(r.down > least, `${what}: the colleague is not`, `${r.down.toFixed(0)} dB down, still heard ${pc(r.still)} of the time`);
}

// ---- the app ----------------------------------------------------------------------------------

(async () => {
  const server = await site();
  fs.mkdirSync(data, { recursive: true });
  fs.writeFileSync(path.join(data, 'microphone.wav'), MICROPHONE);   // the App Store's app reads only its own folder
  fs.writeFileSync(path.join(data, 'desktop-settings.json'), JSON.stringify({ setupDone: true, desktopShortcutOffered: true, permissions: { media: 'granted', notifications: 'granted', location: 'granted' }, lastUsedAt: Date.now() }));
  const switches = [`--host-resolver-rules=MAP home.foorsa.ma 127.0.0.1:${PORT}`, '--ignore-certificate-errors', '--use-fake-device-for-media-stream', `--use-file-for-fake-audio-capture=${path.join(data, 'microphone.wav')}`, '--autoplay-policy=no-user-gesture-required'];
  // Behind a proxy (where Claude works) the models come through it.
  if (process.env.HTTPS_PROXY) switches.push(`--proxy-server=${process.env.HTTPS_PROXY.replace(/^https?:\/\//, '')}`, '--proxy-bypass-list=home.foorsa.ma');
  if (process.platform === 'linux') switches.push('--no-sandbox', '--disable-gpu');
  const env = { ...process.env, FOORSA_CHECK_SWITCHES: JSON.stringify(switches), FOORSA_CHECK_DATA: data, ...(voice ? { FOORSA_TEST_VOICE: path.resolve(voice) } : {}) };
  child = spawn(app, voice ? [...(process.platform === 'linux' ? ['--no-sandbox'] : []), path.join(__dirname, 'boot.cjs')] : switches, { env, stdio: ['ignore', 'pipe', 'pipe'] });
  let log = '';
  for (const out of [child.stdout, child.stderr]) out.on('data', d => { log = (log + String(d).split('\n').filter(l => !/ALSA|alsa_util|dbus/.test(l)).join('\n')).slice(-3000); });
  child.on('error', error => finished(`the app did not start: ${error.message}`));
  child.on('exit', (code, signal) => finished(`the app ended (${signal || code})`));
  const how = await Promise.race([over, wait(LIMIT_MS).then(() => 'it took too long')]);

  const get = what => said.get(what) || {}, ready = get('prepared').state || {}, note = get('note'), recorded = get('recorded note');
  console.log('');
  line(how === 'done', 'it came to its end', how === 'done' ? '' : how);
  if (get('error').error) line(false, 'nothing broke', get('error').error);
  line(get('app').bridge === 'function', 'the page and the app know each other', get('app').version);
  line(ready.state === 'ready', 'the models arrived and the program is ready', ready.problem || `${MODELS.length} files`);
  const speed = ready.speed || {}, pace = get('status').pace;
  // Not much faster than a call: it may have to rest in one, and a voice note may go as it was recorded.
  slow = speed.b64 > 0.4;
  /** When half, and when nearly all, of the cleaned sound of a call was back. */
  const back = ({ ages, delay } = {}) => {
    const all = (ages || []).reduce((a, b) => a + b, 0);
    if (!all) return;
    const within = share => { let n = 0, i = 0; while (i < 99 && (n += ages[i]) < all * share) i++; return i * 8; };
    console.log(`       cleaned sound was back ${within(0.5)} ms after it was spoken half of the time, ${within(0.99)} ms 99 times in 100, ${within(1)} ms at most, with time for ${delay * 8} ms`);
  };
  if (speed.b40) console.log(`       one second of a call takes ${Math.round(speed.b40 * 1000)} ms in short steps, ${Math.round(speed.b64 * 1000)} ms in longer ones: ${pace ? `calls go out ${pace.delay * 8} ms later` : 'too slow for calls, voice notes only'}`);
  line(note.cleaned === true || (slow && note.ms > 3900), note.cleaned ? 'a voice note comes back clean' : 'a voice note is not ready in time and goes as it is', `${note.ms} ms for 9 s`);
  if (saved.has('note')) judge('voice note', soundOf(MICROPHONE), saved.get('note'), null, 20);
  line(recorded.cleaned === true || (slow && recorded.waited > 3900), recorded.cleaned ? 'a voice note recorded here comes back clean' : 'a voice note recorded here is not ready in time and goes as it is', `${recorded.mime}, listened to ${recorded.early} of ${recorded.heard} times while it was recorded, ${recorded.waited} ms after it ended`);
  if (saved.has('recorded')) judge('recorded note', saved.get('recorded-before'), saved.get('recorded'), null, 15);
  line(get('plain call').far > -45, 'a call carries sound', `${Math.round(get('plain call').far)} dB`);
  if (pace) {
    for (const [name, soonest] of [['first call', 25000], ['second call', 8000]]) {
      const one = get(name), file = name.replace(' ', '-'), on = one.on;
      line(one.cleaned === true && on !== null && on < soonest * (slow ? 2 : 1) && (one.events.length <= 3 || (slow && !one.events.some(e => e[1] === 'off'))), `${name}: cleaned`, `after ${(on / 1000).toFixed(1)} s ${JSON.stringify(one.events)}`);
      back(one.back);
      if (saved.has(`${file}-far`) && on) judge(name, saved.get(`${file}-mic`), saved.get(`${file}-far`), Math.round(on / 10) + 100, 12);
    }
    line(get('hang up').microphone === 'ended', 'hanging up turns the microphone off');
    line(get('mute').muted < -70 && get('mute').back > -45 && get('mute').stillClean, 'mute and unmute', `${Math.round(get('mute').muted)} and ${Math.round(get('mute').back)} dB`);
    line(get('stopped by the page').plain === true && get('stopped by the page').live === 'live', 'the page can take it off a call');
    const killed = get('killed');
    line(killed.on !== null && killed.killed === true && killed.plain === true && killed.live === 'live', 'the program killed in a call: the plain microphone goes on', JSON.stringify(killed));
    line(get('after it was killed').far > -45, 'and the client still hears the person', `${Math.round(get('after it was killed').far)} dB`);
    line(get('the call after').cleaned === true && get('the call after').on !== null, 'the next call is cleaned again', `after ${(get('the call after').on / 1000).toFixed(1)} s`);
  }
  if (keep) { fs.mkdirSync(keep, { recursive: true }); for (const [name, x] of saved) fs.writeFileSync(path.join(keep, `${name}.f32`), Buffer.from(x.buffer)); }
  if (failed || how !== 'done') console.log(`\nthe app said:\n${log}`);
  child.removeAllListeners('exit'); child.kill(); await wait(1500); try { child.kill('SIGKILL'); } catch { /* gone */ }
  server.close(); server.closeAllConnections();
  fs.rmSync(work, { recursive: true, force: true, maxRetries: 5, retryDelay: 300 });
  console.log(failed ? `\n${failed} FAILED` : '\nall as it should be');
  process.exit(failed ? 1 : 0);
})().catch(error => { console.error(error); process.exit(1); });
