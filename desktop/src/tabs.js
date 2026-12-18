'use strict';
// Foorsa windows with tabs, like a browser. Each window is a BaseWindow holding a tab bar at the top
// (always there, ending with a + button) and one WebContentsView per tab. Only the active tab's view is
// attached to the window: views are swapped in and out rather than hidden, because a view hidden and
// shown again can stay blank on macOS.
// main.js decides what goes in a tab (guards, permissions, notifications) through the hooks below.
const { app, BaseWindow, WebContentsView, ipcMain, Menu, nativeTheme, screen, clipboard, nativeImage, shell, systemPreferences } = require('electron');
const fs = require('node:fs');

// The tab bar takes the title bar's place, as in Chrome: on a Mac the window buttons sit at its left,
// on Windows the minimise / maximise / close buttons are drawn over its right end.
const BAR = { light: { color: '#e3e7ed', symbolColor: '#041229' }, dark: { color: '#121826', symbolColor: '#eef1f6' } };
function barColors() { return nativeTheme.shouldUseDarkColors ? BAR.dark : BAR.light; }
function titleBarOptions(kind) {
  if (kind === 'call') return {};
  if (process.platform === 'darwin') return { titleBarStyle: 'hidden', trafficLightPosition: { x: 14, y: 13 } };
  if (process.platform === 'win32') return { titleBarStyle: 'hidden', titleBarOverlay: { ...barColors(), height: STRIP_HEIGHT } };
  return {};
}
// Switching tabs: the page in front slides away and the next one slides in under it, in 170 ms, both
// moved by the window itself (no script in the page). The next page is drawn in place first, under the
// one in front, so nothing blank ever shows. Skipped when the system asks for reduced motion.
const SLIDE_MS = 170;
const SLIDE_PARALLAX = 0.25;
const NEXT_FRAME = 'new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)))';
function reducedMotion() {
  try { return !!(systemPreferences.getAnimationSettings && systemPreferences.getAnimationSettings().prefersReducedMotion); }
  catch { return false; }
}
const path = require('node:path');

const STRIP_HEIGHT = 38;
const STRIP_PRELOAD = path.join(__dirname, 'tabstrip-preload.js');
const SHOT_PRELOAD = path.join(__dirname, 'shot-preload.js');
const OVERVIEW_PRELOAD = path.join(__dirname, 'overview-preload.js');
const SPLIT_PRELOAD = path.join(__dirname, 'split-preload.js');
// Split view: two tabs side by side, as in Chrome, Edge and Safari. The two pages sit on the bar's colour
// with a small margin and rounded corners; the one the person is working in has a ring. The gap between
// them is the divider: drag it to resize, double-click it for half and half, right-click for the menu.
const SPLIT = { pad: 6, gap: 10, radius: 9, minPane: 280, minPaneHeight: 160, tweenMs: 260 };
// A split is side by side ('row': a on the left) or top and bottom ('column': a on top).
const FIRST_EDGE = { row: 'left', column: 'top' }, SECOND_EDGE = { row: 'right', column: 'bottom' };
// Zoom steps, as the owner set them (Ctrl/Cmd + and -, the tab menu, Ctrl/Cmd + wheel or a pinch).
const ZOOM_STEPS = [0.4, 0.5, 0.7, 0.8, 0.9, 1, 1.2, 1.4, 1.6, 1.8];
// The screenshot preview at the top middle of the tab: its size, and how long it waits to be dragged
// into a conversation before it is saved to Downloads.
const THUMB = { width: 248, height: 236 };
const SHOT_SECONDS = 10;
// The tab bar is served like the setup and lock screens (home.foorsa.ma/__desktop/ in Foorsa's own UI
// session, answered from the app's files by main.js). Loaded as a file from inside the packaged app it
// drew nothing, a white band at the top of the window.

const all = new Set();     // every TabWindow
const byContents = new Map(); // webContents id -> { tw, tab }
let hooks = null;
let nextTabId = 1;

function alive(tw) { return !!tw && !tw.win.isDestroyed(); }
function contentsAlive(wc) { return !!wc && !wc.isDestroyed(); }

class TabWindow {
  constructor({ kind, options, bounds }) {
    this.kind = kind;            // 'main' | 'extra' | 'call'
    this.tabs = [];
    this.active = null;
    this.htmlFullScreen = null;  // the tab whose page is full screen
    this.shown = null;           // the view currently attached under the tab bar
    this.firstShown = false;
    this.win = new BaseWindow({ ...options, ...titleBarOptions(kind), ...(bounds || {}), show: false });
    this.dragTimer = null;
    this.shotView = null;     // the screenshot layer (area selection, then the preview), made when first used
    this.shotMode = null;     // null | 'select' | 'thumb'
    this.shotOnTop = false;
    this.shot = null;         // the screenshot waiting in the preview: { png, file, name, dragged, saved }
    this.overviewView = null; // the tab overview (every tab as a picture), made when first opened
    this.overviewOpen = false;
    this.overviewOnTop = false;
    this.splits = [];           // [{ a, b, ratio, dir }]: a first (left or top), b second
    this.frameView = null;      // what is drawn around and between the two pages of a split
    this.frameAttached = false;
    this.attachedViews = new Set();
    this.paneRects = new Map(); // view -> its bounds now
    this.splitShown = false;
    this.splitAnim = null;      // what the next layout animates: { entering, leaving, side }
    this.tween = null;
    this.strip = new WebContentsView({ webPreferences: {
      preload: STRIP_PRELOAD, partition: hooks.stripPartition, contextIsolation: true, nodeIntegration: false,
      sandbox: true, webSecurity: true, spellcheck: false, backgroundThrottling: false } });
    this.strip.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
    this.strip.webContents.on('will-navigate', event => event.preventDefault());
    this.strip.setBackgroundColor(barColors().color);
    this.strip.webContents.on('did-finish-load', () => this.sendState());
    this.strip.webContents.loadURL(hooks.stripURL).catch(() => {});
    this.win.contentView.addChildView(this.strip);
    this.win.on('resize', () => this.layout());
    this.win.on('enter-full-screen', () => { this.layout(); this.sendState(); });
    this.win.on('leave-full-screen', () => { this.layout(); this.sendState(); });
    this.win.on('focus', () => {
      const tab = this.activeTab();
      if (tab && contentsAlive(tab.wc)) { applyZoom(tab); if (this.shotMode !== 'select') tab.wc.focus(); }
      hooks.windowFocused(this);
    });
    this.win.on('blur', () => { if (this.shotMode === 'select') this.hideShot(); });
    this.win.on('close', event => hooks.windowClosing(this, event));
    this.win.on('closed', () => {
      this.endWindowDrag();
      this.settleShot();
      all.delete(this);
      for (const tab of this.tabs) destroyTab(tab);
      this.tabs = [];
      if (!this.strip.webContents.isDestroyed()) this.strip.webContents.close();
      if (this.overviewView && !this.overviewView.webContents.isDestroyed()) this.overviewView.webContents.close();
      if (this.frameView && !this.frameView.webContents.isDestroyed()) this.frameView.webContents.close();
      if (this.tween) { clearTimeout(this.tween.timer); this.tween = null; }
      hooks.windowClosed(this);
    });
    all.add(this);
  }

  activeTab() { return this.tabs.find(tab => tab.id === this.active) || null; }
  showsStrip() { return this.kind !== 'call' && !this.htmlFullScreen; }

  /* ---------- split view ---------- */

