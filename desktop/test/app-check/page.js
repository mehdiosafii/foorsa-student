// Runs in the app's own window, where home.foorsa.ma would be, and tells app-check.cjs what happened. It uses the
// site's real files (/voice/) the way the CRM and MFC do.
const wait = ms => new Promise(resolve => { setTimeout(resolve, ms); });
const post = (path, body) => fetch(path, { method: 'POST', body });
const say = (what, more = {}) => { document.body.append(`\n${what} ${JSON.stringify(more).slice(0, 300)}`); return post('/check/say', JSON.stringify({ what, ...more })); };
const ask = async (path, body) => (await post(path, body)).json();
const patient = (promise, ms, what) => Promise.race([promise, wait(ms).then(() => { throw new Error(`${what}: no answer in ${ms / 1000} s`); })]);
const decibels = x => 10 * Math.log10(x.reduce((s, v) => s + v * v, 0) / (x.length || 1) + 1e-12);

/** What a track carries on this computer, 100 ms at a time. */
function listen(track, context) {
  const source = context.createMediaStreamSource(new MediaStream([track])), node = new AudioWorkletNode(context, 'tap'), quiet = context.createGain(), parts = [];
  quiet.gain.value = 0;
  node.port.onmessage = ({ data }) => parts.push(data);
  source.connect(node).connect(quiet).connect(context.destination);
  return { parts, sound() { const x = new Float32Array(parts.length * 1600); parts.forEach((p, i) => x.set(p, i * 1600)); return x; }, lately: (n = 10) => { const x = parts.slice(-n); return x.length ? decibels(Float32Array.from(x.flatMap(p => [...p]))) : -120; } };
}
/** What a client hears: the packets that arrive on this receiver (far.js), each at its own time. */
const farEnd = new Worker('/check/far.js');
function received(receiver) {
  const { port1, port2 } = new MessageChannel(), packets = [];
  let from = performance.now();
  port1.onmessage = ({ data }) => { if (data.error) void say('error', data); else packets.push({ ...data, came: performance.now() }); };
  receiver.transform = new RTCRtpScriptTransform(farEnd, { port: port2 }, [port2]);
  const sound = () => {
    if (!packets.length) return new Float32Array(0);
    const start = Math.max(0, Math.round((packets[0].came - from) * 16) - packets[0].samples.length), at = p => start + Math.round((p.at - packets[0].at) * 0.016);
    const x = new Float32Array(Math.max(...packets.map(p => at(p) + p.samples.length)));
    for (const p of packets) if (at(p) >= 0) x.set(p.samples, at(p));
    return x;
  };
  return { sound, restart() { packets.length = 0; from = performance.now(); }, lately: (n = 10) => { const x = packets.slice(-5 * n); return x.length ? decibels(Float32Array.from(x.flatMap(p => [...p.samples]))) : -120; } };
}
let mic = 'file';
async function microphone(audio) {
  if (mic !== 'page') return navigator.mediaDevices.getUserMedia({ audio: audio || { echoCancellation: false, noiseSuppression: false, autoGainControl: false } });
  const context = new AudioContext(), out = context.createMediaStreamDestination(), source = context.createBufferSource();
  source.buffer = await context.decodeAudioData(await (await fetch('/check/microphone.wav')).arrayBuffer());
  source.loop = true; source.connect(out); source.start(); await context.resume();
  return out.stream;
}

/** A call from this page to itself: the far end is what a client hears. Without voices, nothing is cleaned. */
async function call(voices, mutes, audio) {
  const stream = await microphone(audio), plain = stream.getAudioTracks()[0], a = new RTCPeerConnection(), b = new RTCPeerConnection();
  // Both ends are this computer. It is given as a name that not every Mac looks up, as long as no real microphone is on.
  const near = to => ({ candidate: c }) => { if (c) to.addIceCandidate({ ...c.toJSON(), candidate: c.candidate.replace(/\S+\.local\b/, '127.0.0.1') }); };
  a.onicecandidate = near(b); b.onicecandidate = near(a);
  let far;
  const arrived = new Promise(resolve => { b.ontrack = e => { far = received(e.receiver); resolve(e.track); }; });
  const sender = a.addTrack(plain, stream);
  await a.setLocalDescription(); await b.setRemoteDescription(a.localDescription);
  await b.setLocalDescription(); await a.setRemoteDescription(b.localDescription);
  const track = await arrived, sound = new Audio();
  sound.srcObject = new MediaStream([track]); sound.muted = true; void sound.play().catch(() => {});
  const context = new AudioContext({ sampleRate: 16000 });
  await context.audioWorklet.addModule('/check/tap.js'); await context.resume();
  const from = performance.now(), at = () => Math.round(performance.now() - from), events = [];
  const mic = listen(plain, context);
  far.restart();
  const cleaning = await voices?.cleanCall(sender, { mutes, onState: (state, reason) => events.push([at(), state, reason]) });
  return { plain, sender, events, mic, far, cleaning, at, context, on: () => events.find(e => e[1] === 'on')?.[0] ?? null, off: () => events.find(e => e[1] === 'off') ?? null,
    async until(test, ms) { for (let t = 0; t < ms && !test(); t += 100) await wait(100); return !!test(); },
    close() { a.close(); b.close(); setTimeout(() => context.close(), 200); } };
}
/** A voice note as MFC records one (lib/voice/record.ts). */
async function record(ms, voices) {
  const stream = await microphone({ channelCount: 1, echoCancellation: true, noiseSuppression: true, autoGainControl: false });
  const [type, mime] = [['audio/ogg;codecs=opus', 'audio/ogg'], ['audio/mp4', 'audio/mp4'], ['audio/webm;codecs=opus', 'audio/webm']].find(([t]) => MediaRecorder.isTypeSupported(t));
  const recorder = new MediaRecorder(stream, { mimeType: type, audioBitsPerSecond: 48000 }), chunks = [], cleaner = await voices.noteCleaner();
  recorder.ondataavailable = e => { if (e.data.size) chunks.push(e.data); };
  let heard = 0, early = 0;
  recorder.start(250);
  for (let t = 3000; t <= ms; t += 3000) {
    await wait(3000);
    const soFar = new Blob(chunks, { type: mime });
    cleaner?.hear(soFar); heard++;
    if (await voices.decodeSound(soFar).then(() => true, () => false)) early++;
  }
  await new Promise(resolve => { recorder.onstop = resolve; recorder.stop(); });
  stream.getTracks().forEach(t => t.stop());
  const whole = new Blob(chunks, { type: mime }), from = performance.now();
  const result = cleaner ? await cleaner.finish(whole) : null;
  return { mime, heard, early, waited: Math.round(performance.now() - from), whole, result, cleaner: !!cleaner };
}

