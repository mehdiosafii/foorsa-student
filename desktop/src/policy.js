'use strict';
const HOME = 'https://home.foorsa.ma';
function appURL(value = '/') {
  if (typeof value !== 'string' || value.length > 4096) throw new Error('Invalid URL');
  const url = new URL(value, HOME);
  if (url.origin !== HOME || url.username || url.password) throw new Error('Only home.foorsa.ma URLs are allowed');
  return url.href;
}
function isTrusted(value) {
  try { return new URL(value).origin === HOME; } catch { return false; }
}
// Google's sign-in pages (the "Sign in with Google" window): accounts.google.com and its country and
// YouTube cousins, which Google passes through while signing in.
function isGoogleSignIn(value) {
  try {
    const url = new URL(value);
    return url.protocol === 'https:' && (/^accounts\.google\.[a-z]{2,3}(\.[a-z]{2})?$/.test(url.hostname) || url.hostname === 'accounts.youtube.com');
  } catch { return false; }
}
// Addresses a Google sign-in window may move through without leaving it.
function isGoogleSignInHop(value) {
  try {
    const url = new URL(value);
    if (url.protocol !== 'https:') return false;
    return isGoogleSignIn(value) || /(^|\.)google\.[a-z]{2,3}(\.[a-z]{2})?$/.test(url.hostname) || /(^|\.)(youtube|gstatic|googleusercontent)\.com$/.test(url.hostname);
  } catch { return false; }
}
function externalURL(value) {
  try { const url = new URL(value); return ['https:', 'http:', 'mailto:', 'tel:'].includes(url.protocol) ? url.href : null; } catch { return null; }
}
function notificationPayload(value) {
  if (!value || typeof value !== 'object') throw new Error('Invalid notification');
  return {
    title: typeof value.title === 'string' ? value.title.slice(0, 120) : 'Foorsa',
    body: typeof value.body === 'string' ? value.body.slice(0, 500) : '',
    url: appURL(value.url || '/')
  };
}
module.exports = { HOME, appURL, isTrusted, isGoogleSignIn, isGoogleSignInHop, externalURL, notificationPayload };
