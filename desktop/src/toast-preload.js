'use strict';
// Bridge for Foorsa's own notification banners only (a local page, never the website).
const { contextBridge, ipcRenderer } = require('electron');
contextBridge.exposeInMainWorld('foorsaToast', Object.freeze({
  onUpdate: callback => ipcRenderer.on('toast:update', (_event, items) => callback(items)),
  act: (key, action) => ipcRenderer.send('toast:act', key, action),
  size: height => ipcRenderer.send('toast:size', height)
}));
