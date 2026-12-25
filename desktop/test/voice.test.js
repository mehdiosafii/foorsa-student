'use strict';
// node --test desktop/test/*.test.js
// The desktop side of voice cleaning (src/voice.js) with a stand-in for the engine, and downloads that go wrong.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { EventEmitter } = require('node:events');
const { PassThrough, Writable } = require('node:stream');
const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { Voice } = require('../src/voice');
const { frame } = require('../src/voice-engine');

const sha = data => crypto.createHash('sha256').update(data).digest('hex');
const FILES = { one: Buffer.alloc(300000, 1), two: Buffer.alloc(120000, 2) };
const MODELS = Object.entries(FILES).map(([file, data]) => ({ file, bytes: data.length, sha256: sha(data), url: `https://models.test/${file}` }));
const until = async (what, ms = 3000) => { const end = Date.now() + ms; while (!what()) { if (Date.now() > end) throw new Error('waited too long'); await new Promise(r => { setTimeout(r, 5); }); } };
const silence = n => new Float32Array(n);

/** Answers as the engine does: O with o, P with the same sound back, F with f, V with 256 numbers. */
class StandIn extends EventEmitter {
  constructor(world) {
    super();
    this.pid = 1; this.world = world; this.got = []; this.held = Buffer.alloc(0); this.open = new Set();
    this.stdout = new PassThrough(); this.stderr = new PassThrough();
    this.stdin = new Writable({ write: (chunk, _, next) => { this.held = Buffer.concat([this.held, chunk]); this.read(); next(); } });
  }
  read() {
    while (this.held.length >= 4 && this.held.length >= 4 + this.held.readUInt32LE(0)) {
      const size = this.held.readUInt32LE(0), kind = String.fromCharCode(this.held[4]), id = this.held.readUInt32LE(5), body = Buffer.from(this.held.subarray(9, 4 + size));
      this.held = this.held.subarray(4 + size);
      this.got.push([kind, id, body.length]);
      if (this.world.hang && 'OPFV'.includes(kind)) continue;
      if (kind === 'I') this.say('i', id, Buffer.from('{}'));
      else if (kind === 'B') this.say('b', id, Buffer.from(JSON.stringify(this.world.speed)));
      else if (kind === 'O') { this.open.add(id); this.say('o', id); }
      else if (kind === 'P') { if (this.open.has(id)) this.say('c', id, body); else this.say('e', id, Buffer.from('no such stream')); }
      else if (kind === 'F') this.say('f', id);
      else if (kind === 'V') this.say('v', id, Buffer.from(new Float32Array(256).fill(0.5).buffer));
      else if (kind === 'X') this.open.delete(id);
    }
  }
  say(kind, id, body = Buffer.alloc(0)) { this.stdout.write(frame(kind, id, body)); }
  kill() { this.die(null, 'SIGKILL'); }
  die(code = 1, signal = null) { if (!this.dead) { this.dead = true; setImmediate(() => this.emit('close', code, signal)); } }
}
function world(more = {}) {
  const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'foorsa-voice-test-')), w = { folder, engines: [], asked: [], speed: { b40: 0.1, b64: 0.08 }, ...more };
  w.make = options => new Voice({
    folder: path.join(folder, 'voice'), program: process.execPath, runtime: process.execPath, models: MODELS, version: '1', retryMs: 40, stalledMs: 1000, silentMs: 1000,
    fetch: async (url, { signal } = {}) => { w.asked.push(path.basename(url)); return (w.answer || (name => new Response(FILES[name])))(path.basename(url), signal); },
    spawnWith: () => { const e = new StandIn(w); w.engines.push(e); return e; }, ...options
  });
  return w;
}
/** A page's port as Electron hands it over. */
class Port extends EventEmitter {
  constructor() { super(); this.told = []; this.closed = false; }
  postMessage(message) { if (this.closed) throw new Error('closed'); this.told.push(message); }
  start() {}
  say(data) { this.emit('message', { data }); }
  of(kind) { return this.told.filter(m => m.kind === kind); }
}
const joined = voice => { const port = new Port(); voice.connect(port); return port; };
async function ready(w, options) { const voice = w.make(options); assert.equal((await voice.prepare()).state, 'ready'); return voice; }

