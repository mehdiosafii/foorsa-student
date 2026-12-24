'use strict';
// Talks to "Foorsa Voice" (../voice/foorsa-voice.cc), the program that isolates one person's voice.
// Nothing here knows about Electron, so the tests run it as it is.
const { spawn } = require('node:child_process');
const { EventEmitter } = require('node:events');

const HEAD = 9; // u32 size of what follows, u8 kind, u32 id
const MAX_MESSAGE = 64 * 1024 * 1024;

function frame(kind, id, ...parts) {
  const body = parts.map(p => (Buffer.isBuffer(p) ? p : Buffer.from(p.buffer, p.byteOffset, p.byteLength)));
  const size = body.reduce((n, b) => n + b.length, 0);
  const head = Buffer.allocUnsafe(HEAD);
  head.writeUInt32LE(size + 5, 0); head.write(kind, 4, 'latin1'); head.writeUInt32LE(id >>> 0, 5);
  return Buffer.concat([head, ...body], HEAD + size);
}
// A copy of its own: the pipe's buffer is shared, and its samples may start on an odd byte.
function samples(payload) {
  const out = new Float32Array(payload.length >> 2);
  Buffer.from(out.buffer).set(payload.subarray(0, out.length * 4));
  return out;
}

/** One running engine. Events: 'message' (kind, id, payload Buffer) and 'gone' (reason), once. */
class Engine extends EventEmitter {
  constructor({ program, models, runtime, spawnWith = spawn }) {
    super();
    this.over = false;
    this.waiting = new Map();
    this.next = 0x7f000000; // ids of this class's own questions, far from the streams'
    this.chunks = []; this.size = 0;
    this.child = spawnWith(program, [models, runtime], { stdio: ['pipe', 'pipe', 'pipe'], windowsHide: true });
    let said = '';
    this.child.stderr.on('data', d => { said = (said + d).slice(-400); });
    this.child.stdin.on('error', () => {}); // it has gone: 'close' says so
    this.child.on('error', error => this.end(String(error && error.message || error)));
    this.child.on('close', (code, signal) => this.end(`stopped (${signal || code})${said ? `: ${said.trim()}` : ''}`));
    this.child.stdout.on('data', chunk => this.read(chunk));
  }
  get pid() { return this.child.pid; }
  /** Bytes the engine has not taken yet. */
  get backlog() { return this.child.stdin.writableLength; }
  read(chunk) {
    this.chunks.push(chunk); this.size += chunk.length;
    for (;;) {
      if (this.size < 4) return;
      if (this.chunks[0].length < 4) this.chunks = [Buffer.concat(this.chunks)];
      const size = this.chunks[0].readUInt32LE(0);
      if (size < 5 || size > MAX_MESSAGE) { this.stop('an answer made no sense'); return; }
      if (this.size < size + 4) return;
      const all = this.chunks.length === 1 ? this.chunks[0] : Buffer.concat(this.chunks);
      const rest = all.subarray(size + 4);
      this.chunks = rest.length ? [rest] : []; this.size = rest.length;
      this.take(String.fromCharCode(all[4]), all.readUInt32LE(5), all.subarray(HEAD, size + 4));
      if (this.over) return;
    }
  }
  take(kind, id, payload) {
    const asked = this.waiting.get(id);
    if (asked) {
      this.waiting.delete(id); clearTimeout(asked.timer);
      if (kind === 'e') asked.reject(new Error(payload.toString('utf8'))); else asked.resolve(Buffer.from(payload));
      return;
    }
    if (kind === 'e' && id === 0) { this.stop(payload.toString('utf8')); return; } // it could not start
    this.emit('message', kind, id, payload);
  }
  send(kind, id, ...parts) { if (!this.over) this.child.stdin.write(frame(kind, id, ...parts)); }
  ask(kind, timeoutMs, ...parts) {
    if (this.over) return Promise.reject(new Error('the voice engine is not running'));
    const id = this.next = this.next >= 0x7ffffffe ? 0x7f000000 : this.next + 1;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => { this.waiting.delete(id); reject(new Error('the voice engine did not answer')); }, timeoutMs);
      this.waiting.set(id, { resolve, reject, timer });
      this.send(kind, id, ...parts);
    });
  }
  async info(timeoutMs = 30000) { return JSON.parse((await this.ask('I', timeoutMs)).toString('utf8')); }
  async speed(timeoutMs = 60000) { return JSON.parse((await this.ask('B', timeoutMs)).toString('utf8')); }
  open(id, hops, voice) { const h = Buffer.allocUnsafe(4); h.writeUInt32LE(hops, 0); this.send('O', id, h, voice); }
  end(reason) {
    if (this.over) return;
    this.over = true;
    for (const { reject, timer } of this.waiting.values()) { clearTimeout(timer); reject(new Error(reason)); }
    this.waiting.clear();
    this.emit('gone', reason);
  }
  stop(reason = 'asked to stop') {
    this.end(reason);
    try { this.child.stdin.end(); } catch { /* already closed */ }
    try { this.child.kill(process.platform === 'win32' ? undefined : 'SIGKILL'); } catch { /* already gone */ }
  }
}

module.exports = { Engine, frame, samples };
