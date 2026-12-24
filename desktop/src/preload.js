'use strict';
const { contextBridge, ipcRenderer } = require('electron');
contextBridge.exposeInMainWorld('foorsaDesktop', Object.freeze({
  version: '1.5.0',
  openWindow: (url = '/') => ipcRenderer.invoke('foorsa:window', url),
  openCall: (url = '/') => ipcRenderer.invoke('foorsa:call', url),
  notify: (notification) => ipcRenderer.invoke('foorsa:notify', notification),
  incomingCall: (call) => ipcRenderer.invoke('foorsa:incoming-call', call),
  // Brings this Foorsa window to the front, even from the tray (used when a notification is clicked).
  showWindow: () => ipcRenderer.invoke('foorsa:show-window'),
  // Tells Foorsa a notification the page showed appeared or went away (the unread badge, the call popup).
  notice: (kind, info) => ipcRenderer.send('foorsa:notice', kind, info),
  // A passkey request the browser answers for this page (a Mac app cannot use the person's passkeys itself).
  passkey: (kind, publicKey) => ipcRenderer.invoke('foorsa:passkey', kind, publicKey),
  // Signs in with Google or a passkey in the default browser, where the person's accounts and
  // passkeys already are; the browser hands the sign-in back and this tab opens signed in.
  signInInBrowser: method => ipcRenderer.invoke('foorsa:browser-sign-in', method),
  cancelBrowserSignIn: () => ipcRenderer.send('foorsa:browser-sign-in-cancel'),
  // Voice cleaning (voice.js): whether this computer can do it now ('state'), and getting it ready ('prepare').
  voice: what => ipcRenderer.invoke('foorsa:voice', what === 'prepare' ? 'prepare' : 'state'),
  // Foorsa hands back what happened to a notification it showed for the page: 'click', 'close', or
  // 'reply' with the text typed in the notification.
  onNotice: callback => {
    if (typeof callback !== 'function') return;
    ipcRenderer.on('foorsa:notice-event', (_event, id, kind, text) => {
      if (typeof id !== 'string') return;
      if (kind === 'click' || kind === 'close') callback(id, kind);
      else if (kind === 'reply' && typeof text === 'string') callback(id, kind, text);
    });
  }
}));
// A Foorsa page (or one framed in it) opens a line of its own to the voice program. The app checks the page again.
window.addEventListener('message', event => {
  if (event.data === 'foorsa:voice-port' && event.origin === location.origin && event.ports.length === 1) ipcRenderer.postMessage('foorsa:voice-port', null, [event.ports[0]]);
});
