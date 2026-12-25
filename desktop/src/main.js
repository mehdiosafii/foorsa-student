'use strict';
const { app, BaseWindow, BrowserWindow, Menu, Tray, Notification, dialog, ipcMain, net, session, shell, nativeImage,
  powerMonitor, systemPreferences, screen, webFrameMain, webContents } = require('electron');
const path = require('node:path');
const fs = require('node:fs');
const { spawn } = require('node:child_process');
const crypto = require('node:crypto');
const { HOME, appURL, isTrusted, isGoogleSignIn, isGoogleSignInHop, externalURL, notificationPayload } = require('./policy');
const settings = require('./settings');
const tabs = require('./tabs');
const updater = require('./updater');
const { Voice } = require('./voice');

const VERSION = '1.5.0';
// FOORSA_TEST_PLATFORM lets the test harness walk the macOS code paths on another system; a packaged app ignores it.
const PLATFORM = (!app.isPackaged && process.env.FOORSA_TEST_PLATFORM) || process.platform;
const IS_WIN = PLATFORM === 'win32';
const IS_MAC = PLATFORM === 'darwin';
const AUMID = 'ma.foorsa.home.desktop';
const TOAST_CLSID = '{1B599D04-3923-484C-9B4D-26311EC10C93}';
const LOGIN_ARGS = ['--hidden'];
const UI_PARTITION = 'foorsa-desktop-ui';
const SETUP_URL = `${HOME}/__desktop/setup.html`;
const LOCK_URL = `${HOME}/__desktop/lock.html`;
const SETTINGS_PAGES = IS_MAC ? {
  microphone: 'x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone',
  camera: 'x-apple.systempreferences:com.apple.preference.security?Privacy_Camera',
  location: 'x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices',
  notifications: 'x-apple.systempreferences:com.apple.preference.notifications',
  hello: 'x-apple.systempreferences:com.apple.Touch-ID-Settings.extension'
} : IS_WIN ? {
  microphone: 'ms-settings:privacy-microphone',
  camera: 'ms-settings:privacy-webcam',
  location: 'ms-settings:privacy-location',
  notifications: 'ms-settings:notifications',
  hello: 'ms-settings:signinoptions'
} : {};
// Permissions the Foorsa website gets without asking (harmless, and only for home.foorsa.ma).
const ALWAYS_ALLOWED = new Set(['notifications', 'fullscreen', 'clipboard-sanitized-write']);
// Permissions that are asked once, then remembered.
const ASKED = {
  media: 'media', 'speaker-selection': 'media',
  geolocation: 'location', 'geolocation-approximate': 'location'
};
const ASK_TEXT = {
  media: 'Allow Foorsa to use your microphone and camera for calls?',
  location: 'Allow Foorsa to use this computer’s location?'
};

const notices = new Set();
const seenCalls = new Map();
const pendingPermissions = new Map();
const pendingReveal = new Set();
// mainWindow and callWindow are tab windows (tabs.js); a tab window's own window is .win.
let mainWindow, callWindow, setupWindow, lockWindow, tray, quitting = false;
let mainReady = false;
let holdMain = false;
let locked = false;
let lockChallenge = null;
let startHidden = process.argv.includes('--hidden');
// Foorsa's pages see an ordinary Chrome (Google refuses its sign-in to a browser that calls itself an app).
const CLEAN_UA = (() => {
  const major = String(process.versions.chrome || '140').split('.')[0];
  const os = process.platform === 'darwin' ? 'Macintosh; Intel Mac OS X 10_15_7' : process.platform === 'win32' ? 'Windows NT 10.0; Win64; x64' : 'X11; Linux x86_64';
  return `Mozilla/5.0 (${os}) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/${major}.0.0.0 Safari/537.36`;
})();
app.userAgentFallback = CLEAN_UA;
const icon = path.join(__dirname, '../assets/icon.png');
const partition = 'persist:foorsa';

/* ---------- windows and tabs ---------- */

// Works for tab windows and for the setup and lock windows.
function alive(win) { return !!win && (win.win ? !win.win.isDestroyed() : !win.isDestroyed()); }
function mainTab() { return alive(mainWindow) ? mainWindow.tabs.find(t => t.pinned) || null : null; }
function mainContents() { const tab = mainTab(); return tab && !tab.wc.isDestroyed() ? tab.wc : null; }

function reveal(tw, tab = null) {
  if (!alive(tw)) return;
  if (tab) tw.activate(tab.id);
  if (locked) { pendingReveal.add(tw); showLock(); return; }
  if (tw.win.isMinimized()) tw.win.restore();
  tw.win.show(); tw.win.focus();
}
function external(url) {
  const safe = externalURL(url);
  if (safe) shell.openExternal(safe).catch(() => {});
}
// Extra tabs and windows the pages may have open at once (MFC tabs, previews, documents).
// The Foorsa tab of the main window and the call window don't count.
const MAX_EXTRA_TABS = 12;
const TOO_MANY_TABS = `${MAX_EXTRA_TABS} extra Foorsa tabs are already open. Close one to open another.`;
let lastTooMany = 0;

function tellTooMany(parent) {
  if (Date.now() - lastTooMany < 10000) return; // a burst of window.open calls shows one message, not twelve
  lastTooMany = Date.now();
  dialog.showMessageBox(alive(parent) ? parent.win : undefined, { type: 'info', message: TOO_MANY_TABS }).catch(() => {});
}
// The page bridge (preload.js) is registered on the Foorsa session for home.foorsa.ma pages only
// (setupPermissions), so it reaches every Foorsa tab however it was opened, including the ones the page
// opens itself, which a per-page preload does not reach.
function webPreferences() {
  return { partition,
    contextIsolation: true, nodeIntegration: false, sandbox: true,
    // A page in the background (a hidden window, another tab) rests as in a browser: its timers slow down,
    // its animations stop and it sees document.hidden, so the CRM pauses its polling. Calls, messages and
    // notifications still arrive at once over their live connections.
    backgroundThrottling: true, webSecurity: true };
}
function windowOptions(kind) {
  return {
    title: kind === 'call' ? 'Foorsa — Call' : 'Foorsa',
    width: kind === 'call' ? 540 : 1280, height: kind === 'call' ? 760 : 860,
    minWidth: 420, minHeight: 520, icon, backgroundColor: '#0b1220'
  };
}
function isBlank(url) { return !url || url === 'about:blank'; }
function separateWindows() { return settings.get().newPagesIn === 'windows'; }

function newWindow(kind = 'extra', bounds = null) {
  const tw = new tabs.TabWindow({ kind, options: windowOptions(kind), bounds });
  if (kind === 'main') mainWindow = tw;
  if (kind === 'call') callWindow = tw;
  return tw;
}

function createWindow(url = HOME, kind = 'extra') {
  url = appURL(url);
  if (kind === 'extra') return openPage(url);
  if (kind === 'call' && alive(callWindow)) {
    const tab = callWindow.activeTab();
    if (tab && !tab.wc.isDestroyed() && tab.wc.getURL() !== url) tab.wc.loadURL(url).catch(() => {});
    reveal(callWindow); return callWindow;
  }
  const tw = newWindow(kind);
  tw.addTab({ url, pinned: kind === 'main', webPreferences: webPreferences() });
  return tw;
}

// Opens a Foorsa page in a new tab (always the last tab, as the owner asked), in the main window, or in a window
// of its own when the person prefers separate windows (Window › Open New Pages In).
function openPage(url = HOME, { from = null, activate = true, separate = separateWindows() } = {}) {
  url = appURL(url);
  if (tabs.extraTabCount() >= MAX_EXTRA_TABS) throw new Error(TOO_MANY_TABS);
  const target = targetWindow(from, separate);
  const tab = target.addTab({ url, activate, webPreferences: webPreferences() });
  if (activate) reveal(target, tab);
  return target;
}
function targetWindow(from, separate) {
  if (separate) return newWindow('extra');
  if (alive(from) && from.kind !== 'call') return from;
  return alive(mainWindow) ? mainWindow : newWindow('extra');
}

// Windows the page opens itself (window.open, links with target=_blank).
// The CRM often opens a blank tab during the click and gives it its address later, after an
// asynchronous sign-in (MFC "Open in new tab", the call menu, receipts, arrival photos, previews).
// That only works if the page gets the real tab back, so Foorsa lets Electron create the page and
// puts it in a tab (or a window of its own) instead of refusing it, which made the CRM say "Allow pop-ups".
function openHandler(opener) {
  return ({ url: target, frameName, disposition, referrer }) => {
    const found = tabs.find(opener);
    const from = found ? found.tw : null;
    const blank = isBlank(target);
    // "Sign in with Google": Google's own small window, over Foorsa, as in a browser. It has to stay
    // inside Foorsa: Google hands the account back to the page that opened it, which the browser can't.
    if (isGoogleSignIn(target) || (blank && referrer && isGoogleSignIn(referrer.url))) return googleWindow(from);
    if (!blank && !isTrusted(target)) { external(target); return { action: 'deny' }; }
    if (!blank && /call/i.test(frameName)) {
      try { createWindow(target, 'call'); } catch (error) { dialog.showMessageBox(from ? from.win : undefined, { type: 'info', message: error.message }).catch(() => {}); }
      return { action: 'deny' };
    }
    if (tabs.extraTabCount() >= MAX_EXTRA_TABS) { tellTooMany(from); return { action: 'deny' }; }
    // Like a browser: a sized pop-up (window.open with width/height) or Shift-click gets its own window,
    // Ctrl/Cmd-click opens a tab behind the current one.
    const separate = disposition === 'new-window' || separateWindows();
    const activate = disposition !== 'background-tab';
    // A page opened this way shares its opener's session, so it cannot be given another partition.
    const { partition: _shared, ...preferences } = webPreferences();
    return {
      action: 'allow', outlivesOpener: true,
      overrideBrowserWindowOptions: { webPreferences: preferences },
      createWindow: options => {
        const now = tabs.find(opener);
        const source = now ? now.tw : from;
        const target = targetWindow(source, separate);
        const tab = target.addTab({ webContents: options.webContents, activate: activate || target !== source });
        if (activate || target !== source) reveal(target);
        return tab.wc;
      }
    };
  };
}

function googleWindow(from) {
  const parent = from && alive(from) ? from.win : (alive(mainWindow) ? mainWindow.win : null);
  const width = 480, height = 640;
  let place = {};
  if (parent) {
    const b = parent.getBounds();
    place = { x: Math.round(b.x + (b.width - width) / 2), y: Math.round(b.y + Math.max(40, (b.height - height) / 2)) };
  }
  const { partition: _shared, ...preferences } = webPreferences();
  return {
    action: 'allow',
    overrideBrowserWindowOptions: {
      width, height, ...place, minWidth: 380, minHeight: 480, title: 'Sign in with Google',
      ...(parent ? { parent } : {}), minimizable: false, maximizable: false, fullscreenable: false,
      autoHideMenuBar: true, backgroundColor: '#ffffff', show: true, webPreferences: { ...preferences, backgroundThrottling: false }
    }
  };
}
// The Google window stays on Google's sign-in pages; a link elsewhere (help, privacy, create an account)
// opens in the browser. It closes itself once the account is chosen, or with Escape.
function adoptGoogleWindow(win) {
  const wc = win.webContents;
  wc.setUserAgent(CLEAN_UA);
  wc.setWindowOpenHandler(({ url }) => { external(url); return { action: 'deny' }; });
  const guard = details => {
    if (!details.isMainFrame || isGoogleSignInHop(details.url) || isBlank(details.url)) return;
    details.preventDefault();
    if (isTrusted(details.url)) {
      // Google sent the sign-in back to Foorsa itself: finish it in the Foorsa tab.
      const tab = mainTab();
      if (tab) tab.wc.loadURL(details.url).catch(() => {});
      win.close();
    } else external(details.url);
  };
  wc.on('will-frame-navigate', guard);
  wc.on('will-redirect', guard);
  wc.on('before-input-event', (event, input) => { if (input.type === 'keyDown' && input.key === 'Escape') { event.preventDefault(); win.close(); } });
  win.once('ready-to-show', () => { try { win.show(); win.focus(); } catch { /* closed */ } });
}

