'use strict';
// Bridge for Foorsa's own tab overview only (a local page, never the website).
const { contextBridge, ipcRenderer } = require('electron');
contextBridge.exposeInMainWorld('foorsaOverview', Object.freeze({
  onState: callback => { ipcRenderer.on('overview:state', (_event, state) => callback(state)); ipcRenderer.send('overview:ready'); },
  pick: id => ipcRenderer.send('overview:pick', id),
  close: id => ipcRenderer.send('overview:close-tab', id),
  newTab: () => ipcRenderer.send('overview:new'),
  dismiss: () => ipcRenderer.send('overview:dismiss'),
  split: (id, target, side) => ipcRenderer.send('overview:split', id, target, side),
  menu: id => ipcRenderer.send('overview:menu', id)
}));
