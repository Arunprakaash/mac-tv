const $ = s => document.querySelector(s);

// The page's text in the Mac's language: English is the key, and the Mac puts the translations here
// (RemotePage.swift). `{0}` stands for a value. Text from the Mac itself arrives already translated.
const strings = window.macTVStrings || {};
// Apostrophes are typed straight and shown curly, and Wi-Fi stays on one line.
const tidy = text => text.replace(/'/g, '\u2019').replace(/Wi-Fi/g, 'Wi-\u2060Fi');
const t = (text, ...values) => tidy(strings[text] ?? text).replace(/\{(\d)\}/g, (_, index) => values[index] ?? '');
const timedOut = t('Request timed out.');
if (window.macTVStrings) {
  const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
  while (walker.nextNode()) {
    const node = walker.currentNode, text = node.data.trim();
    if (strings[text]) node.data = node.data.replace(text, () => strings[text]);
  }
  for (const name of ['aria-label', 'placeholder']) {
    for (const el of document.querySelectorAll(`[${name}]`)) el.setAttribute(name, t(el.getAttribute(name)));
  }
}

// Haptics: Android vibrates; iPhone (iOS 18+) ticks when a switch toggles, so flip a hidden one.
const haptic = (() => {
  const vibrate = typeof navigator.vibrate === 'function';
  let iosSwitch = null;
  if (!vibrate) {
    iosSwitch = document.createElement('label');
    iosSwitch.style.display = 'none';
    const input = document.createElement('input');
    input.type = 'checkbox';
    input.setAttribute('switch', '');
    iosSwitch.appendChild(input);
    document.body.appendChild(iosSwitch);
  }
  // Short pulses feel like light ticks; longer ones buzz.
  const patterns = { tick: 6, tap: 10, repeat: 4, error: [10, 50, 10] };
  return kind => {
    try {
      if (vibrate) navigator.vibrate(patterns[kind] ?? 14);
      else if (kind !== 'repeat') {
        iosSwitch.click();
        if (kind === 'error') setTimeout(() => iosSwitch.click(), 140);
      }
    } catch {}
  };
})();

// Visible press feedback on every button (Android Chrome's :active is unreliable on touch).
document.addEventListener('pointerdown', e => {
  const b = e.target.closest('button');
  if (!b) return;
  b.classList.add('pressed');
  const release = () => { b.classList.remove('pressed'); ['pointerup', 'pointercancel', 'pointerleave'].forEach(type => b.removeEventListener(type, release)); };
  ['pointerup', 'pointercancel', 'pointerleave'].forEach(type => b.addEventListener(type, release));
});

const store = {
  get() { try { return localStorage.getItem('mactvKey') || localStorage.getItem('matineeKey') || localStorage.getItem('couchKey') || ''; } catch { return ''; } },
  set(v) {
    for (const old of ['matineeKey', 'couchKey']) { try { localStorage.removeItem(old); } catch {} }
    try { localStorage.setItem('mactvKey', v); } catch {}
  },
};
const qrCode = new URLSearchParams(location.search).get('k') || '';
// A remote that moved here from another of the Mac's addresses brings its key in the fragment,
// which browsers never send to the server.
const carriedKey = new URLSearchParams(location.hash.slice(1)).get('key') || '';
if (carriedKey) store.set(carriedKey);
if (qrCode || carriedKey) history.replaceState(null, '', location.pathname);
let key = store.get();

// Every address the Mac answers at (its name, IP and Tailscale), from its last state.
const addresses = {
  get() { try { const list = JSON.parse(localStorage.getItem('mactvAddresses') || '[]'); return Array.isArray(list) ? list : []; } catch { return []; } },
  set(list) { try { localStorage.setItem('mactvAddresses', JSON.stringify(list)); } catch {} },
};

// A remote saved to the home screen always opens at the address it was saved from, and keeps its key
// there. Opening another address would leave it, so it asks the Mac there instead, from where it is.
const installed = (() => {
  try { return matchMedia('(display-mode: standalone)').matches || navigator.standalone === true; } catch { return false; }
})();
// Where requests go: this address, or another of the Mac's when an installed remote can't reach it here.
let base = '';
const isOrigin = origin => typeof origin === 'string' && /^http:\/\/[^/]+$/.test(origin);

async function answers(origin, fetcher) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 2500);
  try {
    return (await fetcher(origin + '/state', { headers: { 'X-Couch-Key': key }, signal: controller.signal })).ok;
  } catch { return false; } finally { clearTimeout(timer); }
}

// When this address stops answering (the Mac's IP changed while it slept, say), try its other
// addresses and move to the first one that still knows this phone, taking the key along.
let unanswered = 0, moving = false;
async function moveToAnotherAddress(fetcher = fetch, go = url => location.replace(url)) {
  if (moving || !key) return false;
  moving = true;
  try {
    const here = base || location.origin;
    // An installed remote asking from elsewhere tries its own address again too.
    const list = base ? [location.origin, ...addresses.get()] : addresses.get();
    for (const origin of list) {
      if (!isOrigin(origin) || origin === here || !await answers(origin, fetcher)) continue;
      if (installed) base = origin === location.origin ? '' : origin;
      else go(origin + '/#key=' + encodeURIComponent(key));
      return true;
    }
    return false;
  } finally { moving = false; }
}

// The Mac's IP can change; its name doesn't. A remote opened at the IP on the home network moves to
// the name when the phone can reach it there, so the one saved to the home screen keeps working.
// Tailscale addresses stay put: they don't change, and also work away from home.
let settled = false;
async function settleOnHome(home, fetcher = fetch, go = url => location.replace(url)) {
  if (settled || installed || !key || !isOrigin(home) || home === location.origin) return false;
  const ip = location.hostname.split('.').map(Number);
  if (ip.length !== 4 || ip.some(n => !Number.isInteger(n)) || ip[0] === 127 || (ip[0] === 100 && ip[1] >= 64 && ip[1] <= 127)) return false;
  settled = true;
  if (!await answers(home, fetcher)) return false;
  go(home + '/#key=' + encodeURIComponent(key));
  return true;
}

const pause = ms => new Promise(resolve => setTimeout(resolve, ms));

// Keep a reachable sleeping display distinct from an offline Mac. A missed answer is usually a blip, so
// the remote looks for the Mac for a few seconds before it says it can't be reached.
let link = 'ok', troubleSince = 0;
function online(ok, since = Date.now()) {
  if (ok) {
    link = 'ok';
    troubleSince = 0;
  } else {
    troubleSince ||= since;
    link = link === 'lost' || Date.now() - troubleSince >= 8000 ? 'lost' : 'look';
    pending = null;
  }
  paint();
}
function lookAgain() {
  link = 'look';
  troubleSince = Date.now();
  // The next miss tries the Mac's other addresses straight away.
  unanswered = 2;
  paint();
  refresh();
}

// A timed-out POST may already have reached the TV; never replay it automatically.
async function request(path, body, authenticated = true, cancelSignal = null) {
  if (cancelSignal?.aborted) throw new Error('cancelled');
  const controller = new AbortController();
  const credential = key;
  let timer, cancel;
  const interrupted = new Promise((_, reject) => {
    timer = setTimeout(() => { controller.abort(); reject(new Error(timedOut)); }, 9000);
    cancel = () => { controller.abort(); reject(new Error('cancelled')); };
    if (cancelSignal) {
      if (cancelSignal.aborted) cancel();
      else cancelSignal.addEventListener('abort', cancel, { once: true });
    }
  });
  try {
    return await Promise.race([interrupted, (async () => {
      const res = await fetch(base + path, {
        method: body ? 'POST' : 'GET',
        headers: authenticated ? { 'Content-Type': 'application/json', 'X-Couch-Key': credential } : { 'Content-Type': 'application/json' },
        body: body ? JSON.stringify(body) : undefined,
        signal: controller.signal,
      });
      if (authenticated && res.status === 401) {
        // A late response from an old request must not revoke a newly paired key.
        if (key === credential) { key = ''; store.set(''); showPair(); }
        throw new Error('unpaired');
      }
      const data = await res.json();
      if (!res.ok) throw Object.assign(new Error(data.error || res.statusText), { status: res.status });
      return data;
    })()]);
  } finally {
    clearTimeout(timer);
    if (cancelSignal) cancelSignal.removeEventListener('abort', cancel);
  }
}
function api(path, body, signal) { return request(path, body, true, signal); }

// Keep a small bounded queue: repeats are dropped under load and urgent actions jump ahead.
const commandQueue = [];
let activeCommand = null;
function pumpCommands() {
  if (activeCommand || !commandQueue.length) return;
  const item = commandQueue.shift();
  if (!key) { item.done(); pumpCommands(); return; }
  const controller = new AbortController();
  activeCommand = controller;
  api('/cmd', item.body, controller.signal).catch(e => {
    if (e.message === 'unpaired' || e.message === 'cancelled') return;
    // The Mac answering no is still the Mac answering.
    if (!e.status) online(false);
    haptic('error');
  }).finally(() => { activeCommand = null; item.done(); pumpCommands(); });
}
function send(a, extra, kind = 'tick') {
  haptic(kind);
  return new Promise(resolve => {
    const urgent = a === 'home' || a === 'screenoff';
    if (urgent) {
      while (commandQueue.length) commandQueue.shift().done();
      if (activeCommand) activeCommand.abort();
      commandQueue.unshift({ body: { a, ...extra }, done: resolve });
    } else if ((kind === 'repeat' && (activeCommand || commandQueue.length)) || commandQueue.length >= 8) {
      resolve(); return;
    } else {
      commandQueue.push({ body: { a, ...extra }, done: resolve });
    }
    pumpCommands();
  });
}

// State: connection, the app list, settings.
let state = null, stateAt = 0;
let appsShown = '', apps = [], tvSheet = '', currentLocalMovie = null, iinaInstalled = false;
let screenAsleep = false;
let stateGeneration = 0, appMutationPending = false, displayChanging = false, availableDisplays = [];
let stateInFlight = null;
async function refresh(duringMutation = false) {
  if (appMutationPending && !duringMutation) return false;
  if (!key) { showPair(); return false; }
  if (stateInFlight) {
    if (!duringMutation) return stateInFlight;
    await stateInFlight; // The pre-edit snapshot must finish before the reconciliation read.
    if (!key) return false;
  }
  const pending = readState();
  stateInFlight = pending;
  try { return await pending; } finally { if (stateInFlight === pending) stateInFlight = null; }
}
async function readState() {
  const generation = ++stateGeneration, asked = Date.now();
  // A Mac that's gone doesn't refuse; it says nothing. Four seconds of that is worth mentioning.
  const slow = setTimeout(() => { if (generation === stateGeneration) online(false, asked); }, 4000);
  try {
    const s = await api('/state');
    clearTimeout(slow);
    // A newer refresh or an edit invalidates an older in-flight response.
    if (generation !== stateGeneration) return false;
    unanswered = 0;
    if (Array.isArray(s.addresses) && s.addresses.length) addresses.set(s.addresses);
    settleOnHome(s.home);
    takeState(s);
    online(true);
    return true;
  } catch (e) {
    clearTimeout(slow);
    if (generation === stateGeneration && e.message !== 'unpaired') {
      online(false, asked);
      // About nine seconds without an answer: look for the Mac at its other addresses.
      if (++unanswered >= 3) moveToAnotherAddress();
    }
    return false;
  }
}
function takeState(s) {
  // A press here shows at once; the Mac's answer may still be from before it.
  if (state?.movie && s.movie && Date.now() < trustUntil && state.current?.name === s.current?.name) {
    s.movie = { ...s.movie, time: position(), playing: state.movie.playing };
  }
  state = s;
  stateAt = Date.now();
  apps = Array.isArray(s.apps) ? s.apps : [];
  appsShown = JSON.stringify(apps);
  currentLocalMovie = s.currentLocalMovie || null;
  tvSheet = typeof s.sheet === 'string' ? s.sheet : '';
  iinaInstalled = !!s.iinaInstalled;
  screenAsleep = s.displaysSleeping === true;
  if (!screenAsleep) wake = '';
  if (typeof s.device === 'string' && s.device) keepName(s.device);
  document.body.classList.toggle('guest', s.guest === true);
  if (s.guest === true) document.querySelectorAll('.scrim.show').forEach(sheet => sheet.classList.remove('show'));
  $('#power').setAttribute('aria-label', screenAsleep ? t('Wake screen') : t('Screen off'));

  if (typeof s.lockScreenPolicy === 'string' && s.lockScreenPolicy) $('#lock-policy-value').textContent = s.lockScreenPolicy;
  if (s.networkWake && typeof s.networkWake === 'object') updateWakeInfo(s.networkWake);
  updateTouchpadPermission(s);
  showSleep(s.sleepMinutes || 0);
  $('#auto-skip').checked = s.autoSkip;
  $('#auto-next').checked = s.autoNext;
  $('#youtube-casting').checked = s.youtubeCasting !== false;
  $('#keep-awake').checked = s.keepMacAwake;
  $('#lid-override').checked = s.lidOverride;
  $('#lid-status').textContent = s.lidStatus || '';
  if (!displayChanging) updateDisplays(s.displaySetup);
  renderPlayerChoices(typeof s.websitePlayer === 'string' ? s.websitePlayer : 'embedded', s.braveInstalled === true, s.websitePlayers);
  settleOpening();
}
// The TV's name, kept so the remote can say what it's looking for before the Mac answers.
let tvName = (() => { try { return localStorage.getItem('mactvName') || ''; } catch { return ''; } })();
function keepName(name) {
  if (name === tvName) return;
  tvName = name;
  try { localStorage.setItem('mactvName', name); } catch {}
}