async function run() {
  const desktop = window.foorsaDesktop;
  await say('app', { version: desktop?.version, bridge: typeof desktop?.voice, agent: navigator.userAgent, cores: navigator.hardwareConcurrency });
  if (typeof desktop?.voice !== 'function') return;
  const voices = await import('/voice/clean.js');
  await say('before', { state: await desktop.voice('state') });
  let now = await patient(desktop.voice('prepare'), 10 * 60 * 1000, 'getting ready');
  await say('prepared', { state: now });
  if (now.state !== 'ready') return;
  now = await voices.status();
  const pace = voices.pace(now.speed);
  await say('status', { state: now.state, speed: now.speed, pace });

  // A voice note that is already there: a quiet room for 2 s, then the person alone, both, the colleague alone, 3 s each.
  const clip = await (await fetch('/check/microphone.wav')).blob();
  {
    const cleaner = await voices.noteCleaner(), from = performance.now(), result = await cleaner.finish(clip), ms = Math.round(performance.now() - from);
    if (result) await post('/check/save?name=note', await voices.decodeSound(result.blob));
    await say('note', { cleaned: !!result, ms, mime: result?.mime });
  }
  {
    const note = await patient(record(15000, voices), 60000, 'a recorded voice note');
    if (note.result) { await post('/check/save?name=recorded-before', await voices.decodeSound(note.whole)); await post('/check/save?name=recorded', await voices.decodeSound(note.result.blob)); }
    await say('recorded note', { cleaned: !!note.result, mime: note.mime, heard: note.heard, early: note.early, waited: note.waited });
  }

  {                                                       // whether a call carries sound at all: a Mac's sandbox once let none through
    const one = await call(null);
    await one.until(() => one.far.lately(3) > -45, 20000);
    await say('plain call', { far: one.far.lately(3) });
    one.plain.stop(); one.close(); await wait(300);
  }
  if (!pace) { await say('done', { calls: false }); return; }
  // The first call learns the voice; the second starts from it.
  for (const [name, mutes, seconds] of [['first call', 'microphone', 45], ['second call', 'sender', 40]]) {
    globalThis.foorsaAges = undefined;
    const one = await call(voices, mutes);
    if (!one.cleaning) { await say(name, { cleaned: false, events: one.events }); one.close(); continue; }
    await wait(seconds * 1000);
    await post(`/check/save?name=${name.replace(' ', '-')}-mic`, one.mic.sound()); await post(`/check/save?name=${name.replace(' ', '-')}-far`, one.far.sound());
    await say(name, { cleaned: true, on: one.on(), events: one.events, back: globalThis.foorsaAges });
    if (mutes === 'sender') {                             // the CRM's phone switches the sender's track
      one.sender.track.enabled = false; await wait(1500);
      const muted = one.far.lately();
      one.sender.track.enabled = true; await one.until(() => one.far.lately(3) > -45, 9000);
      await say('mute', { muted, back: one.far.lately(3), stillClean: one.sender.track !== one.plain });
      one.cleaning.stop(); await wait(600);               // as a transfer does
      await say('stopped by the page', { plain: one.sender.track === one.plain, live: one.plain.readyState, off: one.off() });
      one.plain.stop();
    } else { one.sender.track.stop(); await wait(300); await say('hang up', { microphone: one.plain.readyState, off: one.off() }); }
    one.close(); await wait(500);
  }
  {                                                       // the program dies in the middle of a call
    const one = await call(voices, 'microphone', { echoCancellation: true, noiseSuppression: true });
    await one.until(() => one.on() !== null, 20000);
    const on = one.on(), killed = await ask('/check/kill');
    await one.until(() => one.off(), 5000); await wait(1500);
    await say('killed', { on, killed, off: one.off(), plain: one.sender.track === one.plain, live: one.plain.readyState });
    await one.until(() => one.far.lately(3) > -45, 9000);
    await say('after it was killed', { far: one.far.lately(3) });
    one.sender.track.stop(); one.close(); await wait(300);
    const again = await call(voices, 'microphone');       // the next call starts it again
    await again.until(() => again.on() !== null, 25000);
    await say('the call after', { cleaned: !!again.cleaning, on: again.on() });
    again.sender.track.stop(); again.close();
  }
  await say('done', { calls: true });
}
const turn = await ask('/check/turn');
mic = turn.mic;
if (turn.yours) run().catch(error => say('error', { error: String(error?.stack || error) }).then(() => say('done')));