test('a build without the program says it cannot, and nothing is downloaded', async () => {
  const w = world(), voice = w.make({ program: null });
  assert.equal(voice.state().state, 'unavailable');
  assert.equal((await voice.prepare()).state, 'unavailable');
  assert.deepEqual(w.asked, []);
});

test('it gets ready once: the next time Foorsa opens nothing is downloaded or measured again', async () => {
  const w = world(), first = w.make();
  assert.equal(first.state().state, 'needed');
  const preparing = first.prepare();
  assert.equal(first.state().state, 'preparing');
  assert.equal((await preparing).state, 'ready');
  assert.equal(first.state().progress, 1);
  first.close();
  const second = await ready(w);
  assert.deepEqual([w.asked, w.engines.length], [['one', 'two'], 1]);
  assert.deepEqual(second.state().speed, w.speed);
  second.close();
  const newer = await ready(w, { version: '2' });
  assert.equal(w.engines.length, 2);                      // another version of the app measures for itself
  newer.close();
});

test('a computer busy just then is measured again the next time, not marked slow for good', async () => {
  const w = world({ speed: { b40: 1.4, b64: 1.2 } }), busy = await ready(w);
  busy.close();
  w.speed = { b40: 0.2, b64: 0.15 };
  const later = await ready(w);
  assert.equal(later.state().speed.b64, 0.15);
  later.close();
});

const measures = w => w.engines.reduce((n, e) => n + e.got.filter(([kind]) => kind === 'B').length, 0);
test('and while Foorsa stays open: after a while, a few times, never during a call, and the best counts', async () => {
  const w = world({ speed: { b40: 1.4, b64: 1.2 } }), voice = await ready(w, { againMs: [30, 400, 30] });
  assert.equal(measures(w), 1);
  w.speed = { b40: 1.9, b64: 1.7 };                        // busier still
  await until(() => measures(w) === 2);
  assert.equal(voice.state().speed.b64, 1.2);
  assert.equal(fs.existsSync(path.join(voice.folder, 'speed.json')), false);
  const page = joined(voice);
  page.say({ kind: 'O', id: 1, hops: 8, samples: silence(48000) });
  await until(() => page.of('o').length === 1);
  w.speed = { b40: 0.2, b64: 0.15 };
  await new Promise(r => { setTimeout(r, 600); });
  assert.equal(measures(w), 2);
  page.say({ kind: 'X', id: 1 });
  await until(() => voice.state().speed.b64 === 0.15);
  await until(() => fs.existsSync(path.join(voice.folder, 'speed.json')));
  await new Promise(r => { setTimeout(r, 120); });
  assert.equal(measures(w), 3);                            // fast enough: that was the last
  voice.close();

  const slow = world({ speed: { b40: 1.4, b64: 1.2 } }), other = await ready(slow, { againMs: [10, 10] });
  await until(() => measures(slow) === 3);
  await new Promise(r => { setTimeout(r, 100); });
  assert.equal(measures(slow), 3);                         // a computer that is slow is let be
  other.close();
});