// ---- Building blocks ----

// Text always goes in as text: names come from the Mac's files and the web.
function el(tag, className = '', ...children) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (tag === 'button') node.type = 'button';
  node.append(...children.filter(child => child != null && child !== false && child !== ''));
  return node;
}
function icon(name, size = '') {
  const holder = document.createElement('template');
  holder.innerHTML = `<svg class="ic ${size}" aria-hidden="true"><use href="#i-${name}"/></svg>`;
  return holder.content.firstChild;
}
function spinner() {
  const holder = document.createElement('template');
  holder.innerHTML = '<svg class="spin" viewBox="0 0 22 22" aria-hidden="true"><circle cx="11" cy="11" r="9"/><path d="M11 2a9 9 0 0 1 9 9"/></svg>';
  return holder.content.firstChild;
}
function symbol(name, tone = '') { return el('span', `symbol ${tone}`, icon(name, 's20')); }
function pill(label, act, className = '') {
  const button = el('button', `pill ${className}`, label);
  button.onclick = () => { haptic('tick'); act(); };
  return button;
}
function iconButton(name, size, label, act, className = '') {
  const button = el('button', className, icon(name, size));
  button.setAttribute('aria-label', label);
  if (act) button.onclick = act;
  return button;
}
// A button that sends a command; the listener under Buttons sends it.
function command(action, className, label, ...children) {
  const button = el('button', className, ...children);
  button.dataset.a = action;
  if (label) button.setAttribute('aria-label', label);
  return button;
}
function hint(node, text, tone = '') {
  node.textContent = text;
  node.className = `hint ${tone}`;
  node.hidden = !text;
}
// Says what an empty place is empty of. `model` null hides it.
function blank(node, model) {
  node.hidden = !model;
  node.className = 'blank';
  node.replaceChildren();
  if (!model) return;
  if (model.busy) node.append(el('span', 'symbol', spinner()));
  else if (model.icon) node.append(symbol(model.icon, model.tone));
  node.append(el('h3', '', model.title));
  if (model.text) node.append(el('p', '', model.text));
  if (model.button) node.append(pill(model.button, model.act));
}
// No answer at all, as against the Mac answering with a problem.
const unreachable = error => error.message === timedOut || error instanceof TypeError;
const problemText = error => error.message === 'unpaired' ? t('Pair with the TV first.')
  : unreachable(error) ? t("Can't reach the Mac. Check this phone's Wi-Fi.") : t(error.message);

// ---- What the remote says ----

let onApps = false, editing = false, chosenApp = '';
let playerOpen = false;
let wake = '';           // '', 'waking' or 'failed'
let said = null;         // A passing word in the bar: saving, saved, or what didn't
let pending = null;      // The app tapped here, until it's on the TV
let closedPermission = false;

// Why the Mac can't be controlled right now. It takes the pad's place, where the thumb already is.
function trouble() {
  if (link === 'look') return { busy: true, off: true, icon: 'tv', title: t('Looking for {0}', tvName || 'Mac TV') };
  if (link === 'lost') {
    return { tone: 'fix', off: true, icon: 'wifi-off', title: t("Can't reach the Mac"), text: t("Wake it, and check this phone's Wi-Fi."),
      button: t('Try again'), act: lookAgain };
  }
  if (!state) return null;
  const asleep = state.displaysSleeping === true, locked = state.screenLocked === true;
  // Guests can't use Wake, though their other buttons wake the screen too.
  const wakes = state.guest === true ? {} : { act: () => wakeScreen() };
  const button = label => state.guest === true ? '' : label;
  if (wake === 'waking') return { busy: true, icon: 'moon', title: t('Waking…') };
  if (wake === 'failed' && asleep) {
    return { tone: 'fail', icon: 'moon', title: t("It didn't wake"), text: t('Press a key on the Mac.'), button: button(t('Try again')), ...wakes };
  }
  if (asleep && locked) {
    return { tone: 'fix', icon: 'lock', title: t('Asleep and locked'), text: t('Wake it, then unlock it on the Mac.'), button: button(t('Wake')), ...wakes };
  }
  if (locked) return { tone: 'fix', icon: 'lock', title: t('The Mac is locked'), text: t('Unlock it on the Mac. Settings can stop it locking.') };
  if (asleep) return { icon: 'moon', title: t('Screen asleep'), text: t('Any button wakes it.'), button: button(t('Wake')), ...wakes };
  return null;
}

// What the Mac says went wrong with what was playing: in this phone's words, with the way to fix it.
function problem() {
  const browser = state?.externalBrowser;
  let notice = state?.notice;
  if (!notice && browser && browser.accessibilityAllowed === false && !closedPermission && state.guest !== true) {
    notice = { kind: 'permission', title: state.current?.name || browser.service || '', app: state.current?.id || '', player: browser.name || t('the browser'), local: true };
  }
  if (!notice) return null;
  const { kind, title, player } = notice, message = tidy(notice.message || '');
  const again = () => send('retryplayback', {}, 'tap').then(refresh);
  const files = [t('Open Files'), () => openFiles()];
  const words = {
    unplayable: iinaInstalled
      ? ['fail', t("This movie won't play"), t("Mac TV can't read this video. Try it in IINA."), t('Open in IINA'), again]
      : ['fail', t("This movie won't play"), t("Mac TV can't read this video. IINA can: install it on the Mac."), ...files],
    missing: ['fail', t("Can't find this movie"), t("It was moved, or its disk isn't connected."), ...files],
    server: ['fail', t("Jellyfin can't play this"), t("The server couldn't send the video."), t('Try again'), again],
    signIn: ['fix', t('Sign in to Jellyfin'), t('{0} is on that server.', title), t('Sign in'), () => openSettings('page-jellyfin')],
    noDisplay: ['fix', t("The TV isn't connected"), t('Check its cable, or use another screen.'), t('Choose a screen'), () => openSettings('page-display')],
    permission: ['fix', t('Mac TV needs access'), t('To control {0}, turn it on under {1}.', player, browser?.permissionPane || state.pointerPermissionPane || t('Accessibility')),
      t('Open on the Mac'), () => api('/system/pointer-settings', {}).catch(() => haptic('error'))],
    closed: ['fail', t('{0} closed', player), notice.app ? t('{0} was playing in it.', title) : t("{0} hadn't finished.", title), t('Open again'), again],
    placement: ['fail', t("{0} isn't on the TV", player), t('It opened on another screen.'), t('Move to the TV'), again],
    behind: ['fail', t("{0} isn't in front", player), t("Something else is covering it."), t('Show {0}', player), again],
    notInstalled: ['fail', t("IINA isn't on the Mac"), t('Install it to play {0}.', title), t('Try again'), again],
    page: ['fail', t("{0} didn't load", title), message, t('Try again'), again],
    attention: ['fail', t('{0} needs a look', player || title), message, t('Try again'), again],
  }[kind] || ['fail', title, message, t('Try again'), again];
  const [tone, heading, text, button, act] = words;
  return { kind: 'problem', tone, title: heading, text, ...(state.guest === true ? {} : { button, act,
    second: t('Close'), actSecond: () => { if (notice.local) { closedPermission = true; paint(); } else send('dismissnotice', {}, 'tap').then(refresh); } }),
    icon: kind === 'noDisplay' ? 'monitor-off' : '', about: about(title, notice.app) };
}

// The picture that stands for a movie or an app: `{ app }` for a tile, `{ letter }` without one, `{ movie }` for a poster.
function about(title, id) {
  if (!id || id === 'movies') return { movie: title || 'movie' };
  const app = apps.find(app => app.id === id);
  return app ? { app: app.id, name: app.name, icon: app.icon === true } : { app: id, name: title || '?', icon: false };
}
function opening() {
  if (pending) return { kind: 'opening', title: pending.name, about: about(pending.name, pending.id) };
  const next = state?.opening || (state?.externalBrowser?.opening && state.current);
  return next ? { kind: 'opening', title: next.name || '', about: about(next.name, next.id) } : null;
}
function nowPlaying() {
  if (state?.mode !== 'player') return null;
  const { externalBrowser: browser, externalPlayer: iina, current, movie } = state;
  const title = current?.name || currentLocalMovie?.title || browser?.service || iina?.name || '';
  if (!title) return null;
  const isMovie = current ? current.id === 'movies' : !browser;
  const timed = !!movie && Number.isFinite(movie.time) && movie.duration > 0;
  return { kind: 'now', title, timed, playing: movie ? movie.playing === true : null, player: browser?.name || iina?.name || '',
    website: !!browser, about: about(title, isMovie ? 'movies' : current?.id || browser?.service) };
}

// Where the movie is by now: the Mac's last word, plus the time since.
let trustUntil = 0, dragging = null;
function position() {
  if (dragging) return dragging.time;
  const movie = state?.movie;
  if (!movie) return 0;
  const since = movie.playing === true && link === 'ok' ? (Date.now() - stateAt) / 1000 : 0;
  return Math.min(movie.duration || 0, Math.max(0, movie.time + since));
}
function moveTo(time, playing = state.movie.playing) {
  state.movie = { ...state.movie, time: Math.min(state.movie.duration, Math.max(0, time)), playing };
  stateAt = Date.now();
  trustUntil = stateAt + 1500;
  paint();
}
function playOrPause() {
  send('playpause', {}, 'tap').then(refresh);
  if (state?.movie) moveTo(position(), state.movie.playing !== true);
}
function skip(seconds) {
  send(seconds < 0 ? 'rewind' : 'forward');
  if (state?.movie?.duration > 0) moveTo(position() + seconds);
}
function jump(time) {
  moveTo(time);
  send('seekto', { t: time }, 'tap');
}

const clock = seconds => {
  const total = Math.max(0, Math.floor(seconds)), pad = n => String(n).padStart(2, '0');
  const h = Math.floor(total / 3600), m = Math.floor(total / 60) % 60;
  return (h ? h + ':' + pad(m) : m) + ':' + pad(total % 60);
};
function placeText(now) {
  if (now.timed) return now.playing ? t('{0} min left', Math.max(1, Math.round((state.movie.duration - position()) / 60))) : t('Paused');
  if (now.playing === false) return t('Paused');
  return now.player ? t('In {0}', now.player) : t('On the TV');
}

// ---- Pictures and their colours ----

