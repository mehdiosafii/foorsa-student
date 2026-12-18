'use strict';
const api = window.foorsaSetup;
const $ = (selector, root = document) => root.querySelector(selector);
const rows = {
  media: $('#row-media'), notifications: $('#row-notifications'),
  location: $('#row-location'), hello: $('#row-hello')
};
const done = { media: false, notifications: false, location: false, hello: false };
let state = null;
let isWin = false;
let isMac = false;
// The same sentence, as Windows and as a Mac would say it.
const os = (windows, mac) => (isMac ? mac : windows);
let helloAvailable = false;
let finishedAll = false;

function b64u(buffer) {
  let text = '';
  for (const byte of new Uint8Array(buffer)) text += String.fromCharCode(byte);
  return btoa(text).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}
function setStatus(row, text, tone) {
  const el = $('.status', row);
  el.textContent = text || '';
  el.className = `status${tone ? ` ${tone}` : ''}`;
}
function showSettings(row, page) {
  const button = $('[data-settings]', row);
  if (!button) return;
  if (page && (isWin || isMac)) { button.dataset.settings = page; button.hidden = false; }
  else button.hidden = true;
}
function markDone(row, on) {
  $('.allow', row).hidden = on;
  $('.done', row).hidden = !on;
}
function busy(row, on) { $('.allow', row).disabled = on; }

function refreshFooter() {
  const pending = !done.media || !done.notifications || !done.location || (helloAvailable && !done.hello);
  const primary = $('#allow-all');
  if (finishedAll || !pending) {
    primary.textContent = 'Continue to Foorsa';
    primary.dataset.mode = 'finish';
    $('#skip').hidden = true;
  } else {
    primary.textContent = 'Allow all';
    primary.dataset.mode = 'all';
    $('#skip').hidden = false;
  }
}

/* microphone & camera */
function describeMedia(result, os) {
  const row = rows.media;
  const blocked = kind => os[kind] === 'denied' || result[kind] === 'NotAllowedError';
  if (blocked('microphone')) {
    setStatus(row, os('Windows is blocking the microphone for desktop apps. Turn on “Let desktop apps access your microphone”.',
      'macOS is blocking the microphone. Turn on Foorsa in System Settings › Privacy & Security › Microphone, then reopen Foorsa.'), 'warn');
    showSettings(row, 'microphone');
  } else if (result.microphone === 'NotFoundError') {
    setStatus(row, 'No microphone found. Plug in a headset before taking calls.', 'warn');
    showSettings(row, null);
  } else if (blocked('camera')) {
    setStatus(row, os('Microphone is ready. Windows is blocking the camera for desktop apps.',
      'Microphone is ready. macOS is blocking the camera; turn on Foorsa under Privacy & Security › Camera.'), 'warn');
    showSettings(row, 'camera');
  } else if (result.camera === 'NotFoundError') {
    setStatus(row, 'Microphone is ready. No camera found, which is fine for voice calls.', 'good');
    showSettings(row, null);
  } else if (result.microphone === 'NotReadableError' || result.camera === 'NotReadableError') {
    setStatus(row, 'Allowed. Another app is using the microphone or camera right now.', 'warn');
    showSettings(row, null);
  } else if (result.microphone === 'ok') {
    setStatus(row, result.camera === 'ok' ? 'Microphone and camera are ready.' : 'Microphone is ready.', 'good');
    showSettings(row, null);
  } else {
    setStatus(row, 'Allowed. Foorsa couldn’t test your devices just now.', 'warn');
  }
}
async function allowMedia() {
  const row = rows.media;
  busy(row, true);
  setStatus(row, 'Checking your microphone and camera…');
  // A Mac shows its own "Foorsa would like to access the microphone/camera" prompts first.
  if (isMac) { setStatus(row, 'macOS will ask for the microphone and camera…'); await api.askMedia(); }
  const result = {};
  for (const [kind, constraints] of [['microphone', { audio: true }], ['camera', { video: true }]]) {
    try {
      const stream = await navigator.mediaDevices.getUserMedia(constraints);
      stream.getTracks().forEach(track => track.stop());
      result[kind] = 'ok';
    } catch (error) { result[kind] = (error && error.name) || 'Error'; }
  }
  await api.grant('media');
  const os = await api.mediaStatus();
  done.media = true;
  markDone(row, true);
  busy(row, false);
  describeMedia(result, os);
}