  splitOf(id) { return this.splits.find(s => s.a === id || s.b === id) || null; }
  partnerOf(id) {
    const s = this.splitOf(id);
    if (!s) return null;
    return this.tabs.find(t => t.id === (s.a === id ? s.b : s.a)) || null;
  }
  // The split on screen, if the tab in front is half of one (and no page is full screen).
  shownSplit() { return this.htmlFullScreen || this.active === null ? null : this.splitOf(this.active); }
  isVisibleTab(id) {
    if (id === this.active) return true;
    const s = this.shownSplit();
    return !!s && (s.a === id || s.b === id);
  }
  splitRects(s, area) {
    const { pad, gap } = SPLIT;
    if (s.dir === 'column') {
      const inner = Math.max(0, area.height - 2 * pad - gap);
      const min = Math.min(SPLIT.minPaneHeight, Math.floor(inner / 2));
      const ha = Math.max(min, Math.min(inner - min, Math.round(inner * s.ratio)));
      const x = area.x + pad, width = Math.max(0, area.width - 2 * pad);
      return { a: { x, y: area.y + pad, width, height: ha }, b: { x, y: area.y + pad + ha + gap, width, height: inner - ha } };
    }
    const inner = Math.max(0, area.width - 2 * pad - gap);
    const min = Math.min(SPLIT.minPane, Math.floor(inner / 2));
    const wa = Math.max(min, Math.min(inner - min, Math.round(inner * s.ratio)));
    const y = area.y + pad, height = Math.max(0, area.height - 2 * pad);
    return { a: { x: area.x + pad, y, width: wa, height }, b: { x: area.x + pad + wa + gap, y, width: inner - wa, height } };
  }
  ratioAt(v, area, dir) { // v: where the divider is, along the split, within the frame (the tab area)
    const column = dir === 'column';
    const inner = Math.max(1, (column ? area.height : area.width) - 2 * SPLIT.pad - SPLIT.gap);
    const min = Math.min(column ? SPLIT.minPaneHeight : SPLIT.minPane, Math.floor(inner / 2));
    const size = Math.max(min, Math.min(inner - min, Math.round(v - SPLIT.pad - SPLIT.gap / 2)));
    return size / inner;
  }
  // Two tabs of a split stay next to each other in the tab bar, left page first (the pinned Foorsa tab
  // always stays first in the bar, wherever its page is).
  arrangePairs() { for (const s of this.splits) this.arrangePair(s); }
  arrangePair(s) {
    const a = this.tabs.find(t => t.id === s.a), b = this.tabs.find(t => t.id === s.b);
    if (!a || !b) return;
    const [first, second] = b.pinned ? [b, a] : [a, b];
    this.tabs.splice(this.tabs.indexOf(second), 1);
    this.tabs.splice(this.tabs.indexOf(first) + 1, 0, second);
  }
  ensureFrame() {
    if (this.frameView && !this.frameView.webContents.isDestroyed()) return this.frameView;
    const view = new WebContentsView({ webPreferences: {
      preload: SPLIT_PRELOAD, partition: hooks.stripPartition, contextIsolation: true, nodeIntegration: false,
      sandbox: true, webSecurity: true, spellcheck: false, backgroundThrottling: false } });
    view.setBackgroundColor(barColors().color);
    view.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
    view.webContents.on('will-navigate', event => event.preventDefault());
    view.webContents.on('did-finish-load', () => this.sendFrame());
    view.webContents.loadURL(hooks.splitURL).catch(() => {});
    this.frameView = view;
    this.frameAttached = false;
    return view;
  }
  attachFrame() {
    const frame = this.ensureFrame();
    if (this.frameAttached) return frame;
    try { this.win.contentView.removeChildView(frame); } catch { /* not attached */ }
    this.win.contentView.addChildView(frame, 1); // just above the tab bar, under the pages
    this.frameAttached = true;
    return frame;
  }
  detachFrame() {
    if (!this.frameView || !this.frameAttached) return;
    try { this.win.contentView.removeChildView(this.frameView); } catch { /* already gone */ }
    this.frameAttached = false;
    this.frameDrag = false;
  }
  addPane(view) {
    this.win.contentView.addChildView(view);
    this.shotOnTop = false;
    this.overviewOnTop = false;
  }
  removePane(view) {
    try { this.win.contentView.removeChildView(view); } catch { /* already gone */ }
    this.attachedViews.delete(view);
    this.paneRects.delete(view);
  }
  sendFrame() {
    const frame = this.frameView;
    if (!frame || frame.webContents.isDestroyed() || !alive(this)) return;
    const s = this.shownSplit();
    const area = this.contentArea();
    const rel = r => r && { x: r.x - area.x, y: r.y - area.y, width: r.width, height: r.height };
    const rects = s ? this.splitRects(s, area) : null;
    frame.webContents.send('split:state', {
      dark: nativeTheme.shouldUseDarkColors, platform: hooks.platform, on: !!s, dragging: !!this.frameDrag,
      moving: !!this.tween, active: s ? (s.a === this.active ? 'a' : 'b') : null,
      dir: s && s.dir === 'column' ? 'column' : 'row', a: rects && rel(rects.a), b: rects && rel(rects.b), gap: SPLIT.gap, radius: SPLIT.radius
    });
  }
  contentArea() {
    const { width, height } = this.win.getContentBounds();
    const strip = this.showsStrip() ? STRIP_HEIGHT : 0;
    return { x: 0, y: strip, width, height: Math.max(0, height - strip) };
  }
  // Moves views from where they are to where they go, in one eased motion (both pages at once).
  runTween(moves, done) {
    if (this.tween) this.tween.finish();
    const t0 = Date.now();
    const tween = { timer: null };
    const ease = p => 1 - Math.pow(1 - p, 3);
    const lerp = (a, b, e) => Math.round(a + (b - a) * e);
    const at = (m, e) => ({ x: lerp(m.from.x, m.to.x, e), y: lerp(m.from.y, m.to.y, e), width: Math.max(1, lerp(m.from.width, m.to.width, e)), height: Math.max(1, lerp(m.from.height, m.to.height, e)) });
    const set = e => { for (const m of moves) { try { m.view.setBounds(at(m, e)); } catch { /* view gone */ } } };
    tween.finish = () => {
      if (this.tween !== tween) return;
      clearTimeout(tween.timer);
      this.tween = null;
      set(1);
      if (done) done();
      this.sendFrame();
    };
    const step = () => {
      if (this.tween !== tween) return;
      const p = Math.min(1, (Date.now() - t0) / SPLIT.tweenMs);
      set(ease(p));
      if (p >= 1) tween.finish(); else tween.timer = setTimeout(step, 8);
    };
    this.tween = tween;
    set(0);
    this.sendFrame();
    tween.timer = setTimeout(step, 8);
  }
  layoutSplit(s, tab, area) {
    const anim = this.splitAnim; this.splitAnim = null;
    const motion = !!anim && !reducedMotion() && this.win.isVisible() && !this.win.isMinimized() && area.width > 0;
    const offside = (r, side) => side === 'top' ? { ...r, y: area.y - r.height - 8 } : side === 'bottom' ? { ...r, y: area.y + area.height + 8 }
      : { ...r, x: side === 'left' ? area.x - r.width - 8 : area.x + area.width + 8 };
    const moves = [];
    if (!s) {
      // Leaving a split: the tab in front fills the window again.
      const keep = tab ? tab.view : null;
      const leaving = [];
      for (const v of [...this.attachedViews]) {
        if (v === keep) continue;
        const r = this.paneRects.get(v);
        if (motion && anim.leaving === v && r) { leaving.push(v); moves.push({ view: v, from: r, to: offside(r, anim.side) }); }
        else this.removePane(v);
      }
      if (keep) {
        const from = this.paneRects.get(keep);
        if (!this.attachedViews.has(keep)) this.addPane(keep);
        try { if (keep.setBorderRadius) keep.setBorderRadius(0); } catch { /* older Electron */ }
        if (motion && from && this.attachedViews.has(keep)) moves.push({ view: keep, from, to: area });
        else keep.setBounds(area);
      }
      this.shown = keep;
      this.attachedViews = new Set([...(keep ? [keep] : []), ...leaving]);
      this.paneRects.clear();
      if (keep) this.paneRects.set(keep, area);
      this.splitShown = false;
      const finish = () => { for (const v of leaving) this.removePane(v); this.detachFrame(); };
      if (moves.length) this.runTween(moves, finish); else finish();
      return;
    }
    const rects = this.splitRects(s, area);
    const frame = this.attachFrame();
    frame.setBounds(area);
    const dir = s.dir === 'column' ? 'column' : 'row';
    const panes = [['a', s.a, FIRST_EDGE[dir]], ['b', s.b, SECOND_EDGE[dir]]].map(([side, id, edge]) => ({ side, edge, tab: this.tabs.find(t => t.id === id) }));
    const want = panes.filter(p => p.tab).map(p => p.tab.view);
    for (const v of [...this.attachedViews]) if (!want.includes(v)) this.removePane(v);
    for (const p of panes) {
      if (!p.tab) continue;
      const v = p.tab.view, to = rects[p.side];
      let from = null;
      if (!this.attachedViews.has(v)) {
        this.addPane(v);
        this.attachedViews.add(v);
        if (motion && anim.entering === p.tab.id) from = offside(to, p.edge);
      } else if (motion) from = this.paneRects.get(v) || null;
      try { if (v.setBorderRadius) v.setBorderRadius(SPLIT.radius); } catch { /* older Electron */ }
      if (from && (from.x !== to.x || from.width !== to.width || from.y !== to.y || from.height !== to.height)) moves.push({ view: v, from, to });
      else v.setBounds(to);
      this.paneRects.set(v, to);
      if (contentsAlive(p.tab.wc)) p.tab.wc.invalidate();
    }
    this.shown = tab.view;
    this.splitShown = true;
    if (moves.length) this.runTween(moves); else this.sendFrame();
  }

