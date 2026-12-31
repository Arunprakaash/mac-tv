// Run with: node Tests/WebPlayback/wake.test.cjs
// Exercise how the phone remote tells a blip from a lost Mac, waking, network-wake details and the Lock Screen settings row.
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
  '#wake-info': { textContent: '' },
  '#open-lock-settings': { disabled: false, onclick: null },
  '#lock-settings-msg': { hidden: true, textContent: '', tone: '' },
};
const calls = [];
let nextApi = async () => ({ ok: true });
let refreshes = 0, answers = true, haptics = [], clock = 0;

const context = vm.createContext({ ...text,
  $: s => elements[s],
  localStorage: {
    getItem: k => storage.get(k) ?? null,
    setItem: (k, v) => storage.set(k, v),
  },
  Date: { now: () => clock },
  api: (path, body) => { calls.push({ path, body }); return nextApi(path, body); },
  haptic: kind => haptics.push(kind),
  paint() {},
  hint: (node, words, tone = '') => Object.assign(node, { textContent: words, tone, hidden: !words }),
  problemText: error => error.message,
  setTimeout: (fn, ms) => { clock += ms; fn(); },
  JSON,
});
vm.runInContext('let wake = "", screenAsleep = false, pending = null, unanswered = 0;'
  + script.slice(onlineStart, onlineEnd) + '\n' + script.slice(wakeStart, wakeEnd), context);
const run = code => vm.runInContext(code, context);
context.pause = async ms => { clock += ms; };
context.refresh = async () => { refreshes++; return answers; };

(async () => {
  // A missed answer: the remote looks for the Mac, and only says it's lost once that's gone on.
  clock = 100000;
  run('online(true)');
  assert.equal(run('link'), 'ok');
  run('online(false)');
  assert.equal(run('link'), 'look', 'a blip is not an outage');
  clock += 5000; run('online(false)');
  assert.equal(run('link'), 'look');
  clock += 3500; run('online(false)');
  assert.equal(run('link'), 'lost');
  clock += 1000; run('online(false)');
  assert.equal(run('link'), 'lost', 'it stays lost rather than flickering back to looking');
  run('lookAgain()');
  assert.equal(run('link'), 'look', 'Try again looks again');
  assert.equal(run('unanswered'), 2, 'and the next miss tries the other addresses');
  run('online(true)');
  assert.equal(run('link'), 'ok');
  // One silent request that has already lasted the whole time counts from when it was sent.
  run(`online(false, ${clock - 9000})`);
  assert.equal(run('link'), 'lost');
  run('online(true)');

  // Network wake info caches MAC address and host in localStorage for offline reference.
  context.updateWakeInfo({ enabled: true, macAddress: 'aa:bb:cc:dd:ee:ff', bonjourName: 'mac.local' });
  assert.match(elements['#wake-info'].textContent, /Wake for network access: on/);
  assert.match(elements['#wake-info'].textContent, /aa:bb:cc:dd:ee:ff/);
  elements['#wake-info'].textContent = '';
  context.updateWakeInfo();
  assert.match(elements['#wake-info'].textContent, /aa:bb:cc:dd:ee:ff/, 'cached wake info survives reload');

  // Waking shows that it's waking until the display says it's on.
  run('screenAsleep = true');
  let asleepFor = 2;
  context.refresh = async () => { refreshes++; if (--asleepFor <= 0) run('screenAsleep = false'); return true; };
  const waking = context.wakeScreen();
  assert.equal(run('wake'), 'waking');
  await waking;
  assert.equal(calls[calls.length - 1].path, '/wake');
  assert.equal(run('wake'), '');

  // A display that stays dark, and a Mac that says it couldn't, both say so.
  run('screenAsleep = true');
  context.refresh = async () => true;
  await context.wakeScreen();
  assert.equal(run('wake'), 'failed');
  nextApi = async () => { throw Object.assign(new Error('The display wake request failed.'), { status: 503 }); };
  await context.wakeScreen();
  assert.equal(run('wake'), 'failed');
  assert.equal(run('link'), 'ok', 'a Mac that answers is not out of reach');
  // No answer at all is a lost Mac, not a display that won't wake.
  nextApi = async () => { throw new TypeError('Failed to fetch'); };
  await context.wakeScreen();
  assert.equal(run('wake'), '');
  assert.equal(run('link'), 'look');

  // Lock Screen password row calls /system/lock-screen-settings and shows confirmation.
  nextApi = async () => ({ ok: true, message: 'Opened Lock Screen settings on the Mac.' });
  await context.openLockScreenSettings();
  assert.equal(calls[calls.length - 1].path, '/system/lock-screen-settings');
  assert.equal(elements['#lock-settings-msg'].tone, 'done');
  assert.match(elements['#lock-settings-msg'].textContent, /Lock Screen settings/);

  // Locked, the Mac can't open them: that's for the person to fix.
  nextApi = async () => { throw Object.assign(new Error('Unlock the Mac first.'), { status: 409 }); };
  await context.openLockScreenSettings();
  assert.equal(elements['#lock-settings-msg'].tone, 'fix');
  assert.match(elements['#lock-settings-msg'].textContent, /Unlock the Mac first/);

  console.log('Lost connection, wake, network-wake details and Lock Screen settings tests passed');
})().catch(error => { console.error(error); process.exitCode = 1; });
