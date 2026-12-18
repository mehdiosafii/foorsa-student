'use strict';
// Bridge for Foorsa's own tab bar only (a local page, never the website).
const { contextBridge, ipcRenderer } = require('electron');
contextBridge.exposeInMainWorld('foorsaTabs', Object.freeze({
  onState: callback => { ipcRenderer.on('tabs:state', (_event, state) => callback(state)); ipcRenderer.send('tabs:ready'); },
  activate: id => ipcRenderer.send('tabs:activate', id),
  close: id => ipcRenderer.send('tabs:close', id),
  newTab: () => ipcRenderer.send('tabs:new'),
  move: (id, index) => ipcRenderer.send('tabs:move', id, index),
  detach: (id, x, y) => ipcRenderer.send('tabs:detach', id, x, y),
  menu: id => ipcRenderer.send('tabs:menu', id),
  nav: (id, what) => ipcRenderer.send('tabs:nav', id, what),
  mute: id => ipcRenderer.send('tabs:mute', id),
  zoom: (id, factor) => ipcRenderer.send('tabs:zoom', id, factor),
  windowDrag: what => ipcRenderer.send('tabs:window-drag', what)
}));