// Notifications the website shows itself (MFC's new messages and mentions, the team chat, new leads,
// the CRM phone's calls). Chromium's own notifications need an app signed by an Apple developer to
// appear on a Mac, and fail without a word otherwise; so every home.foorsa.ma page and frame gets this
// stand-in for window.Notification (and the service worker's showNotification), and Foorsa shows the
// notification itself: as a Windows notification on Windows, as its own banner on a Mac (top right, like
// WhatsApp's), with the unread badge, and a ringing call as Foorsa's call popup. A click is handed back
// to the page as the notification's click event, as a browser would.
const NOTIFICATION_CLICK = `(() => {
  const Native = window.Notification;
  if (typeof Native !== 'function' || Native.__foorsa) return;
  const bridge = () => { try { return window.foorsaDesktop || window.top.foorsaDesktop || null; } catch (e) { return null; } };
  let top = window;
  try { if (window.top && window.top.location.origin === location.origin) top = window.top; } catch (e) { top = window; }
  const live = top.__foorsaNotes || (top.__foorsaNotes = new Map());
  const text = v => (v === undefined || v === null ? '' : String(v));
  let count = 0;
  const fire = (note, type) => { const event = new Event(type, { cancelable: type === 'click' }); note.dispatchEvent(event); return event; };
  class FoorsaNotification extends EventTarget {
    static get permission() { return Native.permission; }
    static requestPermission(callback) {
      const asked = Promise.resolve(Native.requestPermission());
      if (typeof callback === 'function') asked.then(callback);
      return asked;
    }
    static get maxActions() { return 0; }
    constructor(title, options) {
      super();
      if (!arguments.length) throw new TypeError("Failed to construct 'Notification': 1 argument required, but only 0 present.");
      const o = options || {};
      Object.defineProperties(this, {
        __foorsaId: { value: Date.now().toString(36) + '-' + (++count) + '-' + Math.random().toString(36).slice(2, 6) },
        title: { value: text(title), enumerable: true }, body: { value: text(o.body), enumerable: true },
        tag: { value: text(o.tag), enumerable: true }, icon: { value: text(o.icon), enumerable: true },
        data: { value: o.data === undefined ? null : o.data, enumerable: true },
        requireInteraction: { value: !!o.requireInteraction, enumerable: true }, silent: { value: !!o.silent, enumerable: true },
        dir: { value: o.dir || 'auto', enumerable: true }, lang: { value: text(o.lang), enumerable: true },
        badge: { value: text(o.badge), enumerable: true }, image: { value: text(o.image), enumerable: true },
        renotify: { value: !!o.renotify, enumerable: true }, timestamp: { value: Number(o.timestamp) || Date.now(), enumerable: true },
        actions: { value: [], enumerable: true }, vibrate: { value: [], enumerable: true }
      });
      // Its click also brings Foorsa back from the tray (window.focus() alone does not).
      this.addEventListener('click', () => { const b = bridge(); if (b && b.showWindow) b.showWindow(); });
      const b = bridge();
      if (Native.permission !== 'granted' || !b || !b.notice) { setTimeout(() => fire(this, 'error')); return; }
      live.set(this.__foorsaId, this);
      // Shown once the page has set it up (a 'reply' listener added right after it is made asks for a
      // reply field in the notification).
      queueMicrotask(() => { try { b.notice('show', this.__info()); } catch (e) {} });
      setTimeout(() => fire(this, 'show'));
    }
    addEventListener(type, listener, options) {
      if (type === 'reply' && listener) Object.defineProperty(this, '__wantsReply', { value: true, configurable: true });
      return super.addEventListener(type, listener, options);
    }
    __info() { return { id: this.__foorsaId, title: this.title, body: this.body, tag: this.tag, sticky: this.requireInteraction, silent: this.silent, reply: !!this.__wantsReply }; }
    __event(kind, text) {
      if (!live.has(this.__foorsaId)) return;
      if (kind === 'click') { fire(this, 'click'); return; }
      // A reply typed in the notification: a 'reply' event carrying the text (event.reply).
      if (kind === 'reply') { const event = new Event('reply'); Object.defineProperty(event, 'reply', { value: String(text || '') }); this.dispatchEvent(event); return; }
      live.delete(this.__foorsaId);
      fire(this, 'close');
    }
    close() {
      if (!live.has(this.__foorsaId) || this.__closed) return;
      // A message notification stays in the system's list after the page closes it; a click on it
      // there still reaches this notification's click handler.
      if (this.requireInteraction) live.delete(this.__foorsaId);
      else { Object.defineProperty(this, '__closed', { value: true }); while (live.size > 200) live.delete(live.keys().next().value); }
      const b = bridge();
      try { if (b && b.notice) b.notice('close', this.__info()); } catch (e) {}
      setTimeout(() => fire(this, 'close'));
    }
  }
  // onclick, onclose, onshow, onerror behave as on a real notification (they also run for dispatchEvent).
  for (const type of ['click', 'close', 'show', 'error', 'reply']) {
    const slot = Symbol(type);
    Object.defineProperty(FoorsaNotification.prototype, 'on' + type, {
      configurable: true, enumerable: true,
      get() { return this[slot] ? this[slot].handler : null; },
      set(handler) {
        if (this[slot]) this.removeEventListener(type, this[slot].listener);
        if (typeof handler !== 'function') { this[slot] = null; return; }
        const listener = function (event) { return handler.call(this, event); };
        this[slot] = { handler, listener };
        this.addEventListener(type, listener);
      }
    });
  }
  Object.defineProperty(FoorsaNotification, '__foorsa', { value: true });
  window.Notification = FoorsaNotification;
  if (top === window) {
    const b = bridge();
    if (b && b.onNotice) b.onNotice((id, kind, text) => { const note = live.get(id); if (note) note.__event(kind, text); });
  }
  // For the page: its conversation was read here (its notifications leave the system's list), and how many
  // conversations are unread in it (the Dock or taskbar badge).
  if (!window.foorsaDesktopRead) window.foorsaDesktopRead = tag => { const b = bridge(); try { if (b && b.notice && tag) b.notice('read', { tag: String(tag) }); } catch (e) {} };
  if (!window.foorsaDesktopUnread) window.foorsaDesktopUnread = (source, count) => { const b = bridge(); try { if (b && b.notice) b.notice('unread', { source: String(source), count: Number(count) || 0 }); } catch (e) {} };
  // Notifications shown by the page's service worker registration (web push stays the browser's).
  const SWR = window.ServiceWorkerRegistration;
  if (SWR && SWR.prototype && SWR.prototype.showNotification && !SWR.prototype.showNotification.__foorsa) {
    const shown = new Map();
    const showNotification = function (title, options) {
      const note = new FoorsaNotification(title, options);
      shown.set(note.__foorsaId, note);
      note.addEventListener('close', () => shown.delete(note.__foorsaId));
      note.addEventListener('click', () => { try { window.focus(); } catch (e) {} note.close(); });
      return Promise.resolve();
    };
    Object.defineProperty(showNotification, '__foorsa', { value: true });
    SWR.prototype.showNotification = showNotification;
    SWR.prototype.getNotifications = function (filter) {
      const tag = filter && filter.tag;
      return Promise.resolve([...shown.values()].filter(n => !tag || n.tag === tag));
    };
  }
})();`;
// Two fingers swiped sideways on a Mac's trackpad go back and forward, as in Chrome and Safari: that is
// macOS's own "Swipe between pages" (Trackpad settings), which Chromium honours. View > Swipe to Go Back
// and Forward turns it off for Foorsa alone: a page that does not overscroll sideways is never swiped.
const NO_SWIPE_CSS = 'html, body { overscroll-behavior-x: none !important; }';
const swipeCSS = new WeakMap();
function swipeOn() { return settings.get().swipeNavigation !== false; }
async function applySwipe(wc) {
  if (!wc || wc.isDestroyed() || !isTrusted(wc.getURL())) return;
  const key = swipeCSS.get(wc);
  if (swipeOn()) {
    if (key) { swipeCSS.delete(wc); wc.removeInsertedCSS(key).catch(() => {}); }
  } else if (!key) {
    try { swipeCSS.set(wc, await wc.insertCSS(NO_SWIPE_CSS)); } catch { /* page gone */ }
  }
}
function setSwipe(on) {
  settings.update(s => { s.swipeNavigation = on; });
  for (const wc of webContents.getAllWebContents()) applySwipe(wc);
  buildMenus();
}
function watchNotificationClicks(frame) {
  if (!frame || !isTrusted(frame.url)) return;
  frame.executeJavaScript(NOTIFICATION_CLICK).catch(() => {});
  frame.executeJavaScript(PASSKEY_SHIM).catch(() => {});
}

