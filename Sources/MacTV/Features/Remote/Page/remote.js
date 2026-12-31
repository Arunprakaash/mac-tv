const $ = s => document.querySelector(s);

// The page's text in the Mac's language: English is the key, and the Mac puts the translations here
// (RemotePage.swift). `{0}` stands for a value. Text from the Mac itself arrives already translated.
const strings = window.macTVStrings || {};
const t = (text, ...values) => (strings[text] ?? text).replace(/\{(\d)\}/g, (_, index) => values[index] ?? '');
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

// Keep a reachable sleeping display distinct from an offline Mac.
function online(ok, sleeping = false, locked = false) {
  $('.status').hidden = ok && !sleeping && !locked;
  const wakeButton = $('#status-wake');
  if (wakeButton) wakeButton.hidden = !(ok && sleeping);
  // A Mac that's fully asleep is off the network unless Wake for network access wakes it.
  if (!ok) {
    $('#status').textContent = t("Can't reach the Mac. If it's asleep, wake it with its keyboard, lid, or Wake for network access.");
  } else if (locked && sleeping) {
    $('#status').textContent = t('Screen asleep and locked · Wake turns the display on; unlock on the Mac');
  } else if (locked) {
    $('#status').textContent = t('Mac locked · unlock on the Mac, or turn off Lock Screen password in Settings');
  } else if (sleeping) {
    $('#status').textContent = t('Screen asleep · tap Wake or any control');
  } else {
    $('#status').textContent = '';
  }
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
      if (!res.ok) throw new Error(data.error || res.statusText);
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
    if (e.message !== 'unpaired' && e.message !== 'cancelled') { online(false); haptic('error'); }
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
  const generation = ++stateGeneration;
  try {
    const s = await api('/state');
    // A newer refresh or an edit invalidates an older in-flight response.
    if (generation !== stateGeneration) return false;
    unanswered = 0;
    if (Array.isArray(s.addresses) && s.addresses.length) addresses.set(s.addresses);
    settleOnHome(s.home);
    online(true, s.displaysSleeping === true, s.screenLocked === true);
    if (typeof s.lockScreenPolicy === 'string' && s.lockScreenPolicy) $('#lock-policy-value').textContent = s.lockScreenPolicy;
    if (s.networkWake && typeof s.networkWake === 'object') updateWakeInfo(s.networkWake);
    updateTouchpadPermission(s);
    document.body.classList.toggle('guest', s.guest === true);
    $('#tv-name').textContent = typeof s.device === 'string' && s.device || 'Mac TV';
    screenAsleep = s.displaysSleeping === true;
    $('#power').setAttribute('aria-label', screenAsleep ? t('Wake screen') : t('Screen off'));
    showNow(s);
    if (s.guest === true) {
      document.querySelectorAll('.scrim.show').forEach(sheet => sheet.classList.remove('show'));
      if (!$('#apps-view').hidden) tab('remote');
    }
    const focused = appFocus();
    apps = s.apps;
    currentLocalMovie = s.currentLocalMovie || null;
    tvSheet = typeof s.sheet === 'string' ? s.sheet : '';
    iinaInstalled = !!s.iinaInstalled;
    updateMovieOptions();
    showSleep(s.sleepMinutes || 0);
    $('#auto-skip').checked = s.autoSkip;
    $('#auto-next').checked = s.autoNext;
    if ($('#youtube-casting')) $('#youtube-casting').checked = s.youtubeCasting !== false;
    $('#keep-awake').checked = s.keepMacAwake;
    $('#lid-override').checked = s.lidOverride;
    $('#lid-status').textContent = s.lidStatus || '';
    if (!displayChanging) updateDisplays(s.displaySetup);
    renderPlayerChoices(typeof s.websitePlayer === 'string' ? s.websitePlayer : 'embedded', s.braveInstalled === true, s.websitePlayers);
    const player = s.externalPlayer && s.externalPlayer.name === 'IINA' ? s.externalPlayer : null;
    $('#iina-controls').hidden = !player;
    const iinaStatus = player && typeof player.status === 'string' ? player.status : '';
    const iinaError = player && typeof player.error === 'string' ? player.error : '';
    $('#iina-status').textContent = iinaStatus;
    $('#iina-status').hidden = !iinaStatus;
    $('#iina-error').textContent = iinaError;
    $('#iina-error').hidden = !iinaError;
    const browser = s.externalBrowser;
    $('#browser-controls').hidden = !browser;
    const browserError = browser && typeof browser.error === 'string' ? browser.error : '';
    $('#browser-error').textContent = browserError;
    $('#browser-error').hidden = !browserError;
    $('#browser-retry').hidden = !browserError;
    $('#browser-retry').disabled = !!(browser && browser.opening);
    $('#browser-control-note').textContent = browser && browser.accessibilityAllowed === false
      ? t('Allow Mac TV in Privacy & Security > {0} to open, place and send input to {1}.', browser.permissionPane || t('Accessibility'), browser.name || t('the browser')) : '';
    $('#browser-return').textContent = t('Return to {0}', browser && browser.name ? browser.name : t('Browser'));
    const sig = JSON.stringify(s.apps);
    if (sig !== appsShown) {
      appsShown = sig;
      if (!appMutationPending) renderApps(focused);
    }
    return true;
  } catch (e) {
    if (generation === stateGeneration && e.message !== 'unpaired') {
      online(false);
      // About nine seconds without an answer: look for the Mac at its other addresses.
      if (++unanswered >= 3) moveToAnotherAddress();
    }
    return false;
  }
}