  layout() {
    if (!alive(this)) return;
    if (this.slide) this.finishSlide();
    if (this.tween) this.tween.finish();
    const { width, height } = this.win.getContentBounds();
    const strip = this.showsStrip() ? STRIP_HEIGHT : 0;
    this.strip.setBounds({ x: 0, y: 0, width, height: strip });
    const tab = this.activeTab();
    const view = tab ? tab.view : null;
    const area = { x: 0, y: strip, width, height: Math.max(0, height - strip) };
    const split = tab ? this.shownSplit() : null;
    if (split || this.splitShown) {
      this.slideNext = null;
      this.layoutSplit(split, tab, area);
      this.layoutOverlays(area, width, height, strip);
      return;
    }
    this.splitAnim = null;
    const wanted = this.slideNext; this.slideNext = null;
    let sliding = false;
    if (this.shown !== view) {
      const old = this.shown;
      if (old && view && wanted && wanted.from === old && wanted.to === view && area.width > 0) {
        // The next page goes under the one in front, already where it ends up, then the slide starts.
        const children = this.win.contentView.children || [];
        const at = children.indexOf(old);
        if (at >= 0) this.win.contentView.addChildView(view, at); else this.win.contentView.addChildView(view);
        view.setBounds({ ...area, x: area.x + Math.round(wanted.dir * area.width * SLIDE_PARALLAX) });
        this.startSlide(old, view, wanted.dir, area, tab);
        sliding = true;
      } else {
        if (old) { try { this.win.contentView.removeChildView(old); } catch { /* already gone */ } }
        if (view) this.win.contentView.addChildView(view);
      }
      this.shown = view;
      this.shotOnTop = false;
      this.overviewOnTop = false;
      if (tab && contentsAlive(tab.wc)) tab.wc.invalidate();
    }
    if (view && !sliding) view.setBounds(area);
    this.attachedViews = new Set(view ? [view] : []);
    this.paneRects.clear();
    if (view) this.paneRects.set(view, area);
    this.layoutOverlays(area, width, height, strip);
  }
  layoutOverlays(area, width, height, strip) {
    // The screenshot layer sits above the tab: over all of it while an area is chosen, as a small
    // preview at the top middle afterwards.
    if (this.shotView && this.shotMode) {
      if (!this.shotOnTop) {
        try { this.win.contentView.removeChildView(this.shotView); } catch { /* not attached */ }
        this.win.contentView.addChildView(this.shotView);
        this.shotOnTop = true;
      }
      const tabRect = this.splitShown ? (this.paneRects.get(this.shown) || area) : area;
      this.shotView.setBounds(this.shotMode === 'select' ? tabRect : {
        x: Math.max(0, Math.round((width - THUMB.width) / 2)), y: strip + 6,
        width: Math.min(THUMB.width, width), height: Math.min(THUMB.height, area.height)
      });
    }
    // The tab overview covers the whole window, tab bar included, above everything.
    if (this.overviewView && this.overviewOpen) {
      if (!this.overviewOnTop) {
        try { this.win.contentView.removeChildView(this.overviewView); } catch { /* not attached */ }
        this.win.contentView.addChildView(this.overviewView);
        this.overviewOnTop = true;
      }
      this.overviewView.setBounds({ x: 0, y: 0, width, height });
    }
  }
  // The page in front (old) moves out towards -dir, the next one (view) comes from a quarter of the way
  // over towards dir; the next one is under the old one, so the gap between them never shows.
  startSlide(old, view, dir, area, tab) {
    const slide = { old, view, dir, area, timer: null, wait: null };
    this.slide = slide;
    let started = false;
    const begin = () => {
      if (started || this.slide !== slide) return;
      started = true;
      clearTimeout(slide.wait);
      const t0 = Date.now();
      const W = area.width;
      const step = () => {
        if (this.slide !== slide) return;
        const p = Math.min(1, (Date.now() - t0) / SLIDE_MS);
        const e = 1 - Math.pow(1 - p, 3);
        try {
          old.setBounds({ ...area, x: area.x - Math.round(dir * W * e) });
          view.setBounds({ ...area, x: area.x + Math.round(dir * W * SLIDE_PARALLAX * (1 - e)) });
        } catch { /* view gone */ }
        if (p >= 1) this.finishSlide(); else slide.timer = setTimeout(step, 8);
      };
      step();
    };
    // Wait until the next page has drawn a frame where it is (at most 70 ms), so it is never blank.
    slide.wait = setTimeout(begin, 70);
    if (tab && contentsAlive(tab.wc)) {
      tab.wc.executeJavaScriptInIsolatedWorld(1001, [{ code: NEXT_FRAME }]).then(begin, begin);
    } else begin();
  }
  finishSlide() {
    const slide = this.slide;
    if (!slide) return;
    this.slide = null;
    clearTimeout(slide.timer); clearTimeout(slide.wait);
    if (alive(this)) {
      try { this.win.contentView.removeChildView(slide.old); } catch { /* already gone */ }
      if (this.shown === slide.view) { try { slide.view.setBounds(slide.area); } catch { /* view gone */ } }
    }
    try { slide.old.setBounds(slide.area); } catch { /* view gone */ }
  }

  tabArea() {
    const { width, height } = this.win.getContentBounds();
    const strip = this.showsStrip() ? STRIP_HEIGHT : 0;
    const pane = this.splitShown && this.paneRects.get(this.shown);
    if (pane) return { width: pane.width, height: pane.height };
    return { width, height: Math.max(0, height - strip) };
  }
  // The person clicked into the other page of the split: it becomes the tab in front, without moving.
  focusPane(id) {
    const tab = this.tabs.find(t => t.id === id);
    if (!tab || this.active === id) return;
    const from = this.activeTab();
    if (from) from.lastShown = Date.now();
    tab.lastShown = Date.now();
    this.active = id;
    applyZoom(tab);
    this.updateTitle();
    this.sendState();
    this.sendFrame();
  }
  startSplitDrag() {
    // The frame keeps the pointer while the button is down (the system sends the drag to the view that
    // was pressed), so the pages resize under the pointer as it moves.
    if (!this.shownSplit() || !this.frameView) return;
    this.frameDrag = true;
    this.sendFrame();
  }
  moveSplitDrag(x) {
    const s = this.shownSplit();
    if (!s || !this.frameDrag || !Number.isFinite(x)) return;
    s.ratio = this.ratioAt(x, this.contentArea(), s.dir);
    this.layout();
  }
  endSplitDrag() {
    if (!this.frameDrag) return;
    this.frameDrag = false;
    this.sendFrame();
    const tab = this.activeTab();
    if (tab && contentsAlive(tab.wc)) tab.wc.focus();
  }
  resetSplit() {
    const s = this.shownSplit();
    if (!s || Math.abs(s.ratio - 0.5) < 0.001) return;
    s.ratio = 0.5;
    this.splitAnim = {};
    this.layout();
  }

  /* ---------- tab overview ---------- */

  ensureOverview() {
    if (this.overviewView && !this.overviewView.webContents.isDestroyed()) return this.overviewView;
    const view = new WebContentsView({ webPreferences: {
      preload: OVERVIEW_PRELOAD, partition: hooks.stripPartition, contextIsolation: true, nodeIntegration: false,
      sandbox: true, webSecurity: true, spellcheck: false, backgroundThrottling: false } });
    view.setBackgroundColor(nativeTheme.shouldUseDarkColors ? '#1c1f24' : '#e9ecf1');
    view.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
    view.webContents.on('will-navigate', event => event.preventDefault());
    view.webContents.loadURL(hooks.overviewURL).catch(() => {});
    this.overviewView = view;
    return view;
  }
  async showOverview() {
    if (!alive(this) || this.kind === 'call' || !this.tabs.length) return;
    if (this.overviewOpen) { this.hideOverview(); return; }
    if (this.shotMode === 'select') this.hideShot();
    await Promise.all([captureThumb(this.activeTab()), this.active !== null ? captureThumb(this.partnerOf(this.active)) : null]);
    if (!alive(this)) return;
    const view = this.ensureOverview();
    view.setBackgroundColor(nativeTheme.shouldUseDarkColors ? '#1c1f24' : '#e9ecf1');
    this.overviewOpen = true;
    this.overviewOnTop = false;
    this.layout();
    this.sendOverview();
    view.webContents.focus();
  }
  hideOverview() {
    if (!this.overviewOpen) return;
    this.overviewOpen = false;
    this.overviewOnTop = false;
    if (this.overviewView) {
      try { this.win.contentView.removeChildView(this.overviewView); } catch { /* not attached */ }
      if (!this.overviewView.webContents.isDestroyed()) this.overviewView.webContents.send('overview:state', { open: false, tabs: [] });
    }
    const tab = this.activeTab();
    if (tab && contentsAlive(tab.wc) && this.win.isFocused()) tab.wc.focus();
  }
  sendOverview() {
    if (!this.overviewOpen || !this.overviewView || this.overviewView.webContents.isDestroyed()) return;
    const area = this.tabArea();
    this.overviewView.webContents.send('overview:state', {
      open: true, dark: nativeTheme.shouldUseDarkColors, platform: hooks.platform,
      ratio: area.width > 0 && area.height > 0 ? `${area.width} / ${area.height}` : null,
      tabs: this.tabs.map(t => ({ id: t.id, title: t.title, url: t.url || '', favicon: t.favicon, pinned: t.pinned, asleep: t.asleep,
        active: t.id === this.active, split: splitInfo(this, t.id), thumb: t.thumb ? `data:image/jpeg;base64,${t.thumb.toString('base64')}` : null }))
    });
  }

  /* ---------- screenshots ---------- */

