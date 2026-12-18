'use strict';
// Bridge for Foorsa's own setup and lock screens only (not exposed to the website).
const { contextBridge, ipcRenderer } = require('electron');
const call = (channel, ...args) => ipcRenderer.invoke(`desktop:${channel}`, ...args);
contextBridge.exposeInMainWorld('foorsaSetup', Object.freeze({
  state: () => call('state'),
  mediaStatus: () => call('media-status'),
  askMedia: () => call('ask-media'),
  grant: group => call('grant', group),
  enableNotifications: options => call('notifications', options),
  setStartWithWindows: on => call('start-with-windows', on),
  openSettings: page => call('open-settings', page),
  setLock: value => call('set-lock', value),
  finish: () => call('finish'),
  lockChallenge: () => call('lock-challenge'),
  unlock: answer => call('unlock', answer),
  unlockTouchID: () => call('unlock-touchid'),
  signOutReset: () => call('sign-out-reset'),
  quit: () => call('quit')
}));