function tilePicture(app) {
  if (!app.icon) return el('span', 'letter', app.name.slice(0, 1).toUpperCase());
  const img = document.createElement('img');
  // The TV's wide tile, or the plain icon if the Mac has no tile for it.
  const address = kind => `${base}/${kind}/${encodeURIComponent(app.id || app.app)}`;
  img.alt = '';
  if (base) img.crossOrigin = 'anonymous';
  img.onload = () => learnTint('app ' + (app.id || app.app), img);
  img.onerror = () => {
    img.onerror = () => img.replaceWith(el('span', 'letter', app.name.slice(0, 1).toUpperCase()));
    img.className = 'square';
    img.src = address('icon');
  };
  img.src = address('tile');
  return img;
}
// Posters are private to paired phones, so they're asked for with the key, once for each movie.
let poster = { title: '', url: '' };
async function keepPoster(title) {
  const wanted = title && state?.artwork === true && state.guest !== true ? title : '';
  if (wanted === poster.title) return;
  if (poster.url) URL.revokeObjectURL(poster.url);
  const mine = poster = { title: wanted, url: '' };
  if (!wanted) return;
  try {
    const reply = await fetch(base + '/artwork', { headers: { 'X-Couch-Key': key } });
    if (!reply.ok) return;
    const url = URL.createObjectURL(await reply.blob());
    const img = new Image();
    img.onload = () => {
      if (poster !== mine) { URL.revokeObjectURL(url); return; }
      learnTint('movie ' + wanted, img);
      mine.url = url;
      paint();
    };
    img.src = url;
  } catch { if (poster === mine) poster = { title: '', url: '' }; }
}
const posterFor = subject => subject.movie && poster.title === subject.movie ? poster.url : '';
function picture(subject, size) {
  if (!subject.movie) return tilePicture(subject);
  const url = posterFor(subject);
  if (!url) return icon('film', size);
  const img = document.createElement('img');
  img.alt = '';
  img.src = url;
  return img;
}

// Two dark shades of a picture's own colour: one for the bar, and a lighter one for the part that's played.
const tints = new Map();
const plainTint = ['#2b323c', '#465265'];
function tintOf(pixels) {
  let x = 0, y = 0, colour = 0, total = 0;
  for (let i = 0; i < pixels.length; i += 4) {
    const r = pixels[i] / 255, g = pixels[i + 1] / 255, b = pixels[i + 2] / 255;
    const max = Math.max(r, g, b), min = Math.min(r, g, b), spread = max - min;
    total += 1;
    if (spread < .12) continue;
    const hue = (max === r ? (g - b) / spread + 6 : max === g ? (b - r) / spread + 2 : (r - g) / spread + 4) * Math.PI / 3;
    // Strong colours speak for the picture; near-greys and near-blacks don't.
    const weight = spread * spread * max;
    x += Math.cos(hue) * weight; y += Math.sin(hue) * weight; colour += weight;
  }
  if (!total || colour / total < .004) return ['#2c2c30', '#4a4a50'];
  const hue = Math.round((Math.atan2(y, x) * 180 / Math.PI + 360) % 360);
  // Colours that pull every way leave little of any one.
  const strength = Math.round(18 + 34 * Math.min(1, Math.hypot(x, y) / colour));
  return [`hsl(${hue} ${strength}% 15%)`, `hsl(${hue} ${strength}% 27%)`];
}
function learnTint(name, img) {
  if (tints.has(name)) return;
  try {
    const canvas = document.createElement('canvas');
    canvas.width = canvas.height = 24;
    const context = canvas.getContext('2d', { willReadFrequently: true });
    context.drawImage(img, 0, 0, 24, 24);
    tints.set(name, tintOf(context.getImageData(0, 0, 24, 24).data));
    paint();
  } catch { tints.set(name, plainTint); }
}
const tintFor = subject => tints.get(subject.movie ? 'movie ' + subject.movie : 'app ' + subject.app) || plainTint;
function tinted(node, subject) {
  const [a, b] = tintFor(subject);
  node.style.setProperty('--a', a);
  node.style.setProperty('--b', b);
}

// ---- Drawing ----

const still = (() => { try { return matchMedia('(prefers-reduced-motion:reduce)'); } catch { return { matches: false }; } })();
const motion = { duration: 340, easing: 'cubic-bezier(.22,.9,.24,1)' };
// Things that are still there after a change slide from where they were.
function gliding(change) {
  const main = $('#body');
  if (still.matches || !main.animate || document.visibilityState !== 'visible') { change(); return; }
  const before = new Map();
  for (const node of main.querySelectorAll('[data-f]')) {
    const box = node.getBoundingClientRect();
    if (box.width) before.set(node.dataset.f, box);
  }
  change();
  for (const node of main.querySelectorAll('[data-f]')) {
    const name = node.dataset.f, was = before.get(name), box = node.getBoundingClientRect();
    if (!box.width) continue;
    if (name === 'bar') {
      if (!was) { if (before.size) node.animate([{ transform: 'translateY(24px)', opacity: 0 }, { transform: 'none', opacity: 1 }], motion); }
      else if (box.height - was.height > 2) node.animate([{ clipPath: `inset(${box.height - was.height}px 0 0 0 round 24px)` }, { clipPath: 'inset(0 0 0 0 round 24px)' }], motion);
      continue;
    }
    if (!was) continue;
    const dx = was.left - box.left, dy = was.top - box.top, sx = was.width / box.width, sy = was.height / box.height;
    if (Math.abs(dx) + Math.abs(dy) < 1 && Math.abs(sx - 1) < .01) continue;
    node.animate([{ transformOrigin: '0 0', transform: `translate(${dx}px,${dy}px) scale(${sx},${sy})` }, { transformOrigin: '0 0', transform: 'none' }], motion);
  }
}

// What the bar holds. The first of these that has something to say gets it.
function barModel(message) {
  if (message && !onApps) return null;
  if (message?.off) return { kind: message.busy ? 'saying' : 'problem', ...message, text: message.busy ? message.title : message.text, about: null };
  if (said) return said;
  if (editing) return { kind: 'changing', app: chosenApp, order: apps.map(app => app.id + (app.pinned ? '*' : '')).join(), saving: appMutationPending };
  if (message && (state.screenLocked === true || wake)) return { ...message, kind: message.busy ? 'saying' : 'problem', text: message.busy ? message.title : message.text };
  return problem() || opening() || nowPlaying();
}
// Everything that changes how something is drawn, apart from the time.
const looks = model => JSON.stringify(model, (name, value) => typeof value === 'function' ? undefined : value);
const shown = {};
function redraw(part, model, draw) {
  const look = looks(model);
  if (shown[part] === look) return false;
  shown[part] = look;
  draw();
  return true;
}
let painting = false;
function paint() {
  // A picture learnt while drawing asks to draw again; and a finger on the timeline mustn't lose it.
  if (painting || dragging) return;
  painting = true;
  try {
    const message = trouble();
    const guest = state?.guest === true;
    if (guest) { onApps = false; editing = false; }
    const now = nowPlaying(), next = opening(), wrong = problem();
    if (!now && !next) playerOpen = false;
    const full = guest ? { guest, message: message || (wrong ? { ...wrong, icon: wrong.icon || 'triangle-alert' } : !now && next ? { busy: true, icon: 'tv', title: t('Opening {0}…', next.title) } : null), now }
      : playerOpen && now && !message && !wrong ? { now } : null;
    const bar = full ? null : barModel(message);
    const subject = (full?.now && !full.message && full.now.about) || (bar && ['now', 'opening'].includes(bar.kind) && bar.about) || null;
    keepPoster((wrong || next || now)?.about?.movie || '');
    const withArt = model => model && { ...model, art: model.about ? [posterFor(model.about) !== '', ...tintFor(model.about)] : '' };
    const page = { onApps, editing, message, full: full && { ...full, now: withArt(full.now) }, bar: withArt(bar), tvName, subject: subject && tintFor(subject),
      apps: { shown: appsShown, loaded: !!state, chosen: editing ? chosenApp : '', saving: appMutationPending,
        waiting: next?.about.app || '', current: now && !now.about.movie ? now.about.app : '' } };
    if (looks(page) !== shown.page) {
      shown.page = looks(page);
      gliding(() => draw(page, full, bar, message));
    }
  } finally { painting = false; }
  tickTime();
}
function draw(page, full, bar, message) {
  const main = $('#body');
  $('#tv-name').textContent = tvName || 'Mac TV';
  main.classList.toggle('opened', !!full);
  main.classList.toggle('with-bar', !!bar && bar.kind !== 'problem');
  main.classList.toggle('with-problem', bar?.kind === 'problem');
  $('#glow').classList.toggle('on', !!page.subject);
  if (page.subject) { $('#glow').style.setProperty('--b', page.subject[1]); }
  $('#remote-view').hidden = onApps;
  $('#apps-view').hidden = !onApps;
  $('#tabs').hidden = editing;
  $('#edit-head').hidden = !editing;
  $('#tabs').classList.toggle('second', onApps);
  $('#tab-remote').setAttribute('aria-selected', String(!onApps));
  $('#tab-apps').setAttribute('aria-selected', String(onApps));
  $('#stage').hidden = !!message;
  $('#remote-view').classList.toggle('unreachable', !!message?.off);
  $('#keys').inert = !!message?.off;
  redraw('talk', full ? null : message, () => {
    $('#talk').hidden = !message;
    $('#talk').replaceChildren(...(message ? [talk(message)] : []));
  });
  redraw('bar', page.bar, () => $('#dock').replaceChildren(...(bar ? [drawBar(bar)] : [])));
  redraw('player', page.full, () => {
    $('#player').hidden = !full;
    $('#player').replaceChildren(...(full ? drawPlayer(full) : []));
    if (full?.now && !full.message) tinted(main, full.now.about); else { main.style.removeProperty('--a'); main.style.removeProperty('--b'); }
  });
  redraw('apps', { ...page.apps, editing, away: message?.off === true }, () => drawApps(page.apps, message?.off === true));
}
function talk(message) {
  const disc = el('div', 'talk');
  disc.dataset.f = 'disc';
  if (message.busy) {
    const holder = document.createElement('template');
    holder.innerHTML = '<svg class="arc" viewBox="0 0 100 100" aria-hidden="true"><path d="M50 .9a49.1 49.1 0 0 1 49.1 49.1"/></svg>';
    disc.append(holder.content);
  }
  disc.append(symbol(message.icon, message.tone), el('h2', '', message.title));
  if (message.text) disc.append(el('p', '', message.text));
  if (message.button) disc.append(pill(message.button, message.act));
  return disc;
}

function thumb(subject) {
  const box = el('span', subject.movie ? 'pic' : 'pic wide', picture(subject, 's18'));
  if (subject.movie) box.dataset.f = 'art';
  return box;
}
function drawBar(bar) {
  const node = el('div', 'bar');
  node.dataset.f = 'bar';
  if (bar.kind === 'saying') {
    node.className = 'bar saying';
    node.setAttribute('role', 'status');
    node.append(bar.busy ? spinner() : icon('check', 's20'), el('span', '', bar.text));
    return node;
  }
  if (bar.kind === 'problem') {
    node.className = 'bar problem';
    node.setAttribute('role', 'alert');
    const sign = el('span', 'about');
    if (bar.icon || !bar.about) sign.append(symbol(bar.icon || 'triangle-alert', bar.tone));
    else sign.append(thumb(bar.about), el('span', `badge ${bar.tone}`, '!'));
    node.append(el('div', 'problem-top', sign, el('div', '', el('h2', '', bar.title), bar.text && el('p', '', bar.text))));
    if (bar.button) node.append(el('div', 'answers', pill(bar.button, bar.act), bar.second && pill(bar.second, bar.actSecond, 'quiet')));
    return node;
  }
  if (bar.kind === 'changing') return changingBar(node, bar);

  tinted(node, bar.about);
  const place = el('span', '', bar.kind === 'opening' ? t('Opening…') : placeText(bar));
  const words = el('span', 'words', el('b', '', bar.title), place);
  if (bar.kind === 'opening') {
    node.className = 'bar tinted waiting';
    node.setAttribute('role', 'status');
    node.append(el('div', 'line', el('span', 'open-player', thumb(bar.about), words)));
    return node;
  }
  node.className = `bar tinted ${bar.playing === false ? 'paused' : ''}`;
  place.dataset.live = 'place';
  const open = el('button', 'open-player', thumb(bar.about), words);
  open.setAttribute('aria-label', t('{0}, show the player', bar.title));
  open.onclick = () => { haptic('tick'); playerOpen = true; paint(); };
  // Remote has Play among its keys, so there the bar carries the skips; Apps has no keys.
  const buttons = onApps
    ? [command('playpause', 'skip', t('Play or pause'), icon(bar.playing == null ? 'playpause' : bar.playing ? 'pause' : 'play', 's24'))]
    : [command('rewind', 'skip', t('Back 10 seconds'), icon('back10', 's28')), command('forward', 'skip', t('Forward 10 seconds'), icon('ahead10', 's28'))];
  if (bar.timed) {
    const fill = el('i', 'fill');
    fill.dataset.live = 'fill';
    node.append(fill);
    dragAlong(node, node);
  }
  node.append(el('div', 'line', open, ...buttons));
  return node;
}