// Passkeys, on a Mac and on Windows. A Mac lets an app use passkeys (Touch ID, iCloud Keychain, the phone) only when an
// Apple developer has signed it, so in Foorsa the CRM's passkey request went nowhere: no prompt, nothing
// done. The person's passkeys live in their browser, so Foorsa asks the browser: every home.foorsa.ma
// page's navigator.credentials.get/create for a passkey is handed to the main process, which opens
// home.foorsa.ma/desktop-passkey.html in the default browser with the same request; the browser asks for
// the passkey and sends the answer back through the foorsa-desktop:// link, and the page gets it as the
// browser's own answer. The server checks it as from any page (same origin, same challenge).
const PASSKEY_SHIM = `(() => {
  const creds = navigator.credentials;
  if (!creds || creds.__foorsa) return;
  const bridge = () => { try { return window.foorsaDesktop || window.top.foorsaDesktop || null; } catch (e) { return null; } };
  // The page asks first whether this device has a passkey; through the browser it always does. Passkey
  // autofill in the sign-in field (conditional mediation) is the browser's own and is not offered here.
  const PKC = window.PublicKeyCredential;
  if (PKC && bridge()) {
    try { Object.defineProperty(PKC, 'isUserVerifyingPlatformAuthenticatorAvailable', { value: () => Promise.resolve(true), configurable: true, writable: true }); } catch (e) { /* read-only */ }
    try { Object.defineProperty(PKC, 'isConditionalMediationAvailable', { value: () => Promise.resolve(false), configurable: true, writable: true }); } catch (e) { /* read-only */ }
  }
  const enc = value => {
    const bytes = value instanceof ArrayBuffer ? new Uint8Array(value) : new Uint8Array(value.buffer, value.byteOffset, value.byteLength);
    let s = ''; for (let i = 0; i < bytes.length; i++) s += String.fromCharCode(bytes[i]);
    return btoa(s).replace(/\\+/g, '-').replace(/\\//g, '_').replace(/=+$/, '');
  };
  const dec = s => { if (!s) return null; const b = atob(s.replace(/-/g, '+').replace(/_/g, '/') + '==='.slice((s.length + 3) % 4)); const u = new Uint8Array(b.length); for (let i = 0; i < b.length; i++) u[i] = b.charCodeAt(i); return u.buffer; };
  const plain = pk => {
    const o = Object.assign({}, pk);
    o.challenge = enc(pk.challenge);
    if (pk.user) o.user = Object.assign({}, pk.user, { id: enc(pk.user.id) });
    for (const k of ['allowCredentials', 'excludeCredentials']) if (Array.isArray(pk[k])) o[k] = pk[k].map(c => Object.assign({}, c, { id: enc(c.id) }));
    return JSON.parse(JSON.stringify(o));
  };
  const credential = (kind, r) => {
    const response = { clientDataJSON: dec(r.clientDataJSON) };
    if (kind === 'get') Object.assign(response, { authenticatorData: dec(r.authenticatorData), signature: dec(r.signature), userHandle: dec(r.userHandle) });
    else Object.assign(response, {
      attestationObject: dec(r.attestationObject),
      getTransports: () => r.transports || [], getPublicKeyAlgorithm: () => r.publicKeyAlgorithm,
      getPublicKey: () => dec(r.publicKey), getAuthenticatorData: () => dec(r.authenticatorData)
    });
    return { id: r.id, rawId: dec(r.rawId), type: r.type || 'public-key', authenticatorAttachment: r.authenticatorAttachment, response,
      getClientExtensionResults: () => r.clientExtensionResults || {} };
  };
  const through = (kind, original) => function (options) {
    const b = bridge();
    if (!options || !options.publicKey || options.mediation === 'conditional' || !b || !b.passkey) return original.call(creds, options);
    return b.passkey(kind, plain(options.publicKey)).then(r => {
      if (!r || !r.ok) throw new DOMException((r && r.message) || 'The passkey check was not completed.', (r && r.name) || 'NotAllowedError');
      return credential(kind, r);
    });
  };
  creds.get = through('get', creds.get);
  creds.create = through('create', creds.create);
  Object.defineProperty(creds, '__foorsa', { value: true });
})();`;
const PASSKEY_SCHEME = 'foorsa-desktop';
const passkeyWaits = new Map(); // id -> { resolve, timer, wc }
// Signing in through the default browser (Google, passkeys): the browser already knows the
// person's Google accounts and passkeys, so the sign-in happens there and comes back. Foorsa makes
// a secret, opens home.foorsa.ma/native-sign-in in the browser with its SHA-256 (RFC 7636 S256);
// signed in there, the page hands a one-time code back on foorsa-desktop://signed-in, and the tab
// that asked redeems it with the secret (server/routes/native-sign-in.routes.ts in the CRM). The
// secret never leaves Foorsa, so a code caught on its way is useless to anyone else.
const SIGN_IN_CODE = /^[A-Za-z0-9_-]{43}$/;
const SIGN_IN_WAIT_MS = 10 * 60 * 1000;
let browserSignIn = null; // { verifier, wc, resolve, timer }
function endBrowserSignIn(result) {
  const wait = browserSignIn;
  if (!wait) return null;
  browserSignIn = null;
  clearTimeout(wait.timer);
  wait.resolve(result);
  return wait;
}
function signedInAnswer(u) {
  const code = u.searchParams.get('code') || '';
  if (!SIGN_IN_CODE.test(code) || !browserSignIn) return;
  const { verifier, wc } = browserSignIn;
  endBrowserSignIn({ ok: true });
  if (!wc || wc.isDestroyed()) return;
  wc.loadURL(`${HOME}/api/auth/native-handoff/redeem?code=${encodeURIComponent(code)}&verifier=${encodeURIComponent(verifier)}`).catch(() => {});
  const found = tabs.find(wc);
  if (found) reveal(found.tw, found.tab);
  try { app.focus({ steal: true }); } catch { /* older Electron */ }
}
function setupBrowserSignIn() {
  const crypto = require('node:crypto');
  ipcMain.handle('foorsa:browser-sign-in', (e, method) => {
    authorize(e);
    if (method !== 'google' && method !== 'passkey') throw new Error('Bad sign-in request');
    endBrowserSignIn({ ok: false, result: 'cancelled' });
    const verifier = crypto.randomBytes(48).toString('base64url');
    const challenge = crypto.createHash('sha256').update(verifier, 'ascii').digest('base64url');
    return new Promise(resolve => {
      const timer = setTimeout(() => endBrowserSignIn({ ok: false, result: 'cancelled' }), SIGN_IN_WAIT_MS);
      browserSignIn = { verifier, wc: e.sender, resolve, timer };
      shell.openExternal(`${HOME}/native-sign-in?challenge=${challenge}&app=desktop&method=${method}`).catch(() => {
        endBrowserSignIn({ ok: false, result: 'failed' });
      });
    });
  });
  ipcMain.on('foorsa:browser-sign-in-cancel', e => {
    if (browserSignIn && browserSignIn.wc === e.sender) endBrowserSignIn({ ok: false, result: 'cancelled' });
  });
}
function passkeyAnswer(url) {
  let u; try { u = new URL(url); } catch { return; }
  if (u.protocol === `${PASSKEY_SCHEME}:` && u.hostname === 'signed-in') return signedInAnswer(u);
  if (u.protocol !== `${PASSKEY_SCHEME}:` || u.hostname !== 'passkey') return;
  const wait = passkeyWaits.get(u.searchParams.get('id') || '');
  if (!wait) return;
  passkeyWaits.delete(u.searchParams.get('id'));
  clearTimeout(wait.timer);
  let result = { ok: false, name: 'NotAllowedError' };
  try { result = JSON.parse(Buffer.from(u.searchParams.get('r') || '', 'base64url').toString('utf8')); } catch { /* broken answer: not allowed */ }
  wait.resolve(result && typeof result === 'object' ? result : { ok: false, name: 'NotAllowedError' });
  const found = tabs.find(wait.wc);
  if (found) reveal(found.tw, found.tab);
  try { app.focus({ steal: true }); } catch { /* older Electron */ }
}
function setupPasskeys() {
  setupBrowserSignIn();
  try { app.setAsDefaultProtocolClient(PASSKEY_SCHEME); } catch { /* not registrable */ }
  app.on('open-url', (event, url) => { event.preventDefault(); passkeyAnswer(url); });
  ipcMain.handle('foorsa:passkey', (e, kind, publicKey) => {
    authorize(e);
    if ((kind !== 'get' && kind !== 'create') || !publicKey || typeof publicKey !== 'object') throw new Error('Bad passkey request');
    const id = require('node:crypto').randomBytes(18).toString('base64url');
    const request = Buffer.from(JSON.stringify({ id, kind, publicKey })).toString('base64url');
    if (request.length > 12000) throw new Error('Passkey request too large');
    return new Promise(resolve => {
      const timer = setTimeout(() => { passkeyWaits.delete(id); resolve({ ok: false, name: 'NotAllowedError', message: 'The passkey check timed out.' }); }, 5 * 60 * 1000);
      passkeyWaits.set(id, { resolve, timer, wc: e.sender });
      shell.openExternal(`${HOME}/desktop-passkey.html#${request}`).catch(() => {
        clearTimeout(timer); passkeyWaits.delete(id); resolve({ ok: false, name: 'NotAllowedError', message: 'The browser could not be opened.' });
      });
    });
  });
}

// Everything Foorsa does for a page, whichever tab or window it is in.
function adoptContents(wc, tw, tab) {
  // A tab opened blank that has not shown a Foorsa page yet. If its first real address is another
  // website, that website opens in the browser and this empty tab closes.
  let blank = !tab.pinned && isBlank(wc.getURL());
  const owner = () => { const found = tabs.find(wc); return found ? found.tw : null; };
  const leave = target => {
    external(target);
    if (blank) setImmediate(() => { const found = tabs.find(wc); if (found) found.tw.closeTab(found.tab.id); });
  };
  if (!tw.firstShown) {
    let shown = false;
    const show = () => {
      if (shown) return; shown = true;
      const current = owner() || tw;
      current.firstShown = true;
      if (current.kind === 'main') { mainReady = true; if (startHidden || holdMain) return; }
      reveal(current);
    };
    wc.once('dom-ready', show);
    // A blank tab may never load anything until its opener gives it an address.
    setTimeout(() => { if (blank || tw.kind !== 'main') show(); }, blank ? 300 : 4000);
  }
  wc.on('before-input-event', (event, input) => {
    if (input.type !== 'keyDown') return;
    const current = owner();
    if (!current) return;
    // Esc always leaves full screen: page full screen (videos, documents) and window full screen (F11).
    // The menu is hidden in full screen on Windows, so without this people get stuck. On a Mac, Esc already
    // leaves page full screen and the menu bar is always reachable, so a full-screen window stays full screen.
    if (!IS_MAC && input.key === 'Escape' && current.win.isFullScreen()) {
      setTimeout(() => {
        if (!alive(current) || !current.win.isFullScreen()) return;
        if (!wc.isDestroyed()) wc.executeJavaScript('document.fullscreenElement ? document.exitFullscreen() : null', true).catch(() => {});
        current.win.setFullScreen(false);
      }, 250);
      return;
    }
    // Ctrl+Tab / Ctrl+Shift+Tab move between tabs; Cmd/Ctrl+1…9 pick one, as in a browser.
    if (current.tabs.length < 2) return;
    if (input.control && !input.meta && !input.alt && input.key === 'Tab') { current.step(input.shift ? -1 : 1); event.preventDefault(); return; }
    const command = IS_MAC ? input.meta && !input.control : input.control && !input.meta;
    if (command && !input.alt && !input.shift && /^[1-9]$/.test(input.key)) { current.activateIndex(Number(input.key)); event.preventDefault(); }
  });
  // Every navigation of the tab itself, including one started by the page that opened it
  // (tab.location = ...): Foorsa addresses stay here, anything else goes to the browser.
  const guard = details => {
    if (!details.isMainFrame || isTrusted(details.url)) return;
    details.preventDefault(); leave(details.url);
  };
  wc.on('will-frame-navigate', guard);
  wc.on('will-redirect', guard);
  wc.on('did-navigate', (_event, url) => { if (isTrusted(url)) blank = false; });
  wc.on('dom-ready', () => applySwipe(wc));
  wc.on('did-frame-finish-load', (_event, _isMainFrame, processId, routingId) => {
    let frame = null;
    try { frame = webFrameMain.fromId(processId, routingId); } catch { /* frame already gone */ }
    watchNotificationClicks(frame);
  });
  wc.setWindowOpenHandler(openHandler(wc));
  wc.on('did-create-window', win => { if (win && win instanceof BrowserWindow && !win.isDestroyed() && !tabs.find(win.webContents)) adoptGoogleWindow(win); });
  wc.on('did-fail-load', (_event, code, _description, _url, isMainFrame) => {
    if (!isMainFrame || code === -3) return;
    wc.loadFile(path.join(__dirname, 'offline.html')).catch(() => {});
    const current = owner();
    if (current && !(current.kind === 'main' && (startHidden || holdMain))) reveal(current);
  });
}
function windowClosing(tw, event) {
  // Closing the main window keeps Foorsa running (tray on Windows, Dock and menu bar on a Mac) so calls still arrive.
  if (tw.kind !== 'main' || quitting || !(tray || IS_MAC)) return;
  event.preventDefault();
  if (IS_MAC && tw.win.isFullScreen()) { tw.win.once('leave-full-screen', () => tw.win.hide()); tw.win.setFullScreen(false); }
  else tw.win.hide();
}
function windowClosed(tw) {
  pendingReveal.delete(tw);
  if (callWindow === tw) callWindow = null;
  if (mainWindow === tw) mainWindow = null;
}
// A page's icon for its tab, as a data URL (images only, at most 64 KB), fetched with the Foorsa session.
const favicons = new Map();
async function faviconData(url) {
  if (favicons.has(url)) return favicons.get(url);
  let data = null;
  try {
    const response = await session.fromPartition(partition).fetch(url);
    const type = (response.headers.get('content-type') || '').split(';')[0].trim();
    const body = Buffer.from(await response.arrayBuffer());
    if (response.ok && /^image\/(png|x-icon|vnd\.microsoft\.icon|svg\+xml|jpeg|gif|webp)$/.test(type) && body.length <= 65536) {
      data = `data:${type};base64,${body.toString('base64')}`;
    }
  } catch { /* no icon: the tab shows the Foorsa mark */ }
  if (favicons.size > 50) favicons.clear();
  favicons.set(url, data);
  return data;
}
function setupTabs() {
  tabs.setup({
    adoptContents, windowClosing, windowClosed, reveal, newWindow,
    stripURL: `${HOME}/__desktop/tabstrip.html`, stripPartition: UI_PARTITION,
    platform: PLATFORM,
    mainWindow: () => mainWindow,
    openPage: (url, options) => { try { return openPage(url, options); } catch (error) { tellTooMany(options && options.from); return null; } },
    newTab: from => { try { openPage(HOME, { from, separate: false }); } catch { tellTooMany(from); } },
    trustedFavicon: url => typeof url === 'string' && url.startsWith('https://') && isTrusted(url),
    faviconData,
    shotURL: `${HOME}/__desktop/shot.html`,
    overviewURL: `${HOME}/__desktop/overview.html`,
    splitURL: `${HOME}/__desktop/split.html`,
    shotSeconds: (!app.isPackaged && Number(process.env.FOORSA_TEST_SHOT_SECONDS)) || 0,
    downloadsDir: () => (!app.isPackaged && process.env.FOORSA_TEST_DOWNLOADS) || app.getPath('downloads'),
    reloadContents: wc => { if (isTrusted(wc.getURL())) wc.reload(); else wc.loadURL(HOME).catch(() => {}); },
    windowFocused,
    tell: (tw, message) => {
      const options = { type: 'info', message, buttons: ['OK'] };
      (alive(tw) ? dialog.showMessageBox(tw.win, options) : dialog.showMessageBox(options)).catch(() => {});
    }
  });
}
function authorize(event) {
  if (!tabs.find(event.sender) || event.senderFrame !== event.sender.mainFrame || !isTrusted(event.senderFrame.url)) {
    throw new Error('Untrusted request');
  }
}
function showNotification(payload, click) {
  if (!Notification.isSupported()) return false;
  const notice = new Notification({ title: payload.title, body: payload.body, icon });
  notices.add(notice);
  notice.on('click', click);
  notice.on('close', () => notices.delete(notice));
  notice.on('failed', () => notices.delete(notice));
  notice.show();
  return true;
}

/* ---------- notifications like WhatsApp's desktop app: unread badge, call popup ---------- */

const CALL_URL = `${HOME}/__desktop/call.html`;
const CALL_TITLE = /\b(incoming call|call|appel|appel entrant)\b|مكالمة/i;
let unread = 0;
let callPopup = null; // { win, wc, tag, tw, tab, bounce, timer, canAnswer, info }

