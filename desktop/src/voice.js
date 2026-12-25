'use strict';
// Voice cleaning: other people's voices taken out of calls and voice notes, on this computer only.
// When and how is decided by the page (home.foorsa.ma/voice/, foorsa-reward's public/voice). This keeps the
// three models it needs (downloaded once, for people who have it switched on), runs the engine
// (../voice/foorsa-voice.cc) and passes sound between a page's port and the engine. No sound is written down
// or sent anywhere: the voice of the last call is held in memory for the next one, and goes when the app is
// closed. Nothing here knows about Electron but the port's shape, so the tests run it as it is.
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const crypto = require('node:crypto');
const { pipeline } = require('node:stream/promises');
const { Engine, samples } = require('./voice-engine');

// Each file is one exact version, checked before it is used. Licences: ../voice/NOTICE.md.
const VOXLOCK = 'https://huggingface.co/arbazsiddiqui/voxlock/resolve/2413b292bc2c337bfc19a9802aaf3e011e68e9c4/onnx/v2';
const WESPEAKER = 'https://huggingface.co/Wespeaker/wespeaker-voxceleb-resnet34-LM/resolve/f0c48c298fd835726c27956a5d617bad7115627e';
const MODELS = Object.freeze([
  { file: 'enroll.onnx', bytes: 21023799, sha256: '81f305c9b7a32f13d1401f53bb4c6301826a607c9e807e60912f36ef1b9fae29', url: `${VOXLOCK}/enroll.onnx` },
  { file: 'chunk_int8.onnx', bytes: 56560589, sha256: 'c50ffdc8d723fd4f91cb08889f3d0143491f95967b705f35c444a0b4afe88172', url: `${VOXLOCK}/chunk_int8.onnx` },
  { file: 'speaker.onnx', bytes: 26530309, sha256: '7bb2f06e9df17cdf1ef14ee8a15ab08ed28e8d0ef5054ee135741560df2ec068', url: `${WESPEAKER}/voxceleb_resnet34_LM.onnx` }
]);
const IDLE_MS = 10 * 60 * 1000;          // the engine holds some 200 MB: let go when nobody has used it for a while
const SILENT_MS = 15 * 1000;             // it owes an answer for this long: it is stuck
const MAX_CRASHES = 3;
const STALLED_MS = 60 * 1000;            // a download that has brought nothing for this long is given up
const RETRY_MS = 60 * 1000, RETRY_AT_MOST_MS = 30 * 60 * 1000;  // after a failure: a minute, then twice as long each time
const FAST_ENOUGH = 0.7;                 // the share of live time a call may cost (clean.js decides by the same)
// A computer that was busy just then (it has only just started, say) looks slower than it is, and people keep Foorsa
// open for days: one that looks too slow for calls is measured again after these many minutes.
const AGAIN_MS = [3, 15, 60, 240, 720].map(minutes => minutes * 60 * 1000);
const MAX_SAMPLES = 16000 * 60 * 15;

function fingerprint(file) {
  return new Promise((resolve, reject) => {
    const hash = crypto.createHash('sha256');
    fs.createReadStream(file).on('error', reject).on('data', d => hash.update(d)).on('end', () => resolve(hash.digest('hex')));
  });
}

class Voice {
  /** folder: where the models live. program, runtime: the engine and ONNX Runtime, null where this build has none. */
  constructor({ folder, program, runtime, fetch, models = MODELS, version = '', idleMs = IDLE_MS, silentMs = SILENT_MS, stalledMs = STALLED_MS, retryMs = RETRY_MS, againMs = AGAIN_MS, spawnWith }) {
    Object.assign(this, { folder, program, runtime, fetch, models, version, idleMs, silentMs, stalledMs, retryMs, againMs, spawnWith });
    this.engine = null; this.starting = null; this.preparing = null; this.checked = false;
    this.crashes = 0; this.failures = 0; this.retryAt = 0; this.problem = ''; this.progress = 0; this.speed = null;
    this.pages = new Set(); this.streams = new Map(); this.next = 1; this.idle = null; this.closed = false; this.known = null;
    this.measured = 0; this.again = null;
  }
  get possible() { return !!this.program && !!this.runtime && fs.existsSync(this.program) && fs.existsSync(this.runtime); }
  file(model) { return path.join(this.folder, model.file); }
  present() { return this.models.every(m => { try { return fs.statSync(this.file(m)).size === m.bytes; } catch { return false; } }); }

  /** What this computer can do right now, for the page. */
  state() {
    const state = !this.possible ? 'unavailable' : this.crashes >= MAX_CRASHES ? 'failed' : this.preparing ? 'preparing'
      : this.speed && this.present() ? 'ready' : 'needed';
    return { state, progress: this.progress, problem: this.problem, speed: this.speed, megabytes: Math.round(this.models.reduce((n, m) => n + m.bytes, 0) / 1e6) };
  }