function drawPlayer({ guest, message, now }) {
  const nodes = [];
  if (guest) {
    nodes.push(el('header', 'guest-head', el('div', '', el('h1', '', tvName || 'Mac TV'), el('small', '', t('Guest')))));
  } else {
    nodes.push(el('header', '', iconButton('chevron-down', 's24', t('Back to the remote'), () => { haptic('tick'); playerOpen = false; paint(); }, 'bare'),
      el('small', '', tvName || 'Mac TV'), iconButton('dots', '', t('Settings'), () => openSettings(), 'bare')));
  }
  if (message || !now) {
    nodes.push(el('div', 'arts', talk(message || { icon: 'tv', title: t('Nothing playing'), text: t('Play something on the TV to control it here.') })));
  } else {
    const art = el('div', now.about.movie ? 'poster' : 'poster wide', picture(now.about, 's44'));
    art.dataset.f = 'art';
    const place = el('div', 'sub', placeText(now));
    place.dataset.live = 'place';
    nodes.push(el('div', 'arts', art), el('h2', 'title', now.title), place);
    if (now.timed) {
      const played = el('i'), knob = el('span', 'knob'), track = el('div', 'track', el('div', 'rail', played), knob);
      played.dataset.live = 'fill';
      knob.dataset.live = 'knob';
      track.dataset.live = 'track';
      track.tabIndex = 0;
      track.setAttribute('role', 'slider');
      track.setAttribute('aria-label', t('Position'));
      track.setAttribute('aria-valuemin', '0');
      track.onkeydown = e => { if (e.key === 'ArrowLeft') skip(-10); else if (e.key === 'ArrowRight') skip(10); };
      dragAlong(track, track, true);
      const from = el('span'), to = el('span', '', clock(state.movie.duration));
      from.dataset.live = 'time';
      nodes.push(track, el('div', 'times', from, to));
    }
  }
  const active = !!now && !message;
  if (active) {
    nodes.push(el('div', 'transport', command('rewind', '', t('Back 10 seconds'), icon('back10', 's36')),
      command('playpause', '', t('Play or pause'), icon(now.playing == null ? 'playpause' : now.playing ? 'pause' : 'play', 's44')),
      command('forward', '', t('Forward 10 seconds'), icon('ahead10', 's36'))));
    if (now.player) {
      nodes.push(el('div', 'extras', command('activatebrowser', '', '', t('Show {0}', now.player)), command('browserfullscreen', '', '', t('Full screen')),
        ...(now.website && !guest ? [command('previouscontrol', '', '', t('Previous item')), command('nextcontrol', '', '', t('Next item'))] : [])));
    }
  }
  const keys = el('div', 'controls', guest && command('home', '', t('Home'), icon('tv')), command('mute', '', t('Mute'), icon('volume-x')),
    command('voldown', '', t('Volume down'), icon('minus')), command('volup', '', t('Volume up'), icon('plus')));
  keys.inert = message?.off === true;
  if (keys.inert) keys.style.opacity = '.35';
  nodes.push(keys);
  return nodes;
}

// The time moves on its own between answers from the Mac.
function tickTime() {
  const now = nowPlaying();
  if (!now) return;
  const time = position(), share = now.timed ? time / state.movie.duration * 100 + '%' : '0%';
  for (const node of document.querySelectorAll('#body [data-live]')) {
    const part = node.dataset.live;
    if (part === 'fill') node.style.width = share;
    else if (part === 'knob') node.style.left = share;
    else if (part === 'time') node.textContent = clock(time);
    else if (part === 'place') { const text = placeText(now); if (node.textContent !== text) node.textContent = text; }
    else if (part === 'track') {
      node.setAttribute('aria-valuemax', String(Math.round(state.movie.duration)));
      node.setAttribute('aria-valuenow', String(Math.round(time)));
      node.setAttribute('aria-valuetext', clock(time));
    }
  }
}
setInterval(() => { if (document.visibilityState === 'visible') tickTime(); }, 1000);

// Drag along the bar to move in the movie by as much; on the player's line, touch where to go.
function dragAlong(node, area, exact = false) {
  node.addEventListener('pointerdown', e => {
    if (e.button || !state?.movie || (!exact && e.target.closest('.skip'))) return;
    const box = area.getBoundingClientRect(), from = e.clientX, time = position(), duration = state.movie.duration;
    let line = null;
    const start = () => {
      dragging = { time };
      haptic('tick');
      node.classList.add('dragging');
      try { node.setPointerCapture(e.pointerId); } catch {}
      if (exact) return;
      line = el('div', 'line', el('b'), el('span', '', clock(duration)));
      line.firstChild.dataset.live = 'time';
      node.querySelector('.line').hidden = true;
      node.append(line);
    };
    const place = x => {
      dragging.time = Math.min(duration, Math.max(0, exact ? (x - box.left) / box.width * duration : time + (x - from) / box.width * duration));
      tickTime();
    };
    const move = event => {
      if (event.pointerId !== e.pointerId) return;
      if (!dragging && Math.abs(event.clientX - from) < 8) return;
      if (!dragging) start();
      place(event.clientX);
    };
    const end = event => {
      if (event.pointerId !== e.pointerId) return;
      node.removeEventListener('pointermove', move);
      node.removeEventListener('pointerup', end);
      node.removeEventListener('pointercancel', end);
      if (!dragging) return;
      const { time: chosen } = dragging;
      dragging = null;
      node.classList.remove('dragging');
      if (line) { line.remove(); node.querySelector('.line').hidden = false; }
      // The finger may have come up over the bar's own button.
      node.addEventListener('click', stop, { capture: true, once: true });
      setTimeout(() => node.removeEventListener('click', stop, { capture: true }), 50);
      if (event.type === 'pointerup' && state?.movie?.duration > 0) jump(chosen); else paint();
    };
    const stop = event => { event.preventDefault(); event.stopPropagation(); };
    node.addEventListener('pointermove', move);
    node.addEventListener('pointerup', end);
    node.addEventListener('pointercancel', end);
    if (exact) { start(); place(e.clientX); }
  });
}

// Settings choices: a list with a checkmark, in place of a dropdown.
function choiceRow(title, detail, selected, disabled, onPick) {
  const row = document.createElement('button');
  row.className = 'row';
  row.setAttribute('aria-pressed', String(selected));
  row.disabled = disabled;
  const name = document.createElement('span'); name.textContent = title; row.appendChild(name);
  if (detail) { const value = document.createElement('span'); value.className = 'value'; value.textContent = detail; row.appendChild(value); }
  row.onclick = onPick;
  return row;
}

function updateDisplays(setup) {
  availableDisplays = Array.isArray(setup?.displays) ? setup.displays : [];
  const selected = availableDisplays.find(display => display.preferred) || availableDisplays.find(display => display.current);
  $('#display-value').textContent = selected ? selected.name : t('None');
  $('#display-select').replaceChildren(...availableDisplays.map(display => choiceRow(display.name, display.current ? t('Showing now') : '',
    display === selected, displayChanging, () => chooseDisplay(display))));
  blank($('#display-blank'), availableDisplays.length ? null : { icon: 'monitor-off', title: t('No TV connected'), text: t('Connect one and it appears here.') });
}

// The browsers on this Mac, as the Mac lists them; an older Mac TV sends no list, so offer Built-in and Brave.
function renderPlayerChoices(current, braveInstalled, players) {
  if (!Array.isArray(players) || !players.length) {
    $('#website-player-value').textContent = current === 'brave' ? 'Brave' : t('Built-in');
    $('#website-player').replaceChildren(
      choiceRow(t('Built-in'), '', current !== 'brave', false, () => choosePlayer('embedded')),
      choiceRow('Brave', braveInstalled ? '' : t('Not installed'), current === 'brave', !braveInstalled && current !== 'brave', () => choosePlayer('brave')));
    return;
  }
  const selected = players.find(player => player.id === current) || players[0];
  $('#website-player-value').textContent = selected.name;
  $('#website-player').replaceChildren(...players.map(player =>
    choiceRow(player.name, '', player === selected, false, () => choosePlayer(player.id))));
}

// Apps: launch tiles, or the same tiles for arranging them.
const tileNodes = new Map();
function tileFor(app) {
  const made = JSON.stringify([app.name, app.icon]);
  let node = tileNodes.get(app.id);
  if (!node || node.dataset.made !== made) {
    const art = el('span', 'art', tilePicture(app));
    node = el('button', 'app', art, el('span', 'name', app.name));
    node.dataset.made = made;
    node.dataset.appId = app.id;
    art.dataset.f = 'app ' + app.id;
    node.onclick = () => editing ? chooseApp(app.id) : openApp(app);
    tileNodes.set(app.id, node);
  }
  return node;
}
function drawApps({ loaded, chosen, waiting, current, saving }, away) {
  const box = $('#apps');
  const pinned = apps.filter(app => app.pinned), rest = apps.filter(app => !app.pinned);
  box.classList.toggle('waiting', !!waiting);
  box.classList.toggle('away', away);
  box.setAttribute('aria-busy', String(!loaded || saving));
  if (!loaded) {
    const bones = count => Array.from({ length: count }, () => el('div', 'bone'));
    fill($('#pinned'), $('#pinned').childElementCount ? null : bones(4));
    fill($('#rest'), $('#rest').childElementCount ? null : bones(6));
    $('#tools').hidden = true;
    return;
  }
  for (const id of tileNodes.keys()) if (!apps.some(app => app.id === id)) tileNodes.delete(id);
  for (const app of apps) {
    const node = tileFor(app), opens = app.id === waiting && !editing, on = editing ? app.id === chosen : app.id === current;
    node.classList.toggle('current', on);
    node.classList.toggle('opening', opens);
    node.disabled = away || saving;
    if (editing) node.setAttribute('aria-pressed', String(on)); else node.removeAttribute('aria-pressed');
    node.setAttribute('aria-label', editing ? t('Change {0}', app.name) : on ? t('{0}, on the TV now', app.name) : t('Open {0}', app.name));
    const art = node.firstChild, cover = art.querySelector('.cover');
    if (opens && !cover) art.append(el('span', 'cover', spinner()));
    else if (!opens && cover) cover.remove();
  }
  // Favourites are large and the rest are small. Without favourites, everything is large.
  const active = document.activeElement;
  $('#pinned-label').hidden = !pinned.length;
  fill($('#pinned'), pinned.map(tileFor));
  $('#pinned').hidden = !pinned.length;
  $('#rest-label').hidden = !rest.length;
  $('#rest-label').textContent = pinned.length ? t('More') : t('All apps');
  $('#rest').classList.toggle('large', !pinned.length);
  $('#rest').hidden = !rest.length;
  fill($('#rest'), rest.map(tileFor));
  // Moving a tile takes the focus off it.
  if (active && active !== document.activeElement && box.contains(active)) active.focus({ preventScroll: true });
  blank($('#no-apps'), apps.length ? null : { icon: 'plus', title: t('No apps yet'), text: t('Add a streaming app or any website.'), button: t('Add app'), act: openAdd });
  $('#tools').hidden = editing || away;
  $('#tools').classList.toggle('only', !apps.length);
  $('#open-add').hidden = $('#open-edit').hidden = !apps.length;
}
function fill(box, nodes) {
  if (nodes && (nodes.length !== box.children.length || nodes.some((node, index) => box.children[index] !== node))) box.replaceChildren(...nodes);
}