  ensureShotView() {
    if (this.shotView && !this.shotView.webContents.isDestroyed()) return this.shotView;
    const view = new WebContentsView({ webPreferences: {
      preload: SHOT_PRELOAD, partition: hooks.stripPartition, contextIsolation: true, nodeIntegration: false,
      sandbox: true, webSecurity: true, spellcheck: false, backgroundThrottling: false } });
    view.setBackgroundColor('#00000000');
    view.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
    view.webContents.on('will-navigate', event => event.preventDefault());
    this.shotLoaded = new Promise(resolve => view.webContents.once('did-finish-load', resolve));
    view.webContents.loadURL(hooks.shotURL).catch(() => {});
    this.shotView = view;
    return view;
  }
  showShot(mode, message) {
    const view = this.ensureShotView();
    this.shotMode = mode;
    this.shotOnTop = false;
    this.layout();
    this.shotLoaded.then(() => { if (!view.webContents.isDestroyed() && this.shotMode === mode) view.webContents.send('shot:mode', message); });
    if (mode === 'select') view.webContents.focus();
  }
  hideShot() {
    if (!this.shotView) return;
    if (this.shotMode === 'thumb') this.settleShot();
    this.shotMode = null;
    this.shotOnTop = false;
    try { this.win.contentView.removeChildView(this.shotView); } catch { /* not attached */ }
    const tab = this.activeTab();
    if (tab && contentsAlive(tab.wc) && this.win.isFocused()) tab.wc.focus();
  }
  // A screenshot nobody dragged into a conversation is saved to Downloads, as the owner asked.
  settleShot() {
    const shot = this.shot;
    this.shot = null;
    if (shot && !shot.dragged && !shot.saved && !shot.discarded) { try { saveShot(shot); } catch { /* nothing to save to */ } }
  }
  async startScreenshot(tab, mode) {
    if (!alive(this) || !tab || !contentsAlive(tab.wc)) return;
    this.hideShot(); // a preview still on screen is saved first
    if (this.active !== tab.id) { this.activate(tab.id); await wait(260); }
    if (!alive(this) || this.active !== tab.id) return;
    if (tab.asleep) await wakeTab(tab);
    if (mode === 'area') { this.shotTab = tab.id; this.showShot('select', { mode: 'select' }); return; }
    await this.capture(tab, null);
  }
  async capture(tab, rect) {
    this.hideShot();
    if (!tab || !contentsAlive(tab.wc)) return;
    let image;
    try { image = await (rect ? tab.wc.capturePage(rect) : tab.wc.capturePage()); } catch { image = null; }
    if (!image || image.isEmpty()) { hooks.tell(this, 'Foorsa couldn’t take this screenshot. Try again.'); return; }
    const png = image.toPNG();
    const name = shotName();
    const dir = path.join(app.getPath('temp'), 'Foorsa Screenshots');
    fs.mkdirSync(dir, { recursive: true });
    const file = uniquePath(dir, name);
    fs.writeFileSync(file, png);
    this.shot = { png, file, name: path.basename(file), dragged: false, saved: null, discarded: false };
    const size = image.getSize();
    const preview = size.width > size.height ? image.resize({ width: Math.min(size.width, 480), quality: 'best' }) : image.resize({ height: Math.min(size.height, 300), quality: 'best' });
    this.showShot('thumb', { mode: 'thumb', image: preview.toDataURL(), name: this.shot.name, seconds: hooks.shotSeconds || SHOT_SECONDS });
  }

  // Adds a tab for an address, or adopts a page the browser engine has already created (window.open).
  addTab({ url = null, webContents = null, activate = true, pinned = false, index = null, webPreferences } = {}) {
    const view = new WebContentsView(webContents ? { webContents } : { webPreferences });
    view.setBackgroundColor('#ffffff'); // what shows under a page while it fades in
    const wc = view.webContents;
    const tab = { id: nextTabId++, view, wc, pinned, title: pinned ? 'Foorsa' : 'New tab', favicon: null, loading: true, url: url || '',
      zoom: 1, muted: false, audible: false, asleep: false, back: false, forward: false, lastShown: Date.now() };
    this.insert(tab, index);
    attachTabEvents(tab);
    hooks.adoptContents(wc, this, tab);
    if (activate || !this.active) this.activate(tab.id); else { this.layout(); this.sendState(); }
    if (url) wc.loadURL(url).catch(() => {});
    return tab;
  }

  insert(tab, index) {
    let at = index === null || index === undefined ? this.tabs.length : Math.max(this.pinnedCount(), Math.min(index, this.tabs.length));
    const left = this.tabs[at - 1], right = this.tabs[at];
    if (left && right && this.splitOf(left.id) && this.splitOf(left.id) === this.splitOf(right.id)) at += 1;
    this.tabs.splice(tab.pinned ? 0 : at, 0, tab);
    byContents.set(tab.wc.id, { tw: this, tab });
  }
  pinnedCount() { return this.tabs.filter(tab => tab.pinned).length; }

  activate(id) {
    const tab = this.tabs.find(t => t.id === id);
    if (!tab) return;
    if (this.slide) this.finishSlide();
    const switching = this.active !== null && this.active !== id && this.shown !== tab.view;
    if (switching && this.shotMode === 'select') this.hideShot();
    const from = this.tabs.find(t => t.id === this.active);
    if (from) from.lastShown = Date.now();
    // A picture of the page being left, for the tab overview (it is still on screen at this moment).
    if (switching && from && this.shown === from.view) captureThumb(from);
    const leavingPartner = from ? this.partnerOf(from.id) : null;
    if (switching && leavingPartner && leavingPartner.id !== id && this.isVisibleTab(leavingPartner.id)) captureThumb(leavingPartner);
    tab.lastShown = Date.now();
    this.active = id;
    if (tab.asleep) wakeTab(tab);
    applyZoom(tab);
    const partner = this.partnerOf(id);
    if (partner && !this.htmlFullScreen) { partner.lastShown = Date.now(); if (partner.asleep) wakeTab(partner); applyZoom(partner); }
    if (switching && from && this.shown === from.view && !this.splitOf(id) && !this.splitOf(from.id) && this.showsStrip() && this.win.isVisible() &&
        !this.win.isMinimized() && contentsAlive(tab.wc) && !reducedMotion()) {
      const dir = this.tabs.indexOf(tab) > this.tabs.indexOf(from) ? 1 : -1;
      this.slideNext = { from: from.view, to: tab.view, dir };
    }
    this.layout();
    if (contentsAlive(tab.wc) && this.win.isFocused()) tab.wc.focus();
    this.updateTitle();
    this.sendState();
  }

  step(delta) {
    if (this.tabs.length < 2) return;
    const i = this.tabs.findIndex(t => t.id === this.active);
    this.activate(this.tabs[(i + delta + this.tabs.length) % this.tabs.length].id);
  }
  activateIndex(n) { // 1-8 pick that tab, 9 the last one, as in browsers
    if (!this.tabs.length) return;
    const tab = n === 9 ? this.tabs[this.tabs.length - 1] : this.tabs[n - 1];
    if (tab) this.activate(tab.id);
  }

  // Takes a tab out of this window without destroying its page.
  detach(tab) {
    const i = this.tabs.indexOf(tab);
    if (i < 0) return;
    if (this.slide) this.finishSlide();
    // A tab leaving its split leaves the other one alone; if it was the one in front, the other takes its place.
    const s = this.splitOf(tab.id);
    let heir = null;
    if (s) {
      heir = this.partnerOf(tab.id);
      if (this.isVisibleTab(tab.id)) this.splitAnim = {};
      this.splits = this.splits.filter(x => x !== s);
    }
    this.tabs.splice(i, 1);
    byContents.delete(tab.wc.id);
    if (this.attachedViews.has(tab.view) || this.shown === tab.view) {
      if (alive(this)) this.removePane(tab.view);
      if (this.shown === tab.view) this.shown = null;
    }
    if (this.htmlFullScreen === tab) this.htmlFullScreen = null;
    if (this.active === tab.id) {
      const next = heir || this.tabs[Math.min(i, this.tabs.length - 1)] || this.tabs[i - 1];
      this.active = next ? next.id : null;
    }
    if (!this.tabs.length) { if (alive(this)) this.win.close(); return; }
    this.activate(this.active);
  }
  attach(tab, { activate = true, index = null } = {}) {
    this.insert(tab, index);
    if (activate) this.activate(tab.id); else { this.layout(); this.sendState(); }
  }

  closeTab(id) {
    const tab = this.tabs.find(t => t.id === id);
    if (!tab || tab.pinned) return false;
    this.detach(tab);
    destroyTab(tab);
    return true;
  }

  move(id, index) {
    const tab = this.tabs.find(t => t.id === id);
    if (!tab || tab.pinned) return;
    const partner = this.partnerOf(id);
    if (partner && partner.pinned) { this.sendState(); return; } // stays next to the Foorsa tab
    const group = partner ? this.tabs.filter(t => t === tab || t === partner) : [tab]; // in bar order
    const before = this.tabs.slice(0, this.tabs.indexOf(tab)).filter(t => !group.includes(t)).length;
    for (const t of group) this.tabs.splice(this.tabs.indexOf(t), 1);
    // index counts the other tabs before the drop point (the dragged one left out).
    let at = Math.max(this.pinnedCount(), Math.min(index, this.tabs.length));
    // Never between the two tabs of another split.
    const left = this.tabs[at - 1], right = this.tabs[at];
    if (left && right && this.splitOf(left.id) && this.splitOf(left.id) === this.splitOf(right.id)) at += at > before ? 1 : -1;
    this.tabs.splice(Math.max(this.pinnedCount(), at), 0, ...group);
    this.sendState();
  }

