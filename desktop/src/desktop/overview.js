'use strict';
// Foorsa's tab overview: every open tab of the window as a picture of its page, as Safari shows them.
// Click one to go to it, the x to close it, + for a new tab; type to find a tab; arrows and Return work too.
// Drag a card onto another to put the two tabs side by side (split view): drop it on the left or right
// half of the card for the side it goes. Two tabs in a split are one card; right-click (or a two-finger
// click on a trackpad) a card for Separate Tabs, Swap Sides and the rest.
const api = window.foorsaOverview;
const grid = document.getElementById('grid');
const search = document.getElementById('search');
const backdrop = document.getElementById('backdrop');
const X = '<svg viewBox="0 0 10 10"><path d="M1.5 1.5l7 7M8.5 1.5l-7 7"/></svg>';
const PLUS = '<svg viewBox="0 0 24 24" fill="none"><path d="M12 4v16M4 12h16"/></svg>';
const SPLIT = '<svg viewBox="0 0 16 16" fill="none"><rect x="1.5" y="2.5" width="13" height="11" rx="2"/><path d="M8 2.5v11"/></svg>';
const SPLIT_TB = '<svg viewBox="0 0 16 16" fill="none"><rect x="1.5" y="2.5" width="13" height="11" rx="2"/><path d="M1.5 8h13"/></svg>';
const SIDES = ['left', 'right', 'top', 'bottom'];
const reduced = () => matchMedia('(prefers-reduced-motion: reduce)').matches;
let state = { tabs: [] };
let selected = null;
let drag = null;
let suppressClick = false;

function icon(tab) { return tab.favicon && tab.favicon.startsWith('data:image/') ? tab.favicon : 'logo.svg'; }
function byId(id) { return state.tabs.find(t => t.id === id); }
// The tabs as cards: a tab of its own, or the two tabs of a split (left first).
function units() {
  const out = [], done = new Set();
  for (const tab of state.tabs) {
    if (done.has(tab.id)) continue;
    const other = tab.split ? byId(tab.split.with) : null;
    if (other) {
      const [left, right] = tab.split.side === 'left' ? [tab, other] : [other, tab];
      out.push({ split: true, dir: tab.split.dir === 'column' ? 'column' : 'row', left, right, ids: [left.id, right.id] });
      done.add(left.id); done.add(right.id);
    } else { out.push({ split: false, tab, ids: [tab.id] }); done.add(tab.id); }
  }
  return out;
}
function matches(tab, q) { return (tab.title || '').toLowerCase().includes(q) || (tab.url || '').toLowerCase().includes(q); }
function shown() {
  const q = search.value.trim().toLowerCase();
  const all = units();
  return q ? all.filter(u => u.ids.some(id => matches(byId(id), q))) : all;
}
function pick(id) { document.body.classList.add('closing'); setTimeout(() => api.pick(id), 90); }

function makeImg(tab) { const img = new Image(); img.alt = ''; img.src = icon(tab); img.onerror = () => { img.onerror = null; img.src = 'logo.svg'; }; return img; }
function closeButton(tab) {
  const close = document.createElement('button'); close.className = 'close'; close.innerHTML = X;
  close.title = 'Close tab'; close.setAttribute('aria-label', `Close ${tab.title || 'tab'}`);
  close.addEventListener('pointerdown', e => e.stopPropagation());
  close.addEventListener('click', e => { e.stopPropagation(); api.close(tab.id); });
  return close;
}
function shotOf(tab) {
  const shot = document.createElement('div'); shot.className = 'shot';
  if (tab.thumb) shot.style.backgroundImage = `url("${tab.thumb}")`;
  else { shot.classList.add('empty'); shot.append(makeImg(tab)); }
  if (tab.asleep) { const b = document.createElement('span'); b.className = 'badge'; b.textContent = 'Sleeping'; shot.append(b); }
  return shot;
}
function singleCard(tab) {
  const card = document.createElement('div');
  card.className = 'card';
  card.dataset.ids = String(tab.id);
  card.dataset.flip = String(tab.id);
  const head = document.createElement('div'); head.className = 'head';
  if (!tab.pinned) head.append(closeButton(tab));
  const title = document.createElement('span'); title.className = 'title'; title.textContent = tab.title || 'New tab';
  head.append(makeImg(tab), title);
  card.append(head, shotOf(tab));
  card.addEventListener('pointerdown', e => startDrag(e, card, tab));
  card.addEventListener('click', () => { if (!suppressClick) pick(tab.id); });
  card.addEventListener('contextmenu', e => { e.preventDefault(); api.menu(tab.id); });
  card.title = tab.title || 'New tab';
  return card;
}
function splitCard(u) {
  const card = document.createElement('div');
  card.className = 'card split' + (u.dir === 'column' ? ' column' : '');
  card.dataset.ids = `${u.left.id},${u.right.id}`;
  const head = document.createElement('div'); head.className = 'head split-head';
  const body = document.createElement('div'); body.className = 'halves';
  for (const tab of [u.left, u.right]) {
    const part = document.createElement('div'); part.className = 'part';
    if (!tab.pinned) part.append(closeButton(tab));
    const title = document.createElement('span'); title.className = 'title'; title.textContent = tab.title || 'New tab';
    part.append(makeImg(tab), title);
    head.append(part);
    const half = document.createElement('div'); half.className = 'half'; half.dataset.id = String(tab.id); half.dataset.flip = String(tab.id);
    half.append(shotOf(tab));
    if (tab.active) half.classList.add('focused');
    half.title = tab.title || 'New tab';
    half.addEventListener('click', e => { e.stopPropagation(); if (!suppressClick) pick(tab.id); });
    half.addEventListener('contextmenu', e => { e.preventDefault(); e.stopPropagation(); api.menu(tab.id); });
    body.append(half);
  }
  const badge = document.createElement('span'); badge.className = 'split-badge'; badge.innerHTML = u.dir === 'column' ? SPLIT_TB : SPLIT;
  badge.title = u.dir === 'column' ? 'Split view, top and bottom' : 'Split view, side by side';
  head.insertBefore(badge, head.children[1]);
  card.append(head, body);
  card.addEventListener('contextmenu', e => { e.preventDefault(); api.menu(u.left.active ? u.left.id : u.right.active ? u.right.id : u.left.id); });
  return card;
}