// Opening takes a moment. The tile waits, and the remote comes up once the app is on the TV.
function openApp(app) {
  if (pending?.id === app.id) return;
  const mine = pending = { id: app.id, name: app.name, at: Date.now(), seen: false };
  said = null;
  paint();
  send('launch', { id: app.id }, 'tap').then(async () => {
    while (pending === mine) {
      await refresh();
      await pause(600);
    }
  });
}
function settleOpening() {
  if (!pending) return;
  const next = state.opening?.id || (state.externalBrowser?.opening ? state.current?.id : ''), waited = Date.now() - pending.at;
  if (next === pending.id) pending.seen = true;
  const there = state.mode === 'player' && state.current?.id === pending.id && !next;
  const failed = !!state.notice;
  // A Mac app has no player of its own to wait for, so a few seconds is all the wait it gets.
  if (!there && !failed && !(pending.seen && !next) && !(waited > 3000 && !next) && waited < 20000) return;
  pending = null;
  if (!failed && onApps && !editing) tab('remote');
}

let saidTimer = 0;
// A passing word in the bar. Problems stay until they're dealt with; the rest go by themselves.
function say(model, seconds = 0) {
  clearTimeout(saidTimer);
  said = model;
  if (seconds) saidTimer = setTimeout(() => { said = null; paint(); }, seconds * 1000);
  paint();
}
function chooseApp(id) {
  haptic('tick');
  chosenApp = id;
  say(null);
  // The bar has just taken some of the list's room.
  tileNodes.get(id)?.scrollIntoView({ block: 'nearest' });
}
function changingBar(node, { app: id, saving }) {
  const app = apps.find(app => app.id === id);
  if (!app) {
    node.className = 'bar saying';
    node.append(el('span', '', t('Tap an app to change it')));
    return node;
  }
  node.className = 'bar changing';
  const action = (name, label, description, able, act, className = '') => {
    const button = el('button', className, icon(name, 's20'), el('span', '', label));
    button.setAttribute('aria-label', description);
    button.disabled = saving || !able;
    button.dataset.action = name;
    button.onclick = act;
    return button;
  };
  const move = (offset, name) => changeApp('/apps/move', { id, offset }, app, t("{0} didn't move", app.name));
  node.append(el('div', 'chosen', thumb(about(app.name, app.id)), el('span', '', app.name)),
    el('div', 'four',
      action('arrow-left', t('Earlier'), t('Move {0} earlier', app.name), !!app.canMoveEarlier, () => move(-1)),
      action('arrow-right', t('Later'), t('Move {0} later', app.name), !!app.canMoveLater, () => move(1)),
      action('star', app.pinned ? t('Unpin') : t('Pin'), app.pinned ? t('Unpin {0}', app.name) : t('Pin {0}', app.name), true,
        () => changeApp('/apps/pin', { id, pinned: !app.pinned }, app, app.pinned ? t('{0} is still pinned', app.name) : t("{0} wasn't pinned", app.name))),
      action('trash-2', t('Remove'), t('Remove {0}', app.name), true,
        () => changeApp('/apps/remove', { id }, app, t('{0} is still there', app.name), t('{0} removed', app.name)), 'remove')));
  return node;
}
async function changeApp(path, body, app, failure, success = '') {
  if (appMutationPending) return;
  const focused = document.activeElement?.dataset?.action;
  appMutationPending = true;
  ++stateGeneration;
  haptic('tap');
  // Most changes are saved before there's time to read that they're being saved.
  const slow = setTimeout(() => say({ kind: 'saying', busy: true, text: t('Saving…') }), 350);
  let word = null, seconds = 0;
  try {
    await api(path, body);
    if (!await refresh(true)) {
      word = { kind: 'problem', tone: 'fix', icon: 'refresh-cw', title: t('Saved on the TV'), text: t("This list hasn't caught up yet."),
        button: t('Refresh'), act: () => { say(null); refresh(); } };
    } else if (success) {
      word = { kind: 'saying', text: success };
      seconds = 1.8;
    }
  } catch (e) {
    haptic('error');
    if (e.message !== 'unpaired' && !unreachable(e)) {
      // A 400 means the list here is old: another phone moved or removed something.
      word = { kind: 'problem', tone: 'fail', title: failure, about: about(app.name, app.id), button: t('OK'), act: () => say(null),
        text: e.status === 400 ? t('Another phone changed the list.') : t("The Mac couldn't save it. Check its storage.") };
    }
    await refresh(true);
  } finally {
    clearTimeout(slow);
    appMutationPending = false;
    if (!apps.some(app => app.id === chosenApp)) chosenApp = '';
    say(word, seconds);
    if (focused) document.querySelector(`#dock [data-action="${focused}"]:not(:disabled)`)?.focus({ preventScroll: true });
  }
}
function setEditing(on) {
  editing = on;
  chosenApp = '';
  say(null);
  $('#apps').scrollTop = 0;
}
$('#open-edit').onclick = () => { haptic('tick'); setEditing(true); };
$('#edit-done').onclick = () => { haptic('tick'); setEditing(false); };

// Files. IDs come from the server and remain opaque; names are always rendered as text.
let fileTrail = [], fileEntries = [], fileNext = null, selectedMovie = null, fileGeneration = 0, filesPage = 'files-page';
function openFiles() {
  showSheet('files-sheet');
  fileTrail = []; fileEntries = []; fileNext = null;
  $('#files-filter').value = '';
  selectedMovie = currentLocalMovie;
  showFilesPage('files-page');
  loadFiles();
}
// Folders, then a video, then its subtitles, each with a way back.
function showFilesPage(id) {
  filesPage = id;
  for (const page of ['files-page', 'video-page', 'subtitle-page']) $('#' + page).hidden = page !== id;
  const folder = fileTrail[fileTrail.length - 1];
  $('#files-title').textContent = id === 'subtitle-page' ? t('Subtitles') : id === 'video-page' ? selectedMovie.title : folder ? folder.name : t('Files');
  $('#files-back').hidden = id === 'files-page' && !fileTrail.length;
  hint($('#files-msg'), '');
  if (id === 'video-page') drawVideo();
}
$('#files-back').onclick = () => {
  haptic('tick');
  if (filesPage === 'subtitle-page') { showFilesPage('video-page'); return; }
  if (filesPage === 'files-page') fileTrail.pop();
  $('#files-filter').value = '';
  showFilesPage('files-page');
  loadFiles();
};
async function loadFiles(more = false) {
  const generation = ++fileGeneration;
  const folder = fileTrail[fileTrail.length - 1];
  const offset = more ? fileNext : 0;
  $('#files-more').disabled = true;
  if (!more) {
    fileEntries = []; fileNext = null;
    renderFiles({ busy: true, title: t('Opening {0}…', folder ? folder.name : t('Files')) });
  }
  try {
    const data = await api(folder ? `/files?folder=${encodeURIComponent(folder.id)}&offset=${encodeURIComponent(offset)}&limit=100` : '/files/roots');
    if (generation !== fileGeneration) return;
    const items = folder ? (data.entries || []) : (data.roots || []);
    fileEntries = more ? fileEntries.concat(items) : items;
    fileNext = folder && data.nextOffset != null ? data.nextOffset : null;
    renderFiles();
  } catch (e) {
    if (generation !== fileGeneration || e.message === 'unpaired') return;
    if (more) { renderFiles(); hint($('#files-msg'), problemText(e), 'fail'); return; }
    renderFiles({ icon: 'folder', tone: 'fail', title: t("Can't open {0}", folder ? folder.name : t('Files')),
      text: unreachable(e) ? problemText(e) : t("Its disk or server isn't connected."), button: t('Try again'), act: () => loadFiles() });
  } finally { if (generation === fileGeneration) $('#files-more').disabled = false; }
}
function fileRow(title, detail, act, { nav = false, disabled = false } = {}) {
  const row = el('button', nav ? 'row nav' : 'row', el('span', '', title, detail && el('span', 'detail', detail)));
  row.disabled = disabled;
  row.onclick = () => { haptic('tick'); act(); };
  return row;
}
function renderFiles(message = null) {
  const folder = fileTrail[fileTrail.length - 1];
  const filter = $('#files-filter').value.trim().toLocaleLowerCase();
  // A subtitle is only of use to a video that's been picked.
  const usable = fileEntries.filter(item => item.kind !== 'subtitle' || selectedMovie);
  const matches = usable.filter(item => item.name.toLocaleLowerCase().includes(filter));
  $('#files-search').hidden = !!message || (usable.length < 8 && !filter);
  $('#files-more').hidden = !!message || fileNext == null;
  $('#files-now').replaceChildren(...(!folder && !message && currentLocalMovie
    ? [fileRow(currentLocalMovie.title, t('On the TV now'), () => { selectedMovie = currentLocalMovie; showFilesPage('video-page'); }, { nav: true })] : []));
  $('#files-list').replaceChildren(...matches.map(item => {
    if (item.kind === 'directory') {
      return fileRow(item.name, '', () => {
        fileTrail.push({ id: item.id, name: item.name });
        $('#files-filter').value = '';
        showFilesPage('files-page');
        loadFiles();
      }, { nav: true });
    }
    if (item.kind === 'subtitle') return fileRow(item.name, t('Subtitle for {0}', selectedMovie.title), () => applySubtitle(item.id));
    return fileRow(item.name, '', () => { selectedMovie = { id: item.id, title: item.name }; showFilesPage('video-page'); }, { nav: true });
  }));
  if (!message && !matches.length) {
    if (filter) message = { icon: 'folder', title: t('No file called “{0}” here', $('#files-filter').value.trim()) };
    else if (fileNext == null) {
      message = folder ? { icon: 'folder', title: t('Nothing to play here'), text: t('This folder has no videos.'), button: t('Go back'), act: () => $('#files-back').onclick() }
        : { icon: 'folder', title: t('No folders yet'), text: t('Add one in Movies on the TV.') };
    }
  }
  blank($('#files-blank'), message);
}
$('#files-filter').addEventListener('input', () => renderFiles());
$('#files-more').onclick = () => { haptic('tick'); if (fileNext != null) loadFiles(true); };

function drawVideo() {
  $('#video-actions').replaceChildren(
    fileRow(t('Play on Mac TV'), '', () => playFile('native')),
    fileRow(t('Play in IINA'), iinaInstalled ? '' : t('Not installed on the Mac'), () => playFile('iina'), { disabled: !iinaInstalled }),
    fileRow(t('Subtitles'), iinaInstalled ? '' : t('These need IINA on the Mac'), openSubtitles, { nav: iinaInstalled, disabled: !iinaInstalled }));
}
// What the Mac was asked to do with a file, said under the list until it's done.
async function askForFile(words, path, body, { close = true } = {}) {
  hint($('#files-msg'), words);
  try {
    await api(path, body);
    haptic('tap');
    if (close) { closeSheets(); tab('remote'); }
    refresh();
    return true;
  } catch (e) {
    haptic('error');
    hint($('#files-msg'), e.status === 409 ? t("IINA didn't open.") : e.status === 400 ? t("That file isn't there any more.") : problemText(e), 'fail');
    return false;
  }
}
const playFile = player => selectedMovie && askForFile(t('Opening…'), '/files/play', { id: selectedMovie.id, player });
const applySubtitle = id => selectedMovie && askForFile(t('Opening…'), '/files/subtitle', { movie: selectedMovie.id, subtitle: id });