  updateTitle() {
    const tab = this.activeTab();
    if (!alive(this) || !tab) return;
    if (this.kind === 'call') { this.win.setTitle('Foorsa — Call'); return; }
    const title = (tab.title || '').trim();
    this.win.setTitle(!title || /^foorsa$/i.test(title) ? 'Foorsa' : `${title} — Foorsa`);
  }

  // Moving the window from the empty part of the tab bar, for systems that do not honour the bar's
  // drag region inside a tab bar view. Follows the pointer until the button is released.
  startWindowDrag() {
    this.endWindowDrag();
    if (!alive(this) || this.win.isFullScreen() || this.win.isMaximized()) return;
    const from = screen.getCursorScreenPoint();
    const [x, y] = this.win.getPosition();
    const started = Date.now();
    this.dragTimer = setInterval(() => {
      if (!alive(this) || Date.now() - started > 60000) { this.endWindowDrag(); return; }
      const now = screen.getCursorScreenPoint();
      this.win.setPosition(x + now.x - from.x, y + now.y - from.y);
    }, 16);
  }
  endWindowDrag() { if (this.dragTimer) { clearInterval(this.dragTimer); this.dragTimer = null; } }
  zoom() {
    if (!alive(this)) return;
    if (this.win.isMaximized()) this.win.unmaximize(); else this.win.maximize();
  }

  sendState() {
    if (!alive(this) || this.strip.webContents.isDestroyed()) return;
    this.arrangePairs(); // the two tabs of a split are always side by side in the bar, nothing between them
    this.strip.webContents.send('tabs:state', {
      active: this.active,
      dark: nativeTheme.shouldUseDarkColors,
      platform: hooks.platform,
      fullscreen: this.win.isFullScreen(),
      tabs: this.tabs.map(t => ({ id: t.id, title: t.title, favicon: t.favicon, loading: t.loading, pinned: t.pinned,
        split: splitInfo(this, t.id), shown: this.isVisibleTab(t.id), zoom: t.zoom, muted: t.muted, audible: t.audible, asleep: t.asleep, back: t.back, forward: t.forward }))
    });
  }
}


// Electron 45's clipboard is asynchronous, and images go in as a ClipboardItem.
function copyText(text) { try { return Promise.resolve(clipboard.writeText(text)).catch(() => {}); } catch { return Promise.resolve(); } }
async function copyImage(png) {
  if (typeof clipboard.writeImage === 'function') { clipboard.writeImage(nativeImage.createFromBuffer(png)); return; }
  const { ClipboardItem } = require('electron');
  await clipboard.write([new ClipboardItem({ 'image/png': new Blob([new Uint8Array(png)], { type: 'image/png' }) })]);
}
function wait(ms) { return new Promise(resolve => setTimeout(resolve, ms)); }
// A small picture of a tab's page for the tab overview, kept as JPEG on the tab.
function captureThumb(tab) {
  if (!tab || !contentsAlive(tab.wc) || tab.asleep) return Promise.resolve();
  return Promise.race([tab.wc.capturePage().then(image => {
    if (image.isEmpty()) return;
    const { width } = image.getSize();
    tab.thumb = image.resize({ width: Math.min(720, width), quality: 'good' }).toJPEG(74);
  }), wait(600)]).catch(() => {});
}
/* ---------- split view ---------- */
function splitInfo(tw, id) {
  const s = tw.splitOf(id);
  if (!s) return null;
  return { with: s.a === id ? s.b : s.a, side: s.a === id ? 'left' : 'right', dir: s.dir === 'column' ? 'column' : 'row' };
}
// Puts `id` beside `target` in one split, on `side` ('left' or 'right'), and shows it with `id` in front.
// A tab already in another split leaves it (its old partner stays a tab of its own). Splitting the two
// tabs of one split again only changes their sides.
function makeSplit(tw, id, target, side = 'right') {
  if (!alive(tw) || id === target || tw.kind === 'call') return false;
  const tab = tw.tabs.find(t => t.id === id), other = tw.tabs.find(t => t.id === target);
  if (!tab || !other) return false;
  const same = tw.splitOf(id) && tw.splitOf(id) === tw.splitOf(target);
  const targetShown = tw.isVisibleTab(target), idShown = tw.isVisibleTab(id);
  const old = tw.splitOf(id) || tw.splitOf(target);
  const ratio = same && old ? old.ratio : 0.5;
  tw.splits = tw.splits.filter(s => s.a !== id && s.b !== id && s.a !== target && s.b !== target);
  const dir = side === 'top' || side === 'bottom' ? 'column' : 'row';
  const first = side === 'left' || side === 'top';
  const split = first ? { a: id, b: target, ratio, dir } : { a: target, b: id, ratio, dir };
  tw.splits.push(split);
  tw.arrangePair(split);
  if (tw.htmlFullScreen) {
    const full = tw.htmlFullScreen; tw.htmlFullScreen = null;
    if (contentsAlive(full.wc)) full.wc.executeJavaScript('document.fullscreenElement && document.exitFullscreen()', true).catch(() => {});
  }
  // The page already on screen makes room; the other slides in on its side.
  tw.splitAnim = same && old && old.dir === dir ? {} : (same ? {} : { entering: idShown && !targetShown ? target : id });
  if (tw.active === id) { tw.layout(); tw.sendState(); tw.updateTitle(); applyZoom(other); if (other.asleep) wakeTab(other); }
  else tw.activate(id);
  return true;
}
// Ends a split. The page in front stays and grows back to the whole window; the other slides away on
// its side and becomes an ordinary tab again (next to it in the tab bar).
function separate(tw, id) {
  if (!alive(tw)) return false;
  const s = tw.splitOf(id);
  if (!s) return false;
  const shown = tw.shownSplit() === s;
  const goneId = shown ? (s.a === tw.active ? s.b : s.a) : null;
  const gone = goneId !== null ? tw.tabs.find(t => t.id === goneId) : null;
  tw.splits = tw.splits.filter(x => x !== s);
  if (shown) {
    if (gone) captureThumb(gone);
    const dir = s.dir === 'column' ? 'column' : 'row';
    tw.splitAnim = { leaving: gone ? gone.view : null, side: goneId === s.a ? FIRST_EDGE[dir] : SECOND_EDGE[dir] };
    tw.layout();
  }
  tw.sendState();
  return true;
}
function swapSplit(tw, id) {
  const s = alive(tw) && tw.splitOf(id);
  if (!s) return false;
  [s.a, s.b] = [s.b, s.a];
  s.ratio = 1 - s.ratio;
  tw.arrangePair(s);
  if (tw.shownSplit() === s) { tw.splitAnim = {}; tw.layout(); }
  tw.sendState();
  return true;
}
// Side by side <-> top and bottom, the pages gliding into their new places.
function turnSplit(tw, id, dir) {
  const s = alive(tw) && tw.splitOf(id);
  if (!s) return false;
  const want = dir || (s.dir === 'column' ? 'row' : 'column');
  if ((s.dir || 'row') === want) return false;
  s.dir = want;
  s.ratio = 0.5;
  if (tw.shownSplit() === s) { tw.splitAnim = {}; tw.layout(); }
  tw.sendState();
  if (tw.overviewOpen) tw.sendOverview();
  return true;
}
function splitItems(tw, tab, after) {
  const s = tw.splitOf(tab.id);
  const done = () => { if (after) after(); };
  if (s) {
    const column = s.dir === 'column';
    return [
      { label: 'Separate Tabs', click: () => { separate(tw, tab.id); done(); } },
      { label: column ? 'Swap Top and Bottom' : 'Swap Sides', click: () => { swapSplit(tw, tab.id); done(); } },
      { label: column ? 'Arrange Side by Side' : 'Arrange Top and Bottom', click: () => { turnSplit(tw, tab.id); done(); } }
    ];
  }
  const others = tw.tabs.filter(t => t !== tab);
  const list = side => others.length ? others.map(t => ({
    label: (t.title || 'New tab').slice(0, 60) + (tw.splitOf(t.id) ? '  (in a split)' : ''),
    click: () => { makeSplit(tw, tab.id, t.id, side); done(); }
  })) : [{ label: 'No other tab', enabled: false }];
  return [
    { label: 'Split Side by Side With', enabled: others.length > 0, submenu: list('right') },
    { label: 'Split Top and Bottom With', enabled: others.length > 0, submenu: list('bottom') }
  ];
}
function showSplitMenu(tw) {
  const tab = tw.activeTab();
  if (!tab || !tw.splitOf(tab.id)) return;
  Menu.buildFromTemplate([
    ...splitItems(tw, tab),
    { label: 'Make Both Equal', click: () => tw.resetSplit() }
  ]).popup({ window: tw.win });
}

function ownerOf(tab) { const found = byContents.get(tab.wc.id); return found ? found.tw : null; }
function refreshTab(tab) { const tw = ownerOf(tab); if (alive(tw)) tw.sendState(); }