function foorsaFocused() { const win = BaseWindow.getFocusedWindow(); return !!(win && tabs.fromWindow(win)); }
// A red dot over the taskbar icon on Windows (Windows has no number badge for apps like this one).
let badgeDot = null;
function dotImage() {
  if (badgeDot) return badgeDot;
  const n = 16, buf = Buffer.alloc(n * n * 4);
  for (let y = 0; y < n; y++) for (let x = 0; x < n; x++) {
    const d = Math.hypot(x + 0.5 - n / 2, y + 0.5 - n / 2);
    const edge = Math.max(0, Math.min(1, 7.2 - d));      // red disc, soft edge
    const ring = Math.max(0, Math.min(1, 8 - d)) - edge; // thin white rim
    const i = (y * n + x) * 4;
    const a = Math.min(1, edge + ring);
    buf[i] = Math.round((0x4d * edge + 255 * ring)); buf[i + 1] = Math.round((0x48 * edge + 255 * ring));
    buf[i + 2] = Math.round((0xe5 * edge + 255 * ring)); buf[i + 3] = Math.round(255 * a);
  }
  badgeDot = nativeImage.createFromBitmap(buf, { width: n, height: n });
  return badgeDot;
}
// Unread counts the pages report themselves (the team chat, MFC), by page: the badge shows their sum,
// each source counted once however many tabs report it. Until a page reports, the badge counts the
// notifications that arrived while Foorsa was in the background.
const reportedUnread = new Map(); // wc.id -> Map(source -> count)
function reportedTotal() {
  if (!reportedUnread.size) return null;
  const bySource = new Map();
  for (const sources of reportedUnread.values()) for (const [source, count] of sources) bySource.set(source, Math.max(bySource.get(source) || 0, count));
  let total = 0; for (const count of bySource.values()) total += count;
  return total;
}
function unreadReported(wc, source, count) {
  if (!source) return;
  let sources = reportedUnread.get(wc.id);
  if (!sources) {
    sources = new Map(); reportedUnread.set(wc.id, sources);
    wc.once('destroyed', () => { reportedUnread.delete(wc.id); updateBadge(); });
    // A page that loads again reports again; what the previous page said no longer counts.
    wc.on('did-navigate', () => { const old = reportedUnread.get(wc.id); if (old) { old.clear(); updateBadge(); } });
  }
  sources.set(source, count);
  updateBadge();
}
function badgeCount() { const reported = reportedTotal(); return reported === null ? unread : reported; }
function updateBadge() {
  const unread = badgeCount();
  const label = unread > 99 ? '99+' : unread ? String(unread) : '';
  if (IS_MAC) { try { if (app.dock) app.dock.setBadge(label); } catch { /* no Dock */ } }
  else if (IS_WIN) {
    for (const tw of tabs.windows()) {
      if (tw.kind === 'call') continue;
      try { tw.win.setOverlayIcon(unread ? dotImage() : null, unread ? `${label} new` : ''); } catch { /* older Windows */ }
    }
  } else { try { app.setBadgeCount(unread); } catch { /* no badge here */ } }
  if (tray) {
    try { tray.setToolTip(unread ? `Foorsa — ${label} new` : (IS_MAC ? 'Foorsa' : 'Foorsa — running in the background')); } catch { /* tray gone */ }
  }
}
function windowFocused() {
  lockIfUnused();
  if (unread) { unread = 0; if (reportedTotal() === null) updateBadge(); }
  for (const tw of tabs.windows()) { try { tw.win.flashFrame(false); } catch { /* closing */ } }
}
// Every notification a page shows, until it is clicked, closed or dismissed.
const pageNotes = new Map(); // `${wc.id}:${id}` -> { key, id, wc, info, at, native }
const TOAST_URL = `${HOME}/__desktop/toast.html`;
const TOAST_WIDTH = 384;
let toastWin = null;
let toastReady = false;
// Windows shows its own notifications (with the Action Center); a Mac shows Foorsa's banner, since a
// Mac shows an app's own notifications only when an Apple developer has signed it.
function nativeNotes() { try { return !IS_MAC && Notification.isSupported(); } catch { return false; } }
let nativeFailed = false;

function noteKey(wc, id) { return `${wc.id}:${id}`; }
function noteShown(note) {
  // While Foorsa is locked a banner says only that something arrived.
  return locked ? { title: 'Foorsa', body: 'New notification' } : { title: note.info.title || 'Foorsa', body: note.info.body };
}
function noticeShown(found, info, wc) {
  if (!info.id) return;
  if (info.sticky && CALL_TITLE.test(info.title)) { openCallPopup(found, info, wc); return; }
  // The same message often reaches Foorsa from several pages at once (the CRM tab, MFC's frame, the team
  // chat in another tab): shown once. A notification with the same tag replaces the one before it, as in a
  // browser; the same words again within a few seconds are the same message.
  const same = n => n.info.title === info.title && n.info.body === info.body && Date.now() - n.at < 5000;
  for (const note of [...pageNotes.values()]) {
    if (same(note) && (!info.tag || note.info.tag === info.tag || !note.info.tag)) return;
    if (info.tag && note.info.tag === info.tag) dropNote(note);
  }
  const note = { key: noteKey(wc, info.id), id: info.id, wc, info, at: Date.now(), native: null };
  if (![...pageNotes.values()].some(n => n.wc === wc)) wc.once('destroyed', () => { for (const n of [...pageNotes.values()]) if (n.wc === wc) dropNote(n, null, true); });
  pageNotes.set(note.key, note);
  while (pageNotes.size > 200) dropNote(pageNotes.values().next().value, null, true);
  presentNote(note);
  if (!foorsaFocused()) {
    unread += 1;
    updateBadge();
    if (IS_WIN && alive(mainWindow)) { try { mainWindow.win.flashFrame(true); } catch { /* closing */ } }
    // A Mac bounces the Dock icon once, as WhatsApp does for a new message.
    if (IS_MAC && app.dock) { try { app.dock.bounce('informational'); } catch { /* no Dock */ } }
  }
}
// Message notifications make no sound of their own: the CRM page already plays Foorsa's sound when a
// message arrives, so with the system's sound too every message rang twice. Like WhatsApp, only the app's
// sound is heard. (Calls are not notifications: they ring in their own popup, unchanged.)
const SILENT_NOTES = true;
function presentNote(note) {
  if (SILENT_NOTES) note.info = { ...note.info, silent: true };
  if (IS_MAC && macNotifier()) {
    const shown = noteShown(note);
    note.native = { mac: true };
    sendNotifier({ cmd: 'show', id: note.key, title: shown.title, body: shown.body || '', silent: !!note.info.silent, reply: canReply(note) });
    return;
  }
  if (nativeNotes() && !nativeFailed) {
    const shown = noteShown(note);
    const native = new Notification({ title: shown.title, body: shown.body || '', icon, silent: !!note.info.silent,
      timeoutType: note.info.sticky ? 'never' : 'default', ...(canReply(note) ? { hasReply: true, replyPlaceholder: 'Reply' } : {}) });
    note.native = native;
    notices.add(native);
    native.on('click', () => noteClicked(note.key));
    native.on('reply', (details, legacy) => noteReplied(note.key, (details && details.reply) || legacy));
    native.on('close', () => { notices.delete(native); if (pageNotes.get(note.key) === note) dropNote(note, 'close'); });
    native.on('failed', () => {
      notices.delete(native);
      nativeFailed = true;
      if (pageNotes.get(note.key) === note) { note.native = null; updateToasts(); }
    });
    native.show();
    return;
  }
  updateToasts();
}
// Takes a notification off the screen. tellPage: 'close' when the person dismissed it (the page hears
// its close event), nothing when the page closed it itself or it simply went away.
function dropNote(note, tellPage = null, keepShown = false) {
  if (!note || pageNotes.get(note.key) !== note) return;
  pageNotes.delete(note.key);
  if (keepShown && note.native) note.native = null;
  if (note.native && note.native.mac) { note.native = null; if (!quitting) sendNotifier({ cmd: 'remove', id: note.key }); }
  else if (note.native) { const native = note.native; note.native = null; notices.delete(native); try { native.close(); } catch { /* gone */ } }
  if (tellPage && !note.wc.isDestroyed()) note.wc.send('foorsa:notice-event', note.id, tellPage);
  updateToasts();
}
// A reply field only while Foorsa is unlocked: a locked Foorsa shows no message, so nothing to answer.
function canReply(note) { return !!note.info.reply && !note.info.sticky && !locked; }
// A reply typed in the notification goes to the page that showed it (it sends the message), without
// bringing Foorsa to the front, as WhatsApp does.
function noteReplied(key, text) {
  const note = pageNotes.get(key);
  const reply = String(text || '').replace(/\u0000/g, '').trim().slice(0, 4000);
  if (!note || !reply || locked) { if (note) noteClicked(key); return; }
  const { wc, id } = note;
  dropNote(note);
  if (wc.isDestroyed()) return;
  tabs.wake(wc).catch(() => {}).then(() => { if (!wc.isDestroyed()) wc.send('foorsa:notice-event', id, 'reply', reply); });
}
// The page opened this conversation: its notifications leave Notification Center (or the Action Center).
function noticeRead(tag) {
  if (!tag) return;
  for (const note of [...pageNotes.values()]) if (note.info.tag === tag && !note.info.sticky) dropNote(note);
}
function noteClicked(key) {
  if (key === 'foorsa-update') { restartToUpdate(); return; }
  const note = pageNotes.get(key);
  if (!note) { // an older notification from the list whose page has gone: open Foorsa
    reveal(mainWindow, mainTab());
    if (IS_MAC) { try { app.focus({ steal: true }); } catch { /* older Electron */ } }
    return;
  }
  const { wc, id } = note;
  dropNote(note);
  const found = tabs.find(wc);
  if (!found || wc.isDestroyed()) { reveal(mainWindow, mainTab()); return; }
  tabs.wake(wc).catch(() => {}).then(() => { if (!wc.isDestroyed()) wc.send('foorsa:notice-event', id, 'click'); });
  reveal(found.tw, found.tab);
  if (IS_MAC) { try { app.focus({ steal: true }); } catch { /* older Electron */ } }
}

// Voice cleaning: colleagues' voices taken out of calls and voice notes by "Foorsa Voice", a small program
// beside the app (voice.js). A build without it answers that this computer cannot.
let voice = null;
function voiceCleaning() {
  if (voice) return voice;
  const test = !app.isPackaged && process.env.FOORSA_TEST_VOICE;
  const [folder, program, library] = test ? [test, IS_WIN ? 'foorsa-voice.exe' : 'foorsa-voice', IS_WIN ? 'onnxruntime.dll' : 'runtime']
    : IS_MAC ? [path.join(path.dirname(process.execPath), '..', 'Frameworks'), 'Foorsa Voice.app/Contents/MacOS/Foorsa Voice', 'libonnxruntime.1.23.2.dylib']
      : [path.join(process.resourcesPath, 'voice'), 'foorsa-voice.exe', 'onnxruntime.dll'];
  voice = new Voice({
    folder: path.join(app.getPath('userData'), 'voice'), program: path.join(folder, program), runtime: path.join(folder, library),
    fetch: (url, more) => net.fetch(url, { credentials: 'omit', ...more }), version: app.getVersion()
  });
  return voice;
}