async function openSubtitles() {
  const movie = selectedMovie;
  showFilesPage('subtitle-page');
  subtitleActions();
  $('#subtitle-list').replaceChildren(el('div', 'row', el('span', '', t('Looking beside the movie…')), spinner()));
  try {
    const data = await api(`/files/subtitles?movie=${encodeURIComponent(movie.id)}`);
    if (movie !== selectedMovie) return;
    const found = (data.entries || []).map(item => fileRow(item.name, '', () => applySubtitle(item.id)));
    $('#subtitle-list').replaceChildren(...(found.length ? found : [el('div', 'row', el('span', '', t('No subtitles next to this movie')))]));
  } catch (e) {
    $('#subtitle-list').replaceChildren();
    hint($('#files-msg'), problemText(e), 'fail');
  }
}
function subtitleActions(wrong = null) {
  $('#subtitle-actions').replaceChildren(
    el('div', 'row', el('span', '', wrong ? wrong.name : t('A file on this phone'), wrong && el('span', 'detail fail', wrong.text)),
      pill(t('Choose'), () => $('#subtitle-upload').click(), 'quiet small')),
    fileRow(t('Search in IINA'), '', () => askForFile(t('Opening…'), '/files/subtitle-search', { movie: selectedMovie.id })),
    fileRow(t('Search on this phone'), '', () => {
      window.open('https://www.opensubtitles.org/en/search/sublanguageid-all/moviename-' + encodeURIComponent(selectedMovie.title.replace(/\.(mp4|m4v|mov|mkv|webm|avi|wmv|flv|ts|m2ts|mts|mpg|mpeg|3gp)$/i, '')), '_blank', 'noopener,noreferrer');
      hint($('#files-msg'), t('Download one, then choose it here.'));
    }));
}
$('#subtitle-upload').onchange = async e => {
  const input = e.target, file = input.files[0];
  if (!file || !selectedMovie) return;
  const wrong = text => { haptic('error'); subtitleActions({ name: file.name, text }); };
  try {
    if (!/\.srt$/i.test(file.name)) { wrong(t('Not a subtitle file')); return; }
    if (!file.size) { wrong(t('This file is empty')); return; }
    if (file.size > 256 * 1024) { wrong(t('Larger than 256 KB')); return; }
    let content;
    try { content = new TextDecoder('utf-8', { fatal: true }).decode(await file.arrayBuffer()); } catch { wrong(t("This subtitle can't be read. Try another file.")); return; }
    subtitleActions();
    await askForFile(t('Opening…'), '/files/subtitle-upload', { movie: selectedMovie.id, name: file.name, content });
  } finally { input.value = ''; }
};

function openAdd() {
  showSheet('add-sheet');
  webWrong('');
  hint($('#mac-hint'), '');
  addTab('web');
}
function addTab(which) {
  const mac = which === 'mac';
  $('#add-tabs').classList.toggle('second', mac);
  $('#add-web-tab').setAttribute('aria-selected', String(!mac));
  $('#add-mac-tab').setAttribute('aria-selected', String(mac));
  $('#web-form').hidden = mac;
  $('#mac-form').hidden = !mac;
  if (mac) searchMac();
}
$('#add-web-tab').onclick = () => { haptic('tick'); addTab('web'); };
$('#add-mac-tab').onclick = () => { haptic('tick'); addTab('mac'); };

