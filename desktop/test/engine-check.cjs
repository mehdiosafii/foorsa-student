'use strict';
// node desktop/test/engine-check.cjs <Foorsa Voice> <the ONNX Runtime library> [folder for the models]
// The voice program on the computer this runs on: it fetches the models as the app does, takes a colleague out of a
// short clip and is compared with what it gave where it was measured, says how fast this computer is, and then
// everything is done to it that should not be. Ends with an error when anything is not as it should be.
// two-voices.wav: LibriSpeech (CC BY 4.0), readers 4077 (the person, 0 to 6 s) and 1995 (somebody behind, from 3 s).
const { spawn } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { Voice } = require('../src/voice');
const { Engine, samples } = require('../src/voice-engine');

const [program, runtime, folder = path.join(os.tmpdir(), 'foorsa-voice-models')] = process.argv.slice(2);
if (!program || !runtime) { console.error('usage: engine-check.cjs <Foorsa Voice> <ONNX Runtime library> [folder for the models]'); process.exit(2); }
let failed = 0;
const say = (what, ok, more = '') => { console.log(`${ok ? '  ok  ' : ' FAIL '} ${what}${more === '' ? '' : `: ${more}`}`); if (!ok) failed++; };
const wait = ms => new Promise(r => { setTimeout(r, ms); });
const inTime = (promise, ms = 15000) => Promise.race([promise, wait(ms).then(() => null)]);
const gone = engine => new Promise(r => { engine.on('gone', r); });
const exited = child => new Promise(r => { child.on('exit', (code, signal) => r(`ended (${signal || code})`)); });
const start = (options = {}) => new Engine({ program, models: folder, runtime, ...options });
const loudness = x => { const out = []; for (let i = 0; i + 1600 <= x.length; i += 1600) { let s = 0; for (let k = i; k < i + 1600; k++) s += x[k] * x[k]; out.push(10 * Math.log10(s / 1600 + 1e-9)); } return out; };
let ids = 1;
function answer(engine, id, ms = 20000) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('no answer')), ms);
    const on = (kind, from, payload) => { if (from === id) { clearTimeout(timer); engine.off('message', on); resolve([kind, payload.toString('utf8')]); } };
    engine.on('message', on);
  });
}
function run(engine, x, voice, { hops = 5, bite = 640 } = {}) {
  const id = ids++;
  return new Promise((resolve, reject) => {
    const parts = [];
    const on = (kind, from, payload) => {
      if (from !== id) return;
      if (kind === 'c') { parts.push(samples(payload)); return; }
      if (kind === 'o') return;
      engine.off('message', on); engine.send('X', id);
      if (kind === 'e') { reject(new Error(payload.toString('utf8'))); return; }
      const out = new Float32Array(parts.reduce((n, p) => n + p.length, 0));
      let at = 0;
      for (const p of parts) { out.set(p, at); at += p.length; }
      resolve(out);
    };
    engine.on('message', on);
    engine.open(id, hops, voice);
    for (let i = 0; i < x.length; i += bite) engine.send('P', id, x.subarray(i, i + bite));
    engine.send('F', id);
  });
}
// The person's loud moments after the cleaning, where this was measured (100 ms each, dB).
const PERSON = [-19.9, -29.8, -20.4, -18.1, -30.2, -33.3, -23.8, -28.4, -35.5, -39.5, -24.9, -27.5, -25.5, -23.7, -32.8, -34.6, -28.1, -28.6, -39.4, -30, -41, -47.8, -41.5, -33.7, -39.5, -21.2, -27.9, -35.2, -26.5, -24.1];