// A Mac shows an app's own notifications only when an Apple developer has signed it (Chromium's and
// Electron's notifications fail without a word otherwise). The older notification centre still serves
// locally signed apps, so Foorsa's notifications go through "Foorsa Notifications", a small helper inside
// Foorsa.app (native/notifier.swift): they are real macOS notifications, named Foorsa with its icon, in
// Notification Center, Focus and the Lock Screen. Foorsa talks to it one JSON line at a time.
let notifier = null;
let notifierFailures = 0;
function notifierPath() {
  if (!IS_MAC) return null;
  if (!app.isPackaged && process.env.FOORSA_TEST_NOTIFIER) return process.env.FOORSA_TEST_NOTIFIER;
  const p = path.join(path.dirname(process.execPath), '..', 'Frameworks', 'Foorsa Notifications.app', 'Contents', 'MacOS', 'Foorsa Notifications');
  return fs.existsSync(p) ? p : null;
}
function macNotifier() {
  if (notifier) return notifier;
  if (notifierFailures >= 3 || quitting) return null;
  const file = notifierPath();
  if (!file) return null;
  let proc;
  try { proc = spawn(file, ['--foorsa'], { stdio: ['pipe', 'pipe', 'ignore'] }); } catch { notifierFailures = 3; return null; }
  const helper = { proc, buffer: '' };
  notifier = helper;
  // The helper also watches the trackpad for three fingers held still (it only reports; Foorsa decides).
  try { proc.stdin.write(JSON.stringify({ cmd: 'touch', on: true }) + '\n'); } catch { /* helper gone */ }
  proc.stdout.setEncoding('utf8');
  proc.stdout.on('data', chunk => {
    helper.buffer += chunk;
    let i;
    while ((i = helper.buffer.indexOf('\n')) >= 0) {
      const line = helper.buffer.slice(0, i); helper.buffer = helper.buffer.slice(i + 1);
      let msg = null; try { msg = JSON.parse(line); } catch { /* not ours */ }
      if (msg && msg.event === 'click' && typeof msg.id === 'string') noteClicked(msg.id);
      else if (msg && msg.event === 'reply' && typeof msg.id === 'string') noteReplied(msg.id, msg.text);
      else if (msg && msg.event === 'three-finger-hold') showAllTabs();
    }
  });
  proc.stdin.on('error', () => {});
  const gone = () => {
    if (notifier !== helper) return;
    notifier = null;
    if (!quitting) notifierFailures += 1;
  };
  proc.on('error', gone);
  proc.on('exit', gone);
  return helper;
}
function sendNotifier(message) {
  const helper = macNotifier();
  if (!helper) return;
  try { helper.proc.stdin.write(JSON.stringify(message) + '\n'); } catch { /* helper gone; the next message starts it again */ }
}
function toastItems() {
  return [...pageNotes.values()].filter(n => !n.native).sort((a, b) => b.at - a.at)
    .map(n => ({ key: n.key, at: n.at, sticky: !!n.info.sticky, ...noteShown(n) }));
}
function toastPlace(height) {
  const point = alive(mainWindow) && mainWindow.win.isVisible() ? mainWindow.win.getBounds() : screen.getCursorScreenPoint();
  const area = screen.getDisplayNearestPoint({ x: Math.round(point.x || 0), y: Math.round(point.y || 0) }).workArea;
  const below = callPopup && !callPopup.win.isDestroyed() ? 104 : 0;
  return { x: area.x + area.width - TOAST_WIDTH - 4, y: area.y + 4 + below, width: TOAST_WIDTH, height: Math.max(1, Math.min(height, area.height - 8)) };
}
function ensureToastWindow() {
  if (toastWin && !toastWin.isDestroyed()) return toastWin;
  toastReady = false;
  const win = new BrowserWindow({
    ...toastPlace(120), frame: false, transparent: true, hasShadow: false, resizable: false, movable: false,
    minimizable: false, maximizable: false, fullscreenable: false, skipTaskbar: true, alwaysOnTop: true,
    focusable: false, show: false, title: 'Foorsa notifications', backgroundColor: '#00000000',
    ...(IS_MAC ? { type: 'panel' } : {}),
    webPreferences: { preload: path.join(__dirname, 'toast-preload.js'), partition: UI_PARTITION,
      contextIsolation: true, nodeIntegration: false, sandbox: true, webSecurity: true, spellcheck: false, backgroundThrottling: false }
  });
  try { win.setAlwaysOnTop(true, 'pop-up-menu'); } catch { /* older systems */ }
  if (IS_MAC) { try { win.setVisibleOnAllWorkspaces(true, { visibleOnFullScreen: true, skipTransformProcessType: true }); } catch { /* older macOS */ } }
  win.removeMenu();
  win.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
  win.webContents.on('will-navigate', event => event.preventDefault());
  win.webContents.once('did-finish-load', () => { toastReady = true; updateToasts(); });
  win.on('closed', () => { if (toastWin === win) { toastWin = null; toastReady = false; } });
  win.loadURL(TOAST_URL).catch(() => {});
  toastWin = win;
  return win;
}
function updateToasts() {
  const items = toastItems();
  if (!items.length && !(toastWin && !toastWin.isDestroyed())) return;
  const win = ensureToastWindow();
  if (toastReady) win.webContents.send('toast:update', items);
}
function setupToasts() {
  ipcMain.on('toast:size', (e, height) => {
    const win = toastWin;
    if (!win || win.isDestroyed() || e.sender !== win.webContents) return;
    const h = Math.round(Number(height) || 0);
    if (h <= 0) { if (win.isVisible()) win.hide(); return; }
    win.setBounds(toastPlace(h));
    if (!win.isVisible()) win.showInactive();
  });
  ipcMain.on('toast:act', (e, key, action) => {
    if (!toastWin || toastWin.isDestroyed() || e.sender !== toastWin.webContents) return;
    if (action === 'open') { reveal(mainWindow, mainTab()); return; }
    const note = pageNotes.get(String(key));
    if (!note) return;
    if (action === 'click') noteClicked(note.key);
    else if (action === 'dismiss') dropNote(note, 'close');
    else if (action === 'timeout') dropNote(note);
  });
}
function noticeClosed(wc, info) {
  // Only this notification's own close ends its popup: a new call with the same tag replaces the old
  // notification, and the old one's close must not take the new call's popup with it.
  if (callPopup && callPopup.wc === wc && callPopup.noteId === info.id) closeCallPopup();
  const note = pageNotes.get(noteKey(wc, info.id));
  // A message notification the system shows stays in its notification list until the person opens or
  // dismisses it, like any messaging app's (pages close theirs after a few seconds); only one that
  // asks for attention until dealt with (requireInteraction) goes away when the page closes it.
  if (note && note.native && !note.info.sticky) return;
  dropNote(note);
}
function noticeInfo(value) {
  const text = (v, max) => (typeof v === 'string' ? v : '').replace(/[\u0000-\u001f\u007f]/g, ' ').trim().slice(0, max);
  const count = Math.round(Number(value && value.count));
  return { id: text(value && value.id, 40), title: text(value && value.title, 120), body: text(value && value.body, 240), tag: text(value && value.tag, 120), sticky: !!(value && value.sticky), silent: !!(value && value.silent),
    reply: !!(value && value.reply), source: text(value && value.source, 20), count: Number.isFinite(count) && count > 0 ? Math.min(count, 9999) : 0 };
}

function openCallPopup(found, info, wc) {
  closeCallPopup();
  const W = 380, H = 96;
  const area = screen.getDisplayNearestPoint(screen.getCursorScreenPoint()).workArea;
  const win = new BrowserWindow({
    width: W, height: H, x: area.x + area.width - W - 16, y: area.y + 16,
    frame: false, resizable: false, minimizable: false, maximizable: false, fullscreenable: false,
    skipTaskbar: true, alwaysOnTop: true, show: false, focusable: true, hasShadow: true,
    backgroundColor: '#0f1726', title: 'Incoming call', icon,
    webPreferences: { preload: path.join(__dirname, 'call-preload.js'), partition: UI_PARTITION,
      contextIsolation: true, nodeIntegration: false, sandbox: true, webSecurity: true, spellcheck: false }
  });
  try { win.setAlwaysOnTop(true, 'screen-saver'); } catch { /* older systems */ }
  if (IS_MAC) { try { win.setVisibleOnAllWorkspaces(true, { visibleOnFullScreen: true, skipTransformProcessType: true }); } catch { /* older macOS */ } }
  win.removeMenu();
  win.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
  win.webContents.on('will-navigate', event => event.preventDefault());
  // The CRM phone answers from the popup; any other call opens Foorsa on its tab.
  const canAnswer = info.tag === 'foorsa-phone';
  const popup = { win, wc, tag: info.tag, noteId: info.id, tw: found.tw, tab: found.tab, bounce: null, timer: null, canAnswer, info };
  callPopup = popup;
  win.webContents.once('did-finish-load', () => {
    if (win.isDestroyed()) return;
    win.webContents.send('call:info', { title: info.title, body: info.body, canAnswer, locked, platform: PLATFORM });
    win.showInactive();
  });
  win.loadURL(CALL_URL).catch(() => {});
  win.on('closed', () => { if (callPopup === popup) closeCallPopup(); });
  // Ring for attention: the Dock icon bounces, the taskbar button flashes, until the call is handled.
  if (IS_MAC && app.dock) { try { popup.bounce = app.dock.bounce('critical'); } catch { /* no Dock */ } }
  if (alive(found.tw)) { try { found.tw.win.flashFrame(true); } catch { /* closing */ } }
  popup.timer = setTimeout(() => { if (callPopup === popup) closeCallPopup(); }, 90000);
  wc.once('destroyed', () => { if (callPopup === popup) closeCallPopup(); });
}
function closeCallPopup() {
  const popup = callPopup;
  if (!popup) return;
  callPopup = null;
  clearTimeout(popup.timer);
  if (popup.bounce !== null && IS_MAC && app.dock) { try { app.dock.cancelBounce(popup.bounce); } catch { /* stopped */ } }
  if (alive(popup.tw)) { try { popup.tw.win.flashFrame(false); } catch { /* closing */ } }
  if (!popup.win.isDestroyed()) popup.win.close();
}
// The button pressed in the popup reaches the CRM phone of the page that rang (and its frames: MFC's
// office phone lives in a frame).
function dispatchCallAction(wc, action) {
  if (!wc || wc.isDestroyed()) return;
  const code = `window.dispatchEvent(new CustomEvent('foorsa:desktop-call', { detail: { action: ${JSON.stringify(action)} } }))`;
  let frames = [];
  try { frames = wc.mainFrame.framesInSubtree; } catch { frames = []; }
  for (const frame of frames) {
    try { if (isTrusted(frame.url)) frame.executeJavaScript(code).catch(() => {}); } catch { /* frame gone */ }
  }
}
function setupNotices() {
  ipcMain.on('foorsa:notice', (e, kind, value) => {
    const found = tabs.find(e.sender);
    if (!found || !e.senderFrame || !isTrusted(e.senderFrame.url)) return;
    const info = noticeInfo(value);
    if (kind === 'show') noticeShown(found, info, e.sender);
    else if (kind === 'close') noticeClosed(e.sender, info);
    else if (kind === 'read') noticeRead(info.tag);
    else if (kind === 'unread') unreadReported(e.sender, info.source, info.count);
  });
  ipcMain.on('call:act', (e, action) => {
    const popup = callPopup;
    if (!popup || e.sender !== popup.win.webContents) return;
    const { wc, tw, tab } = popup;
    if (action === 'answer' && popup.canAnswer && !locked) { dispatchCallAction(wc, 'answer'); closeCallPopup(); reveal(tw, tab); }
    else if (action === 'decline' && popup.canAnswer && !locked) { dispatchCallAction(wc, 'decline'); closeCallPopup(); }
    else if (action === 'open' || action === 'answer') { closeCallPopup(); reveal(tw, tab); }
    else if (action === 'dismiss') closeCallPopup();
  });
}

function setupIPC() {
  ipcMain.handle('foorsa:window', (e, url) => {
    authorize(e);
    openPage(appURL(url), { from: tabs.find(e.sender).tw });
    return true;
  });
  ipcMain.handle('foorsa:call', (e, url) => { authorize(e); createWindow(appURL(url), 'call'); return true; });
  // Voice cleaning: only for Foorsa's own pages, tabs and call windows alike.
  const ownPage = e => !!e.senderFrame && e.senderFrame === e.sender.mainFrame && isTrusted(e.senderFrame.url);
  ipcMain.handle('foorsa:voice', (e, what) => {
    if (!ownPage(e)) throw new Error('Not a Foorsa page');
    return what === 'prepare' ? voiceCleaning().prepare() : voiceCleaning().state();
  });
  ipcMain.on('foorsa:voice-port', e => {
    const [port] = e.ports;
    if (port && ownPage(e)) voiceCleaning().connect(port); else if (port) port.close();
  });
  ipcMain.handle('foorsa:show-window', e => {
    authorize(e);
    const found = tabs.find(e.sender);
    reveal(found.tw, found.tab);
    return true;
  });
  ipcMain.handle('foorsa:notify', (e, value) => {
    authorize(e); const payload = notificationPayload(value);
    return showNotification(payload, () => {
      const wc = mainContents();
      if (wc) tabs.wake(wc).then(() => wc.loadURL(payload.url)).catch(() => {});
      reveal(mainWindow, mainTab());
    });
  });
  ipcMain.handle('foorsa:incoming-call', (e, value) => {
    authorize(e);
    const payload = notificationPayload(value);
    if (typeof value.id !== 'string' || !value.id || value.id.length > 200) throw new Error('A call ID is required');
    const now = Date.now();
    for (const [id, timestamp] of seenCalls) if (now - timestamp > 60000) seenCalls.delete(id);
    if (seenCalls.has(value.id)) return false;
    seenCalls.set(value.id, now);
    if (seenCalls.size > 500) seenCalls.delete(seenCalls.keys().next().value);
    const tw = createWindow(payload.url, 'call');
    const win = tw.win;
    win.flashFrame(true);
    // A Mac bounces the Dock icon until Foorsa is brought to the front.
    let bounce = null;
    if (IS_MAC && app.dock) { try { bounce = app.dock.bounce('critical'); } catch { /* no Dock */ } }
    win.once('focus', () => {
      win.flashFrame(false);
      if (bounce !== null && app.dock) { try { app.dock.cancelBounce(bounce); } catch { /* already stopped */ } }
    });
    showNotification(payload, () => reveal(tw));
    return true;
  });
}

