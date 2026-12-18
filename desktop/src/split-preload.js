'use strict';
// Bridge for Foorsa's own split view frame only (a local page, never the website).
const { contextBridge, ipcRenderer } = require('electron');
contextBridge.exposeInMainWorld('foorsaSplit', Object.freeze({
  onState: callback => { ipcRenderer.on('split:state', (_event, state) => callback(state)); ipcRenderer.send('split:ready'); },
  drag: (what, x) => ipcRenderer.send('split:drag', what, x),
  reset: () => ipcRenderer.send('split:reset'),
  menu: () => ipcRenderer.send('split:menu'),
  focus: side => ipcRenderer.send('split:focus', side)
}));
