'use strict';
// Foorsa's own notification banners (top right, like WhatsApp's desktop app on a Mac): newest on top,
// three at most with a "N more" pill, each gone after a few seconds unless the pointer is over it
// (a call or another notification the page keeps up stays until it is dealt with).
const api = window.foorsaToast;
const stack = document.getElementById('stack');
const SHOW_MS = 6000;
const MAX = 3;
const cards = new Map(); // key -> { el, item, timer, left }
let items = [];
let hovered = false;

function ago(at) {
  const s = Math.round((Date.now() - at) / 1000);
  if (s < 45) return 'now';
  const m = Math.round(s / 60);
  return m < 60 ? `${m}m ago` : `${Math.round(m / 60)}h ago`;
}
function arm(card) {
  clearTimeout(card.timer);
  if (card.item.sticky || hovered) return;
  card.timer = setTimeout(() => api.act(card.item.key, 'timeout'), card.left);
  card.started = Date.now();
}
function build(item) {
  const el = document.createElement('article');
  el.className = 'toast';
  el.setAttribute('role', 'button');
  el.tabIndex = 0;
  el.innerHTML = '<div class="mark" aria-hidden="true"></div><div><p class="top"><span class="app">Foorsa</span><span class="when"></span></p><p class="title"></p><p class="body"></p></div><button type="button" class="close" aria-label="Dismiss" title="Dismiss">×</button>';
  el.querySelector('.title').textContent = item.title || 'Foorsa';
  el.querySelector('.body').textContent = item.body || '';
  el.querySelector('.when').textContent = ago(item.at);
  el.title = [item.title, item.body].filter(Boolean).join('\n');
  el.addEventListener('click', e => { if (!e.target.closest('.close')) api.act(item.key, 'click'); });
  el.addEventListener('keydown', e => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); api.act(item.key, 'click'); } });
  el.querySelector('.close').addEventListener('click', e => { e.stopPropagation(); api.act(item.key, 'dismiss'); });
  return el;
}
function report() {
  requestAnimationFrame(() => api.size(cards.size || stack.querySelector('.more') ? Math.ceil(stack.getBoundingClientRect().height) : 0));
}
function render(next) {
  items = next;
  const shown = items.slice(0, MAX);
  const keys = new Set(shown.map(i => i.key));
  for (const [key, card] of cards) {
    if (keys.has(key)) continue;
    cards.delete(key);
    clearTimeout(card.timer);
    card.el.classList.add('leaving');
    card.el.addEventListener('animationend', () => { card.el.remove(); report(); }, { once: true });
  }
  let before = stack.firstChild;
  for (const item of shown) {
    let card = cards.get(item.key);
    if (!card) {
      card = { el: build(item), item, timer: null, left: SHOW_MS };
      cards.set(item.key, card);
      arm(card);
    }
    if (card.el !== before) stack.insertBefore(card.el, before);
    before = card.el.nextSibling;
  }
  let more = stack.querySelector('.more');
  const extra = items.length - shown.length;
  if (extra > 0) {
    if (!more) { more = document.createElement('button'); more.type = 'button'; more.className = 'more'; more.addEventListener('click', () => api.act('', 'open')); }
    more.textContent = `${extra} more`;
    stack.appendChild(more);
  } else if (more) more.remove();
  report();
}
// The pointer over the banners holds them all, as on macOS; they carry on when it leaves.
stack.addEventListener('mouseenter', () => {
  hovered = true;
  for (const card of cards.values()) { if (card.timer) { clearTimeout(card.timer); card.timer = null; card.left = Math.max(1500, card.left - (Date.now() - card.started)); } }
});
stack.addEventListener('mouseleave', () => { hovered = false; for (const card of cards.values()) arm(card); });
setInterval(() => { for (const card of cards.values()) card.el.querySelector('.when').textContent = ago(card.item.at); }, 30000);
api.onUpdate(render);