/* ---------- permissions for the Foorsa website ---------- */

function setupPermissions() {
  const ses = session.fromPartition(partition);
  ses.registerPreloadScript({ type: 'frame', id: 'foorsa-bridge', filePath: path.join(__dirname, 'preload.js'), matches: [`${HOME}/*`] });
  ses.setPermissionCheckHandler((contents, permission, origin) => {
    if (!contents || !isTrusted(contents.getURL()) || !isTrusted(origin)) return false;
    if (ALWAYS_ALLOWED.has(permission)) return true;
    const group = ASKED[permission];
    return !!group && settings.granted(group);
  });
  ses.setPermissionRequestHandler(async (contents, permission, callback, details) => {
    // Frames of home.foorsa.ma itself are allowed (MFC's office phone runs in /phone-frame inside the
    // MFC page); a frame from any other website is refused, because its URL is not home.foorsa.ma.
    if (!isTrusted(contents.getURL()) || !isTrusted(details.requestingUrl)) return callback(false);
    if (ALWAYS_ALLOWED.has(permission)) return callback(true);
    const group = ASKED[permission];
    if (!group) return callback(false);
    if (settings.granted(group)) return callback(true);
    if (!pendingPermissions.has(group)) {
      const found = tabs.find(contents);
      const owner = found ? found.tw.win : null;
      const options = {
        type: 'question', title: 'Foorsa permissions', message: ASK_TEXT[group],
        detail: 'Foorsa will remember your answer. You can review it anytime under Foorsa › Permissions & security.',
        buttons: ['Allow', 'Cancel'], defaultId: 0, cancelId: 1
      };
      const ask = owner && !owner.isDestroyed() ? dialog.showMessageBox(owner, options) : dialog.showMessageBox(options);
      pendingPermissions.set(group, ask.then(({ response }) => {
        if (response === 0) settings.grant(group);
        return response === 0;
      }));
    }
    try { callback(await pendingPermissions.get(group)); }
    finally { pendingPermissions.delete(group); }
  });
}

/* ---------- Windows integration: shortcuts, start with Windows ---------- */

function runningFromTemp() {
  if (!IS_WIN) return false;
  const exe = path.resolve(process.execPath).toLowerCase();
  const temp = path.resolve(app.getPath('temp')).toLowerCase();
  return exe.startsWith(temp + path.sep);
}
function shortcutPath(where) {
  return where === 'desktop'
    ? path.join(app.getPath('desktop'), 'Foorsa.lnk')
    : path.join(app.getPath('appData'), 'Microsoft', 'Windows', 'Start Menu', 'Programs', 'Foorsa.lnk');
}
function writeShortcut(where) {
  if (!IS_WIN || !app.isPackaged || runningFromTemp()) return false;
  const file = shortcutPath(where);
  try {
    fs.mkdirSync(path.dirname(file), { recursive: true });
    return shell.writeShortcutLink(file, 'create', {
      target: process.execPath, cwd: path.dirname(process.execPath), description: 'Foorsa',
      icon: process.execPath, iconIndex: 0, appUserModelId: AUMID, toastActivatorClsid: TOAST_CLSID
    });
  } catch { return false; }
}
// Windows only shows notifications for apps that have a Start menu shortcut carrying their app ID.
function ensureStartMenuShortcut() {
  if (!IS_WIN || !app.isPackaged || runningFromTemp()) return false;
  try {
    const link = shell.readShortcutLink(shortcutPath('start'));
    if (path.resolve(link.target).toLowerCase() === path.resolve(process.execPath).toLowerCase() &&
        link.appUserModelId === AUMID && (link.toastActivatorClsid || '').toUpperCase() === TOAST_CLSID) return true;
  } catch { /* missing or unreadable: recreate below */ }
  return writeShortcut('start');
}
// "Start with Windows" on Windows, "Open at login" on a Mac. On a Mac the login item cannot carry
// --hidden, so Foorsa asks macOS whether it was opened at login instead (see openedAtLogin).
function startsWithWindows() {
  if (IS_MAC && !app.isPackaged) return false;
  try { return app.getLoginItemSettings(IS_WIN ? { args: LOGIN_ARGS } : undefined).openAtLogin; }
  catch { return false; }
}
function openedAtLogin() {
  if (!IS_MAC || !app.isPackaged) return false;
  try { return app.getLoginItemSettings().wasOpenedAtLogin === true; } catch { return false; }
}
function setStartWithWindows(on) {
  if (IS_MAC && !app.isPackaged) { buildMenus(); return false; } // would register Electron itself
  try {
    if (IS_WIN) app.setLoginItemSettings({ openAtLogin: !!on, args: LOGIN_ARGS });
    else app.setLoginItemSettings({ openAtLogin: !!on });
  } catch { /* not supported on this system */ }
  buildMenus();
  return startsWithWindows();
}
// If "Start with Windows" was turned on from another copy of Foorsa (e.g. the old zip), point it at this one.
function moveStartupEntryHere() {
  if (!IS_WIN || !app.isPackaged || runningFromTemp()) return;
  try {
    const { launchItems = [] } = app.getLoginItemSettings({ args: LOGIN_ARGS });
    const entry = launchItems.find(item => item.name === AUMID && item.scope === 'user');
    if (entry && path.resolve(entry.path).toLowerCase() !== path.resolve(process.execPath).toLowerCase()) {
      app.setLoginItemSettings({ openAtLogin: true, args: LOGIN_ARGS, enabled: entry.enabled !== false });
    }
  } catch { /* leave it as it is */ }
}
function mediaAccess() {
  const read = type => {
    if (!IS_WIN && !IS_MAC) return 'unknown';
    try { return systemPreferences.getMediaAccessStatus(type); } catch { return 'unknown'; }
  };
  return { microphone: read('microphone'), camera: read('camera') };
}

// macOS asks once per app before the microphone or camera can be used; this shows those two system prompts.
async function askMacMedia() {
  if (!IS_MAC) return mediaAccess();
  for (const type of ['microphone', 'camera']) {
    try { if (systemPreferences.getMediaAccessStatus(type) === 'not-determined') await systemPreferences.askForMediaAccess(type); }
    catch { /* not available here */ }
  }
  return mediaAccess();
}
function touchIdAvailable() {
  if (!IS_MAC) return false;
  try { return systemPreferences.canPromptTouchID(); } catch { return false; }
}
// Throws if Touch ID is cancelled or fails; macOS shows the fingerprint prompt itself.
async function askTouchID(reason) {
  if (!touchIdAvailable()) throw new Error('Touch ID is not available');
  await systemPreferences.promptTouchID(reason);
}
// Offered once, on the first start of a Mac copy opened from Downloads or the disk image.
async function offerMoveToApplications() {
  if (!IS_MAC || !app.isPackaged || process.mas || settings.get().moveToApplicationsOffered) return;
  let inApplications = true;
  try { inApplications = app.isInApplicationsFolder(); } catch { return; }
  settings.update(s => { s.moveToApplicationsOffered = true; });
  if (inApplications) return;
  const { response } = await dialog.showMessageBox({
    type: 'question', buttons: ['Move to Applications', 'Not now'], defaultId: 0, cancelId: 1,
    message: 'Move Foorsa to your Applications folder?',
    detail: 'Foorsa works best from Applications: it can open at login and stays where Launchpad and Spotlight find it.'
  });
  if (response !== 0) return;
  try { app.moveToApplicationsFolder(); } catch (error) {
    await dialog.showMessageBox({ type: 'warning', message: 'Foorsa couldn’t move itself.',
      detail: 'Drag Foorsa from this window into Applications, then open it from there.' });
  }
}

/* ---------- setup and lock screens (local pages served under home.foorsa.ma/__desktop/) ---------- */

