'use strict';
// Foorsa's incoming-call popup, like WhatsApp's desktop app: the caller, Decline and Answer.
// A call that the CRM phone cannot answer from here (or while Foorsa is locked) offers Open instead.
const api = window.foorsaCall;
const $ = id => document.getElementById(id);
function initials(text) {
  const words = String(text || '').replace(/[^\p{L}\p{N}\s]/gu, ' ').trim().split(/\s+/).filter(Boolean);
  if (!words.length || /^\d/.test(words[0])) return '☎';
  return (words[0][0] + (words.length > 1 ? words[words.length - 1][0] : '')).toUpperCase();
}
api.onInfo(info => {
  const who = (info.body || '').split(' · ')[0] || info.title || 'Incoming call';
  $('who').textContent = who;
  $('who').title = info.body || who;
  $('what').textContent = `${info.title || 'Incoming call'} · Foorsa`;
  $('initials').textContent = initials(who);
  const direct = info.canAnswer && !info.locked;
  $('answer').hidden = !direct; $('decline').hidden = !direct;
  $('open').hidden = direct; $('dismiss').hidden = direct;
  if (info.locked) $('open').textContent = 'Unlock to answer';
  (direct ? $('answer') : $('open')).focus();
});
$('answer').addEventListener('click', () => api.act('answer'));
$('decline').addEventListener('click', () => api.act('decline'));
$('open').addEventListener('click', () => api.act('open'));
$('dismiss').addEventListener('click', () => api.act('dismiss'));
document.addEventListener('keydown', e => { if (e.key === 'Escape') api.act('dismiss'); }); // hides the popup; the call keeps ringing in Foorsa