for (const [what, answer] of Object.entries({
  'refused': () => new Response('no', { status: 403 }),
  'answered with a page of the network': () => new Response('<html>please sign in to the Wi-Fi</html>'),
  'the right size but not the file': name => new Response(Buffer.alloc(FILES[name].length, 9)),
  'too long': name => new Response(Buffer.concat([FILES[name], FILES[name]])),
  'never answered': (_, signal) => new Promise((_resolve, reject) => { signal.addEventListener('abort', () => reject(signal.reason)); }),
  'stopped half way': name => new Response(new ReadableStream({ start(c) { c.enqueue(new Uint8Array(FILES[name].subarray(0, 1000))); } })),
  'cut half way': name => new Response(new ReadableStream({ start(c) { c.enqueue(new Uint8Array(FILES[name].subarray(0, 1000))); setTimeout(() => c.error(new Error('the line dropped')), 5); } })),
  'no internet': () => { throw new TypeError('net::ERR_INTERNET_DISCONNECTED'); }
})) {
  test(`a download ${what}: nothing is kept, and it is not asked for again at once`, async () => {
    const w = world({ answer }), voice = w.make({ retryMs: 60000 }), minutes = () => Math.round((voice.retryAt - Date.now()) / 60000);
    const state = await voice.prepare();
    assert.equal(state.state, 'needed'); assert.ok(state.problem);
    assert.deepEqual(fs.readdirSync(voice.folder), []);
    for (let i = 0; i < 20; i++) await voice.prepare();      // the phone asks every 3 s while its panel is open
    assert.deepEqual([w.asked.length, minutes()], [1, 1]);
    voice.retryAt = 0;                                    // a minute later
    await voice.prepare();
    assert.deepEqual([w.asked.length, minutes()], [2, 2]);  // the second time it waits twice as long
    voice.retryAt = 0; w.answer = null;
    assert.equal((await voice.prepare()).state, 'ready');
    voice.close();
  });
}

test('on a slow disk nothing of a failed download is left behind either', async t => {
  const { open } = fs;
  t.after(() => { fs.open = open; });
  fs.open = (...args) => { setTimeout(() => open(...args), 60); };   // the file appears after the download has failed
  const w = world({ answer: name => new Response(Buffer.concat([FILES[name], FILES[name]])) }), voice = w.make();
  assert.equal((await voice.prepare()).problem, 'the download is not the right file');
  await new Promise(r => { setTimeout(r, 120); });
  assert.deepEqual(fs.readdirSync(voice.folder), []);
  voice.close();
});

test('a folder that cannot be written to is a problem to report, not the end of the app', async () => {
  const w = world();
  fs.writeFileSync(path.join(w.folder, 'voice'), 'a file where the folder should be');
  const state = await w.make().prepare();
  assert.equal(state.state, 'needed'); assert.match(state.problem, /EEXIST|ENOTDIR/);
  fs.rmSync(path.join(w.folder, 'voice'));
  fs.mkdirSync(path.join(w.folder, 'voice', 'one.part'), { recursive: true });
  fs.writeFileSync(path.join(w.folder, 'voice', 'one.part', 'x'), 'in the way');
  const again = await w.make().prepare();
  assert.equal(again.state, 'needed'); assert.ok(again.problem);
});

test('a file damaged on the disk is noticed and fetched again', async () => {
  const w = world(), voice = await ready(w);
  voice.close();
  fs.writeFileSync(path.join(voice.folder, 'two'), Buffer.alloc(FILES.two.length, 7));
  const again = await ready(w);
  assert.deepEqual(w.asked, ['one', 'two', 'two']);
  again.close();
});

test('two pages with the same numbers each get their own sound back', async () => {
  const w = world(), voice = await ready(w), a = joined(voice), b = joined(voice);
  for (const [port, value] of [[a, 0.1], [b, 0.2]]) {
    port.say({ kind: 'O', id: 1, hops: 5, samples: silence(48000) });
    port.say({ kind: 'P', id: 1, samples: new Float32Array(640).fill(value) });
    port.say({ kind: 'V', id: 2, samples: silence(9600) });
    port.say({ kind: 'F', id: 1 });
  }
  await until(() => a.of('f').length && b.of('f').length);
  assert.equal(a.of('c')[0].samples[5].toFixed(2), '0.10'); assert.equal(b.of('c')[0].samples[5].toFixed(2), '0.20');
  assert.deepEqual([a, b].map(p => [p.of('c').length, p.of('v')[0].samples.length, p.of('v')[0].id, p.of('e').length]), [[1, 256, 2, 0], [1, 256, 2, 0]]);
  a.emit('close');                                        // a page that goes takes its streams with it
  await until(() => w.engines[0].open.size === 1);
  b.say({ kind: 'P', id: 1, samples: silence(640) });
  await until(() => b.of('c').length === 2);
  voice.close();
});