function setupDesktopUI() {
  const ui = session.fromPartition(UI_PARTITION);
  const types = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8',
    '.css': 'text/css; charset=utf-8', '.svg': 'image/svg+xml' };
  ui.protocol.handle('https', async request => {
    try {
      const url = new URL(request.url);
      const name = url.pathname.slice('/__desktop/'.length);
      if (url.origin === HOME && url.pathname.startsWith('/__desktop/') && /^[a-z-]+\.(html|js|css|svg)$/.test(name)) {
        const body = await fs.promises.readFile(path.join(__dirname, 'desktop', name));
        return new Response(body, { headers: { 'content-type': types[path.extname(name)], 'cache-control': 'no-store' } });
      }
    } catch { /* fall through */ }
    return new Response('Not found', { status: 404 });
  });
  ui.protocol.handle('http', () => new Response('Blocked', { status: 403 }));
  const setupAsks = (contents, permission) => alive(setupWindow) && contents === setupWindow.webContents &&
    ['media', 'geolocation', 'geolocation-approximate'].includes(permission);
  ui.setPermissionCheckHandler((contents, permission) => !!contents && setupAsks(contents, permission));
  ui.setPermissionRequestHandler((contents, permission, callback) => callback(setupAsks(contents, permission)));
}
function uiWindow(url, { width, height, parent, modal = false, title = 'Foorsa' }) {
  const win = new BrowserWindow({
    title, width, height, resizable: false, maximizable: false, fullscreenable: false, show: false,
    icon, backgroundColor: '#ffffff', autoHideMenuBar: true, parent, modal,
    webPreferences: { preload: path.join(__dirname, 'desktop-preload.js'), partition: UI_PARTITION,
      contextIsolation: true, nodeIntegration: false, sandbox: true, webSecurity: true, spellcheck: false }
  });
  win.removeMenu();
  win.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
  win.webContents.on('will-navigate', event => event.preventDefault());
  win.once('ready-to-show', () => { win.show(); win.focus(); });
  win.loadURL(url).catch(() => {});
  return win;
}
function openSetup() {
  if (locked) { showLock(); return; }
  if (alive(setupWindow)) { setupWindow.show(); setupWindow.focus(); return; }
  const parent = alive(mainWindow) && mainWindow.win.isVisible() ? mainWindow.win : undefined;
  const room = screen.getPrimaryDisplay().workAreaSize.height - 40;
  setupWindow = uiWindow(SETUP_URL, { width: 580, height: Math.max(560, Math.min(760, room)), parent, modal: !!parent, title: 'Set up Foorsa' });
  setupWindow.on('closed', () => {
    setupWindow = null;
    if (!settings.get().setupDone) settings.update(s => { s.setupDone = true; });
    buildMenus();
    if (holdMain) {
      holdMain = false;
      if (mainReady && !startHidden) reveal(mainWindow);
    }
  });
}
function lockEnabled() {
  const lock = settings.get().lock;
  if (lock.enabled !== true) return false;
  // A Touch ID lock copied to a computer without Touch ID (or a Windows Hello key on a Mac) can never be opened.
  return lock.method === 'touchid' ? IS_MAC : !IS_MAC;
}
function lockMethod() { return settings.get().lock.method === 'touchid' ? 'touchid' : 'webauthn'; }
function showLock() {
  if (alive(lockWindow)) { lockWindow.show(); lockWindow.focus(); return; }
  lockWindow = uiWindow(LOCK_URL, { width: 420, height: 520, title: 'Foorsa is locked' });
  lockWindow.on('closed', () => { lockWindow = null; });
}
// showScreen: true when the person chose "Lock Foorsa" or comes back after a week away; false to only hide.
// in which case Foorsa just hides and asks for Windows Hello the next time it is opened.
// Foorsa stays unlocked while it is used: the Mac or PC sleeping or locking its screen does not lock it.
// It locks itself only after a week without use (and when the person chooses "Lock Foorsa").
const IDLE_LOCK_MS = (!app.isPackaged && Number(process.env.FOORSA_TEST_IDLE_LOCK_MS)) || 7 * 24 * 60 * 60 * 1000;
let lastUsedSaved = 0;
function markUsed() {
  const now = Date.now();
  if (now - lastUsedSaved < 10 * 60 * 1000 && !(!app.isPackaged && process.env.FOORSA_TEST_IDLE_LOCK_MS)) return;
  lastUsedSaved = now;
  settings.update(s => { s.lastUsedAt = now; });
}
function unusedTooLong() {
  const last = settings.get().lastUsedAt;
  return !!last && Date.now() - last > IDLE_LOCK_MS;
}
// Called when Foorsa comes back (opened, woken, focused): locks only after a week away.
function lockIfUnused() {
  if (locked || !lockEnabled() || !unusedTooLong()) { if (!locked) markUsed(); return; }
  lockNow(true);
}
function lockNow(showScreen) {
  if (!lockEnabled()) return;
  locked = true; updateToasts();
  for (const tw of tabs.windows()) {
    if (tw.win.isVisible()) { pendingReveal.add(tw); tw.win.hide(); }
  }
  if (alive(setupWindow)) setupWindow.close();
  if (showScreen) showLock();
}
function unlock() {
  locked = false; updateToasts();
  lastUsedSaved = 0; markUsed();
  const targets = [...pendingReveal].filter(alive);
  pendingReveal.clear();
  if (!targets.length && alive(mainWindow)) targets.push(mainWindow);
  if (alive(lockWindow)) lockWindow.close();
  targets.forEach(reveal);
}
function b64(value, max = 8192) {
  if (typeof value !== 'string' || value.length > max || !/^[A-Za-z0-9_-]*$/.test(value)) throw new Error('Invalid data');
  return Buffer.from(value, 'base64url');
}
// Checks the Windows Hello answer against the key saved when the lock was turned on.
function verifyUnlock(answer) {
  const lock = settings.get().lock;
  if (lock.method === 'touchid') return false;
  const challenge = lockChallenge;
  lockChallenge = null;
  if (!lock.enabled || !challenge || Date.now() - challenge.at > 120000 || !answer) return false;
  if (answer.credentialId !== lock.credentialId) return false;
  const authData = b64(answer.authenticatorData);
  const clientData = b64(answer.clientDataJSON);
  const signature = b64(answer.signature);
  const client = JSON.parse(clientData.toString('utf8'));
  if (client.type !== 'webauthn.get' || client.challenge !== challenge.value || client.origin !== HOME) return false;
  const rpIdHash = crypto.createHash('sha256').update(new URL(HOME).hostname).digest();
  if (authData.length < 37 || !authData.subarray(0, 32).equals(rpIdHash)) return false;
  const flags = authData[32];
  if (!(flags & 0x01) || !(flags & 0x04)) return false; // user present + verified (fingerprint, face or PIN)
  const key = crypto.createPublicKey({ key: b64(lock.publicKey), format: 'der', type: 'spki' });
  const signed = Buffer.concat([authData, crypto.createHash('sha256').update(clientData).digest()]);
  return crypto.verify('sha256', signed, key, signature);
}
function fromUI(event, allowed) {
  const pages = { setup: [setupWindow, SETUP_URL], lock: [lockWindow, LOCK_URL] };
  const ok = allowed.some(name => {
    const [win, url] = pages[name];
    return alive(win) && event.sender === win.webContents && event.senderFrame === event.sender.mainFrame &&
      event.senderFrame.url === url;
  });
  if (!ok) throw new Error('Untrusted request');
}
function setupDesktopIPC() {
  ipcMain.handle('desktop:state', e => {
    fromUI(e, ['setup', 'lock']);
    const s = settings.get();
    return {
      version: VERSION, platform: PLATFORM, runningFromTemp: runningFromTemp(),
      outsideApplications: IS_MAC && app.isPackaged && (() => { try { return !app.isInApplicationsFolder(); } catch { return false; } })(),
      touchId: touchIdAvailable(),
      permissions: { ...s.permissions }, startWithWindows: startsWithWindows(), media: mediaAccess(),
      notificationsSupported: Notification.isSupported(),
      lock: { enabled: lockEnabled(), method: lockMethod(), credentialId: lockEnabled() && lockMethod() === 'webauthn' ? s.lock.credentialId : null }
    };
  });
  ipcMain.handle('desktop:media-status', e => { fromUI(e, ['setup']); return mediaAccess(); });
  ipcMain.handle('desktop:ask-media', e => { fromUI(e, ['setup']); return askMacMedia(); });
  ipcMain.handle('desktop:grant', (e, group) => {
    fromUI(e, ['setup']);
    if (group !== 'media' && group !== 'location') throw new Error('Unknown permission');
    settings.grant(group); return true;
  });
  ipcMain.handle('desktop:notifications', (e, options) => {
    fromUI(e, ['setup']);
    const shortcut = IS_WIN ? ensureStartMenuShortcut() : null;
    const startup = setStartWithWindows(!!(options && options.startWithWindows));
    settings.grant('notifications');
    const shown = showNotification({ title: 'Foorsa', body: 'Notifications are on. Calls and messages will show up here.' },
      () => reveal(mainWindow));
    return { shortcut, startWithWindows: startup, shown };
  });
  ipcMain.handle('desktop:start-with-windows', (e, on) => { fromUI(e, ['setup']); return setStartWithWindows(on === true); });
  ipcMain.handle('desktop:open-settings', (e, page) => {
    fromUI(e, ['setup', 'lock']);
    if (!Object.hasOwn(SETTINGS_PAGES, page)) return false;
    shell.openExternal(SETTINGS_PAGES[page]).catch(() => {});
    return true;
  });
  ipcMain.handle('desktop:set-lock', async (e, value) => {
    fromUI(e, ['setup']);
    if (!value || value.enabled !== true) {
      settings.update(s => { s.lock = { enabled: false }; });
    } else if (value.method === 'touchid') {
      if (!IS_MAC) throw new Error('Touch ID is only on a Mac');
      await askTouchID('turn on the Foorsa lock'); // proves Touch ID works before relying on it
      settings.update(s => { s.lock = { enabled: true, method: 'touchid' }; });
    } else {
      if (IS_MAC) throw new Error('Use Touch ID on a Mac');
      b64(value.credentialId, 2048);
      crypto.createPublicKey({ key: b64(value.publicKey), format: 'der', type: 'spki' });
      if (value.alg !== -7 && value.alg !== -257) throw new Error('Unsupported key type');
      settings.update(s => {
        s.lock = { enabled: true, credentialId: value.credentialId, publicKey: value.publicKey, alg: value.alg };
      });
    }
    buildMenus();
    return lockEnabled();
  });
  ipcMain.handle('desktop:finish', e => {
    fromUI(e, ['setup']);
    settings.update(s => { s.setupDone = true; });
    if (alive(setupWindow)) setupWindow.close();
    return true;
  });
  ipcMain.handle('desktop:lock-challenge', e => {
    fromUI(e, ['lock']);
    lockChallenge = { value: crypto.randomBytes(32).toString('base64url'), at: Date.now() };
    return lockChallenge.value;
  });
  ipcMain.handle('desktop:unlock-touchid', async e => {
    fromUI(e, ['lock']);
    if (!locked || lockMethod() !== 'touchid') return false;
    try { await askTouchID('unlock Foorsa'); } catch { return false; }
    setImmediate(unlock);
    return true;
  });
  ipcMain.handle('desktop:unlock', (e, answer) => {
    fromUI(e, ['lock']);
    let ok = false;
    try { ok = verifyUnlock(answer); } catch { ok = false; }
    if (ok) setImmediate(unlock); // reply to the lock screen first, then close it
    return ok;
  });
  ipcMain.handle('desktop:sign-out-reset', async e => {
    fromUI(e, ['lock']);
    const { response } = await dialog.showMessageBox(lockWindow, {
      type: 'warning', title: 'Sign out of Foorsa', buttons: ['Sign out', 'Cancel'], defaultId: 1, cancelId: 1,
      message: 'Sign out of Foorsa on this computer?',
      detail: 'This turns off the fingerprint lock and signs you out. You will need your Foorsa login to sign back in.'
    });
    if (response !== 0) return false;
    await session.fromPartition(partition).clearStorageData().catch(() => {});
    settings.update(s => { s.lock = { enabled: false }; });
    app.relaunch(); app.exit(0);
    return true;
  });
  ipcMain.handle('desktop:quit', e => { fromUI(e, ['lock']); app.quit(); return true; });
}

/* ---------- menus ---------- */

function newTab(options = {}) {
  if (locked) { showLock(); return; }
  try { openPage(HOME, { from: tabs.focused() || mainWindow, separate: false, ...options }); }
  catch (error) { dialog.showMessageBox({ message: error.message }).catch(() => {}); }
}
function openExtra() { newTab({ separate: true }); }
// The focused Foorsa window's tab, else the main window's.
function activeContents(win) {
  const tw = (win && tabs.fromWindow(win)) || tabs.focused() || mainWindow;
  const tab = alive(tw) ? tw.activeTab() : null;
  return tab && !tab.wc.isDestroyed() ? tab.wc : null;
}
function closeTabOrWindow() {
  const tw = tabs.focused();
  if (!tw) { const win = BaseWindow.getFocusedWindow(); if (win) win.close(); return; } // setup, lock
  const tab = tw.activeTab();
  if (tab && !tab.pinned) tw.closeTab(tab.id); else tw.win.close();
}
function moveActiveTab() {
  const tw = tabs.focused();
  const tab = tw && tw.activeTab();
  if (tab) tabs.moveToNewWindow(tw, tab);
}
function mergeWindows() { if (alive(mainWindow)) tabs.mergeAll(mainWindow); }
function setNewPagesIn(value) {
  settings.update(s => { s.newPagesIn = value; });
  buildMenus();
}
// The tab overview: every tab of the window as a picture (View > Show All Tabs, Cmd/Ctrl+Shift+\, or three
// fingers held still on a Mac's trackpad for 1.2 s).
function tellNoSplit() {
  const tw = tabs.focused();
  if (tw) dialog.showMessageBox(tw.win, { type: 'info', message: 'This tab isn’t in split view.', detail: 'To put two tabs side by side, open Show All Tabs and drag one tab onto another, or right-click a tab and choose Open in Split View With.', buttons: ['OK'] }).catch(() => {});
}
function showAllTabs() { const tw = tabs.focused(); if (tw && !locked) tabs.showOverview(tw); }
function stepTab(delta) { const tw = tabs.focused(); if (tw) tw.step(delta); }
// View menu items that act on the tab on screen: zoom, screenshots, link, sound.
function tabViewItems(mac) {
  return [
    { label: 'Actual Size', accelerator: 'CmdOrCtrl+0', click: () => tabs.zoomActive(0) },
    { label: 'Zoom In', accelerator: 'CmdOrCtrl+=', click: () => tabs.zoomActive(1) },
    { label: 'Zoom Out', accelerator: 'CmdOrCtrl+-', click: () => tabs.zoomActive(-1) },
    { type: 'separator' },
    { label: mac ? 'Take Screenshot of Tab' : 'Take screenshot of tab', click: () => tabs.screenshotActive('whole') },
    { label: mac ? 'Screenshot an Area…' : 'Screenshot an area…', accelerator: 'CmdOrCtrl+Shift+S', click: () => tabs.screenshotActive('area') },
    { type: 'separator' },
    { label: mac ? 'Copy Link' : 'Copy link', click: () => tabs.copyActiveLink() },
    ...(mac ? [{ label: 'Swipe to Go Back and Forward', type: 'checkbox', checked: swipeOn(), click: item => setSwipe(item.checked) }] : []),
    { label: mac ? 'Mute / Unmute Tab' : 'Mute / unmute tab', click: () => tabs.muteActive() }
  ];
}
function tabItems(mac) {
  const separate = separateWindows();
  return [
    { label: mac ? 'Show All Tabs' : 'Show all tabs', accelerator: 'CmdOrCtrl+Shift+\\', click: showAllTabs },
    { type: 'separator' },
    { label: mac ? 'Separate Split View' : 'Separate split view', click: () => { if (!tabs.separateActive()) tellNoSplit(); } },
    { label: mac ? 'Swap Split View Sides' : 'Swap split view sides', click: () => { if (!tabs.swapActive()) tellNoSplit(); } },
    { label: mac ? 'Switch Split Layout (Side by Side / Top and Bottom)' : 'Switch split layout (side by side / top and bottom)', click: () => { if (!tabs.turnActive()) tellNoSplit(); } },
    { type: 'separator' },
    { label: mac ? 'Show Next Tab' : 'Next tab', accelerator: 'Ctrl+Tab', registerAccelerator: false, click: () => stepTab(1) },
    { label: mac ? 'Show Previous Tab' : 'Previous tab', accelerator: 'Ctrl+Shift+Tab', registerAccelerator: false, click: () => stepTab(-1) },
    { type: 'separator' },
    { label: mac ? 'Move Tab to New Window' : 'Move tab to new window', click: moveActiveTab },
    { label: mac ? 'Merge All Windows' : 'Merge all windows', click: mergeWindows },
    { type: 'separator' },
    { label: mac ? 'Open New Pages In' : 'Open new pages in', submenu: [
      { label: mac ? 'Tabs' : 'Tabs (this window)', type: 'radio', checked: !separate, click: () => setNewPagesIn('tabs') },
      { label: mac ? 'Separate Windows' : 'Separate windows', type: 'radio', checked: separate, click: () => setNewPagesIn('windows') }
    ] }
  ];
}
function reloadWindow(win) {
  const wc = activeContents(win);
  if (!wc) return;
  if (isTrusted(wc.getURL())) wc.reload(); else wc.loadURL(HOME).catch(() => {});
}
function goHome(win) { const wc = activeContents(win); if (wc) wc.loadURL(HOME).catch(() => {}); }
function testNotification() {
  showNotification({ title: 'Foorsa', body: 'Desktop notifications are working.' }, () => reveal(mainWindow));
}
const ABOUT_DETAIL = IS_MAC
  ? 'Closing the window keeps Foorsa running, so calls and messages still reach you. Use Foorsa › Quit Foorsa (⌘Q) to stop it. Alerts follow System Settings › Notifications › Foorsa.'
  : 'Closing the main window keeps Foorsa running in the system tray. Use Quit to stop it. Incoming calls require the website integration. Windows notification settings can silence alerts.';
