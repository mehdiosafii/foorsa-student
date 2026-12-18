'use strict';
const api = window.foorsaSetup;
const statusEl = document.getElementById('status');
let state = null;
let working = false;
let tried = false;

function b64u(buffer) {
  let text = '';
  for (const byte of new Uint8Array(buffer)) text += String.fromCharCode(byte);
  return btoa(text).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}
function fromB64u(value) {
  let text = value.replace(/-/g, '+').replace(/_/g, '/');
  while (text.length % 4) text += '=';
  return Uint8Array.from(atob(text), c => c.charCodeAt(0));
}
function say(text) { statusEl.textContent = text || ''; }

function isTouchID() { return !!state && state.lock.method === 'touchid'; }
async function unlockTouchID() {
  const ok = await api.unlockTouchID();
  if (!ok) say('Not unlocked. Click Unlock to try again.');
}
async function unlock() {
  if (working) return;
  working = true;
  say('');
  try {
    if (!state) state = await api.state();
    if (isTouchID()) { await unlockTouchID(); return; }
    const challenge = await api.lockChallenge();
    const assertion = await navigator.credentials.get({ publicKey: {
      challenge: fromB64u(challenge), rpId: location.hostname, userVerification: 'required', timeout: 120000,
      allowCredentials: [{ type: 'public-key', id: fromB64u(state.lock.credentialId), transports: ['internal'] }]
    } });
    const r = assertion.response;
    const ok = await api.unlock({
      credentialId: b64u(assertion.rawId), authenticatorData: b64u(r.authenticatorData),
      clientDataJSON: b64u(r.clientDataJSON), signature: b64u(r.signature)
    });
    if (!ok) say('That didn’t work. Try again.');
  } catch (error) {
    say(error && error.name === 'NotAllowedError'
      ? 'Cancelled. Click Unlock to try again.'
      : 'Windows Hello isn’t responding. Try again, or use “Can’t unlock?”.');
  } finally { working = false; }
}
// Windows Hello only opens for a focused window, so try automatically once the lock screen has focus.
function autoTry() {
  if (!tried && document.hasFocus()) { tried = true; unlock(); }
}

document.getElementById('unlock').addEventListener('click', unlock);
document.getElementById('reset').addEventListener('click', () => api.signOutReset());
document.getElementById('quit').addEventListener('click', () => api.quit());
window.addEventListener('focus', autoTry);
api.state().then(value => {
  state = value;
  if (isTouchID()) {
    document.getElementById('prompt').textContent = 'Use your fingerprint to continue.';
    document.getElementById('unlock').textContent = 'Unlock with Touch ID';
  }
  autoTry();
});