// Cards glide from where they were to where they are now (a split separating, a card closing).
function rectsNow() {
  const out = new Map();
  for (const el of grid.querySelectorAll('[data-flip]')) out.set(el.dataset.flip, el.getBoundingClientRect());
  for (const el of grid.querySelectorAll('.card.split')) out.set(`card:${el.dataset.ids}`, el.getBoundingClientRect());
  return out;
}
function flip(before) {
  if (!before || reduced()) return;
  for (const card of grid.querySelectorAll('.card')) {
    const ids = card.dataset.ids.split(',');
    const old = before.get(`card:${card.dataset.ids}`) || before.get(ids[0]) || before.get(ids[1]);
    if (!old) { card.classList.add('pop'); continue; }
    const now = card.getBoundingClientRect();
    if (!now.width || !now.height) continue;
    const dx = old.left - now.left, dy = old.top - now.top, sx = old.width / now.width, sy = old.height / now.height;
    if (Math.abs(dx) < 1 && Math.abs(dy) < 1 && Math.abs(sx - 1) < 0.01 && Math.abs(sy - 1) < 0.01) continue;
    card.style.animation = 'none';
    card.style.transformOrigin = '0 0';
    card.style.transform = `translate(${dx}px, ${dy}px) scale(${sx}, ${sy})`;
    card.getBoundingClientRect();
    card.style.transition = 'transform .34s cubic-bezier(.2, .8, .2, 1)';
    card.style.transform = '';
    card.addEventListener('transitionend', () => { card.style.transition = ''; card.style.transformOrigin = ''; }, { once: true });
  }
}

function render(animate = false) {
  const before = animate ? rectsNow() : null;
  const list = shown();
  if (!list.some(u => u.ids.includes(selected))) {
    const act = list.find(u => u.ids.some(id => byId(id).active));
    selected = act ? act.ids.find(id => byId(id).active) : (list.length ? list[0].ids[0] : null);
  }
  grid.textContent = '';
  list.forEach((u, i) => {
    const card = u.split ? splitCard(u) : singleCard(u.tab);
    if (u.ids.some(id => byId(id).active)) card.classList.add('active');
    if (u.ids.includes(selected)) card.classList.add('selected');
    card.setAttribute('role', 'option'); card.setAttribute('aria-selected', String(u.ids.includes(selected)));
    if (!animate) card.style.animationDelay = `${Math.min(i, 12) * 18}ms`; else card.style.animation = 'none';
    grid.append(card);
  });
  if (!list.length && search.value.trim()) {
    const note = document.createElement('div'); note.className = 'empty-note'; note.textContent = 'No tab matches.'; grid.append(note);
  }
  if (!search.value.trim()) {
    const plus = document.createElement('button'); plus.className = 'new'; plus.innerHTML = PLUS;
    plus.title = 'New tab'; plus.setAttribute('aria-label', 'New tab');
    if (animate) plus.style.animation = 'none';
    plus.addEventListener('click', () => api.newTab());
    grid.append(plus);
  }
  flip(before);
}