/* ---------- updates ---------- */
let updates = null;
function updateItems(mac) {
  const ready = updates && updates.ready;
  if (ready) return [{ label: mac ? `Restart to Update (${ready.version})` : `Restart to update (${ready.version})`, click: restartToUpdate }];
  return [{ label: mac ? 'Check for Updates…' : 'Check for updates…', enabled: !!updates, click: checkNow }];
}
async function checkNow() {
  if (!updates) return;
  const ready = await updates.check();
  if (!ready) dialog.showMessageBox({ type: 'info', message: 'Foorsa is up to date', detail: `You have version ${VERSION}.` }).catch(() => {});
}
function restartToUpdate() {
  if (!updates || !updates.ready) return;
  restartingForUpdate = true;
  app.quit();
}
let restartingForUpdate = false;
function updateReady(ready) {
  buildMenus();
  const body = `Foorsa ${ready.version} is ready. It installs when you restart Foorsa.`;
  if (IS_MAC && macNotifier()) sendNotifier({ cmd: 'show', id: 'foorsa-update', title: 'Update ready', body, silent: true });
  else showNotification({ title: 'Update ready', body: `${body} Click to restart now.` }, restartToUpdate);
}
function setupUpdates() {
  // The Mac App Store copy (TestFlight, desktop/mas) is updated by the App Store, never by Foorsa.
  if (process.mas) return;
  const testFeed = !app.isPackaged && process.env.FOORSA_TEST_UPDATE_FEED;
  if (!app.isPackaged && !testFeed) return;
  if (!IS_MAC && !IS_WIN) return;
  updates = updater.create({ version: VERSION, platform: PLATFORM, feedURL: testFeed || undefined,
    dir: (!app.isPackaged && process.env.FOORSA_TEST_UPDATE_DIR) || undefined, onReady: updateReady,
    log: (...a) => { if (!app.isPackaged) console.log('[updater]', ...a); } });
  updates.start();
  // Installed as Foorsa quits: right away for "Restart to update", otherwise the next time it is opened.
  app.on('will-quit', () => { if (updates && updates.ready && !(!app.isPackaged && process.env.FOORSA_TEST_NO_INSTALL)) updates.install(restartingForUpdate); });
  buildMenus();
}
function about() { dialog.showMessageBox({ message: `Foorsa Desktop ${VERSION}`, detail: ABOUT_DETAIL }).catch(() => {}); }

function macMenu() {
  return [
    { label: 'Foorsa', submenu: [
      { label: 'About Foorsa', click: about },
      ...updateItems(true),
      { type: 'separator' },
      { label: 'Permissions & Security…', accelerator: 'Cmd+,', click: openSetup },
      { label: 'Lock Foorsa', accelerator: 'Cmd+Ctrl+L', enabled: lockEnabled(), click: () => lockNow(true) },
      { label: 'Open at Login', type: 'checkbox', checked: startsWithWindows(), enabled: app.isPackaged,
        click: item => setStartWithWindows(item.checked) },
      { type: 'separator' }, { role: 'services' },
      { type: 'separator' }, { role: 'hide', label: 'Hide Foorsa' }, { role: 'hideOthers' }, { role: 'unhide' },
      { type: 'separator' }, { role: 'quit', label: 'Quit Foorsa' }
    ] },
    { label: 'File', submenu: [
      { label: 'New Tab', accelerator: 'Cmd+T', click: () => newTab() },
      { label: 'New Window', accelerator: 'Cmd+N', click: openExtra },
      { label: 'Open Call Window', accelerator: 'Cmd+Shift+C', click: () => createWindow(HOME, 'call') },
      { type: 'separator' },
      { label: 'Close Tab', accelerator: 'Cmd+W', click: closeTabOrWindow },
      { label: 'Close Window', accelerator: 'Cmd+Shift+W', click: () => { const win = BaseWindow.getFocusedWindow(); if (win) win.close(); } }
    ] },
    { label: 'Edit', submenu: [
      { role: 'undo' }, { role: 'redo' }, { type: 'separator' },
      { role: 'cut' }, { role: 'copy' }, { role: 'paste' }, { role: 'pasteAndMatchStyle' }, { role: 'delete' }, { role: 'selectAll' },
      { type: 'separator' },
      { label: 'Speech', submenu: [{ role: 'startSpeaking' }, { role: 'stopSpeaking' }] }
    ] },
    { label: 'View', submenu: [
      { label: 'Reload', accelerator: 'Cmd+R', click: (_item, win) => reloadWindow(win) },
      { label: 'Home', accelerator: 'Cmd+Shift+H', click: (_item, win) => goHome(win) },
      { type: 'separator' },
      ...tabViewItems(true),
      { type: 'separator' }, { role: 'togglefullscreen' }
    ] },
    { role: 'window', submenu: [
      { role: 'minimize' }, { role: 'zoom' }, { type: 'separator' },
      ...tabItems(true),
      { type: 'separator' }, { role: 'front' }
    ] },
    { role: 'help', submenu: [{ label: 'Test Desktop Notification', click: testNotification }] }
  ];
}
function windowsMenu() {
  return [
    { label: 'Foorsa', submenu: [
      { label: 'New tab', accelerator: 'CmdOrCtrl+T', click: () => newTab() },
      { label: 'New window', accelerator: 'CmdOrCtrl+N', click: openExtra },
      { label: 'Open call window', accelerator: 'CmdOrCtrl+Shift+C', click: () => createWindow(HOME, 'call') },
      { label: 'Close tab', accelerator: 'CmdOrCtrl+W', click: closeTabOrWindow },
      { label: 'Home', accelerator: 'Alt+Home', click: (_item, win) => goHome(win) },
      { type: 'separator' },
      { label: 'Permissions & security…', click: openSetup },
      { label: 'Lock Foorsa', accelerator: 'CmdOrCtrl+L', enabled: lockEnabled(), click: () => lockNow(true) },
      { type: 'separator' },
      { label: 'Start with Windows', type: 'checkbox', checked: startsWithWindows(),
        click: item => setStartWithWindows(item.checked) },
      { type: 'separator' }, { role: 'quit' }
    ] },
    { label: 'Edit', submenu: [{ role: 'undo' }, { role: 'redo' }, { type: 'separator' }, { role: 'cut' }, { role: 'copy' }, { role: 'paste' }, { role: 'selectAll' }] },
    { label: 'View', submenu: [
      { label: 'Reload', accelerator: 'CmdOrCtrl+R', click: (_item, win) => reloadWindow(win) },
      { type: 'separator' },
      ...tabViewItems(false),
      { type: 'separator' }, { role: 'togglefullscreen' }
    ] },
    { label: 'Tabs', submenu: tabItems(false) },
    { label: 'Help', submenu: [
      { label: 'Test desktop notification', click: testNotification },
      ...updateItems(false),
      { label: 'About Foorsa Desktop', click: about }
    ] }
  ];
}
function buildMenus() {
  if (!app.isReady()) return;
  Menu.setApplicationMenu(Menu.buildFromTemplate(IS_MAC ? macMenu() : windowsMenu()));
  const shortcuts = [
    { label: 'Open Foorsa', click: () => reveal(mainWindow) },
    { label: IS_MAC ? 'New Tab' : 'New tab', click: () => newTab() },
    { label: IS_MAC ? 'New Window' : 'New window', click: openExtra },
    { label: IS_MAC ? 'Permissions & Security…' : 'Permissions & security…', click: openSetup },
    { label: 'Lock Foorsa', enabled: lockEnabled(), click: () => lockNow(true) }
  ];
  const update = updates && updates.ready ? [{ type: 'separator' }, ...updateItems(IS_MAC)] : [];
  if (tray) tray.setContextMenu(Menu.buildFromTemplate([...shortcuts, ...update, { type: 'separator' }, { label: 'Quit Foorsa', click: () => app.quit() }]));
  // The Dock adds its own Quit and Options, so its menu carries only Foorsa's shortcuts.
  if (IS_MAC && app.dock) { try { app.dock.setMenu(Menu.buildFromTemplate(shortcuts)); } catch { /* no Dock */ } }
}

/* ---------- start ---------- */

if (IS_MAC) app.setName('Foorsa');
// Background pages slow their timers to once a second, never to Chromium's once a minute: live
// connections (calls, the team chat, MFC) keep their heartbeats.
app.commandLine.appendSwitch('disable-features', 'IntensiveWakeUpThrottling');
if (!app.requestSingleInstanceLock()) app.quit();
else {
  if (IS_WIN) app.setAppUserModelId(AUMID);
  if (IS_WIN) { try { app.setToastActivatorCLSID(TOAST_CLSID); } catch { /* older Electron */ } }
  app.on('second-instance', () => { if (mainWindow) reveal(mainWindow); });
  app.on('before-quit', () => { quitting = true; });
  app.on('will-quit', () => { if (voice) voice.close(); });
  app.on('second-instance', (_event, argv) => { const link = (argv || []).find(a => typeof a === 'string' && a.startsWith('foorsa-desktop://')); if (link) passkeyAnswer(link); });
  app.whenReady().then(async () => {
    await offerMoveToApplications(); // relaunches from Applications if the person agrees
    if (openedAtLogin()) startHidden = true;
    if (IS_MAC) {
      try { app.setAboutPanelOptions({ applicationName: 'Foorsa', applicationVersion: VERSION, copyright: '© 2026 Foorsa' }); } catch { /* older macOS */ }
    }
    const firstRun = !settings.get().setupDone;
    // Locked at start only after a week without use; otherwise Foorsa opens as it was left.
    locked = lockEnabled() && unusedTooLong();
    if (!locked) markUsed();
    holdMain = firstRun && !startHidden;
    setupPermissions(); setupDesktopUI(); setupIPC(); setupNotices(); setupToasts(); setupPasskeys(); setupUpdates(); setupDesktopIPC(); setupTabs();
    if (IS_MAC) macNotifier(); // started now so the trackpad gesture works before any notification
    ensureStartMenuShortcut();
    moveStartupEntryHere();
    if (firstRun && !settings.get().desktopShortcutOffered) {
      writeShortcut('desktop');
      settings.update(s => { s.desktopShortcutOffered = true; });
    }
    createWindow(HOME, 'main');
    try {
      if (IS_MAC) {
        // A black-and-clear "template" image: macOS tints it to match a light or dark menu bar.
        const mark = nativeImage.createFromPath(path.join(__dirname, '../assets/trayTemplate.png'));
        mark.setTemplateImage(true);
        tray = new Tray(mark);
        tray.setToolTip('Foorsa');
      } else {
        tray = new Tray(nativeImage.createFromPath(icon).resize({ width: 32, height: 32 }));
        tray.setToolTip('Foorsa — running in the background');
        tray.on('double-click', () => reveal(mainWindow));
      }
    } catch { tray = null; }
    buildMenus();
    if (holdMain) openSetup();
    // Sleeping or locking the computer does not lock Foorsa; coming back after a week away does.
    for (const event of ['resume', 'unlock-screen']) { try { powerMonitor.on(event, lockIfUnused); } catch { /* not supported here */ } }
    setInterval(() => { if (BaseWindow.getFocusedWindow && BaseWindow.getFocusedWindow()) lockIfUnused(); }, 5 * 60 * 1000).unref?.();
  });
  // A Mac app keeps running with no window open; Windows quits unless the tray is holding it.
  app.on('window-all-closed', () => { if (!IS_MAC) app.quit(); });
  // Clicking the Dock icon brings the main window back.
  app.on('activate', () => {
    if (!app.isReady()) return;
    if (alive(mainWindow)) reveal(mainWindow);
    else if (locked) showLock();
    else createWindow(HOME, 'main');
  });
}