/* notifications & calls */
async function allowNotifications() {
  const row = rows.notifications;
  busy(row, true);
  setStatus(row, 'Turning on notifications…');
  const result = await api.enableNotifications({ startWithWindows: $('#start-with-windows').checked });
  done.notifications = true;
  markDone(row, true);
  busy(row, false);
  $('#start-with-windows').checked = !!result.startWithWindows;
  if (result.shortcut === false) {
    setStatus(row, 'Allowed, but Foorsa couldn’t add itself to the Start menu, so Windows may hide its notifications.', 'warn');
  } else if (!result.shown) {
    setStatus(row, os('Windows notifications are turned off on this computer.', 'Notifications aren’t available for Foorsa on this Mac.'), 'warn');
  } else {
    setStatus(row, os('A test notification was sent. If it didn’t appear, check Windows notification settings.',
      'A test notification was sent. If macOS asked, choose Allow. If nothing appeared, turn on Foorsa in System Settings › Notifications.'), 'good');
  }
  showSettings(row, 'notifications');
}

/* location */
function readLocation() {
  return new Promise(resolve => {
    if (!navigator.geolocation) { resolve(-1); return; }
    const guard = setTimeout(() => resolve(3), 30000);
    navigator.geolocation.getCurrentPosition(
      () => { clearTimeout(guard); resolve(0); },
      error => { clearTimeout(guard); resolve(error.code); },
      { enableHighAccuracy: false, timeout: 25000, maximumAge: 600000 });
  });
}
async function allowLocation() {
  const row = rows.location;
  busy(row, true);
  setStatus(row, 'Checking location…');
  await api.grant('location');
  const outcome = await readLocation();
  done.location = true;
  markDone(row, true);
  busy(row, false);
  if (outcome === 0) {
    setStatus(row, 'Location works on this computer.', 'good');
    showSettings(row, null);
  } else if (outcome === 1) {
    setStatus(row, os('Allowed, but Windows location is off or blocked for desktop apps.',
      'Allowed, but Location Services is off or blocked for Foorsa.'), 'warn');
    showSettings(row, 'location');
  } else {
    setStatus(row, os('Allowed, but this computer couldn’t find its location right now. Check that Windows location is on.',
      'Allowed, but this Mac couldn’t find its location right now. Check that Location Services is on.'), 'warn');
    showSettings(row, 'location');
  }
}

/* fingerprint / Windows Hello */
async function detectHello() {
  if (isMac) return !!(state && state.touchId);
  try {
    return !!(window.PublicKeyCredential &&
      await PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable());
  } catch { return false; }
}
async function enableTouchID() {
  const row = rows.hello;
  busy(row, true);
  setStatus(row, 'Touch your fingerprint sensor…');
  try {
    await api.setLock({ enabled: true, method: 'touchid' });
    done.hello = true;
    markDone(row, true);
    $('#hello-off').hidden = false;
    setStatus(row, 'On. Foorsa will ask for your fingerprint when it opens.', 'good');
  } catch {
    setStatus(row, 'Not turned on. Touch ID was cancelled or didn’t recognise the fingerprint.', 'warn');
  } finally { busy(row, false); }
}
async function enableHello() {
  if (isMac) return enableTouchID();
  const row = rows.hello;
  busy(row, true);
  setStatus(row, 'Follow the Windows Hello prompt…');
  try {
    const credential = await navigator.credentials.create({ publicKey: {
      rp: { id: location.hostname, name: 'Foorsa' },
      user: { id: crypto.getRandomValues(new Uint8Array(16)), name: 'foorsa-desktop', displayName: 'Foorsa Desktop unlock' },
      challenge: crypto.getRandomValues(new Uint8Array(32)),
      pubKeyCredParams: [{ type: 'public-key', alg: -7 }, { type: 'public-key', alg: -257 }],
      authenticatorSelection: { authenticatorAttachment: 'platform', userVerification: 'required', residentKey: 'discouraged' },
      timeout: 120000, attestation: 'none'
    } });
    const response = credential.response;
    const publicKey = response.getPublicKey && response.getPublicKey();
    if (!publicKey) throw new Error('No public key');
    await api.setLock({ enabled: true, credentialId: b64u(credential.rawId), publicKey: b64u(publicKey),
      alg: response.getPublicKeyAlgorithm() });
    done.hello = true;
    markDone(row, true);
    $('#hello-off').hidden = false;
    setStatus(row, 'On. Foorsa will ask for your fingerprint, face or PIN when it opens.', 'good');
  } catch (error) {
    setStatus(row, error && error.name === 'NotAllowedError'
      ? 'Not turned on. The Windows Hello prompt was cancelled.'
      : 'Windows Hello couldn’t be set up on this computer.', 'warn');
  } finally { busy(row, false); }
}
async function disableHello() {
  await api.setLock({ enabled: false });
  done.hello = false;
  markDone(rows.hello, false);
  $('#hello-off').hidden = true;
  setStatus(rows.hello, 'Off.', '');
  refreshFooter();
}