/* ---------- drag a card onto another: split view ---------- */
function startDrag(e, card, tab) {
  if (e.button !== 0 || drag || e.target.closest('.close')) return;
  drag = { tab, card, x0: e.clientX, y0: e.clientY, pointer: e.pointerId, ghost: null, target: null, side: null };
  card.setPointerCapture(e.pointerId);
  card.addEventListener('pointermove', onDragMove);
  card.addEventListener('pointerup', onDragEnd);
  card.addEventListener('pointercancel', onDragEnd);
}
function lift(e) {
  const r = drag.card.getBoundingClientRect();
  const ghost = drag.card.cloneNode(true);
  ghost.className = 'card ghost';
  ghost.removeAttribute('data-flip');
  Object.assign(ghost.style, { left: `${r.left}px`, top: `${r.top}px`, width: `${r.width}px`, height: `${r.height}px`, animation: 'none' });
  document.body.append(ghost);
  drag.ghost = ghost;
  drag.rect = r;
  drag.dx = e.clientX - r.left; drag.dy = e.clientY - r.top;
  drag.card.classList.add('lifted');
  document.body.classList.add('dragging');
}
function cardAt(x, y) {
  for (const el of document.elementsFromPoint(x, y)) {
    if (el === drag.ghost || drag.ghost.contains(el)) continue;
    const card = el.closest && el.closest('.card');
    if (card && card !== drag.card && !card.classList.contains('ghost')) return card;
    if (el === grid) return null;
  }
  return null;
}
function clearTarget() {
  if (!drag || !drag.target) return;
  drag.target.classList.remove('drop', ...SIDES.map(x => `drop-${x}`));
  const preview = drag.target.querySelector('.drop-preview');
  if (preview) preview.remove();
  drag.target = null; drag.side = null;
}
function clearTargetOf(card) {
  card.classList.remove('drop', ...SIDES.map(x => `drop-${x}`));
  const preview = card.querySelector('.drop-preview');
  if (preview) preview.remove();
}
function showTarget(card, side) {
  if (drag.target === card && drag.side === side) return;
  if (drag.target !== card) clearTarget();
  drag.target = card; drag.side = side;
  card.classList.add('drop');
  for (const x of SIDES) card.classList.toggle(`drop-${x}`, side === x);
  let preview = card.querySelector('.drop-preview');
  if (!preview) {
    preview = document.createElement('div'); preview.className = 'drop-preview';
    const shot = document.createElement('div'); shot.className = 'incoming';
    if (drag.tab.thumb) shot.style.backgroundImage = `url("${drag.tab.thumb}")`;
    const label = document.createElement('span'); label.className = 'drop-label';
    label.append(makeImg(drag.tab), document.createTextNode(card.classList.contains('split') ? 'Replace' : 'Split View'));
    preview.append(shot, label);
    (card.querySelector('.halves') || card.querySelector('.shot')).append(preview);
  }
}
// Where on a card the pointer is: nearer the left or right edge splits side by side, nearer the top or
// bottom edge splits top and bottom. On a split card, the half under the pointer is the one replaced.
function sideAt(card, x, y) {
  const r = card.getBoundingClientRect();
  const px = (x - r.left) / r.width - 0.5, py = (y - r.top) / r.height - 0.5;
  if (card.classList.contains('split')) {
    return card.classList.contains('column') ? (py < 0 ? 'top' : 'bottom') : (px < 0 ? 'left' : 'right');
  }
  if (Math.abs(py) * 1.15 > Math.abs(px)) return py < 0 ? 'top' : 'bottom';
  return px < 0 ? 'left' : 'right';
}
function onDragMove(e) {
  if (!drag) return;
  if (!drag.ghost) {
    if (Math.hypot(e.clientX - drag.x0, e.clientY - drag.y0) < 6) return;
    lift(e);
  }
  drag.ghost.style.transform = `translate(${e.clientX - drag.dx - drag.rect.left}px, ${e.clientY - drag.dy - drag.rect.top}px) scale(.86) rotate(-1.2deg)`;
  const card = cardAt(e.clientX, e.clientY);
  if (!card) { clearTarget(); drag.ghost.classList.remove('over'); return; }
  showTarget(card, sideAt(card, e.clientX, e.clientY));
  drag.ghost.classList.add('over');
}
function settleGhost(ghost, to, done) {
  if (reduced()) { done(); return; }
  ghost.style.transition = 'transform .24s cubic-bezier(.2, .8, .2, 1), opacity .24s ease';
  ghost.style.transform = to;
  let finished = false;
  const fin = () => { if (finished) return; finished = true; done(); };
  ghost.addEventListener('transitionend', fin, { once: true });
  setTimeout(fin, 320);
}
function onDragEnd(e) {
  const d = drag;
  if (!d) return;
  d.card.removeEventListener('pointermove', onDragMove);
  d.card.removeEventListener('pointerup', onDragEnd);
  d.card.removeEventListener('pointercancel', onDragEnd);
  try { d.card.releasePointerCapture(d.pointer); } catch { /* released */ }
  if (!d.ghost) { drag = null; return; } // a plain click
  suppressClick = true; setTimeout(() => { suppressClick = false; }, 0);
  const target = d.target, side = d.side;
  if (target && e.type === 'pointerup') {
    // The card flies into the half it was dropped on, the two pages join, then the split opens.
    const zone = target.querySelector('.drop-preview') || target;
    const z = zone.getBoundingClientRect();
    const sx = z.width / d.rect.width, sy = z.height / d.rect.height;
    d.ghost.classList.add('landing');
    settleGhost(d.ghost, `translate(${z.left - d.rect.left}px, ${z.top - d.rect.top}px) scale(${sx}, ${sy})`, () => {
      target.classList.add('joined');
      d.ghost.style.opacity = '0';
      const ids = target.dataset.ids.split(',').map(Number);
      // Dropped on a half of a split, that half is replaced and the other half stays.
      const first = side === 'left' || side === 'top';
      const other = ids.length === 2 ? (first ? ids[1] : ids[0]) : ids[0];
      const done = () => {
        document.body.classList.add('closing');
        setTimeout(() => { api.split(d.tab.id, other, side); d.ghost.remove(); d.card.classList.remove('lifted'); target.classList.remove('joined'); clearTargetOf(target); document.body.classList.remove('dragging'); }, 120);
      };
      setTimeout(done, reduced() ? 0 : 220);
    });
  } else {
    clearTarget();
    settleGhost(d.ghost, 'translate(0, 0) scale(1)', () => { d.ghost.remove(); d.card.classList.remove('lifted'); });
    document.body.classList.remove('dragging');
  }
  drag = null;
}