  /**
   * Gets everything ready: the models if they are not here, and once per version how fast this computer is.
   * The pages ask again and again while it is not: after a failure nothing is tried for a while.
   */
  prepare() {
    if (!this.possible || this.crashes >= MAX_CRASHES || (!this.preparing && Date.now() < this.retryAt)) return Promise.resolve(this.state());
    this.preparing ??= (async () => {
      this.problem = '';
      await this.download();
      await this.measure();
      this.failures = 0; this.retryAt = 0;
    })().catch(error => {
      this.problem = String(error && error.message || error).slice(0, 200);
      this.retryAt = Date.now() + Math.min(RETRY_AT_MOST_MS, this.retryMs * 2 ** this.failures++);
    }).finally(() => { this.preparing = null; });
    return this.preparing.then(() => this.state());
  }
  async download() {
    fs.mkdirSync(this.folder, { recursive: true });
    const total = this.models.reduce((n, m) => n + m.bytes, 0);
    let done = 0;
    this.progress = 0;
    for (const model of this.models) {
      const file = this.file(model), part = `${file}.part`;
      const whole = async f => { try { return fs.statSync(f).size === model.bytes && await fingerprint(f) === model.sha256; } catch { return false; } };
      if (!(await whole(file))) {
        fs.rmSync(part, { force: true });
        const giveUp = new AbortController(), { signal } = giveUp;
        const stopped = new Promise((_, reject) => { signal.addEventListener('abort', () => reject(signal.reason), { once: true }); });
        stopped.catch(() => {});
        let timer = null, into = null;
        const alive = () => { clearTimeout(timer); timer = setTimeout(() => giveUp.abort(new Error('the download stopped')), this.stalledMs); };
        try {
          alive();
          const response = await Promise.race([this.fetch(model.url, { signal }), stopped]);
          if (!response.ok || !response.body) throw new Error(`the download was refused (${response.status})`);
          let got = 0;
          const arriving = async function* (voice) {
            for await (const chunk of response.body) {
              alive();
              got += chunk.length;
              if (got > model.bytes) throw new Error('the download is not the right file');
              voice.progress = (done + got) / total;
              yield chunk;
            }
          };
          into = fs.createWriteStream(part);
          await Promise.race([pipeline(arriving(this), into, { signal }), stopped]);
          if (!(await whole(part))) throw new Error('the download did not arrive whole');
          fs.renameSync(part, file);
        } catch (error) {
          giveUp.abort(error);
          if (into && !into.closed) await new Promise(resolve => { into.once('close', resolve); into.destroy(); });
          try { fs.rmSync(part, { force: true }); } catch { /* still being let go of: the next try starts with it */ }
          throw signal.reason;
        } finally { clearTimeout(timer); }
      }
      done += model.bytes; this.progress = done / total;
    }
    this.checked = true;
  }
  async measure() {
    const card = path.join(this.folder, 'speed.json'), key = `${this.version}|${os.arch()}|${(os.cpus()[0] || {}).model || ''}`;
    try { const kept = JSON.parse(fs.readFileSync(card, 'utf8')); if (kept.key === key && kept.speed && kept.speed.b64 > 0) { this.speed = kept.speed; return; } } catch { /* not measured yet */ }
    const speed = await (await this.start()).speed();
    if (!this.speed || speed.b64 < this.speed.b64) this.speed = speed;
    // Only one fast enough for calls is kept: any other is measured again, today and the next time Foorsa opens.
    if (this.speed.b64 <= FAST_ENOUGH) fs.writeFileSync(card, JSON.stringify({ key, speed: this.speed }));
    else this.measureIn(this.againMs[this.measured++]);
  }
  /** Not while something is being cleaned: measuring takes a few seconds of the engine's time. */
  measureIn(ms) {
    clearTimeout(this.again);
    if (ms === undefined || this.closed) return;
    this.again = setTimeout(() => { if (this.streams.size) this.measureIn(this.againMs[0]); else this.measure().catch(() => { /* as slow as it was */ }); }, ms);
    this.again.unref?.();
  }

  // ---- the engine ----------------------------------------------------------------------------

