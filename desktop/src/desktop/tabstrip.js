'use strict';
// Foorsa's tab bar. Tabs are kept as elements and updated in place (never rebuilt), so the
// highlight eases from tab to tab, new tabs grow in and closed tabs shrink away, as in Chrome.
const api = window.foorsaTabs;
const strip = document.getElementById('strip');
const X = '<svg viewBox="0 0 10 10"><path d="M1.5 1.5l7 7M8.5 1.5l-7 7"/></svg>';
const PLUS = '<svg viewBox="0 0 12 12"><path d="M6 1v10M1 6h10"/></svg>';
const BACK = '<svg viewBox="0 0 12 12"><path d="M7.5 2.5L4 6l3.5 3.5"/></svg>';
const FORWARD = '<svg viewBox="0 0 12 12"><path d="M4.5 2.5L8 6 4.5 9.5"/></svg>';
const RELOAD = '<svg viewBox="0 0 12 12"><path d="M9.6 6a3.6 3.6 0 1 1-1.1-2.6M9.6 1.8v2.4H7.2"/></svg>';
const SOUND = '<svg viewBox="0 0 12 12"><path class="fill" d="M2 4.5h1.8L6.5 2.3v7.4L3.8 7.5H2z"/><path d="M8.2 4.3a2.4 2.4 0 0 1 0 3.4M9.6 3a4.2 4.2 0 0 1 0 6"/></svg>';
const MUTED = '<svg viewBox="0 0 12 12"><path class="fill" d="M2 4.5h1.8L6.5 2.3v7.4L3.8 7.5H2z"/><path d="M8.3 4.4l2.4 3.2M10.7 4.4L8.3 7.6"/></svg>';
const elements = new Map(); // tab id -> element
let state = { tabs: [], active: null };
let drag = null;
let first = true;

const plus = document.createElement('button');
plus.className = 'new'; plus.innerHTML = PLUS; plus.title = 'New tab'; plus.setAttribute('aria-label', 'New tab');
plus.addEventListener('click', () => api.newTab());

function setIcon(el, tab) {
  const box = el.querySelector('.icon');
  const want = tab.loading ? 'spin' : (tab.favicon && tab.favicon.startsWith('data:image/') ? tab.favicon : 'logo.svg');
  if (box.dataset.src === want) return;
  box.dataset.src = want;
  box.textContent = '';
  if (want === 'spin') { box.innerHTML = '<span class="spin" aria-hidden="true"></span>'; return; }
  const img = new Image(); img.alt = ''; img.src = want;
  img.onerror = () => { img.onerror = null; img.src = 'logo.svg'; };
  box.append(img);
}

function makeTab(tab) {
  const el = document.createElement('div');
  el.className = 'tab';
  el.dataset.id = tab.id;
  el.setAttribute('role', 'tab');
  el.innerHTML = '<span class="icon"></span><span class="title"></span><button class="zoomchip" tabindex="-1" hidden></button>' +
    '<button class="audio" tabindex="-1" hidden></button>' +
    `<span class="nav"><button class="back" tabindex="-1" title="Back" aria-label="Back">${BACK}</button>` +
    `<button class="forward" tabindex="-1" title="Forward" aria-label="Forward">${FORWARD}</button>` +
    `<button class="reload" tabindex="-1" title="Reload" aria-label="Reload">${RELOAD}</button></span>`;
  // Back, forward and reload appear while the pointer is on the tab, and act on that tab.
  for (const what of ['back', 'forward', 'reload']) {
    const button = el.querySelector(`.${what}`);
    button.addEventListener('pointerdown', e => e.stopPropagation());
    button.addEventListener('click', e => { e.stopPropagation(); if (!button.disabled) api.nav(tab.id, what); });
  }
  const audio = el.querySelector('.audio');
  audio.addEventListener('pointerdown', e => e.stopPropagation());
  audio.addEventListener('click', e => { e.stopPropagation(); api.mute(tab.id); });
  const chip = el.querySelector('.zoomchip');
  chip.addEventListener('pointerdown', e => e.stopPropagation());
  chip.addEventListener('click', e => { e.stopPropagation(); api.zoom(tab.id, 1); });
  if (!tab.pinned) {
    const close = document.createElement('button');
    close.className = 'close'; close.innerHTML = X; close.title = 'Close tab'; close.tabIndex = -1;
    close.addEventListener('pointerdown', e => e.stopPropagation());
    close.addEventListener('click', e => { e.stopPropagation(); closeTab(tab.id); });
    el.append(close);
  }
  el.addEventListener('pointerdown', e => startDrag(e, el));
  el.addEventListener('auxclick', e => { if (e.button === 1) closeTab(tab.id); });
  el.addEventListener('contextmenu', e => { e.preventDefault(); api.menu(tab.id); });
  el.addEventListener('keydown', e => keys(e, Number(el.dataset.id)));
  if (!first) el.classList.add('entering');
  el.addEventListener('animationend', () => el.classList.remove('entering'));
  return el;
}