/* wiring */
async function step(action) {
  try { await action(); } catch { /* keep going; each row shows its own result */ }
  refreshFooter();
}
async function allowAll() {
  const primary = $('#allow-all');
  primary.disabled = true; $('#skip').disabled = true;
  if (!done.media) await step(allowMedia);
  if (!done.notifications) await step(allowNotifications);
  if (!done.location) await step(allowLocation);
  if (helloAvailable && !done.hello) await step(enableHello);
  finishedAll = true;
  primary.disabled = false; $('#skip').disabled = false;
  refreshFooter();
}

$('.allow', rows.media).addEventListener('click', () => step(allowMedia));
$('.allow', rows.notifications).addEventListener('click', () => step(allowNotifications));
$('.allow', rows.location).addEventListener('click', () => step(allowLocation));
$('.allow', rows.hello).addEventListener('click', () => step(enableHello));
$('#hello-off').addEventListener('click', () => step(disableHello));
$('#start-with-windows').addEventListener('change', event => {
  if (done.notifications) api.setStartWithWindows(event.target.checked).then(on => { event.target.checked = on; });
});
$('#skip').addEventListener('click', () => api.finish());
$('#allow-all').addEventListener('click', event => {
  if (event.currentTarget.dataset.mode === 'finish') api.finish(); else allowAll();
});
document.addEventListener('click', event => {
  const button = event.target.closest('[data-settings]');
  if (button && button.dataset.settings) api.openSettings(button.dataset.settings);
});

(async () => {
  state = await api.state();
  isWin = state.platform === 'win32';
  isMac = state.platform === 'darwin';
  if (isMac) for (const el of document.querySelectorAll('[data-mac]')) el.textContent = el.dataset.mac;
  $('#temp-banner').hidden = !state.runningFromTemp;
  $('#apps-banner').hidden = !state.outsideApplications;
  const p = state.permissions;
  if (p.media === 'granted') {
    done.media = true; markDone(rows.media, true);
    if (state.media.microphone === 'denied' || state.media.camera === 'denied') describeMedia({}, state.media);
  }
  if (p.notifications === 'granted') {
    done.notifications = true; markDone(rows.notifications, true);
    $('#start-with-windows').checked = state.startWithWindows;
    showSettings(rows.notifications, 'notifications');
  }
  if (!state.notificationsSupported) setStatus(rows.notifications, os('Windows notifications aren’t available on this computer.', 'Notifications aren’t available on this Mac.'), 'warn');
  if (p.location === 'granted') { done.location = true; markDone(rows.location, true); }
  helloAvailable = await detectHello();
  if (state.lock.enabled) {
    done.hello = true; markDone(rows.hello, true); $('#hello-off').hidden = false;
    setStatus(rows.hello, 'On.', 'good');
  } else if (!helloAvailable) {
    rows.hello.classList.add('unavailable');
    $('.allow', rows.hello).hidden = true;
    setStatus(rows.hello, os('Windows Hello isn’t set up on this computer.', 'This Mac has no Touch ID, or no fingerprint is set up.'), '');
    showSettings(rows.hello, 'hello');
  }
  refreshFooter();
})();
