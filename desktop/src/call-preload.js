'use strict';
// Bridge for Foorsa's own incoming-call popup only (a local page, never the website).
const { contextBridge, ipcRenderer } = require('electron');
contextBridge.exposeInMainWorld('foorsaCall', Object.freeze({
  onInfo: callback => ipcRenderer.on('call:info', (_event, info) => callback(info)),
  act: action => ipcRenderer.send('call:act', action)
}));