// What's on: the app or movie, with its place in a movie that Mac TV plays itself.
const clock = seconds => {
  const total = Math.max(0, Math.floor(seconds)), pad = n => String(n).padStart(2, '0');
  const h = Math.floor(total / 3600), m = Math.floor(total / 60) % 60;
  return (h ? h + ':' + pad(m) : m) + ':' + pad(total % 60);
};
let artShown = '';
function showNow(s) {
  const title = s.mode === 'player' ? s.current?.name || s.currentLocalMovie?.title || '' : '';
  document.body.classList.toggle('playing', !!title);
  $('#now').hidden = !title;
  $('#now-title').textContent = title;
  const { time, duration, playing } = s.movie || {};
  $('#now-play').classList.toggle('playing', !!title && playing === true);
  showArt(s, title);
  const timed = !!title && Number.isFinite(time) && duration > 0;
  $('#now-progress').hidden = !timed;
  if (!timed) return;
  $('#now-bar').style.width = Math.min(100, Math.max(0, time / duration * 100)) + '%';
  $('#now-time').textContent = clock(time);
  $('#now-duration').textContent = clock(duration);
}
// The movie's poster, or the wide tile of the app that's open. Changes only when what's on does.
async function showArt(s, title) {
  const app = title && (s.apps || []).find(app => app.id === s.current?.id && app.icon);
  const wanted = app ? 'app ' + app.id : title && s.movie?.artwork && s.guest !== true ? 'movie ' + title : '';
  if (wanted === artShown) return;
  artShown = wanted;
  const art = $('#now-art');
  const show = shown => { art.hidden = !shown; document.body.classList.toggle('art', shown); };
  show(false);
  if (art.src.startsWith('blob:')) URL.revokeObjectURL(art.src);
  if (!wanted) return;
  art.className = app ? 'tile' : '';
  art.onload = () => show(true);
  art.onerror = () => show(false);
  if (app) { art.src = `${base}/tile/${encodeURIComponent(app.id)}`; return; }
  try {
    // Posters are private to paired phones, so they're asked for with the key.
    const reply = await fetch(base + '/artwork', { headers: { 'X-Couch-Key': key } });
    if (reply.ok && artShown === wanted) art.src = URL.createObjectURL(await reply.blob());
  } catch { artShown = ''; }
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
  const list = $('#display-select');
  availableDisplays = Array.isArray(setup?.displays) ? setup.displays : [];
  const selected = availableDisplays.find(display => display.preferred) || availableDisplays.find(display => display.current);
  $('#display-value').textContent = selected ? selected.name : t('None');
  list.replaceChildren(...(availableDisplays.length
    ? availableDisplays.map(display => choiceRow(display.name, display.current ? t('Showing now') : '', display === selected,
        displayChanging, () => chooseDisplay(display)))
    : [choiceRow(t('No displays available'), '', false, true, () => {})]));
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

// Apps: launch tiles, or accessible controls for arranging the same apps.
let editing = false;
function appFocus() {
  const active = document.activeElement;
  if (!$('#apps').contains(active) || !active.dataset.appId) return null;
  return { id: active.dataset.appId, action: active.dataset.action, element: active,
           index: apps.findIndex(app => app.id === active.dataset.appId) };
}
function appArt(app) {
  const art = document.createElement('span');
  art.className = 'art';
  if (app.icon) {
    const img = document.createElement('img');
    // The TV's wide tile, or the plain icon if the Mac has no tile for it.
    const version = `${encodeURIComponent(app.id)}?v=${encodeURIComponent(appsShown.length)}`;
    img.src = `${base}/tile/${version}`;
    img.onerror = () => { img.onerror = null; img.className = 'square'; img.src = `${base}/icon/${version}`; };
    img.alt = '';
    art.appendChild(img);
  } else {
    art.textContent = app.name.slice(0, 1).toUpperCase();
  }
  return art;
}
function favouriteBadge() {
  const badge = document.createElement('span');
  badge.className = 'favourite';
  badge.textContent = '★';
  badge.setAttribute('aria-hidden', 'true');
  return badge;
}
function appMessage(message, error = false) {
  const note = $('#apps-msg');
  note.textContent = message;
  note.className = error ? 'note err' : 'note ok';
  note.hidden = !message;
}
async function changeApp(path, body, message) {
  if (appMutationPending) return;
  const focused = appFocus();
  appMutationPending = true;
  ++stateGeneration;
  $('#apps').setAttribute('aria-busy', 'true');
  $('#apps').querySelectorAll('button').forEach(button => { button.disabled = true; });
  $('#edit-apps').disabled = true;
  appMessage(t('Saving…'));
  haptic('tap');
  try {
    await api(path, body);
    const updated = await refresh(true);
    appMessage(updated ? message : t('Saved on the TV. Reconnect to refresh the app list.'), !updated);
  } catch (e) {
    haptic('error');
    appMessage(e.message === 'unpaired' ? t('Pair with the TV first.') : t(e.message), true);
    // Another remote may have changed the app or its position.
    await refresh(true);
  } finally {
    appMutationPending = false;
    // Do not take focus back if the user moved to Done or another sheet while waiting.
    const keepFocus = focused && (document.activeElement === focused.element || document.activeElement === document.body);
    renderApps(keepFocus ? focused : null);
  }
}
function renderApps(focused = appFocus()) {
  const box = $('#apps');
  const view = $('#apps-view');
  const scrollTop = view.scrollTop;
  box.textContent = '';
  box.classList.toggle('editing', editing);
  box.setAttribute('aria-busy', String(appMutationPending));
  for (const app of apps) {
    if (editing) {
      const card = document.createElement('div');
      card.className = 'app-editor';
      const head = document.createElement('div');
      head.className = 'app-editor-head';
      const icon = document.createElement('span');
      icon.className = 'app';
      icon.appendChild(appArt(app));
      if (app.pinned) icon.appendChild(favouriteBadge());
      const name = document.createElement('span');
      name.className = 'app-editor-name';
      name.textContent = app.name;
      head.append(icon, name);
      const actions = document.createElement('div');
      actions.className = 'app-actions';
      const action = (kind, label, description, available, path, body, message) => {
        const button = document.createElement('button');
        button.className = kind;
        button.textContent = label;
        button.dataset.appId = app.id;
        button.dataset.action = kind;
        button.setAttribute('aria-label', description);
        button.disabled = appMutationPending || !available;
        button.onclick = () => changeApp(path, body, message);
        actions.appendChild(button);
        return button;
      };
      const pin = action('pin', app.pinned ? t('★ Unpin') : t('☆ Pin favourite'),
        app.pinned ? t('Unpin {0}', app.name) : t('Pin {0}', app.name), true, '/apps/pin', { id: app.id, pinned: !app.pinned },
        app.pinned ? t('{0} unpinned.', app.name) : t('{0} pinned as a favourite.', app.name));
      pin.setAttribute('aria-pressed', String(!!app.pinned));
      action('remove', t('Remove'), t('Remove {0}', app.name), true, '/apps/remove', { id: app.id }, t('Removed {0}.', app.name));
      action('earlier', t('↑ Earlier'), t('Move {0} earlier', app.name), !!app.canMoveEarlier,
        '/apps/move', { id: app.id, offset: -1 }, t('Moved {0} earlier.', app.name));
      action('later', t('↓ Later'), t('Move {0} later', app.name), !!app.canMoveLater,
        '/apps/move', { id: app.id, offset: 1 }, t('Moved {0} later.', app.name));
      card.append(head, actions);
      box.appendChild(card);
      continue;
    }
    const b = document.createElement('button');
    b.className = 'app';
    b.dataset.appId = app.id;
    b.dataset.action = 'launch';
    const name = document.createElement('span');
    name.textContent = app.name;
    b.append(appArt(app), name);
    if (app.pinned) b.appendChild(favouriteBadge());
    b.setAttribute('aria-label', app.pinned ? t('Open {0}, favourite', app.name) : t('Open {0}', app.name));
    b.onclick = () => {
      tab('remote');
      send('launch', { id: app.id }, 'tap');
    };
    box.appendChild(b);
  }
  if (!editing) {
    box.append(
      toolTile('files', t('Files on Mac'), '<path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/>', openFiles),
      toolTile('add', t('Add app'), '<path d="M12 5v14M5 12h14"/>', openAdd),
      toolTile('edit', t('Edit apps'), '<path d="M4 20l1-5L16 4l4 4L9 19z"/>', () => setEditing(true)));
  }
  $('#edit-head').hidden = !editing;
  $('#edit-apps').disabled = appMutationPending;
  $('#edit-note').hidden = !editing;
  if (focused && !view.hidden && !$('#pair').classList.contains('show')) {
    const buttons = [...box.querySelectorAll('button[data-app-id]')];
    const sameApp = buttons.filter(button => button.dataset.appId === focused.id && !button.disabled);
    const target = sameApp.find(button => button.dataset.action === focused.action) || sameApp[0]
      || buttons.find(button => button.dataset.appId === apps[Math.min(Math.max(focused.index, 0), apps.length - 1)]?.id && !button.disabled)
      || $('#edit-apps');
    target.focus({ preventScroll: true });
  }
  view.scrollTop = scrollTop;
}
// A grey tile after the apps, for something that isn't one.
function toolTile(kind, label, path, onClick) {
  const tile = document.createElement('button');
  tile.className = `app tool ${kind}`;
  tile.innerHTML = `<span class="art"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">${path}</svg></span>`;
  const name = document.createElement('span');
  name.textContent = label;
  tile.appendChild(name);
  tile.onclick = () => { haptic('tick'); onClick(); };
  return tile;
}
function setEditing(on) {
  editing = on;
  appMessage('');
  renderApps();
  $('#apps-view').scrollTop = 0;
}
$('#edit-apps').onclick = () => { haptic('tick'); setEditing(false); };

// File IDs come from the server and remain opaque; names are always rendered as text.
let fileTrail = [], fileEntries = [], fileNext = null, selectedMovie = null, fileGeneration = 0;
function fileMessage(message, error = false) {
  $('#files-msg').textContent = message;
  $('#files-msg').className = error ? 'note err' : 'note';
}
function updateMovieOptions() {
  $('#play-iina').disabled = !iinaInstalled;
  $('#play-iina').textContent = iinaInstalled ? t('Play in IINA') : t('IINA not installed');
  $('#subtitle-search-iina').disabled = !iinaInstalled;
}
async function loadFiles(more = false) {
  const generation = ++fileGeneration;
  const folder = fileTrail[fileTrail.length - 1];
  const offset = more ? fileNext : 0;
  fileMessage(t('Loading…'));
  try {
    const data = await api(folder ? `/files?folder=${encodeURIComponent(folder.id)}&offset=${encodeURIComponent(offset)}&limit=100` : '/files/roots');
    if (generation !== fileGeneration) return;
    const items = folder ? (data.entries || []) : (data.roots || []);
    fileEntries = more ? fileEntries.concat(items) : items;
    fileNext = folder && data.nextOffset != null ? data.nextOffset : null;
    fileMessage('');
    renderFiles();
  } catch (e) {
    if (generation !== fileGeneration) return;
    fileMessage(e.message === 'unpaired' ? t('Pair with the TV first.') : t(e.message), true);
  }
}
function renderFiles() {
  $('#files-path').textContent = [t('Locations'), ...fileTrail.map(item => item.name)].join(' › ');
  $('#files-back').disabled = !fileTrail.length;
  $('#files-more').hidden = fileNext == null;
  const list = $('#files-list'); list.textContent = '';
  const filter = $('#files-filter').value.trim().toLocaleLowerCase();
  const matches = fileEntries.filter(item => item.name.toLocaleLowerCase().includes(filter));
  for (const item of matches) {
    const button = document.createElement('button');
    const name = document.createElement('span'); name.textContent = item.name;
    const tag = document.createElement('span');
    tag.textContent = item.kind === 'directory' ? t('Folder ›') : item.kind === 'subtitle' ? t('Subtitle') : t('Video');
    button.append(name, tag);
    button.onclick = () => {
      if (item.kind === 'directory') {
        fileTrail.push({ id:item.id, name:item.name });
        $('#files-filter').value = ''; loadFiles();
      } else if (item.kind === 'video') {
        selectedMovie = { id:item.id, title:item.name };
        $('#movie-name').textContent = item.name;
        $('#movie-options').hidden = false;
        $('#subtitle-panel').hidden = true;
        fileMessage(t('Choose a player or subtitle option.'));
      } else if (item.kind === 'subtitle' && selectedMovie) {
        applySubtitle(item.id);
      } else {
        fileMessage(t('Select a video first, then choose a subtitle.'));
      }
    };
    list.appendChild(button);
  }
  if (!matches.length) {
    const empty = document.createElement('p'); empty.className = 'note';
    empty.textContent = filter ? t('No loaded filenames match.') : t('No playable files or folders here.');
    list.appendChild(empty);
  }
}
function openFiles() {
  $('#files-sheet').classList.add('show');
  fileTrail = []; fileEntries = []; fileNext = null; $('#files-filter').value = '';
  selectedMovie = currentLocalMovie;
  $('#movie-options').hidden = !selectedMovie; $('#subtitle-panel').hidden = true;
  if (selectedMovie) $('#movie-name').textContent = selectedMovie.title;
  updateMovieOptions(); loadFiles();
}
$('#files-back').onclick = () => { if (fileTrail.length) { fileTrail.pop(); $('#files-filter').value = ''; loadFiles(); } };
$('#files-filter').addEventListener('input', renderFiles);
$('#files-more').onclick = () => { if (fileNext != null) loadFiles(true); };
async function playFile(player) {
  if (!selectedMovie) return;
  try {
    fileMessage(t('Opening video…'));
    await api('/files/play', { id:selectedMovie.id, player });
    fileMessage(player === 'iina' ? t('Playback requested in IINA on the Mac.') : t('Playback requested on Mac TV.'));
    refresh();
  } catch (e) { fileMessage(e.message === 'unpaired' ? t('Pair with the TV first.') : t(e.message), true); }
}
$('#play-native').onclick = () => playFile('native');
$('#play-iina').onclick = () => playFile('iina');
async function applySubtitle(id) {
  if (!selectedMovie) return;
  try { await api('/files/subtitle', { movie:selectedMovie.id, subtitle:id }); fileMessage(t('Opening the video with subtitles in IINA.')); }
  catch (e) { fileMessage(e.message === 'unpaired' ? t('Pair with the TV first.') : t(e.message), true); }
}
$('#subtitle-options').onclick = async () => {
  if (!selectedMovie) return;
  $('#subtitle-panel').hidden = false;
  const list = $('#subtitle-list'); list.textContent = '';
  try {
    const data = await api(`/files/subtitles?movie=${encodeURIComponent(selectedMovie.id)}`);
    for (const item of data.entries || []) {
      const button = document.createElement('button'); button.textContent = item.name;
      button.onclick = () => applySubtitle(item.id); list.appendChild(button);
    }
    if (!list.childElementCount) { const note = document.createElement('p'); note.className = 'note'; note.textContent = t('No subtitles found beside this video.'); list.appendChild(note); }
  } catch (e) { fileMessage(e.message === 'unpaired' ? t('Pair with the TV first.') : t(e.message), true); }
};
$('#subtitle-upload').onchange = async e => {
  const input = e.target, file = input.files[0];
  if (!file || !selectedMovie) return;
  try {
    if (!/\.srt$/i.test(file.name) || !file.size || file.size > 256 * 1024) throw new Error(t('Choose a non-empty .srt file up to 256 KB.'));
    const content = new TextDecoder('utf-8', { fatal:true }).decode(await file.arrayBuffer());
    await api('/files/subtitle-upload', { movie:selectedMovie.id, name:file.name, content });
    fileMessage(t('Subtitle uploaded; opening the video in IINA.'));
  } catch (err) { fileMessage(err.message === 'unpaired' ? t('Pair with the TV first.') : t(err.message), true); }
  finally { input.value = ''; }
};
$('#subtitle-search-iina').onclick = async () => {
  if (!selectedMovie) return;
  try { await api('/files/subtitle-search', { movie:selectedMovie.id }); fileMessage(t('Requested subtitle search in IINA.')); }
  catch (e) { fileMessage(e.message === 'unpaired' ? t('Pair with the TV first.') : t(e.message), true); }
};
$('#subtitle-search-web').onclick = () => {
  if (!selectedMovie) return;
  window.open('https://www.opensubtitles.org/en/search/sublanguageid-all/moviename-' + encodeURIComponent(selectedMovie.title.replace(/\.(mp4|m4v|mov|mkv|webm|avi|wmv|flv|ts|m2ts|mts|mpg|mpeg|3gp)$/i, '')), '_blank', 'noopener,noreferrer');
  fileMessage(t('Download a subtitle on your phone, then upload the .srt here.'));
};

function openAdd() {
  $('#add-sheet').classList.add('show');
  $('#add-msg').textContent = '';
  $('#add-msg').className = 'note';
  addTab('web');
}
function addTab(which) {
  $('#add-web-tab').classList.toggle('on', which === 'web');
  $('#add-mac-tab').classList.toggle('on', which === 'mac');
  $('#web-form').hidden = which !== 'web';
  $('#mac-form').hidden = which !== 'mac';
  if (which === 'mac') searchMac();
}
$('#add-web-tab').onclick = () => { haptic('tick'); addTab('web'); };
$('#add-mac-tab').onclick = () => { haptic('tick'); addTab('mac'); };

function added(result) {
  haptic('tap');
  const msg = $('#add-msg');
  msg.className = 'note ok';
  msg.textContent = t("Added {0}. It's on the TV now.", result.name);
  refresh();
  setTimeout(() => { closeSheets(); }, 1400);
}
function failed(e) {
  haptic('error');
  const msg = $('#add-msg');
  msg.className = 'note err';
  msg.textContent = e.message === 'unpaired' ? t('Pair with the TV first.') : t(e.message);
}
$('#web-form').onsubmit = e => {
  e.preventDefault();
  const url = $('#web-url').value.trim();
  if (!url) { failed(new Error(t('Enter a website address.'))); return; }
  $('#add-msg').className = 'note';
  $('#add-msg').textContent = t('Adding…');
  api('/apps/add', { url, name: $('#web-name').value.trim() }).then(r => {
    $('#web-url').value = ''; $('#web-name').value = '';
    added(r);
  }).catch(failed);
};

let macTimer = 0;
$('#mac-q').addEventListener('input', () => { clearTimeout(macTimer); macTimer = setTimeout(searchMac, 200); });
async function searchMac() {
  try {
    const list = await api(`/macapps?q=${encodeURIComponent($('#mac-q').value)}`);
    const box = $('#mac-list');
    box.textContent = '';
    for (const app of list) {
      const b = document.createElement('button');
      const name = document.createElement('span');
      name.textContent = app.name;
      const tag = document.createElement('span');
      tag.textContent = app.added ? t('On TV') : t('Add');
      b.append(name, tag);
      b.disabled = app.added;
      b.onclick = () => api('/apps/add', { bundleID: app.bundleID }).then(added).catch(failed);
      box.appendChild(b);
    }
    if (!list.length) box.innerHTML = `<p class="note">${t('No apps match.')}</p>`;
  } catch (e) { failed(e); }
}

// A six-digit code is exchanged once for a separate device credential.
function showPair() { if ($('#pair').classList.contains('show')) return; $('#pair').classList.add('show'); }
async function pair(code, name) {
  const data = await request('/pair', { code, name }, false);
  key = data.token;
  store.set(key);
  $('#pair').classList.remove('show');
  $('#pair-err').textContent = '';
  return refresh();
}
// The code goes in on the page's own keypad (or a real keyboard), and pairs on its last digit.
let code = '', checkingCode = false;
function showCode() {
  [...$('#digits').children].forEach((box, index) => {
    box.textContent = code[index] || '';
    box.classList.toggle('next', index === code.length);
  });
  $('#pair').classList.toggle('busy', checkingCode);
}
// What Paired devices calls this phone.
function phoneName() {
  const agent = navigator.userAgent;
  if (/iPhone/.test(agent)) return 'iPhone';
  if (/iPad/.test(agent) || (/Macintosh/.test(agent) && navigator.maxTouchPoints > 1)) return 'iPad';
  return /Android/.test(agent) ? t('Android phone') : t('Phone');
}
async function enterCode(next) {
  if (checkingCode) return;
  code = next.replace(/\D/g, '').slice(0, 6);
  $('#pair-err').textContent = '';
  $('#digits').classList.remove('wrong');
  if (code.length < 6) { showCode(); return; }
  checkingCode = true;
  showCode();
  try { await pair(code, phoneName()); haptic('tap'); }
  catch (e) {
    haptic('error');
    $('#pair-err').textContent = e.message;
    $('#digits').classList.add('wrong');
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
// A list row: a name with a detail under it, and its buttons on the right.
function itemRow(title, detail, buttons) {
  const row = document.createElement('div');
  row.className = 'row item';
  const text = document.createElement('span'); text.className = 'text';
  const name = document.createElement('span'); name.textContent = title; text.appendChild(name);
  if (detail) { const sub = document.createElement('span'); sub.className = 'detail'; sub.textContent = detail; text.appendChild(sub); }
  const actions = document.createElement('div'); actions.className = 'item-actions';
  actions.append(...buttons);
  row.append(text, actions);
  return row;
}
function linkButton(label, onClick, danger = false, aria = '') {
  const button = document.createElement('button');
  button.className = danger ? 'link danger' : 'link';
  button.textContent = label;
  if (aria) button.setAttribute('aria-label', aria);
  button.onclick = onClick;
  return button;
}
const countLabel = count => count ? String(count) : t('None');

async function loadDevices() {
  const box = $('#devices');
  try {
    const devices = await api('/devices');
    box.replaceChildren(...devices.map(device => itemRow(device.name + (device.current ? t(' · this phone') : ''),
      device.guest ? t('Guest until {0}', new Date(device.expiresAt).toLocaleString([], { dateStyle: 'medium', timeStyle: 'short' })) : '',
      [linkButton(t('Remove'), async () => {
        if (!confirm(t('Remove {0}?', device.name))) return;
        try {
          await api('/devices/revoke', { id: device.id });
          if (device.current) { key = ''; store.set(''); closeSheets(); showPair(); }
          else await loadDevices();
        } catch (e) { $('#devices-msg').textContent = e.message; }
      }, true, t('Remove {0}', device.name))])));
    box.hidden = devices.length === 0;
    $('#devices-count').textContent = countLabel(devices.length);
    $('#revoke-all').hidden = false;
    $('#devices-msg').textContent = '';
  } catch (e) {
    box.replaceChildren();
    $('#revoke-all').hidden = true;
    $('#devices-msg').textContent = e.message === 'Guests cannot manage devices' ? t('Guest devices cannot manage pairing.') : e.message;
  }
}
let sharesPoll = 0;
async function loadShares() {
  const box = $('#shares');
  let list;
  try { list = await api('/shares'); } catch (e) { $('#shares-msg').textContent = e.message; return; }
  box.replaceChildren(...list.map(share => {
    const buttons = [];
    if (!share.connected && !share.connecting) {
      buttons.push(linkButton(t('Connect'), async () => { try { await api('/shares/connect', { id: share.id }); } catch {} watchShares(); }));
    }
    buttons.push(linkButton(t('Remove'), async () => {
      if (!confirm(t('Remove {0} from Mac TV?', share.name))) return;
      try { await api('/shares/remove', { id: share.id }); } catch (e) { $('#shares-msg').textContent = e.message; }
      loadShares();
    }, true, t('Remove {0}', share.name)));
    const row = itemRow(share.name, share.status, buttons);
    row.title = share.address || '';
    return row;
  }));
  box.hidden = list.length === 0;
  $('#shares-count').textContent = countLabel(list.length);
  return list;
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
$('#share-form').onsubmit = async e => {
  e.preventDefault();
  const address = $('#share-address').value.trim();
  if (!address) { $('#shares-msg').textContent = t('Enter a shared folder, e.g. nas.local/Movies.'); return; }
  try {
    await api('/shares/add', { address, user: $('#share-user').value.trim(), password: $('#share-password').value });
    $('#share-address').value = ''; $('#share-password').value = '';
    $('#shares-msg').textContent = t('Its movies appear in Movies on the TV.');
    haptic('tap');
  } catch (err) { $('#shares-msg').textContent = err.message; haptic('error'); }
  watchShares();
};
let jellyfinPoll = 0;
const jellyfinNote = t('Its movies appear in Movies on the TV.');
async function loadJellyfin() {
  const box = $('#jellyfin');
  let reply;
  try { reply = await api('/jellyfin'); } catch (e) { $('#jellyfin-msg').textContent = e.message; return; }
  box.replaceChildren(...reply.servers.map(server => {
    const row = itemRow(server.name, server.status, [linkButton(t('Remove'), async () => {
      if (!confirm(t('Sign out of {0} and remove it from Mac TV?', server.name))) return;
      try { await api('/jellyfin/remove', { id: server.id }); } catch (e) { $('#jellyfin-msg').textContent = e.message; }
      loadJellyfin();
    }, true, t('Remove {0}', server.name))]);
    row.title = t('{0} on {1}', server.user, server.address);
    return row;
  }));
  box.hidden = reply.servers.length === 0;
  $('#jellyfin-count').textContent = countLabel(reply.servers.length);
  if (reply.signingIn) $('#jellyfin-msg').textContent = t('Signing in…');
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
    if (reply.error) { $('#jellyfin-msg').textContent = reply.error; haptic('error'); }
    else { $('#jellyfin-msg').textContent = jellyfinNote; $('#jellyfin-password').value = ''; }
  };
  tick();
}
$('#jellyfin-form').onsubmit = async e => {
  e.preventDefault();
  const address = $('#jellyfin-address').value.trim();
  const user = $('#jellyfin-user').value.trim();
  if (!address || !user) { $('#jellyfin-msg').textContent = t('Enter the server and your user name.'); return; }
  try {
    await api('/jellyfin/add', { address, user, password: $('#jellyfin-password').value });
    haptic('tap');
  } catch (err) { $('#jellyfin-msg').textContent = err.message; haptic('error'); return; }
  watchJellyfin();
};
$('#revoke-all').onclick = async () => {
  if (!confirm(t('Remove all paired devices, including this one?'))) return;
  try { await api('/devices/revoke-all', {}); key = ''; store.set(''); closeSheets(); showPair(); }
  catch (e) { $('#devices-msg').textContent = e.message; }
};

// Buttons
document.querySelectorAll('[data-a]').forEach(b => b.addEventListener('click', () => send(b.dataset.a, {}, b.dataset.h || 'tick').then(() => { if (b.dataset.a === 'playpause') refresh(); })));
$('#browser-retry').onclick = () => send('retrybrowser', {}, 'tap').then(refresh);
let websiteOpening = false;
$('#open-website').onsubmit = async e => {
  e.preventDefault();
  if (websiteOpening) return;
  const input = $('#website-address'), note = $('#website-open-error');
  const url = input.value.trim();
  if (!url) { note.textContent = t('Enter a website address.'); note.hidden = false; return; }
  websiteOpening = true;
  $('#website-go').disabled = true;
  note.hidden = true;
  try {
    await api('/browser/open', { url });
    input.value = '';
    haptic('tap');
    await refresh();
  } catch (error) {
    if (error.message !== 'unpaired') {
      note.textContent = error.message || t('Could not open website.');
      note.hidden = false;
      haptic('error');
    }
  } finally {
    websiteOpening = false;
    $('#website-go').disabled = false;
  }
};
$('#type').onsubmit = e => {
  e.preventDefault();
  const t = $('#typed').value;
  if (t) send('text', { t }, 'tap');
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
async function wakeScreen(fromSettings = false) {
  if (wakingScreen) return;
  wakingScreen = true;
  const button = fromSettings ? $('#screen-on') : $('#status-wake');
  const note = $('#wake-status');
  if (button) button.disabled = true;
  if (fromSettings && note) { note.className = 'footnote'; note.textContent = t('Waking display…'); note.hidden = false; }
  try {
    const reply = await api('/wake', {});
    haptic('tap');
    if (fromSettings && note) {
      note.className = reply.screenLocked ? 'footnote' : 'footnote ok';
      note.textContent = reply.message || t('Display wake requested.');
      note.hidden = false;
    }
    if (fromSettings && !reply.screenLocked) closeSheets();
    await refresh();
  } catch (error) {
    if (error.message !== 'unpaired') {
      haptic('error');
      if (fromSettings && note) {
        note.className = 'footnote err';
        note.textContent = error.message || t('Could not wake the display.');
        note.hidden = false;
      } else if (error.message === timedOut || error instanceof TypeError) {
        // Only a request that never got an answer means the Mac is out of reach.
        online(false);
      }
    }
  } finally {
    wakingScreen = false;
    if (button) button.disabled = false;
  }
}
async function openLockScreenSettings() {
  if (openingLockSettings) return;
  openingLockSettings = true;
  const button = $('#open-lock-settings'), note = $('#lock-settings-msg');
  if (button) button.disabled = true;
  if (note) { note.className = 'footnote'; note.textContent = t('Opening Lock Screen settings…'); note.hidden = false; }
  try {
    const reply = await api('/system/lock-screen-settings', {});
    haptic('tap');
    if (note) {
      note.className = 'footnote ok';
      note.textContent = reply.message || t('Opened Lock Screen settings on the Mac.');
      note.hidden = false;
    }
    await refresh();
  } catch (error) {
    if (error.message !== 'unpaired') {
      haptic('error');
      if (note) {
        note.className = 'footnote err';
        note.textContent = error.message || t('Could not open Lock Screen settings.');
        note.hidden = false;
      }
    }
  } finally {
    openingLockSettings = false;
    if (button) button.disabled = false;
  }
}
$('#status-wake').onclick = () => wakeScreen(false);
$('#open-lock-settings').onclick = () => openLockScreenSettings();
updateWakeInfo();

// Sheets
const closeSheets = () => {
  const closingText = $('#text-sheet').classList.contains('show');
  document.querySelectorAll('.scrim').forEach(s => s.classList.remove('show'));
  if (closingText) $('#open-text').focus();
};
document.querySelectorAll('.scrim').forEach(s => s.addEventListener('click', e => { if (e.target === s) closeSheets(); }));
document.querySelectorAll('[data-close]').forEach(b => b.onclick = closeSheets);
$('#open-text').onclick = () => { haptic('tick'); $('#text-sheet').classList.add('show'); $('#text-sheet [data-close]').focus(); };
// Like a TV remote's power key: the screen goes off, and the same key wakes it.
$('#power').onclick = () => { if (screenAsleep) wakeScreen(); else send('screenoff', {}, 'tap').then(refresh); };
$('#open-power').onclick = () => { haptic('tick'); resetSleep(); showPage('settings-main'); refresh(); loadDevices(); loadShares(); loadJellyfin(); $('#power-sheet').classList.add('show'); };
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
  note.hidden = true;
  updateDisplays({ displays: availableDisplays.map(item => ({ ...item, preferred: item === display })) });
  try {
    await api('/display/select', { id: display.id });
    haptic('tap');
  } catch (error) {
    if (error.message !== 'unpaired') {
      note.textContent = error.message || t('Could not change display.');
      note.className = 'footnote err';
      note.hidden = false;
      haptic('error');
    }
  } finally {
    displayChanging = false;
    await refresh();
  }
}
async function choosePlayer(player) {
  const note = $('#browser-msg');
  note.hidden = true;
  try {
    await api('/browser/preference', { player });
    haptic('tap');
  } catch (error) {
    if (error.message !== 'unpaired') {
      note.textContent = error.message || t('Could not change website player.');
      note.hidden = false;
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
$('#screen-on').onclick = () => wakeScreen(true);
$('#screen-off').onclick = () => { closeSheets(); send('screenoff', {}, 'tap'); };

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
  const onApps = which === 'apps';
  $('#remote-view').hidden = onApps;
  $('#apps-view').hidden = !onApps;
  document.body.classList.toggle('on-apps', onApps);
  for (const [button, on] of [[$('#tab-remote'), !onApps], [$('#tab-apps'), onApps]]) {
    button.classList.toggle('on', on);
    button.setAttribute('aria-selected', String(on));
  }
  if (editing) setEditing(false);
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
  if (!systemPointerAllowed && state.guest !== true) {
    const pane = state.pointerPermissionPane || t('Accessibility');
    $('#touchpad-permission-note').textContent = t('Works in Mac TV. To use it in other apps too, allow Mac TV in Privacy & Security → {0}.', pane);
  }
}
$('#touchpad-settings').onclick = async () => {
  const button = $('#touchpad-settings');
  button.disabled = true;
  try {
    await api('/system/pointer-settings', {});
  } catch (e) {
    $('#touchpad-permission-note').textContent = e.message;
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
const initialCode = /^\d{6}$/.test(qrCode) ? qrCode : (/^\d{6}$/.test(key) ? key : '');
if (initialCode) {
  if (/^\d{6}$/.test(key)) { key = ''; store.set(''); }
  pair(initialCode, phoneName()).catch(showPair);
} else { refresh(); }
let pausedForSleep = false;
document.addEventListener('pointerdown', () => { pausedForSleep = false; }, true);
setInterval(() => { if (document.visibilityState === 'visible' && !pausedForSleep) refresh(); }, 3000);
document.addEventListener('visibilitychange', () => { if (document.visibilityState === 'visible') refresh(); });