/* ---------- zoom ---------- */
// Chromium keeps one zoom for every page of a website, and every tab here is home.foorsa.ma. So each tab
// keeps its own zoom, and it is put back on the page whenever that tab is the one on screen.
function nearestZoom(factor) {
  return ZOOM_STEPS.reduce((best, z) => Math.abs(z - factor) < Math.abs(best - factor) ? z : best, 1);
}
function applyZoom(tab) {
  if (!tab || !contentsAlive(tab.wc) || tab.asleep) return;
  if (Math.abs(tab.wc.getZoomFactor() - tab.zoom) > 0.001) tab.wc.setZoomFactor(tab.zoom);
}
function zoomTo(tab, factor) {
  if (!tab || !Number.isFinite(factor)) return;
  tab.zoom = nearestZoom(factor);
  const tw = ownerOf(tab);
  if (alive(tw) && tw.isVisibleTab(tab.id)) applyZoom(tab);
  refreshTab(tab);
}
function stepZoom(tab, direction) {
  if (!tab) return;
  if (direction === 0) { zoomTo(tab, 1); return; }
  const at = ZOOM_STEPS.indexOf(nearestZoom(tab.zoom));
  zoomTo(tab, ZOOM_STEPS[Math.max(0, Math.min(ZOOM_STEPS.length - 1, at + Math.sign(direction)))]);
}

/* ---------- sound ---------- */
function setMuted(tab, muted) {
  tab.muted = !!muted;
  if (contentsAlive(tab.wc) && !tab.asleep) tab.wc.setAudioMuted(tab.muted);
  refreshTab(tab);
}

/* ---------- sleep ---------- */
// A sleeping tab is frozen by the browser engine: its scripts, timers and network work stop until it
// is woken (by clicking it, or Wake Tab). It keeps its page as it was, so nothing reloads.
async function sleepTab(tw, tab, quiet = false) {
  if (!tab || tab.asleep || tab.sleeping || !contentsAlive(tab.wc) || tw.tabs.length < 2) return false;
  if (tw.shownSplit() && tw.isVisibleTab(tab.id)) { if (!quiet) hooks.tell(tw, 'A tab on screen in split view can’t sleep.'); return false; }
  if (tw.active === tab.id) {
    const i = tw.tabs.indexOf(tab);
    const next = tw.tabs[i + 1] || tw.tabs[i - 1];
    if (!next) return false;
    tw.activate(next.id);
  }
  tab.sleeping = true;
  const dbg = tab.wc.debugger;
  try {
    if (!dbg.isAttached()) dbg.attach('1.3');
    await dbg.sendCommand('Page.setWebLifecycleState', { state: 'frozen' });
  } catch {
    tab.sleeping = false;
    try { if (dbg.isAttached()) dbg.detach(); } catch { /* already detached */ }
    if (!quiet) hooks.tell(tw, 'This tab can’t sleep right now.');
    return false;
  }
  tab.sleeping = false;
  tab.asleep = true;
  try { tab.wc.setAudioMuted(true); } catch { /* closing */ }
  const owner = ownerOf(tab);
  if (alive(owner) && owner.isVisibleTab(tab.id)) { await wakeTab(tab); return false; } // clicked meanwhile
  refreshTab(tab);
  return true;
}
async function wakeTab(tab) {
  if (!tab || !tab.asleep) return;
  tab.asleep = false;
  if (contentsAlive(tab.wc)) {
    const dbg = tab.wc.debugger;
    try { if (dbg.isAttached()) await dbg.sendCommand('Page.setWebLifecycleState', { state: 'active' }); } catch { /* page gone */ }
    try { if (dbg.isAttached()) dbg.detach(); } catch { /* already detached */ }
    try { tab.wc.setAudioMuted(tab.muted); } catch { /* closing */ }
    const tw = ownerOf(tab);
    if (alive(tw) && tw.isVisibleTab(tab.id)) applyZoom(tab);
  }
  refreshTab(tab);
}
function wake(wc) { const found = find(wc); if (found) return wakeTab(found.tab); return Promise.resolve(); }

/* ---------- back, forward, reload ---------- */
function updateNav(tab) {
  if (!contentsAlive(tab.wc)) return;
  const history = tab.wc.navigationHistory;
  tab.back = !!(history && history.canGoBack());
  tab.forward = !!(history && history.canGoForward());
}
async function navigate(tw, tab, what) {
  if (!contentsAlive(tab.wc)) return;
  if (tab.asleep) await wakeTab(tab);
  if (tw.active !== tab.id) tw.activate(tab.id);
  const history = tab.wc.navigationHistory;
  if (what === 'back' && history.canGoBack()) history.goBack();
  else if (what === 'forward' && history.canGoForward()) history.goForward();
  else if (what === 'reload') hooks.reloadContents(tab.wc);
}

/* ---------- screenshots ---------- */
function shotName() {
  const d = new Date();
  const p = n => String(n).padStart(2, '0');
  return `Foorsa screenshot ${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())} at ${p(d.getHours())}.${p(d.getMinutes())}.${p(d.getSeconds())}.png`;
}
function uniquePath(dir, name) {
  const ext = path.extname(name);
  const base = name.slice(0, -ext.length);
  let file = path.join(dir, name);
  for (let n = 2; fs.existsSync(file) && n < 1000; n++) file = path.join(dir, `${base} (${n})${ext}`);
  return file;
}
function saveShot(shot) {
  if (shot.saved) return shot.saved;
  const dir = hooks.downloadsDir();
  fs.mkdirSync(dir, { recursive: true });
  const file = uniquePath(dir, shot.name);
  fs.writeFileSync(file, shot.png);
  shot.saved = file;
  return file;
}
// Screenshots waiting to be dropped live in a temporary folder; ones older than a day are removed.
function tidyShotFolder() {
  const dir = path.join(app.getPath('temp'), 'Foorsa Screenshots');
  let names = [];
  try { names = fs.readdirSync(dir); } catch { return; }
  const old = Date.now() - 24 * 3600 * 1000;
  for (const name of names) {
    try { const file = path.join(dir, name); if (fs.statSync(file).mtimeMs < old) fs.unlinkSync(file); } catch { /* in use */ }
  }
}

function destroyTab(tab) {
  byContents.delete(tab.wc.id);
  if (contentsAlive(tab.wc)) tab.wc.close();
}

function attachTabEvents(tab) {
  const { wc } = tab;
  const owner = () => (byContents.get(wc.id) || {}).tw;
  const refresh = () => { const tw = owner(); if (alive(tw)) { tw.sendState(); if (tw.active === tab.id) tw.updateTitle(); } };
  wc.on('page-title-updated', (_e, title) => { tab.title = String(title || '').slice(0, 200); refresh(); });
  // The tab bar cannot load from home.foorsa.ma itself, so main.js fetches the icon and hands it over as data.
  wc.on('page-favicon-updated', (_e, icons) => {
    const url = (icons || []).find(hooks.trustedFavicon);
    if (!url) { tab.favicon = null; refresh(); return; }
    hooks.faviconData(url).then(data => { if (data) { tab.favicon = data; refresh(); } }).catch(() => {});
  });
  wc.on('did-start-loading', () => { tab.loading = true; refresh(); });
  wc.on('did-stop-loading', () => {
    tab.loading = false;
    if (!tab.title || tab.title === 'New tab') tab.title = wc.getTitle() || tab.title;
    refresh();
  });
  wc.on('did-navigate', (_e, url) => { tab.url = url; updateNav(tab); const tw = owner(); if (alive(tw) && tw.active === tab.id) applyZoom(tab); refresh(); });
  wc.on('did-navigate-in-page', (_e, url, isMainFrame) => { if (isMainFrame) { tab.url = url; updateNav(tab); refresh(); } });
  wc.on('audio-state-changed', event => { tab.audible = !!event.audible; refresh(); });
  // Clicking into the other page of a split makes it the tab in front.
  wc.on('focus', () => { const tw = owner(); if (alive(tw) && tw.active !== tab.id && tw.isVisibleTab(tab.id)) tw.focusPane(tab.id); });
  // Ctrl/Cmd + the mouse wheel, or a pinch on a trackpad, steps through the same zoom levels.
  let lastWheelZoom = 0;
  wc.on('zoom-changed', (_e, direction) => {
    const now = Date.now();
    if (now - lastWheelZoom < 140) return;
    lastWheelZoom = now;
    stepZoom(tab, direction === 'in' ? 1 : -1);
  });
  // Ctrl/Cmd and +, - or 0 zoom this tab, whatever key layout makes the + sign.
  wc.on('before-input-event', (event, input) => {
    if (input.type !== 'keyDown') return;
    const command = hooks.platform === 'darwin' ? input.meta && !input.control : input.control && !input.meta;
    if (!command || input.alt) return;
    const key = input.key;
    if (key === '+' || key === '=' || (key === 'Add')) { stepZoom(tab, 1); event.preventDefault(); }
    else if (key === '-' || key === '_' || key === 'Subtract') { stepZoom(tab, -1); event.preventDefault(); }
    else if (key === '0' && !input.shift) { stepZoom(tab, 0); event.preventDefault(); }
  });
  // A page that closes itself (window.close()) closes its tab.
  wc.on('destroyed', () => {
    const tw = owner();
    if (!tw) return;
    if (tab.pinned) { byContents.delete(wc.id); return; }
    tw.detach(tab);
  });
  // Page full screen (videos, documents): the tab fills the window and the tab bar steps aside.
  wc.on('enter-html-full-screen', () => { const tw = owner(); if (alive(tw)) { tw.htmlFullScreen = tab; tw.activate(tab.id); } });
  wc.on('leave-html-full-screen', () => { const tw = owner(); if (alive(tw)) { tw.htmlFullScreen = null; tw.layout(); } });
}

