'use strict';
// Bridge for Foorsa's own screenshot layer only (a local page, never the website).
const { contextBridge, ipcRenderer } = require('electron');
contextBridge.exposeInMainWorld('foorsaShot', Object.freeze({
  onMode: callback => ipcRenderer.on('shot:mode', (_event, message) => callback(message)),
  onDone: callback => ipcRenderer.on('shot:done', (_event, message) => callback(message)),
  area: rect => ipcRenderer.send('shot:area', rect),
  whole: () => ipcRenderer.send('shot:whole'),
  cancel: () => ipcRenderer.send('shot:cancel'),
  drag: () => ipcRenderer.send('shot:drag'),
  copy: () => ipcRenderer.send('shot:copy'),
  save: () => ipcRenderer.send('shot:save'),
  timeout: () => ipcRenderer.send('shot:timeout'),
  showFile: () => ipcRenderer.send('shot:show-file'),
  discard: () => ipcRenderer.send('shot:discard'),
  hide: () => ipcRenderer.send('shot:hide')
}));
