'use strict';
// The app as it is in this folder, started by app-check.cjs: on the stand-in for home.foorsa.ma, with a
// microphone that plays a file.
const { app, systemPreferences } = require('electron');
for (const one of JSON.parse(process.env.FOORSA_CHECK_SWITCHES)) { const [name, value] = one.split(/=(.*)/s); app.commandLine.appendSwitch(name.replace(/^--/, ''), value ?? ''); }
app.setPath('userData', process.env.FOORSA_CHECK_DATA);
// Nobody is there to answer macOS, and the microphone is not a real one.
if (process.platform === 'darwin') { systemPreferences.getMediaAccessStatus = () => 'granted'; systemPreferences.askForMediaAccess = async () => true; }
require('../../src/main.js');
