'use strict';
// Around and between the two pages of a split view: the ring on the page you are in, and the divider.
// Drag the divider to resize, double-click it for half and half, right-click (or a two-finger click) for
// Separate Tabs and Swap Sides. A click in the margin next to a page goes to that page.
const api = window.foorsaSplit;
const ring = document.getElementById('ring');
const divider = document.getElementById('divider');
const root = document.documentElement;
let state = { on: false };
let dragging = null;

function place(el, r) { el.style.left = `${r.x}px`; el.style.top = `${r.y}px`; el.style.width = `${r.width}px`; el.style.height = `${r.height}px`; }
function render() {
  root.classList.toggle('dark', !!state.dark);
  root.classList.toggle('moving', !!state.moving);
  root.classList.toggle('dragging', !!state.dragging || !!dragging);
  const on = !!(state.on && state.a && state.b);
  ring.classList.toggle('on', on && !!state.active);
  divider.classList.toggle('on', on);
  if (!on) return;
  const pane = state.active === 'b' ? state.b : state.a;
  place(ring, { x: pane.x - 3, y: pane.y - 3, width: pane.width + 6, height: pane.height + 6 });
  ring.style.borderRadius = `${(state.radius || 9) + 3}px`;
  root.classList.toggle('column', state.dir === 'column');
  if (state.dir === 'column') {
    const top = state.a.y + state.a.height;
    place(divider, { x: 0, y: top, width: window.innerWidth, height: Math.max(4, state.b.y - top) });
  } else {
    const left = state.a.x + state.a.width;
    place(divider, { x: left, y: 0, width: Math.max(4, state.b.x - left), height: window.innerHeight });
  }
}

divider.addEventListener('pointerdown', e => {
  if (e.button !== 0) return;
  e.preventDefault();
  divider.setPointerCapture(e.pointerId);
  const column = state.dir === 'column';
  const mid = column ? state.a.y + state.a.height + (state.b.y - state.a.y - state.a.height) / 2 : state.a.x + state.a.width + (state.b.x - state.a.x - state.a.width) / 2;
  dragging = { pointer: e.pointerId, column, off: (column ? e.clientY : e.clientX) - mid };
  root.classList.add('dragging');
  api.drag('start');
});
let pending = null;
divider.addEventListener('pointermove', e => {
  if (!dragging) return;
  const x = (dragging.column ? e.clientY : e.clientX) - dragging.off;
  if (pending === null) requestAnimationFrame(() => { api.drag('move', pending); pending = null; });
  pending = x;
});
function end() {
  if (!dragging) return;
  try { divider.releasePointerCapture(dragging.pointer); } catch { /* already released */ }
  dragging = null;
  root.classList.remove('dragging');
  api.drag('end');
}
divider.addEventListener('pointerup', end);
divider.addEventListener('pointercancel', end);
divider.addEventListener('lostpointercapture', end);
divider.addEventListener('dblclick', () => api.reset());
document.addEventListener('contextmenu', e => { e.preventDefault(); if (state.on) api.menu(); });
document.addEventListener('pointerdown', e => {
  if (e.button !== 0 || e.target === divider || divider.contains(e.target) || !state.on) return;
  const first = state.dir === 'column' ? e.clientY < (state.a.y + state.a.height + state.b.y) / 2 : e.clientX < (state.a.x + state.a.width + state.b.x) / 2;
  api.focus(first ? 'a' : 'b');
});
window.addEventListener('resize', render);
api.onState(next => { state = next; render(); });
