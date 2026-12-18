'use strict';
// Small persisted settings store for the desktop app (lives in the user's app data folder, not in the app files).
const { app } = require('electron');
const fs = require('node:fs');
const path = require('node:path');

const GROUPS = ['media', 'location', 'notifications'];
let state = null;

function file() {
  return path.join(app.getPath('userData'), 'desktop-settings.json');
}

function clean(raw) {
  const value = raw && typeof raw === 'object' ? raw : {};
  const permissions = {};
  for (const group of GROUPS) {
    if (value.permissions && value.permissions[group] === 'granted') permissions[group] = 'granted';
  }
  const lock = { enabled: false };
  const l = value.lock;
  if (l && l.enabled === true && typeof l.credentialId === 'string' && typeof l.publicKey === 'string' &&
      (l.alg === -7 || l.alg === -257)) {
    Object.assign(lock, { enabled: true, credentialId: l.credentialId, publicKey: l.publicKey, alg: l.alg });
  } else if (l && l.enabled === true && l.method === 'touchid') {
    // macOS: Touch ID is checked by the system itself, so there is no key to keep.
    Object.assign(lock, { enabled: true, method: 'touchid' });
  }
  return {
    version: 1,
    setupDone: value.setupDone === true,
    desktopShortcutOffered: value.desktopShortcutOffered === true,
    moveToApplicationsOffered: value.moveToApplicationsOffered === true,
    // Where pages that open a new tab go: tabs in the same window (like a browser) or separate windows.
    newPagesIn: value.newPagesIn === 'windows' ? 'windows' : 'tabs',
    permissions,
    lock,
    // When Foorsa was last used: it locks itself only after a week without use.
    lastUsedAt: Number.isFinite(value.lastUsedAt) && value.lastUsedAt > 0 ? value.lastUsedAt : 0,
    swipeNavigation: value.swipeNavigation !== false
  };
}

function get() {
  if (!state) {
    try { state = clean(JSON.parse(fs.readFileSync(file(), 'utf8'))); }
    catch { state = clean(null); }
  }
  return state;
}

function save() {
  const target = file();
  fs.mkdirSync(path.dirname(target), { recursive: true });
  const tmp = `${target}.tmp`;
  fs.writeFileSync(tmp, JSON.stringify(state, null, 2));
  fs.renameSync(tmp, target);
}

function update(change) {
  change(get());
  state = clean(state);
  try { save(); } catch { /* settings are best-effort; the app keeps working */ }
  return state;
}

function granted(group) {
  return get().permissions[group] === 'granted';
}

function grant(group) {
  if (!GROUPS.includes(group)) throw new Error('Unknown permission');
  update(s => { s.permissions[group] = 'granted'; });
}

module.exports = { get, update, granted, grant, GROUPS };