(async () => {
  const bytes = fs.readFileSync(path.join(__dirname, 'two-voices.wav')).subarray(44);
  const clip = Float32Array.from({ length: bytes.length >> 1 }, (_, i) => bytes.readInt16LE(i * 2) / 32768);
  const voice = clip.slice(0, 48000), call = clip.slice(48000);
  console.log(`${os.type()} ${os.release()} ${os.arch()}, ${os.cpus().length} cores, ${(os.cpus()[0] || {}).model}`);

  let from = Date.now();
  const ready = new Voice({ folder, program, runtime, fetch: (url, more) => fetch(url, more), version: 'check' });
  const state = await ready.prepare();
  say('the models arrive and it gets ready', state.state === 'ready', state.problem || `${Math.round((Date.now() - from) / 1000)} s`);
  if (state.state !== 'ready') process.exit(1);
  console.log(`       speed: one second of a call takes ${Math.round(state.speed.b40 * 1000)} ms in short steps, ${Math.round(state.speed.b64 * 1000)} ms in longer ones; a voice check ${Math.round(state.speed.check)} ms`);
  ready.close();

  {
    from = Date.now();
    const engine = start();
    console.log(`       ${JSON.stringify(await engine.info())}, loaded in ${Date.now() - from} ms`);
    const cleaned = loudness(await run(engine, call, voice)), before = loudness(call);
    const off = PERSON.map((v, i) => (v > -32 ? Math.abs(cleaned[i] - v) : 0));
    say('the person is as they were where this was measured', Math.max(...off) < 1.5, `at most ${Math.max(...off).toFixed(2)} dB apart`);
    const behind = before.map((v, i) => (i >= 30 && v > -45 ? cleaned[i] : null)).filter(v => v !== null);
    say('the colleague is gone', Math.max(...behind) < -55, `at most ${Math.max(...behind).toFixed(0)} dB left of ${Math.max(...before.slice(30)).toFixed(0)}`);
    const whose = async x => samples(await engine.ask('V', 20000, x)), dot = (a, b) => a.reduce((s, v, i) => s + v * b[i], 0);
    const mine = await whose(voice), same = dot(mine, await whose(call.slice(0, 48000))), other = dot(mine, await whose(call.slice(48000)));
    say('it tells the two apart', Math.abs(same - 0.666) < 0.05 && Math.abs(other - 0.02) < 0.05, `${same.toFixed(3)} and ${other.toFixed(3)}`);

    // Wrong requests, broken sound, too many at once.
    let a = answer(engine, 905); engine.send('P', 905, new Float32Array(1024)); say('sound before a voice is refused', (await a)[0] === 'e');
    a = answer(engine, 906); engine.open(906, 8, new Float32Array(100)); say('a voice sample too short is refused', (await a)[0] === 'e'); engine.send('X', 906);
    a = answer(engine, 907); engine.send('O', 907, Buffer.from([1, 2])); say('a request cut short is refused', (await a)[0] === 'e');
    a = answer(engine, 908); engine.send('?', 908); say('an unknown request is refused', (await a)[0] === 'e');
    const broken = call.slice(); for (let i = 8000; i < 8400; i++) broken[i] = i % 3 ? NaN : Infinity;
    const after = await run(engine, broken, voice), late = loudness(after);
    say('a few broken samples do not spread', after.every(Number.isFinite) && PERSON.every((v, i) => i < 10 || v < -32 || Math.abs(late[i] - v) < 4));
    say('silence stays silent', Math.max(...(await run(engine, new Float32Array(48000), voice)).map(Math.abs)) < 0.001);
    say('nothing, and next to nothing', (await run(engine, new Float32Array(0), voice)).length === 0 && (await run(engine, call.slice(0, 100), voice)).length <= 100);
    const four = [921, 922, 923, 924], opened = four.map(id => answer(engine, id));
    for (const id of four) engine.open(id, 8, voice);
    say('four streams at once', (await Promise.all(opened)).every(([kind]) => kind === 'o'));
    a = answer(engine, 925); engine.open(925, 8, voice); say('a fifth is refused', (await a)[0] === 'e');
    const ended = exited(engine.child);
    engine.stop();
    say('it stops when it is told', !!(await inTime(ended, 5000)));
  }

  {
    const engine = start(), over = gone(engine);
    await engine.info();
    run(engine, call, voice).catch(() => {});
    setTimeout(() => engine.child.kill(process.platform === 'win32' ? undefined : 'SIGKILL'), 200);
    say('killed in the middle of a call: the app hears of it', /stopped/.test((await inTime(over)) || ''));
  }
  {
    const child = spawn(program, [folder, runtime], { windowsHide: true }), over = exited(child);
    child.stdin.on('error', () => {}); child.stdin.end();
    const how = await inTime(over);
    say('when Foorsa is closed it ends by itself', !!how, how || 'still there');
    if (!how) child.kill();
  }
  {
    const child = spawn(program, [folder, runtime], { windowsHide: true }), over = exited(child);
    child.stdin.on('error', () => {}); child.stdin.write('GET / HTTP/1.1\r\n\r\n');
    const how = await inTime(over);
    say('nonsense ends it', !!how, how || 'still there');
    if (!how) child.kill();
  }
  const other = fs.mkdtempSync(path.join(os.tmpdir(), 'foorsa-voice-check-'));
  say('without models it says so and ends', /onnx|load|exist|file/i.test((await inTime(gone(start({ models: other })))) || ''));
  for (const file of fs.readdirSync(folder).filter(f => f.endsWith('.onnx'))) fs.copyFileSync(path.join(folder, file), path.join(other, file));
  fs.truncateSync(path.join(other, 'chunk_int8.onnx'), 30000000);
  say('a model cut short: it says so and ends', !!(await inTime(gone(start({ models: other })))));
  const odd = path.join(other, 'مجلد é ü 中 with spaces');
  fs.mkdirSync(odd);
  for (const file of fs.readdirSync(folder).filter(f => f.endsWith('.onnx'))) fs.copyFileSync(path.join(folder, file), path.join(odd, file));
  const there = start({ models: odd });
  say('a folder named in Arabic, Chinese and with accents', !!(await there.info().catch(() => null)));
  there.stop();
  say('without the runtime it says so and ends', /did not load/.test((await inTime(gone(start({ runtime: path.join(other, 'nothing') })))) || ''));
  say('without the program the app is told', /ENOENT/.test((await inTime(gone(start({ program: path.join(other, 'nothing') })))) || ''));
  await wait(300);
  fs.rmSync(other, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
  console.log(failed ? `${failed} FAILED` : 'all as it should be');
  process.exit(failed ? 1 : 0);
})().catch(error => { console.error(error); process.exit(1); });