function webWrong(text) {
  $('#web-url').parentNode.classList.toggle('wrong', !!text);
  hint($('#web-hint'), text || t('Mac TV finds the icon for you.'), text ? 'fail' : '');
}
// Commas and spaces are easy to type for dots; offer what was probably meant.
function meantAddress(typed) {
  const guess = typed.trim().toLowerCase().replace(/^https?:\/\//, '').replace(/[,\s]+/g, '.').replace(/[^a-z0-9./-]/g, '').replace(/^\.+|\.+$/g, '');
  return /^[a-z0-9-]+(\.[a-z0-9-]+)+(\/.*)?$/.test(guess) && guess !== typed.trim() ? guess : 'netflix.com';
}
$('#web-url').addEventListener('input', () => webWrong(''));
$('#web-form').onsubmit = e => { e.preventDefault(); addWebsite($('#web-url').value.trim(), $('#web-name').value.trim()); };
let addingApp = false;
async function addWebsite(url, name = '') {
  if (addingApp) return;
  if (!url) { haptic('error'); webWrong(t('Type its address, like netflix.com.')); return; }
  const field = $('#web-url').parentNode, busy = spinner();
  addingApp = true;
  $('#web-add').disabled = true;
  webWrong('');
  field.append(busy);
  hint($('#web-hint'), t('Adding it to the TV…'));
  try {
    const app = await api('/apps/add', { url, name });
    $('#web-url').value = ''; $('#web-name').value = '';
    webWrong('');
    added(app);
  } catch (error) {
    haptic('error');
    webWrong(error.status === 400 ? t("That isn't a website address. Try {0}.", meantAddress(url)) : problemText(error));
  } finally {
    addingApp = false;
    $('#web-add').disabled = false;
    busy.remove();
  }
}
async function added(app) {
  haptic('tap');
  closeSheets();
  await refresh();
  say({ kind: 'saying', text: t('{0} added', app.name) }, 1.8);
}

let macTimer = 0, macSearch = 0;
$('#mac-q').addEventListener('input', () => { clearTimeout(macTimer); macTimer = setTimeout(searchMac, 200); });
async function searchMac() {
  const mine = ++macSearch, query = $('#mac-q').value.trim();
  hint($('#mac-hint'), '');
  try {
    const list = await api(`/macapps?q=${encodeURIComponent(query)}`);
    if (mine !== macSearch) return;
    $('#mac-list').replaceChildren(...list.map(app => {
      const button = pill(app.added ? t('On the TV') : t('Add'), async () => {
        button.disabled = true;
        try { added(await api('/apps/add', { bundleID: app.bundleID })); }
        catch (e) { haptic('error'); button.disabled = false; hint($('#mac-hint'), problemText(e), 'fail'); }
      }, 'quiet small');
      button.setAttribute('aria-label', app.added ? t('{0} is on the TV', app.name) : t('Add {0}', app.name));
      button.disabled = app.added;
      return el('div', 'row', el('span', '', app.name), button);
    }));
    const site = query.toLowerCase().replace(/[^a-z0-9-]/g, '');
    blank($('#mac-blank'), list.length ? null : !query ? { icon: 'plus', title: t('No apps found on the Mac') }
      : site ? { title: t('No app called “{0}”', query), text: t('Add it by its website instead.'), button: t('Use {0}', site + '.com'),
        act: () => { addTab('web'); $('#web-url').value = site + '.com'; webWrong(''); $('#web-url').focus(); } }
        : { title: t('No app called “{0}”', query) });
  } catch (e) { if (mine === macSearch) hint($('#mac-hint'), problemText(e), 'fail'); }
}

// A six-digit code is exchanged once for a separate device credential.
function showPair() { if ($('#pair').classList.contains('show')) return; $('#pair').classList.add('show'); }
async function pair(code, name) {
  const data = await request('/pair', { code, name }, false);
  key = data.token;
  store.set(key);
  $('#pair').classList.remove('show');
  pairMessage('');
  return refresh();
}
// The code goes in on the page's own keypad (or a real keyboard), and pairs on its last digit.
let code = '', checkingCode = false, codeRest = 0;
function showCode() {
  const wrong = $('#digits').classList.contains('wrong');
  [...$('#digits').children].forEach((box, index) => {
    box.textContent = code[index] || '';
    box.classList.toggle('next', index === code.length && !checkingCode && !codeRest && !wrong);
  });
  $('#pair').classList.toggle('checking', checkingCode);
  $('#pair').classList.toggle('resting', !!codeRest);
  $('#pair-pad').inert = checkingCode || !!codeRest;
}
function pairMessage(text, tone = '', name = 'triangle-alert') {
  $('#pair-message').className = `pair-message ${tone}`;
  $('#pair-message').replaceChildren(...(text ? [name === 'busy' ? spinner() : icon(name, 's20'), el('span', '', text)] : []));
}
// What Paired devices calls this phone.
function phoneName() {
  const agent = navigator.userAgent;
  if (/iPhone/.test(agent)) return 'iPhone';
  if (/iPad/.test(agent) || (/Macintosh/.test(agent) && navigator.maxTouchPoints > 1)) return 'iPad';
  return /Android/.test(agent) ? t('Android phone') : t('Phone');
}
async function enterCode(next) {
  if (checkingCode || codeRest) return;
  code = next.replace(/\D/g, '').slice(0, 6);
  $('#digits').classList.remove('wrong');
  if (code.length < 6) { pairMessage(''); showCode(); return; }
  checkingCode = true;
  pairMessage(t('Checking…'), '', 'busy');
  showCode();
  try { await pair(code, phoneName()); haptic('tap'); }
  catch (e) {
    haptic('error');
    if (e.status === 429) {
      // The Mac takes no codes for a minute, so neither does the keypad.
      pairMessage(t('Too many tries. Wait a minute, then try again.'), 'fix', 'clock');
      codeRest = setTimeout(() => { codeRest = 0; pairMessage(''); showCode(); }, 60000);
    } else if (e.status === 401) {
      pairMessage(t("That code didn't work. Enter the one on the TV now."), 'fail');
      $('#digits').classList.add('wrong');
    } else if (unreachable(e)) pairMessage(problemText(e), 'fix', 'wifi-off');
    else pairMessage(e.status === 500 ? t("The Mac couldn't save this phone. Check its storage.") : e.message, 'fail');
  } finally {
    code = '';
    checkingCode = false;
    showCode();
  }
}
document.querySelectorAll('[data-digit]').forEach(b => b.onclick = () => { haptic('tick'); enterCode(code + b.dataset.digit); });
$('#erase').onclick = () => { haptic('tick'); enterCode(code.slice(0, -1)); };
document.addEventListener('keydown', e => {
  if (!$('#pair').classList.contains('show') || e.metaKey || e.ctrlKey || e.altKey) return;
  if (/^\d$/.test(e.key)) enterCode(code + e.key);
  else if (e.key === 'Backspace') enterCode(code.slice(0, -1));
});
document.addEventListener('paste', e => { if ($('#pair').classList.contains('show')) enterCode(e.clipboardData.getData('text')); });
showCode();

// A list row: a name with a detail under it, what fixes it, and a way to remove it.
function itemRow(title, detail, { tone = '', fix = null, remove, removeLabel }) {
  return el('div', 'row', el('span', '', title, detail && el('span', `detail ${tone}`, detail)), fix,
    iconButton('trash-2', 's20', removeLabel, () => { haptic('tick'); remove(); }, 'bare'));
}
const countLabel = count => count ? String(count) : t('None');

async function loadDevices() {
  const box = $('#devices'), note = $('#devices-msg');
  try {
    const devices = await api('/devices');
    box.replaceChildren(...devices.map(device => itemRow(device.name,
      [device.current && t('This phone'), device.guest && t('Guest until {0}', new Date(device.expiresAt).toLocaleString([], { dateStyle: 'medium', timeStyle: 'short' }))].filter(Boolean).join(' · '),
      { removeLabel: t('Remove {0}', device.name), remove: async () => {
        if (!confirm(t('Remove {0}?', device.name))) return;
        try {
          await api('/devices/revoke', { id: device.id });
          if (device.current) { key = ''; store.set(''); closeSheets(); showPair(); }
          else await loadDevices();
        } catch (e) { hint(note, notSaved(e), 'fail'); }
      } })));
    $('#devices-count').textContent = countLabel(devices.length);
    $('#revoke-all').hidden = devices.length === 0;
    hint(note, '');
  } catch (e) {
    box.replaceChildren();
    $('#revoke-all').hidden = true;
    hint(note, problemText(e), 'fail');
  }
}
const notSaved = e => e.status === 500 ? t("The Mac couldn't save it. Check its storage.") : e.status === 400 ? t('That was removed on another phone.') : problemText(e);

// A note under a field: the usual word, or what's wrong with what was typed.
function fieldNote(field, note, text, usual) {
  $(field).parentNode.classList.toggle('wrong', !!text);
  hint($(note), text || usual, text ? 'fail' : '');
}
const libraryNote = t('Its movies appear in Movies on the TV.');
const shareWrong = text => fieldNote('#share-address', '#shares-msg', text, libraryNote);
let sharesPoll = 0;
async function loadShares() {
  const box = $('#shares');
  let list;
  try { list = await api('/shares'); } catch (e) { hint($('#shares-msg'), problemText(e), 'fail'); return; }
  box.replaceChildren(...list.map(share => {
    const offline = !share.connected && !share.connecting;
    const row = itemRow(share.name, share.status, {
      tone: offline ? share.needsSignIn ? 'fix' : 'fail' : '',
      fix: share.connecting ? spinner() : !offline ? null : share.needsSignIn
        ? pill(t('Sign in'), () => signInToShare(share), 'quiet small')
        : pill(t('Try again'), async () => { try { await api('/shares/connect', { id: share.id }); } catch {} watchShares(); }, 'quiet small'),
      removeLabel: t('Remove {0}', share.name), remove: async () => {
        if (!confirm(t('Remove {0} from Mac TV?', share.name))) return;
        try { await api('/shares/remove', { id: share.id }); } catch (e) { hint($('#shares-msg'), notSaved(e), 'fail'); }
        loadShares();
      } });
    row.title = share.address || '';
    return row;
  }));
  box.hidden = list.length === 0;
  $('#shares-count').textContent = countLabel(list.length);
  return list;
}
// Signing in again is adding the same folder with a new password.
function signInToShare(share) {
  $('#share-form-label').textContent = t('Sign in to {0}', share.name);
  $('#share-add').textContent = t('Sign in');
  $('#share-address').value = share.address || '';
  $('#share-user').value = share.user || '';
  $('#share-password').value = '';
  shareWrong('');
  $(share.user ? '#share-password' : '#share-user').focus();
}
function resetShareForm() {
  $('#share-form-label').textContent = t('Add a folder');
  $('#share-add').textContent = t('Add');
  $('#share-address').value = ''; $('#share-user').value = ''; $('#share-password').value = '';
}
// Connecting takes a few seconds: refresh the list until it settles.
function watchShares() {
  clearTimeout(sharesPoll);
  let tries = 0;
  const tick = async () => {
    const list = await loadShares();
    if (list && list.some(share => share.connecting) && ++tries < 50) sharesPoll = setTimeout(tick, 1500);
  };
  tick();
}
$('#share-address').addEventListener('input', () => shareWrong(''));
$('#share-form').onsubmit = async e => {
  e.preventDefault();
  const address = $('#share-address').value.trim();
  if (!address) { haptic('error'); shareWrong(t('Type it like nas.local/Movies.')); return; }
  $('#share-add').disabled = true;
  try {
    await api('/shares/add', { address, user: $('#share-user').value.trim(), password: $('#share-password').value });
    resetShareForm();
    shareWrong('');
    haptic('tap');
  } catch (err) { shareWrong(err.status === 400 ? t('Type it like nas.local/Movies.') : problemText(err)); haptic('error'); }
  finally { $('#share-add').disabled = false; }
  watchShares();
};

let jellyfinPoll = 0;
const jellyfinWrong = text => fieldNote('#jellyfin-address', '#jellyfin-msg', text, libraryNote);
async function loadJellyfin() {
  const box = $('#jellyfin');
  let reply;
  try { reply = await api('/jellyfin'); } catch (e) { hint($('#jellyfin-msg'), problemText(e), 'fail'); return; }
  box.replaceChildren(...reply.servers.map(server => {
    const row = itemRow(server.name, server.status, { tone: server.connected === false ? 'fail' : '', removeLabel: t('Remove {0}', server.name), remove: async () => {
      if (!confirm(t('Sign out of {0} and remove it from Mac TV?', server.name))) return;
      try { await api('/jellyfin/remove', { id: server.id }); } catch (e) { hint($('#jellyfin-msg'), notSaved(e), 'fail'); }
      loadJellyfin();
    } });
    row.title = t('{0} on {1}', server.user, server.address);
    return row;
  }));
  box.hidden = reply.servers.length === 0;
  $('#jellyfin-count').textContent = countLabel(reply.servers.length);
  $('#jellyfin-add').disabled = reply.signingIn === true;
  if (reply.signingIn) hint($('#jellyfin-msg'), t('Signing in…'));
  return reply;
}
// Signing in takes a moment: check until it's done, then say how it went.
function watchJellyfin() {
  clearTimeout(jellyfinPoll);
  let tries = 0;
  const tick = async () => {
    const reply = await loadJellyfin();
    if (!reply) return;
    if (reply.signingIn && ++tries < 40) { jellyfinPoll = setTimeout(tick, 1000); return; }
    if (reply.error) { jellyfinWrong(reply.error); haptic('error'); }
    else { jellyfinWrong(''); $('#jellyfin-password').value = ''; }
  };
  tick();
}
$('#jellyfin-address').addEventListener('input', () => jellyfinWrong(''));
$('#jellyfin-form').onsubmit = async e => {
  e.preventDefault();
  const address = $('#jellyfin-address').value.trim();
  const user = $('#jellyfin-user').value.trim();
  if (!address || !user) { haptic('error'); jellyfinWrong(t('Add the server and your name.')); return; }
  try {
    await api('/jellyfin/add', { address, user, password: $('#jellyfin-password').value });
    haptic('tap');
  } catch (err) { jellyfinWrong(err.status === 400 ? t('Type it like 192.168.1.5:8096.') : problemText(err)); haptic('error'); return; }
  watchJellyfin();
};
$('#revoke-all').onclick = async () => {
  if (!confirm(t('Remove all paired devices, including this one?'))) return;
  try { await api('/devices/revoke-all', {}); key = ''; store.set(''); closeSheets(); showPair(); }
  catch (e) { hint($('#devices-msg'), notSaved(e), 'fail'); }
};

// Buttons. The bar and the player come and go, so one listener serves them all.
document.addEventListener('click', e => {
  const button = e.target.closest?.('[data-a]');
  if (!button) return;
  const action = button.dataset.a;
  if (action === 'playpause') playOrPause();
  else if (action === 'rewind') skip(-10);
  else if (action === 'forward') skip(10);
  else if (action === 'home') send(action).then(refresh);
  else send(action);
});
let websiteOpening = false;
$('#website-address').addEventListener('input', () => websiteWrong(''));
function websiteWrong(text) {
  $('#website-address').parentNode.classList.toggle('wrong', !!text);
  hint($('#website-error'), text, 'fail');
}
$('#open-website').onsubmit = async e => {
  e.preventDefault();
  if (websiteOpening) return;
  const input = $('#website-address'), url = input.value.trim();
  if (!url) { haptic('error'); websiteWrong(t('Type its address, like youtube.com.')); return; }
  websiteOpening = true;
  $('#website-go').disabled = true;
  websiteWrong('');
  try {
    await api('/browser/open', { url });
    input.value = '';
    haptic('tap');
    closeSheets();
    await refresh();
  } catch (error) {
    if (error.message !== 'unpaired') {
      websiteWrong(error.status === 400 ? t("That isn't a website address. Try {0}.", meantAddress(url))
        : error.status === 409 ? t('The TV is still opening something. Try again in a moment.') : problemText(error));
      haptic('error');
    }
  } finally {
    websiteOpening = false;
    $('#website-go').disabled = false;
  }
};
$('#type').onsubmit = e => {
  e.preventDefault();
  const typed = $('#typed').value;
  if (typed) send('text', { t: typed }, 'tap');
  $('#typed').value = '';
};

// Wake and Lock Screen settings
let wakingScreen = false, openingLockSettings = false;
function updateWakeInfo(info) {
  const note = $('#wake-info');
  if (!note) return;
  let stored = info;
  if (stored && typeof stored === 'object') {
    try { localStorage.setItem('mactvNetworkWake', JSON.stringify(stored)); } catch {}
  } else {
    try { stored = JSON.parse(localStorage.getItem('mactvNetworkWake') || 'null'); } catch { stored = null; }
  }
  const parts = [
    t('Use Screen off with Keep Mac awake to wake from this phone.'),
    t('To wake without a password prompt, set Require password after display turns off to Never in Lock Screen settings.')
  ];
  if (stored && typeof stored === 'object') {
    const details = [];
    if (typeof stored.enabled === 'boolean') details.push(stored.enabled ? t('Wake for network access: on') : t('Wake for network access: off'));
    if (stored.macAddress) details.push(t('MAC: {0}', stored.macAddress));
    if (stored.bonjourName) details.push(t('Host: {0}', stored.bonjourName));
    if (details.length) parts.push(details.join(' · ') + '.');
  }
  note.textContent = parts.join(' ');
}
// The pad's place shows how it's going: waking, then back to the pad, or why not.
async function wakeScreen() {
  if (wakingScreen) return;
  wakingScreen = true;
  wake = 'waking';
  paint();
  try {
    await api('/wake', {});
    haptic('tap');
    // A display can take a few seconds to say it's on.
    for (let tries = 0; tries < 6 && await refresh() && screenAsleep; tries++) await pause(800);
    wake = screenAsleep ? 'failed' : '';
  } catch (error) {
    // Only a request that never got an answer means the Mac is out of reach.
    wake = error.status ? 'failed' : '';
    if (error.message !== 'unpaired') {
      haptic('error');
      if (!error.status) online(false);
    }
  } finally {
    wakingScreen = false;
    paint();
  }
}
async function openLockScreenSettings() {
  if (openingLockSettings) return;
  openingLockSettings = true;
  const button = $('#open-lock-settings'), note = $('#lock-settings-msg');
  button.disabled = true;
  hint(note, t('Opening it on the Mac…'));
  try {
    const reply = await api('/system/lock-screen-settings', {});
    haptic('tap');
    hint(note, reply.message || t('Opened Lock Screen settings on the Mac.'), 'done');
    await refresh();
  } catch (error) {
    if (error.message !== 'unpaired') {
      haptic('error');
      if (error.status === 409) hint(note, t('Unlock the Mac first.'), 'fix');
      else hint(note, error.status ? t("The Mac couldn't open that page.") : problemText(error), 'fail');
    }
  } finally {
    openingLockSettings = false;
    button.disabled = false;
  }
}
$('#open-lock-settings').onclick = () => openLockScreenSettings();
updateWakeInfo();

// Sheets
let sheetOpener = null;
function showSheet(id) {
  if (!document.querySelector('.scrim.show')) sheetOpener = document.activeElement;
  document.querySelectorAll('.scrim').forEach(s => s.classList.toggle('show', s.id === id));
  const sheet = $(`#${id} .sheet`);
  sheet.tabIndex = -1;
  sheet.scrollTop = 0;
  sheet.focus({ preventScroll: true });
}
const closeSheets = () => {
  const open = document.querySelector('.scrim.show');
  document.querySelectorAll('.scrim').forEach(s => s.classList.remove('show'));
  if (open && sheetOpener?.isConnected) sheetOpener.focus({ preventScroll: true });
  sheetOpener = null;
};
document.querySelectorAll('.scrim').forEach(s => s.addEventListener('click', e => { if (e.target === s) closeSheets(); }));
document.querySelectorAll('[data-close]').forEach(b => b.onclick = () => { haptic('tick'); closeSheets(); });
document.addEventListener('keydown', e => { if (e.key === 'Escape') closeSheets(); });
$('#open-files').onclick = () => { haptic('tick'); openFiles(); };
$('#open-add').onclick = () => { haptic('tick'); openAdd(); };
$('#open-text').onclick = () => { haptic('tick'); websiteWrong(''); showSheet('text-sheet'); };
// Like a TV remote's power key: the screen goes off, and the same key wakes it.
$('#power').onclick = () => { if (screenAsleep) wakeScreen(); else send('screenoff', {}, 'tap').then(refresh); };
$('#open-power').onclick = () => { haptic('tick'); openSettings(); };
function openSettings(page = 'settings-main') {
  resetSleep();
  resetShareForm();
  shareWrong('');
  jellyfinWrong('');
  hint($('#lock-settings-msg'), '');
  showSheet('power-sheet');
  showPage(page);
  refresh(); loadDevices(); loadShares(); loadJellyfin();
}
// Settings opens sub-pages in place, each with a way back.
function showPage(id) {
  document.querySelectorAll('#power-sheet .page').forEach(page => { page.hidden = page.id !== id; });
  $('#power-sheet .sheet').scrollTop = 0;
}
document.querySelectorAll('#power-sheet [data-page]').forEach(row => row.onclick = () => { haptic('tick'); showPage(row.dataset.page); });
document.querySelectorAll('#power-sheet [data-back]').forEach(back => back.onclick = () => { haptic('tick'); showPage('settings-main'); });
document.querySelectorAll('#sleep-chips button').forEach(b => b.onclick = () => {
  const m = Number(b.dataset.m);
  send('sleeptimer', { m }, 'tap').then(refresh);
  showSleep(m);
});
async function chooseDisplay(display) {
  if (displayChanging) return;
  const note = $('#display-msg');
  displayChanging = true;
  hint(note, '');
  updateDisplays({ displays: availableDisplays.map(item => ({ ...item, preferred: item === display })) });
  try {
    await api('/display/select', { id: display.id });
    haptic('tap');
  } catch (error) {
    if (error.message !== 'unpaired') {
      hint(note, error.status === 400 ? t("{0} isn't connected.", display.name) : problemText(error), 'fail');
      haptic('error');
    }
  } finally {
    displayChanging = false;
    await refresh();
  }
}
async function choosePlayer(player) {
  const note = $('#browser-msg');
  hint(note, '');
  try {
    await api('/browser/preference', { player });
    haptic('tap');
  } catch (error) {
    if (error.message !== 'unpaired') {
      hint(note, error.status === 400 ? t("That browser isn't on the Mac any more.") : problemText(error), 'fail');
      haptic('error');
    }
  }
  await refresh();
}
$('#auto-skip').onchange = e => send('setting', { k: 'autoSkip', v: e.target.checked });
$('#auto-next').onchange = e => send('setting', { k: 'autoNext', v: e.target.checked });
$('#youtube-casting').onchange = e => send('setting', { k: 'youtubeCasting', v: e.target.checked });
$('#keep-awake').onchange = e => send('setting', { k: 'keepMacAwake', v: e.target.checked });
$('#lid-override').onchange = e => send('setting', { k: 'lidOverride', v: e.target.checked });
function showSleep(minutes) {
  document.querySelectorAll('#sleep-chips button').forEach(b => b.classList.toggle('on', Number(b.dataset.m) === (minutes ? -1 : 0)));
  $('#sleep-left').textContent = minutes ? t('Playback stops and the screen turns off in {0} min.', minutes) : '';
  $('#sleep-left').hidden = !minutes;
  if (minutes) document.querySelectorAll('#sleep-chips button').forEach(b => b.classList.toggle('on', b.dataset.m !== '0' && Number(b.dataset.m) >= minutes && Number(b.dataset.m) - minutes < 15));
}
$('#screen-on').onclick = () => { closeSheets(); tab('remote'); wakeScreen(); };
$('#screen-off').onclick = () => { closeSheets(); send('screenoff', {}, 'tap').then(refresh); };

let sleepArmed = false;
function resetSleep() { sleepArmed = false; $('#sleep').classList.remove('armed'); $('#sleep').textContent = t('Sleep Mac'); }
$('#sleep').onclick = () => {
  if (!sleepArmed) { sleepArmed = true; haptic('tick'); $('#sleep').classList.add('armed'); $('#sleep').textContent = t('Tap again to sleep the Mac'); return; }
  closeSheets(); send('sleep', {}, 'tap');
  // Stop asking for state until the next touch: with Wake for network access on, each request
  // through a Bonjour Sleep Proxy would wake the Mac straight back up.
  pausedForSleep = true;
};

// Tabs
function tab(which) {
  onApps = which === 'apps';
  playerOpen = false;
  editing = false;
  chosenApp = '';
  if (said) { clearTimeout(saidTimer); said = null; }
  paint();
}
$('#tab-remote').onclick = () => { haptic('tick'); tab('remote'); };
$('#tab-apps').onclick = () => { haptic('tick'); refresh(); tab('apps'); };

// Clickpad: tap a dot on the ring or swipe anywhere; hold a dot to repeat; tap the middle
// for OK. Taps outside the ring do nothing.
(() => {
  const pad = $('#clickpad');
  pad.querySelectorAll('button').forEach(button => button.addEventListener('click', e => {
    // Pointer gestures are handled below; keyboard/assistive activation produces detail=0.
    if (e.detail === 0) send(button.dataset.dir || 'ok', {}, 'tap');
  }));
  let start = null, timer = null, repeated = false;
  const zoneAt = (x, y) => {
    const r = pad.getBoundingClientRect();
    const cx = x - (r.left + r.width / 2), cy = y - (r.top + r.height / 2);
    const distance = Math.hypot(cx, cy);
    if (distance < $('#ok').getBoundingClientRect().width / 2 + 8) return 'ok';
    if (distance > pad.querySelector('.ring').getBoundingClientRect().width / 2 + 6) return null;
    return Math.abs(cx) > Math.abs(cy) ? (cx > 0 ? 'right' : 'left') : (cy > 0 ? 'down' : 'up');
  };
  const flash = zone => {
    const el = zone === 'ok' ? $('#ok') : pad.querySelector(`[data-dir="${zone}"]`);
    el.classList.add('hit');
    setTimeout(() => el.classList.remove('hit'), 140);
  };
  const stop = () => { clearTimeout(timer); clearInterval(timer); timer = null; };
  pad.addEventListener('pointerdown', e => {
    pad.setPointerCapture(e.pointerId);
    start = { x: e.clientX, y: e.clientY, zone: zoneAt(e.clientX, e.clientY), okHeld: false };
    repeated = false;
    if (start.zone === 'ok') {
      // Holding OK only means something in Arrange Apps (hold to remove), and only once the thumb has
      // stayed put for a moment: a swipe that starts in the middle is still a swipe, and a tap an OK.
      if (tvSheet === 'arrange-apps') {
        timer = setTimeout(() => {
          if (!start) return;
          start.okHeld = true;
          flash('ok');
          send('okdown', {}, 'tap');
        }, 200);
      }
    } else if (start.zone) {
      timer = setTimeout(() => {
        repeated = true;
        timer = setInterval(() => { flash(start.zone); send(start.zone, {}, 'repeat'); }, 130);
      }, 420);
    }
  });
  pad.addEventListener('pointermove', e => {
    if (!start || Math.hypot(e.clientX - start.x, e.clientY - start.y) <= 24) return;
    stop();
    // Moving away lets go of a hold, and the gesture carries on as a swipe.
    if (start.okHeld) { start.okHeld = false; send('okup', {}, 'tap'); }
  });
  pad.addEventListener('pointerup', e => {
    if (!start) return;
    stop();
    const dx = e.clientX - start.x, dy = e.clientY - start.y;
    const okHeld = start.okHeld;
    let zone = start.zone;
    start = null;
    if (okHeld) {
      send('okup', {}, 'tap');
      return;
    }
    if (Math.hypot(dx, dy) > 28) zone = Math.abs(dx) > Math.abs(dy) ? (dx > 0 ? 'right' : 'left') : (dy > 0 ? 'down' : 'up');
    else if (repeated || !zone) return;
    flash(zone);
    send(zone, {}, zone === 'ok' ? 'tap' : 'tick');
  });
  const cancelHold = () => {
    if (start?.okHeld) send('okup', {}, 'tap');
    stop();
    start = null;
  };
  pad.addEventListener('pointercancel', cancelHold);
  pad.addEventListener('lostpointercapture', cancelHold);
  document.addEventListener('visibilitychange', () => { if (document.visibilityState !== 'visible') cancelHold(); });
})();

let systemPointerAllowed = true;
function updateTouchpadPermission(state) {
  systemPointerAllowed = state.systemPointerAllowed !== false && state.guest !== true;
  $('#touchpad-hint').hidden = !systemPointerAllowed;
  $('#touchpad-permission').hidden = systemPointerAllowed || state.guest === true;
}
$('#touchpad-settings').onclick = async () => {
  const button = $('#touchpad-settings');
  button.disabled = true;
  try {
    await api('/system/pointer-settings', {});
  } catch (e) {
    $('#touchpad-permission-note').textContent = problemText(e);
  } finally {
    button.disabled = false;
  }
};

// Touchpad: one finger moves the pointer, tap clicks, two fingers scroll.
(() => {
  const tp = $('#touchpad');
  const fingers = new Map();
  let travel = 0, downAt = 0, multi = false, timer = 0, inFlight = null;
  let acc = { dx: 0, dy: 0, sy: 0 };
  const flush = () => {
    clearTimeout(timer);
    timer = 0;
    if (inFlight) return inFlight;
    inFlight = (async () => {
      // Keep fractional remainders so frequent small movements are not rounded away.
      while (true) {
        const dx = Math.round(acc.dx), dy = Math.round(acc.dy), sy = Math.round(acc.sy * -3);
        if (!dx && !dy && !sy) break;
        acc.dx -= dx; acc.dy -= dy; acc.sy += sy / 3;
        // One request at a time, including when a gesture changes from moving to scrolling.
        if (dx || dy) await api('/cmd', { a: 'pointer', dx, dy }).catch(() => {});
        if (sy) await api('/cmd', { a: 'scroll', dy: sy }).catch(() => {});
      }
    })().finally(() => { inFlight = null; });
    return inFlight;
  };
  tp.addEventListener('pointerdown', e => {
    // The settings button inside the pad is a button, not a touch on the Mac.
    if (e.target && e.target.closest && e.target.closest('button')) return;
    tp.setPointerCapture(e.pointerId);
    if (fingers.size === 0) { travel = 0; downAt = Date.now(); multi = false; }
    fingers.set(e.pointerId, { x: e.clientX, y: e.clientY });
    if (fingers.size > 1) multi = true;
  });
  tp.addEventListener('pointermove', e => {
    const f = fingers.get(e.pointerId);
    if (!f) return;
    const dx = e.clientX - f.x, dy = e.clientY - f.y;
    f.x = e.clientX; f.y = e.clientY;
    travel += Math.abs(dx) + Math.abs(dy);
    if (fingers.size > 1) acc.sy += dy / fingers.size;
    else { const gain = 1.6 + Math.min(Math.hypot(dx, dy) / 6, 3); acc.dx += dx * gain; acc.dy += dy * gain; }
    if (!timer) timer = setTimeout(flush, 33);
  });
  const lift = e => {
    if (!fingers.delete(e.pointerId)) return;
    if (fingers.size === 0 && e.type === 'pointerup' && !multi && travel < 8 && Date.now() - downAt < 300) {
      // Deliver the last movement before the tap, even on a slow connection.
      flush().then(() => send('click', {}, 'tap'));
    }
  };
  tp.addEventListener('pointerup', lift);
  tp.addEventListener('pointercancel', lift);
})();

// Old installations stored the shared six-digit code; exchange it automatically during migration.
paint();
const initialCode = /^\d{6}$/.test(qrCode) ? qrCode : (/^\d{6}$/.test(key) ? key : '');
if (initialCode) {
  if (/^\d{6}$/.test(key)) { key = ''; store.set(''); }
  pair(initialCode, phoneName()).catch(showPair);
} else { refresh(); }
let pausedForSleep = false;
document.addEventListener('pointerdown', () => { pausedForSleep = false; }, true);
setInterval(() => { if (document.visibilityState === 'visible' && !pausedForSleep) refresh(); }, 3000);
document.addEventListener('visibilitychange', () => {
  if (document.visibilityState !== 'visible') return;
  // Time spent out of sight isn't time without the Mac.
  troubleSince = 0;
  refresh();
});
