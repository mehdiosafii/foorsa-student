'use strict';
// Foorsa's screenshot layer: first a dimmed tab to drag an area on (or take the whole tab), then a small
// preview at the top middle of the tab. The preview is dragged into a conversation (team chat or MFC)
// as an image file; one nobody drags is saved to Downloads when its time runs out.
const api = window.foorsaShot;
const $ = id => document.getElementById(id);
const select = $('select'), box = $('box'), size = $('size');
const thumb = $('thumb'), image = $('image'), note = $('note'), bar = $('bar');
const reduced = () => matchMedia('(prefers-reduced-motion: reduce)').matches;
let start = null;
let timer = null;

/* ---------- choosing an area ---------- */

function showSelect() {
  thumb.hidden = true;
  select.hidden = false;
  select.classList.remove('drawing');
  box.hidden = true;
  start = null;
  select.focus();
}
function rectFrom(e) {
  const x = Math.min(start.x, e.clientX), y = Math.min(start.y, e.clientY);
  return { x, y, width: Math.abs(e.clientX - start.x), height: Math.abs(e.clientY - start.y) };
}
select.addEventListener('pointerdown', e => {
  if (e.button !== 0 || e.target.closest('.hint')) return;
  start = { x: e.clientX, y: e.clientY };
  select.setPointerCapture(e.pointerId);
  select.classList.add('drawing');
});
select.addEventListener('pointermove', e => {
  if (!start) return;
  const r = rectFrom(e);
  box.hidden = false;
  Object.assign(box.style, { left: `${r.x}px`, top: `${r.y}px`, width: `${r.width}px`, height: `${r.height}px` });
  size.textContent = `${Math.round(r.width)} × ${Math.round(r.height)}`;
  size.style.top = r.y < 26 ? `${r.height + 4}px` : '-24px';
});
select.addEventListener('pointerup', e => {
  if (!start) return;
  const r = rectFrom(e);
  start = null;
  if (r.width < 6 || r.height < 6) { showSelect(); return; } // a click, not a drag
  box.hidden = true;
  select.hidden = true;
  api.area(r);
});
$('whole').addEventListener('click', () => { select.hidden = true; api.whole(); });
$('cancel').addEventListener('click', () => { select.hidden = true; api.cancel(); });

/* ---------- the preview ---------- */

function stopTimer() { if (timer) { clearTimeout(timer.id); timer = null; } }
function startTimer(seconds) {
  stopTimer();
  const ms = seconds * 1000;
  timer = { left: ms, began: Date.now(), id: setTimeout(() => { timer = null; api.timeout(); }, ms) };
  bar.style.transition = 'none';
  bar.style.transform = 'scaleX(1)';
  void bar.offsetWidth;
  bar.style.transition = reduced() ? 'none' : `transform ${ms}ms linear`;
  bar.style.transform = 'scaleX(0)';
}
// The countdown waits while the pointer is on the preview, so nobody is rushed.
function pauseTimer() {
  if (!timer) return;
  clearTimeout(timer.id);
  timer.left = Math.max(1500, timer.left - (Date.now() - timer.began));
  const left = timer.left;
  bar.style.transition = 'none';
  bar.style.transform = `scaleX(${left / (timerTotal || left)})`;
  timer = { left, paused: true };
}
function resumeTimer() {
  if (!timer || !timer.paused) return;
  const left = timer.left;
  timer = { left, began: Date.now(), id: setTimeout(() => { timer = null; api.timeout(); }, left) };
  bar.style.transition = reduced() ? 'none' : `transform ${left}ms linear`;
  bar.style.transform = 'scaleX(0)';
}
let timerTotal = 0;
function showThumb(message) {
  select.hidden = true;
  thumb.classList.remove('leaving');
  thumb.hidden = false;
  image.src = message.image;
  note.textContent = 'Drag into a chat · or it’s saved to Downloads';
  note.classList.remove('ok');
  $('show').hidden = true;
  $('copy').hidden = false; $('save').hidden = false;
  timerTotal = message.seconds * 1000;
  startTimer(message.seconds);
}
function leave() {
  stopTimer();
  if (reduced()) { api.hide(); return; }
  thumb.classList.add('leaving');
  setTimeout(() => api.hide(), 200);
}

image.addEventListener('dragstart', e => {
  e.preventDefault(); // Foorsa starts a real file drag, so a chat receives an image file
  api.drag();
  note.textContent = 'Drop it in a conversation';
});
thumb.addEventListener('pointerenter', pauseTimer);
thumb.addEventListener('pointerleave', resumeTimer);
$('copy').addEventListener('click', () => api.copy());
$('save').addEventListener('click', () => api.save());
$('show').addEventListener('click', () => api.showFile());
$('discard').addEventListener('click', () => { stopTimer(); api.discard(); });

api.onDone(message => {
  if (message.what === 'copied') { note.textContent = 'Copied. Paste it anywhere.'; note.classList.add('ok'); return; }
  if (message.what === 'saved') {
    note.textContent = `Saved to Downloads`;
    note.classList.add('ok');
    $('save').hidden = true;
    $('show').hidden = false;
    if (message.closing) { stopTimer(); setTimeout(leave, 2600); }
  }
});

/* ---------- keys and modes ---------- */

document.addEventListener('keydown', e => {
  if (e.key === 'Escape') {
    if (!select.hidden) { select.hidden = true; api.cancel(); }
    else if (!thumb.hidden) { stopTimer(); api.discard(); }
  } else if (e.key === 'Enter' && !select.hidden) { select.hidden = true; api.whole(); }
});
select.tabIndex = -1;
api.onMode(message => {
  if (message.mode === 'select') showSelect();
  else if (message.mode === 'thumb') showThumb(message);
});