function closeTab(id) {
  const tab = state.tabs.find(t => t.id === id);
  const el = elements.get(id);
  if (!tab || tab.pinned || !el || el.classList.contains('leaving')) return;
  el.classList.add('leaving'); // shrink away, then ask Foorsa to close it
  const done = () => api.close(id);
  if (matchMedia('(prefers-reduced-motion: reduce)').matches) done();
  else { el.addEventListener('animationend', done, { once: true }); setTimeout(done, 250); }
}

function render() {
  if (drag) return; // updated when the drag ends
  const root = document.documentElement;
  root.classList.toggle('dark', !!state.dark);
  root.dataset.platform = state.platform || '';
  root.classList.toggle('fullscreen', !!state.fullscreen);
  const ids = new Set(state.tabs.map(t => t.id));
  for (const [id, el] of elements) if (!ids.has(id)) { el.remove(); elements.delete(id); }
  if (!plus.isConnected) strip.append(plus);
  state.tabs.forEach((tab, i) => {
    let el = elements.get(tab.id);
    if (!el) { el = makeTab(tab); elements.set(tab.id, el); }
    const at = strip.children[i];
    if (at !== el) strip.insertBefore(el, at || plus);
    const active = tab.id === state.active;
    el.classList.toggle('active', active);
    // The two tabs of a split view sit together as one pair; the other half of the one in front is lit too.
    const prev = state.tabs[i - 1], next = state.tabs[i + 1];
    const inSplit = !!tab.split;
    el.classList.toggle('split', inSplit);
    el.classList.toggle('split-start', inSplit && !!next && next.id === tab.split.with);
    el.classList.toggle('split-end', inSplit && !!prev && prev.id === tab.split.with);
    el.classList.toggle('shown', !active && !!tab.shown);
    el.classList.toggle('pinned', !!tab.pinned);
    el.setAttribute('aria-selected', String(active));
    el.tabIndex = active ? 0 : -1;
    const title = tab.title || 'Foorsa';
    el.classList.toggle('asleep', !!tab.asleep);
    el.title = (tab.asleep ? `${title} · sleeping (click to wake)` : title) + (inSplit ? ' · split view (right-click to separate)' : '');
    el.querySelector('.title').textContent = title;
    const back = el.querySelector('.back'), forward = el.querySelector('.forward');
    back.disabled = !tab.back; forward.disabled = !tab.forward;
    const audio = el.querySelector('.audio');
    const showAudio = !!(tab.muted || (tab.audible && !tab.asleep));
    audio.hidden = !showAudio;
    if (showAudio) {
      const want = tab.muted ? 'muted' : 'sound';
      if (audio.dataset.kind !== want) { audio.dataset.kind = want; audio.innerHTML = tab.muted ? MUTED : SOUND; }
      audio.title = tab.muted ? 'Unmute this tab' : 'Mute this tab';
      audio.setAttribute('aria-label', audio.title);
    }
    const chip = el.querySelector('.zoomchip');
    const zoomed = typeof tab.zoom === 'number' && Math.abs(tab.zoom - 1) > 0.001;
    chip.hidden = !zoomed;
    if (zoomed) { chip.textContent = `${Math.round(tab.zoom * 100)}%`; chip.title = `Zoom ${chip.textContent} · click for 100%`; }
    const close = el.querySelector('.close');
    if (close) close.setAttribute('aria-label', `Close ${title}`);
    setIcon(el, tab);
  });
  if (strip.lastElementChild !== plus) strip.append(plus);
  first = false;
}