  start() {
    if (this.engine) return Promise.resolve(this.engine);
    if (this.closed || !this.possible || this.crashes >= MAX_CRASHES) return Promise.reject(new Error('voice cleaning is not available'));
    this.starting ??= (async () => {
      if (!this.checked) {                                   // once per run: a damaged file is fetched again next time
        for (const m of this.models) if (!this.present() || await fingerprint(this.file(m)) !== m.sha256) { this.speed = null; throw new Error('the models are not on this computer'); }
        this.checked = true;
      }
      const engine = new Engine({ program: this.program, models: this.folder, runtime: this.runtime, spawnWith: this.spawnWith });
      engine.owed = 0; engine.heard = Date.now();
      engine.on('message', (kind, id, payload) => this.fromEngine(engine, kind, id, payload));
      engine.on('gone', reason => this.lost(engine, reason));
      await engine.info();
      if (this.closed) { engine.stop(); throw new Error('Foorsa is closing'); }
      this.engine = engine;
      this.watch = setInterval(() => this.look(engine), Math.min(2000, this.silentMs / 3));
      this.watch.unref?.();
      this.rest();
      return engine;
    })().catch(error => { this.crashes++; this.problem = error.message; throw error; }).finally(() => { this.starting = null; });
    return this.starting;
  }
  look(engine) { if (engine === this.engine && engine.owed > 0 && Date.now() - engine.heard > this.silentMs) engine.stop('it stopped answering'); }
  lost(engine, reason) {
    if (engine !== this.engine) return;
    this.engine = null; clearInterval(this.watch); clearTimeout(this.idle);
    this.streams.clear();
    if (reason === 'resting' || this.closed) return;
    this.crashes++; this.problem = reason;
    for (const page of this.pages) { page.ids.clear(); page.say({ kind: 'gone', reason }); }
  }
  /** Lets the engine go once nobody has used it for a while. */
  rest() {
    clearTimeout(this.idle);
    this.idle = setTimeout(() => { if (this.engine && !this.streams.size) this.engine.stop('resting'); else if (this.engine) this.rest(); }, this.idleMs);
    this.idle.unref?.();
  }

  // ---- the pages -------------------------------------------------------------------------------

  /** One page's port (an Electron MessagePortMain). */
  connect(port) {
    const page = { port, ids: new Map(), queue: [], say: message => { try { port.postMessage(message); } catch { /* the page has gone */ } } };
    this.pages.add(page);
    port.on('message', event => {
      const job = event && event.data;
      if (!job || typeof job !== 'object' || typeof job.kind !== 'string' || job.kind.length !== 1 || !Number.isInteger(job.id)) return;
      if (job.kind === 'K') { this.remember(job.known); return; }
      if (!'OPFXV'.includes(job.kind)) return;
      if (job.samples !== undefined && (!(job.samples instanceof Float32Array) || job.samples.length > MAX_SAMPLES)) return;
      page.queue.push(job);
      if (page.queue.length === 1 || this.engine) this.serve(page);
    });
    port.on('close', () => this.leave(page));
    port.start?.();
    if (this.known) page.say({ kind: 'k', known: this.known });
    return page;
  }
  remember(known) {
    const { sample, voice, level } = known && typeof known === 'object' ? known : {};
    if (sample instanceof Float32Array && sample.length === 48000 && voice instanceof Float32Array && voice.length === 256 && Number.isFinite(level) && level > -80 && level <= 0) this.known = { sample, voice, level };
  }
  serve(page) {
    const go = engine => { for (const job of page.queue.splice(0)) this.fromPage(engine, page, job); };
    if (this.engine) { go(this.engine); return; }
    this.start().then(go, error => { page.queue.length = 0; page.say({ kind: 'gone', reason: error.message }); });
  }
  fromPage(engine, page, { kind, id, hops, samples: sound }) {
    if (!this.pages.has(page) || engine !== this.engine) return;
    this.rest();
    let own = page.ids.get(id);
    if (kind === 'O' || kind === 'V') {
      if (own) { engine.send('X', own); this.streams.delete(own); }
      own = this.next = this.next >= 0x6fffffff ? 1 : this.next + 1;
      page.ids.set(id, own); this.streams.set(own, { page, id, kind });
    } else if (!own) { page.say({ kind: 'e', id, text: 'no such stream' }); return; }
    if (!engine.owed) engine.heard = Date.now();
    if (kind === 'O') { engine.owed++; engine.open(own, Math.min(50, Math.max(1, hops | 0)), sound || new Float32Array(0)); }
    else if (kind === 'X') { engine.send('X', own); page.ids.delete(id); this.streams.delete(own); }
    else {
      if (kind !== 'P') engine.owed++;                       // a block may be too short to answer
      if (sound) engine.send(kind, own, sound); else engine.send(kind, own);
    }
  }
  fromEngine(engine, kind, own, payload) {
    if (engine !== this.engine) return;
    engine.heard = Date.now();
    if (kind !== 'c') engine.owed = Math.max(0, engine.owed - 1);
    const to = this.streams.get(own);
    if (!to) return;
    if (kind === 'c' || kind === 'v') to.page.say({ kind, id: to.id, samples: samples(payload) });
    else to.page.say(kind === 'e' ? { kind, id: to.id, text: payload.toString('utf8') } : { kind, id: to.id });
    if (to.kind === 'V') { to.page.ids.delete(to.id); this.streams.delete(own); }
  }
  leave(page) {
    this.pages.delete(page); page.queue.length = 0;
    for (const own of page.ids.values()) { this.streams.delete(own); if (this.engine) this.engine.send('X', own); }
    page.ids.clear();
  }
  close() { this.closed = true; clearTimeout(this.idle); clearTimeout(this.again); clearInterval(this.watch); if (this.engine) this.engine.stop('Foorsa is closing'); }
}

module.exports = { Voice, MODELS };