test('nonsense from a page changes nothing', async () => {
  const w = world(), voice = await ready(w), port = joined(voice), before = w.engines[0].got.length;
  for (const junk of [null, 5, 'O', {}, { kind: 'O' }, { kind: 'B', id: 1 }, { kind: 'OP', id: 1 }, { kind: 'O', id: 1.5 }, { kind: 'P', id: 1, samples: [1, 2] }, { kind: 'V', id: 1, samples: silence(16000 * 60 * 15 + 1) },
    { kind: 'K', id: 0 }, { kind: 'K', id: 0, known: { sample: silence(10), voice: silence(256), level: -20 } }, { kind: 'K', id: 0, known: { sample: silence(48000), voice: silence(256), level: NaN } }]) port.say(junk);
  port.say({ kind: 'P', id: 9, samples: silence(640) });  // never opened: the page is told, the engine is not asked
  await until(() => port.of('e').length === 1);
  assert.equal(w.engines[0].got.length, before);
  assert.equal(joined(voice).told.length, 0);
  voice.close();
});

test('the voice of a call is there for the next one, and gone when the app closes', async () => {
  const w = world(), voice = await ready(w), known = { sample: silence(48000).fill(0.3), voice: silence(256).fill(0.1), level: -24 };
  joined(voice).say({ kind: 'K', id: 0, known });
  const next = joined(voice).of('k');
  assert.equal(next.length, 1); assert.equal(next[0].known.level, -24);
  assert.deepEqual(fs.readdirSync(voice.folder).sort(), ['one', 'speed.json', 'two']);
  voice.close();
  assert.equal(joined(await ready(w)).told.length, 0);
});

test('an engine that crashes tells every page, and the next call starts another; the third time it stays off', async () => {
  const w = world(), voice = await ready(w);
  for (let i = 1; i <= 3; i++) {
    const a = joined(voice), b = joined(voice);
    a.say({ kind: 'O', id: 1, hops: 5, samples: silence(48000) }); b.say({ kind: 'V', id: 1, samples: silence(9600) });
    await until(() => a.of('o').length && b.of('v').length);
    assert.equal(w.engines.length, i);
    w.engines[i - 1].die();
    await until(() => a.of('gone').length && b.of('gone').length);
    a.emit('close'); b.emit('close');
  }
  assert.equal(voice.state().state, 'failed');
  const late = joined(voice);
  late.say({ kind: 'O', id: 1, hops: 5, samples: silence(48000) });
  await until(() => late.of('gone').length);
  assert.equal((await voice.prepare()).state, 'failed');
  assert.equal(w.engines.length, 3);
});

test('an engine that stops answering is stopped, and the page is told', async () => {
  const w = world(), voice = await ready(w), port = joined(voice);
  port.say({ kind: 'O', id: 1, hops: 5, samples: silence(48000) });
  await until(() => port.of('o').length);
  await new Promise(r => { setTimeout(r, 400); });
  assert.equal(port.of('gone').length, 0);                // nothing owed: a quiet page is not a stuck engine
  w.hang = true;
  port.say({ kind: 'V', id: 2, samples: silence(9600) });
  await until(() => port.of('gone').length);
  assert.match(port.of('gone')[0].reason, /stopped answering/);
  voice.close();
});

test('an engine nobody uses is let go, and starts again when it is needed', async () => {
  const w = world(), voice = await ready(w, { idleMs: 60 });
  await until(() => w.engines[0].dead);
  assert.equal(voice.state().state, 'ready');
  const port = joined(voice);
  port.say({ kind: 'O', id: 1, hops: 5, samples: silence(48000) });
  await until(() => port.of('o').length);
  await new Promise(r => { setTimeout(r, 200); });
  assert.equal(w.engines.length, 2); assert.ok(!w.engines[1].dead);   // a call in progress keeps it
  port.say({ kind: 'X', id: 1 });
  await until(() => w.engines[1].dead);
  assert.equal(port.of('gone').length, 0);
  voice.close();
});