/* ---------- tab bar requests ---------- */

function stripOwner(event) {
  for (const tw of all) if (alive(tw) && event.sender === tw.strip.webContents) return tw;
  throw new Error('Untrusted request');
}
function tabIn(tw, id) {
  const tab = tw.tabs.find(t => t.id === id);
  if (!tab) throw new Error('Unknown tab');
  return tab;
}

// Tabs left in the background a long time sleep by themselves, so they stop using the processor and
// let the system reclaim their memory; clicking one wakes it where it was. Never the Foorsa tab (it
// carries the chat, MFC and the phone), a tab playing sound, a call window or a page still loading.
const AUTO_SLEEP_MS = (!app.isPackaged && Number(process.env.FOORSA_TEST_AUTOSLEEP_MS)) || 30 * 60 * 1000;
function autoSleep() {
  const now = Date.now();
  for (const tw of windows()) {
    if (tw.kind === 'call') continue;
    for (const tab of tw.tabs) {
      if (tab.pinned || tw.isVisibleTab(tab.id) || tab.asleep || tab.sleeping || tab.audible) continue;
      if (!contentsAlive(tab.wc) || tab.wc.isLoading() || now - (tab.lastShown || now) < AUTO_SLEEP_MS) continue;
      sleepTab(tw, tab, true).catch(() => {});
    }
  }
}
function setup(h) {
  hooks = h;
  const sleeper = setInterval(autoSleep, (!app.isPackaged && Number(process.env.FOORSA_TEST_AUTOSLEEP_TICK)) || 5 * 60 * 1000);
  if (sleeper.unref) sleeper.unref();
  ipcMain.on('tabs:ready', event => { try { stripOwner(event).sendState(); } catch { /* not a tab bar */ } });
  ipcMain.on('tabs:activate', (event, id) => { try { const tw = stripOwner(event); tw.activate(tabIn(tw, id).id); } catch { /* ignore */ } });
  ipcMain.on('tabs:close', (event, id) => { try { const tw = stripOwner(event); tw.closeTab(tabIn(tw, id).id); } catch { /* ignore */ } });
  ipcMain.on('tabs:new', event => { try { hooks.newTab(stripOwner(event)); } catch { /* ignore */ } });
  ipcMain.on('tabs:move', (event, id, index) => {
    try { const tw = stripOwner(event); if (Number.isInteger(index)) tw.move(tabIn(tw, id).id, index); } catch { /* ignore */ }
  });
  ipcMain.on('tabs:detach', (event, id, x, y) => {
    try {
      const tw = stripOwner(event); const tab = tabIn(tw, id);
      const at = Number.isFinite(x) && Number.isFinite(y) ? { x: Math.round(x), y: Math.round(y) } : null;
      moveToNewWindow(tw, tab, at);
    } catch { /* ignore */ }
  });
  ipcMain.on('tabs:window-drag', (event, what) => {
    try {
      const tw = stripOwner(event);
      if (what === 'start') tw.startWindowDrag(); else if (what === 'zoom') tw.zoom(); else tw.endWindowDrag();
    } catch { /* ignore */ }
  });
  ipcMain.on('tabs:nav', (event, id, what) => {
    try { const tw = stripOwner(event); if (['back', 'forward', 'reload'].includes(what)) navigate(tw, tabIn(tw, id), what); } catch { /* ignore */ }
  });
  ipcMain.on('tabs:mute', (event, id) => { try { const tw = stripOwner(event); const tab = tabIn(tw, id); setMuted(tab, !tab.muted); } catch { /* ignore */ } });
  ipcMain.on('tabs:zoom', (event, id, factor) => { try { const tw = stripOwner(event); zoomTo(tabIn(tw, id), Number(factor)); } catch { /* ignore */ } });
  ipcMain.on('tabs:wake', (event, id) => { try { const tw = stripOwner(event); const tab = tabIn(tw, id); tw.activate(tab.id); } catch { /* ignore */ } });
  setupShotRequests();
  tidyShotFolder();
  const overviewOwner = event => { for (const tw of all) if (alive(tw) && tw.overviewView && event.sender === tw.overviewView.webContents) return tw; throw new Error('Untrusted request'); };
  ipcMain.on('overview:ready', event => { try { overviewOwner(event).sendOverview(); } catch { /* ignore */ } });
  ipcMain.on('overview:pick', (event, id) => { try { const tw = overviewOwner(event); const tab = tabIn(tw, id); tw.hideOverview(); tw.activate(tab.id); } catch { /* ignore */ } });
  ipcMain.on('overview:close-tab', (event, id) => {
    try { const tw = overviewOwner(event); if (tw.closeTab(tabIn(tw, id).id) && alive(tw)) tw.sendOverview(); } catch { /* ignore */ }
  });
  ipcMain.on('overview:new', event => { try { const tw = overviewOwner(event); tw.hideOverview(); hooks.newTab(tw); } catch { /* ignore */ } });
  ipcMain.on('overview:dismiss', event => { try { overviewOwner(event).hideOverview(); } catch { /* ignore */ } });
  // A card dropped on another: those two tabs side by side (side = where the dropped one goes).
  ipcMain.on('overview:split', (event, id, target, side) => {
    try {
      const tw = overviewOwner(event); const tab = tabIn(tw, id); const other = tabIn(tw, target);
      tw.hideOverview();
      makeSplit(tw, tab.id, other.id, ['left', 'right', 'top', 'bottom'].includes(side) ? side : 'right');
    } catch { /* ignore */ }
  });
  ipcMain.on('overview:menu', (event, id) => {
    try {
      const tw = overviewOwner(event); const tab = tabIn(tw, id);
      const refresh = () => { if (alive(tw)) tw.sendOverview(); };
      const items = tw.splitOf(tab.id)
        ? splitItems(tw, tab, refresh)
        : splitItems(tw, tab, () => { if (alive(tw)) tw.hideOverview(); });
      Menu.buildFromTemplate([
        { label: 'Show Tab', click: () => { tw.hideOverview(); tw.activate(tab.id); } },
        { type: 'separator' }, ...items, { type: 'separator' },
        { label: 'Close Tab', enabled: !tab.pinned, click: () => { if (tw.closeTab(tab.id) && alive(tw)) tw.sendOverview(); } }
      ]).popup({ window: tw.win });
    } catch { /* ignore */ }
  });
  // The frame around a split: dragging the divider, double-click, right-click.
  const frameOwner = event => { for (const tw of all) if (alive(tw) && tw.frameView && event.sender === tw.frameView.webContents) return tw; throw new Error('Untrusted request'); };
  ipcMain.on('split:ready', event => { try { frameOwner(event).sendFrame(); } catch { /* ignore */ } });
  ipcMain.on('split:drag', (event, what, x) => {
    try {
      const tw = frameOwner(event);
      if (what === 'start') tw.startSplitDrag(); else if (what === 'move') tw.moveSplitDrag(Number(x)); else tw.endSplitDrag();
    } catch { /* ignore */ }
  });
  ipcMain.on('split:reset', event => { try { frameOwner(event).resetSplit(); } catch { /* ignore */ } });
  ipcMain.on('split:menu', event => { try { showSplitMenu(frameOwner(event)); } catch { /* ignore */ } });
  ipcMain.on('split:focus', (event, side) => {
    try {
      const tw = frameOwner(event); const s = tw.shownSplit(); if (!s) return;
      const tab = tw.tabs.find(t => t.id === (side === 'a' ? s.a : s.b));
      if (tab) { tw.focusPane(tab.id); if (contentsAlive(tab.wc)) tab.wc.focus(); }
    } catch { /* ignore */ }
  });
  ipcMain.on('tabs:menu', (event, id) => {
    try { const tw = stripOwner(event); showTabMenu(tw, tabIn(tw, id)); } catch { /* ignore */ }
  });
  nativeTheme.on('updated', () => {
    for (const tw of all) {
      if (!alive(tw)) continue;
      tw.strip.setBackgroundColor(barColors().color);
      if (tw.frameView && !tw.frameView.webContents.isDestroyed() && !tw.frameDrag) { tw.frameView.setBackgroundColor(barColors().color); tw.sendFrame(); }
      if (process.platform === 'win32' && tw.kind !== 'call') { try { tw.win.setTitleBarOverlay({ ...barColors(), height: STRIP_HEIGHT }); } catch { /* older systems */ } }
      tw.sendState();
    }
  });
}


/* ---------- screenshot layer requests ---------- */