function keys(e, id) {
  const i = state.tabs.findIndex(t => t.id === id);
  const tab = state.tabs[i];
  if (!tab) return;
  if (e.key === 'ArrowRight' || e.key === 'ArrowLeft') {
    const next = state.tabs[(i + (e.key === 'ArrowRight' ? 1 : -1) + state.tabs.length) % state.tabs.length];
    api.activate(next.id); e.preventDefault();
  } else if ((e.key === 'Delete' || e.key === 'Backspace') && !tab.pinned) { closeTab(id); e.preventDefault(); }
  else if (e.key === 'ContextMenu' || (e.shiftKey && e.key === 'F10')) { api.menu(id); e.preventDefault(); }
}

// Drag a tab along the bar to reorder it, or drag it down out of the bar to give it its own window.
function startDrag(e, el) {
  if (e.button !== 0) return;
  const id = Number(el.dataset.id);
  const tab = state.tabs.find(t => t.id === id);
  if (!tab) return;
  api.activate(id);
  if (tab.pinned) return;
  drag = { id, el, x0: e.clientX, y0: e.clientY, moved: false, pointer: e.pointerId };
  el.setPointerCapture(e.pointerId);
  el.addEventListener('pointermove', onMove);
  el.addEventListener('pointerup', onUp);
  el.addEventListener('pointercancel', onUp);
}
function outside(e) { return e.clientY > window.innerHeight + 24 || e.clientY < -24 || e.clientX < -40 || e.clientX > window.innerWidth + 40; }
function onMove(e) {
  if (!drag) return;
  const dx = e.clientX - drag.x0;
  if (!drag.moved && Math.abs(dx) < 5 && Math.abs(e.clientY - drag.y0) < 5) return;
  drag.moved = true;
  drag.el.classList.add('dragging');
  drag.el.style.transform = `translateX(${dx}px)`;
  drag.el.style.opacity = outside(e) ? '.45' : '';
}
function onUp(e) {
  const d = drag;
  if (!d) return;
  drag = null;
  d.el.releasePointerCapture(d.pointer);
  d.el.removeEventListener('pointermove', onMove);
  d.el.removeEventListener('pointerup', onUp);
  d.el.removeEventListener('pointercancel', onUp);
  d.el.classList.remove('dragging');
  d.el.style.transform = ''; d.el.style.opacity = '';
  if (d.moved && e.type === 'pointerup') {
    if (outside(e)) api.detach(d.id, e.screenX, e.screenY);
    else {
      const others = [...strip.querySelectorAll('.tab')].filter(t => t !== d.el);
      const index = others.filter(t => { const r = t.getBoundingClientRect(); return r.left + r.width / 2 < e.clientX; }).length;
      api.move(d.id, index);
    }
  }
  render();
}

// The empty part of the bar moves the window, like a title bar. The CSS marks it as a drag region;
// where the system does not honour that inside the tab bar, Foorsa moves the window itself.
strip.addEventListener('pointerdown', e => {
  if (e.button !== 0 || e.target !== strip) return;
  strip.setPointerCapture(e.pointerId);
  api.windowDrag('start');
  const end = () => { api.windowDrag('end'); strip.removeEventListener('pointerup', end); strip.removeEventListener('pointercancel', end); };
  strip.addEventListener('pointerup', end);
  strip.addEventListener('pointercancel', end);
});
strip.addEventListener('dblclick', e => { if (e.target === strip) api.windowDrag('zoom'); });

api.onState(next => { state = next; render(); });