function move(dx, dy) {
  const list = shown();
  if (!list.length) return;
  const cards = [...grid.querySelectorAll('.card')];
  const perRow = Math.max(1, cards.filter(c => c.offsetTop === cards[0].offsetTop).length);
  let i = Math.max(0, list.findIndex(u => u.ids.includes(selected)));
  i = Math.min(list.length - 1, Math.max(0, i + dx + dy * perRow));
  selected = list[i].ids[0];
  render();
  const el = grid.querySelectorAll('.card')[i];
  if (el) el.scrollIntoView({ block: 'nearest' });
}

api.onState(next => {
  const opening = !state.open && next.open;
  const wasOpen = !!state.open;
  state = next;
  if (!next.open) {
    if (drag && drag.ghost) drag.ghost.remove();
    drag = null;
    for (const g of document.querySelectorAll('.card.ghost')) g.remove();
    document.body.classList.remove('dragging');
    return;
  }
  if (drag && !opening) return; // the cards stay as they are under the card being dragged
  document.documentElement.classList.toggle('light', !next.dark);
  document.documentElement.dataset.platform = next.platform || '';
  document.documentElement.style.setProperty('--ratio', next.ratio ? String(next.ratio) : '16 / 10');
  const active = next.tabs.find(t => t.active);
  backdrop.style.backgroundImage = active && active.thumb ? `url("${active.thumb}")` : '';
  if (opening) { document.body.classList.remove('closing', 'dragging'); search.value = ''; selected = active ? active.id : null; }
  render(wasOpen && !opening);
  if (opening) search.focus();
});

document.addEventListener('keydown', e => {
  if (e.key === 'Escape') {
    e.preventDefault();
    if (drag && drag.ghost) { onDragEnd({ type: 'pointercancel' }); return; }
    if (search.value) { search.value = ''; render(); } else api.dismiss();
    return;
  }
  if (e.key === 'Enter') { e.preventDefault(); if (selected !== null) pick(selected); return; }
  if (e.key === 'ArrowRight') { e.preventDefault(); move(1, 0); }
  else if (e.key === 'ArrowLeft') { e.preventDefault(); move(-1, 0); }
  else if (e.key === 'ArrowDown') { e.preventDefault(); move(0, 1); }
  else if (e.key === 'ArrowUp') { e.preventDefault(); move(0, -1); }
});
search.addEventListener('input', () => render());
grid.addEventListener('click', e => { if (e.target === grid) api.dismiss(); });