function shotOwner(event) {
  for (const tw of all) if (alive(tw) && tw.shotView && event.sender === tw.shotView.webContents) return tw;
  throw new Error('Untrusted request');
}
function setupShotRequests() {
  const on = (name, handler) => ipcMain.on(name, (event, ...args) => {
    let tw;
    try { tw = shotOwner(event); } catch { return; }
    try { handler(tw, event, ...args); } catch { /* ignore */ }
  });
  on('shot:area', (tw, _event, rect) => {
    if (tw.shotMode !== 'select') return;
    const tab = tw.tabs.find(t => t.id === tw.shotTab);
    const area = tw.tabArea();
    const n = v => Math.round(Number(v));
    let { x, y, width, height } = rect || {};
    [x, y, width, height] = [n(x), n(y), n(width), n(height)];
    if (![x, y, width, height].every(Number.isFinite) || width < 4 || height < 4) return;
    x = Math.max(0, Math.min(x, area.width - 1)); y = Math.max(0, Math.min(y, area.height - 1));
    width = Math.min(width, area.width - x); height = Math.min(height, area.height - y);
    tw.capture(tab, { x, y, width, height });
  });
  on('shot:whole', tw => {
    if (tw.shotMode !== 'select') return;
    tw.capture(tw.tabs.find(t => t.id === tw.shotTab), null);
  });
  on('shot:cancel', tw => { if (tw.shotMode === 'select') tw.hideShot(); });
  on('shot:drag', (tw, event) => {
    const shot = tw.shot;
    if (tw.shotMode !== 'thumb' || !shot || !fs.existsSync(shot.file)) return;
    shot.dragged = true;
    let icon = nativeImage.createFromBuffer(shot.png);
    const size = icon.getSize();
    icon = size.width >= size.height ? icon.resize({ width: Math.min(160, size.width) }) : icon.resize({ height: Math.min(120, size.height) });
    event.sender.startDrag({ file: shot.file, icon });
  });
  on('shot:copy', tw => {
    if (!tw.shot) return;
    copyImage(tw.shot.png).then(() => {
      if (tw.shotView && !tw.shotView.webContents.isDestroyed()) tw.shotView.webContents.send('shot:done', { what: 'copied' });
    }).catch(() => {});
  });
  on('shot:save', tw => {
    if (!tw.shot) return;
    const file = saveShot(tw.shot);
    tw.shotView.webContents.send('shot:done', { what: 'saved', name: path.basename(file) });
  });
  // The preview's time ran out: one dragged into a conversation simply goes; any other is saved.
  on('shot:timeout', tw => {
    const shot = tw.shot;
    if (!shot || shot.dragged || shot.saved) { tw.hideShot(); return; }
    const file = saveShot(shot);
    tw.shotView.webContents.send('shot:done', { what: 'saved', name: path.basename(file), closing: true });
  });
  on('shot:show-file', tw => { if (tw.shot && tw.shot.saved) shell.showItemInFolder(tw.shot.saved); });
  on('shot:discard', tw => { if (tw.shot) tw.shot.discarded = true; tw.hideShot(); });
  on('shot:hide', tw => tw.hideShot());
}

function zoomMenu(tab) {
  const percent = Math.round(tab.zoom * 100);
  return { label: `Zoom (${percent}%)`, submenu: [
    { label: 'Zoom In', enabled: tab.zoom < ZOOM_STEPS[ZOOM_STEPS.length - 1], click: () => stepZoom(tab, 1) },
    { label: 'Zoom Out', enabled: tab.zoom > ZOOM_STEPS[0], click: () => stepZoom(tab, -1) },
    { label: 'Actual Size', enabled: tab.zoom !== 1, click: () => stepZoom(tab, 0) },
    { type: 'separator' },
    ...ZOOM_STEPS.map(z => ({ label: `${Math.round(z * 100)}%`, type: 'radio', checked: Math.abs(tab.zoom - z) < 0.001, click: () => zoomTo(tab, z) }))
  ] };
}
function showTabMenu(tw, tab) {
  const template = [
    { label: 'Reload', click: () => navigate(tw, tab, 'reload') },
    { label: 'Duplicate Tab', enabled: !!tab.url, click: () => hooks.openPage(tab.url, { from: tw, activate: true }) },
    { label: 'Copy Link', enabled: !!(tab.url && /^https:/.test(tab.url)), click: () => copyText(tab.url) },
    { type: 'separator' },
    { label: 'Take Screenshot', submenu: [
      { label: 'Whole Tab', click: () => tw.startScreenshot(tab, 'whole') },
      { label: 'Select an Area…', click: () => tw.startScreenshot(tab, 'area') }
    ] },
    zoomMenu(tab),
    { label: tab.muted ? 'Unmute Tab' : 'Mute Tab', click: () => setMuted(tab, !tab.muted) },
    tab.asleep
      ? { label: 'Wake Tab', click: () => tw.activate(tab.id) }
      : { label: 'Sleep Tab', enabled: tw.tabs.length > 1 && !(tw.shownSplit() && tw.isVisibleTab(tab.id)), click: () => sleepTab(tw, tab) },
    { type: 'separator' },
    ...splitItems(tw, tab),
    { type: 'separator' },
    { label: 'Move Tab to New Window', enabled: !tab.pinned && tw.tabs.length > 1, click: () => moveToNewWindow(tw, tab) }
  ];
  const main = hooks.mainWindow();
  if (tw.kind !== 'main' && alive(main) && !tab.pinned) {
    template.push({ label: 'Move Tab to Main Window', click: () => moveTo(tw, tab, main) });
  }
  template.push({ type: 'separator' },
    { label: 'Close Tab', enabled: !tab.pinned, click: () => tw.closeTab(tab.id) },
    { label: 'Close Other Tabs', enabled: tw.tabs.some(t => t !== tab && !t.pinned),
      click: () => tw.tabs.filter(t => t !== tab && !t.pinned).forEach(t => tw.closeTab(t.id)) });
  Menu.buildFromTemplate(template).popup({ window: tw.win });
}

// The app menu's tab commands act on the focused window's tab on screen.
function focusedTab() {
  const tw = focused();
  const tab = tw && tw.activeTab();
  return tab ? { tw, tab } : null;
}
function zoomActive(direction) { const f = focusedTab(); if (f) stepZoom(f.tab, direction); }
function screenshotActive(mode) { const f = focusedTab(); if (f) f.tw.startScreenshot(f.tab, mode); }
function copyActiveLink() { const f = focusedTab(); return f && f.tab.url && /^https:/.test(f.tab.url) ? copyText(f.tab.url) : Promise.resolve(); }
function muteActive() { const f = focusedTab(); if (f) setMuted(f.tab, !f.tab.muted); }
function separateActive() { const f = focusedTab(); return f ? separate(f.tw, f.tab.id) : false; }
function swapActive() { const f = focusedTab(); return f ? swapSplit(f.tw, f.tab.id) : false; }
function turnActive() { const f = focusedTab(); return f ? turnSplit(f.tw, f.tab.id) : false; }
function activeSplit() { const f = focusedTab(); return !!(f && f.tw.splitOf(f.tab.id)); }
function activeTabState() { const f = focusedTab(); return f ? { zoom: f.tab.zoom, muted: f.tab.muted } : null; }

function moveTo(from, tab, to, options) {
  if (from === to || tab.pinned) return;
  from.detach(tab);
  to.attach(tab, options);
  hooks.reveal(to);
}

// "Move Tab to New Window", or a tab dragged out of the tab bar (at = where it was dropped on screen).
function moveToNewWindow(from, tab, at = null) {
  if (tab.pinned || from.tabs.length < 2) return null;
  let bounds = null;
  if (at) {
    const area = screen.getDisplayNearestPoint(at).workArea;
    const [w, h] = from.win.getSize();
    bounds = {
      x: Math.min(Math.max(area.x, at.x - 120), area.x + area.width - w),
      y: Math.min(Math.max(area.y, at.y - 16), area.y + area.height - h),
      width: w, height: h
    };
  }
  const tw = hooks.newWindow('extra', bounds);
  moveTo(from, tab, tw);
  return tw;
}

// Brings every tab of every other window into the main window (Window › Merge All Windows).
function mergeAll(into) {
  for (const tw of [...all]) {
    if (tw === into || tw.kind === 'call' || !alive(tw)) continue;
    for (const tab of [...tw.tabs]) if (!tab.pinned) moveTo(tw, tab, into, { activate: false });
  }
  hooks.reveal(into);
}

function find(wc) { return wc ? byContents.get(wc.id) || null : null; }
function fromWindow(win) { for (const tw of all) if (tw.win === win) return tw; return null; }
function focused() { return fromWindow(BaseWindow.getFocusedWindow()); }
function windows() { return [...all].filter(alive); }
function extraTabCount() {
  let n = 0;
  for (const tw of all) if (alive(tw) && tw.kind !== 'call') n += tw.tabs.filter(t => !t.pinned).length;
  return n;
}

function showOverview(tw) { if (alive(tw)) return tw.showOverview(); }

module.exports = { TabWindow, setup, showOverview, find, fromWindow, focused, windows, extraTabCount, moveToNewWindow, moveTo, mergeAll, STRIP_HEIGHT,
  ZOOM_STEPS, makeSplit, separate, swapSplit, turnSplit, separateActive, swapActive, turnActive, activeSplit, zoomActive, screenshotActive, copyActiveLink, muteActive, activeTabState, wake, sleepTab, wakeTab, stepZoom, zoomTo, setMuted };
