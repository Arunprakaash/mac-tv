// Run with: node Tests/WebPlayback/wake.test.cjs
// Exercise the phone remote's wake status, Lock Screen notice, network-wake details and Lock Screen settings row.
const assert = require('node:assert/strict');
const vm = require('node:vm');
const { script, text } = require('./page.cjs');

const onlineStart = script.indexOf('// Keep a reachable sleeping display distinct');
const onlineEnd = script.indexOf('// A timed-out POST', onlineStart);
const wakeStart = script.indexOf('// Wake and Lock Screen settings');
const wakeEnd = script.indexOf('// Sheets', wakeStart);
assert.ok(onlineStart >= 0 && onlineEnd > onlineStart, 'found online() block');
assert.ok(wakeStart >= 0 && wakeEnd > wakeStart, 'found wake and lock settings block');

const storage = new Map();
const elements = {
  '.status': { hidden: true },
  '#status': { textContent: '' },
  '#status-wake': { hidden: true, disabled: false, onclick: null },
  '#screen-on': { disabled: false },
  '#wake-status': { hidden: true, textContent: '', className: 'footnote' },
  '#wake-info': { textContent: '' },
  '#open-lock-settings': { disabled: false, onclick: null },
  '#lock-settings-msg': { hidden: true, textContent: '', className: 'footnote' },
};

const calls = [];
let nextApi = async () => ({ ok: true });
let refreshes = 0, closed = 0, haptics = [];

const context = vm.createContext({ ...text,
  $: s => elements[s],
  localStorage: {
    getItem: k => storage.get(k) ?? null,
    setItem: (k, v) => storage.set(k, v),
  },
  api: (path, body) => { calls.push({ path, body }); return nextApi(path, body); },
  haptic: kind => haptics.push(kind),
  refresh: async () => { refreshes++; return true; },
  closeSheets: () => { closed++; },
  JSON,
});

vm.runInContext(
  script.slice(onlineStart, onlineEnd) + '\n' + script.slice(wakeStart, wakeEnd),
  context
);

(async () => {
  // Online and awake keeps the status banner and Wake button hidden.
  context.online(true, false, false);
  assert.equal(elements['.status'].hidden, true);
  assert.equal(elements['#status-wake'].hidden, true);

  // Sleeping display exposes the header Wake button.
  context.online(true, true, false);
  assert.equal(elements['.status'].hidden, false);
  assert.equal(elements['#status-wake'].hidden, false);
  assert.match(elements['#status'].textContent, /Screen asleep/);

  // Locked screen shows unlock and Lock Screen settings guidance.
  context.online(true, false, true);
  assert.equal(elements['.status'].hidden, false);
  assert.equal(elements['#status-wake'].hidden, true);
  assert.match(elements['#status'].textContent, /Mac locked/);

  // Network wake info caches MAC address and host in localStorage for offline reference.
  context.updateWakeInfo({ enabled: true, macAddress: 'aa:bb:cc:dd:ee:ff', bonjourName: 'mac.local' });
  assert.match(elements['#wake-info'].textContent, /Wake for network access: on/);
  assert.match(elements['#wake-info'].textContent, /aa:bb:cc:dd:ee:ff/);
  elements['#wake-info'].textContent = '';
  context.updateWakeInfo();
  assert.match(elements['#wake-info'].textContent, /aa:bb:cc:dd:ee:ff/, 'cached wake info survives reload');

  // Wake button from Settings calls /wake and keeps Settings open when the Mac is locked.
  nextApi = async () => ({ ok: true, wokeDisplay: true, screenLocked: true, message: 'Woke the display. The Mac is locked.' });
  await context.wakeScreen(true);
  assert.equal(calls[calls.length - 1].path, '/wake');
  assert.equal(closed, 0, 'keeps Settings open so the Lock Screen notice stays visible');
  assert.match(elements['#wake-status'].textContent, /locked/);

  // Wake button from Settings closes the sheet when awake and unlocked.
  nextApi = async () => ({ ok: true, wokeDisplay: true, screenLocked: false, message: 'Display wake requested.' });
  await context.wakeScreen(true);
  assert.equal(closed, 1);

  // Lock Screen password row calls /system/lock-screen-settings and shows confirmation.
  nextApi = async () => ({ ok: true, message: 'Opened Lock Screen settings on the Mac.' });
  await context.openLockScreenSettings();
  assert.equal(calls[calls.length - 1].path, '/system/lock-screen-settings');
  assert.equal(elements['#lock-settings-msg'].className, 'footnote ok');
  assert.match(elements['#lock-settings-msg'].textContent, /Lock Screen settings/);

  // Error from /system/lock-screen-settings when locked displays clearly.
  nextApi = async () => { throw new Error('Unlock the Mac first.'); };
  await context.openLockScreenSettings();
  assert.equal(elements['#lock-settings-msg'].className, 'footnote err');
  assert.match(elements['#lock-settings-msg'].textContent, /Unlock the Mac first/);

  console.log('Wake status, network-wake details and Lock Screen settings tests passed');
})().catch(error => { console.error(error); process.exitCode = 1; });
