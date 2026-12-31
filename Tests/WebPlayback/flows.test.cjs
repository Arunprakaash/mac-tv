// Run with Node 22+: node Tests/WebPlayback/flows.test.cjs
// Uses the real remote with real touches: dragging the timeline, opening apps, losing the Mac and getting it back,
// arranging apps and pairing.
const assert = require('node:assert/strict');
const { withRemote } = require('./browser.cjs');
const { mock } = require('./fakemac.cjs');

const flows = {
  async 'dragging the bar moves the movie, and tapping it opens the player'({ evaluate, touch, box }) {
    await evaluate('mac.movie(); refresh()');
    const bar = await box('.bar'), y = bar.top + bar.height / 2;
    await touch([[bar.left + 60, y], [bar.left + 80, y], [bar.left + 60 + bar.width * .3, y]], { hold: true });
    assert.equal(await evaluate(`document.querySelector('.bar').classList.contains('dragging')`), true);
    // The Mac's answers keep coming; they mustn't take the bar out from under the thumb.
    await evaluate('refresh()');
    assert.equal(await evaluate(`document.querySelector('.bar').classList.contains('dragging')`), true);
    await touch.end();
    const sent = await evaluate(`mac.sent.filter(s => s.action === 'seekto').map(s => s.body.t)`);
    assert.equal(sent.length, 1, 'one jump, when the thumb lifts');
    assert.ok(Math.abs(sent[0] - (1051 + .3 * 2919)) < 12, `jumped to ${sent[0]}`);
    assert.equal(await evaluate('playerOpen'), false, 'a drag is not a tap');
    await evaluate('refresh()');
    assert.ok(await evaluate('position()') > 1800, 'an answer from before the jump does not pull it back');
    await touch([[bar.left + 60, y]]);
    assert.equal(await evaluate(`document.querySelector('.track').offsetHeight > 0`), true, 'the player opens');
    const track = await box('.track');
    await evaluate('mac.sent = []');
    await touch([[track.left + track.width / 2, track.top + track.height / 2]]);
    const jump = await evaluate(`mac.sent.find(s => s.action === 'seekto').body.t`);
    assert.ok(Math.abs(jump - 2919 / 2) < 20, `touching the middle goes to the middle: ${jump}`);
    await touch.on('[aria-label="Back to the remote"]');
    assert.equal(await evaluate(`document.querySelector('#player').hidden && !!document.querySelector('.ring').offsetHeight`), true);
  },
  async 'play, pause and skips show at once'({ evaluate, touch }) {
    await evaluate('mac.movie(); refresh()');
    await touch.on('.keys [data-a="playpause"]');
    assert.match(await evaluate(`document.querySelector('.bar').innerText`), /Paused/);
    await touch.on('[aria-label="Forward 10 seconds"]');
    assert.deepEqual(await evaluate('mac.sent.map(s => s.action)'), ['playpause', 'forward']);
    assert.ok(Math.abs(await evaluate('position()') - 1061) < 2);
    // Once the Mac has had time to act, what it says goes.
    await evaluate('trustUntil = 0; refresh()');
    assert.match(await evaluate(`document.querySelector('.bar').innerText`), /31 min left/);
  },
  async 'the poster is asked for once, with the key, and never for a guest'({ evaluate }) {
    const asked = await evaluate(`(async () => {
      const real = window.fetch, asked = [];
      window.fetch = (address, options) => { if (address === '/artwork') asked.push(options.headers['X-Couch-Key']); return real(address, options); };
      mac.movie();
      for (let i = 0; i < 4; i++) { await refresh(); await pause(20); }
      const picture = !!document.querySelector('.bar .pic img');
      mac.state.guest = true; await refresh(); await pause(20);
      return { asked, picture, guest: !!document.querySelector('#player .poster img') };
    })()`);
    assert.deepEqual(asked, { asked: ['a'.repeat(64)], picture: true, guest: false });
  },
  async 'answers that change nothing leave the page alone'({ evaluate }) {
    assert.equal(await evaluate(`(async () => {
      mac.movie(); await refresh(); await pause(50); await refresh();
      const bar = document.querySelector('.bar'), tile = document.querySelector('.app');
      for (let i = 0; i < 3; i++) { mac.state.movie.time += 3; await refresh(); }
      return document.querySelector('.bar') === bar && document.querySelector('.app') === tile;
    })()`), true);
  },
  async 'opening an app waits on Apps until it is on the TV'({ evaluate, touch }) {
    await touch.on('#tab-apps');
    await evaluate('mac.state.opening = { id: "spotify", name: "Spotify" }');
    await touch.on('[data-app-id="spotify"]');
    await evaluate('pause(700)');
    assert.deepEqual(await evaluate(`({ sent: mac.sent.map(s => [s.action, s.body.id]), apps: onApps, spinner: !!document.querySelector('[data-app-id="spotify"] .spin') })`),
      { sent: [['launch', 'spotify']], apps: true, spinner: true });
    await evaluate('delete mac.state.opening; mac.app("spotify"); pause(900)');
    assert.deepEqual(await evaluate(`({ apps: onApps, bar: document.querySelector('.bar').innerText.split('\\n')[0], spinner: !!document.querySelector('.app .spin') })`),
      { apps: false, bar: 'Spotify', spinner: false });
  },
  async 'an app that fails to open says so on Apps'({ evaluate, touch }) {
    await touch.on('#tab-apps');
    await evaluate('mac.notice("page", { app: "netflix", title: "Netflix", message: "No internet." })');
    await touch.on('[data-app-id="netflix"]');
    await evaluate('pause(100)');
    assert.deepEqual(await evaluate(`({ apps: onApps, pending, says: document.querySelector('.problem h2').textContent })`), { apps: true, pending: null, says: 'Netflix didn’t load' });
  },
  async 'a lost Mac darkens the keys, and comes back by itself'({ evaluate }) {
    const seen = await evaluate(`(async () => {
      const look = () => [link, $('#keys').inert, !!document.querySelector('.ring').offsetHeight];
      const seen = [], now = Date.now;
      mac.fail['*'] = 'gone'; await refresh(); seen.push(look());
      Date.now = () => now() + 9000; await refresh(); seen.push(look());
      mac.fail = {}; await refresh(); seen.push(look());
      // The Mac turning a command down is still the Mac.
      mac.fail['/cmd'] = 403; await send('up'); seen.push(look());
      return seen;
    })()`);
    assert.deepEqual(seen, [['look', true, false], ['lost', true, false], ['ok', false, true], ['ok', false, true]]);
  },
  async 'a Mac that goes silent is noticed in seconds'({ evaluate }) {
    assert.equal(await evaluate(`(async () => { mac.fail['/state'] = 'silent'; refresh(); await pause(4300); return link; })()`), 'look');
  },
  async 'arranging: the tiles move, and the choice stays'({ evaluate, touch }) {
    await touch.on('#tab-apps');
    await touch.on('#open-edit');
    await touch.on('[data-app-id="youtube"]');
    await evaluate(`(() => { const list = mac.list(); [list[0], list[1]] = [list[1], list[0]]; list[0].canMoveEarlier = false; list[1].canMoveEarlier = true; mac.state.apps = list; })()`);
    await touch.on('[data-action="arrow-left"]');
    await evaluate('pause(60)');
    assert.deepEqual(await evaluate(`({ sent: mac.sent[0], order: [...document.querySelectorAll('#pinned .app')].map(a => a.dataset.appId).slice(0, 2), chosen: chosenApp,
      earlier: document.querySelector('[data-action="arrow-left"]').disabled })`),
      { sent: { path: '/apps/move', body: { id: 'youtube', offset: -1 } }, order: ['youtube', 'netflix'], chosen: 'youtube', earlier: true });
    await touch.on('#edit-done');
    assert.equal(await evaluate('editing || !$("#edit-head").hidden'), false);
  },
  async 'names are only ever text'({ evaluate }) {
    assert.deepEqual(await evaluate(`(async () => {
      const bad = '<img src=x onerror="window.hacked=1">';
      mac.state.apps = [{ id: 'x', name: bad, icon: false, pinned: true }]; mac.app('x', { current: { id: 'x', name: bad } });
      mac.notice('closed', { player: bad, title: bad, app: 'x' }); tab('apps'); await refresh(); await pause(30);
      setEditing(true); chooseApp('x'); await pause(30);
      return { hacked: !!window.hacked, images: document.querySelectorAll('#body img').length };
    })()`), { hacked: false, images: 0 });
  },
  async 'the pad: a tap on OK, a tap on an arrow and a swipe'({ evaluate, touch, box }) {
    const ring = await box('.ring'), x = ring.left + ring.width / 2, y = ring.top + ring.height / 2;
    await touch([[x, y]]);
    await touch([[ring.left + ring.width * .9, y]]);
    await touch([[x, y], [x, y - 30], [x, y - 70]]);
    assert.deepEqual(await evaluate('mac.sent.map(s => s.action)'), ['ok', 'right', 'up']);
  },
  async 'signing in to a shared folder again sends the same folder'({ evaluate, touch }) {
    await evaluate(`mac.reply['/shares'] = [{ id: 2, name: 'studio', status: 'Wrong user name or password', needsSignIn: true, address: 'studio.local/Films', user: 'alex' }]; openSettings('page-shares'); pause(60)`);
    await evaluate(`[...document.querySelectorAll('#shares .pill')].find(b => b.textContent === 'Sign in').click()`);
    await evaluate(`$('#share-password').value = 'secret'; $('#share-form').requestSubmit(); pause(40)`);
    assert.deepEqual(await evaluate(`mac.sent.find(s => s.path === '/shares/add').body`), { address: 'studio.local/Films', user: 'alex', password: 'secret' });
    assert.deepEqual(await evaluate(`[$('#share-address').value, $('#share-password').value]`), ['', '']);
  },
  async 'the touchpad comes back once it is allowed'({ evaluate }) {
    assert.deepEqual(await evaluate(`(async () => {
      const look = () => [$('#touchpad-permission').hidden, $('#touchpad-hint').hidden];
      mac.state.systemPointerAllowed = false; openSettings('page-touchpad'); await pause(40); const before = look();
      mac.state.systemPointerAllowed = true; await refresh(); return [before, look()];
    })()`), [[false, true], [true, false]]);
  },
  async 'pairing: the keypad enters a code and pairs on its last digit'({ evaluate, touch }) {
    await evaluate(`mac.fail['/pair'] = 401; mac.reply['/pair'] = { token: 'b'.repeat(64) }; key = ''; showPair()`);
    for (const digit of '1299') await touch.on(`[data-digit="${digit}"]`);
    await touch.on('#erase');
    // Asking the Mac how it is doesn't disturb a code being typed.
    await evaluate('refresh()');
    assert.equal(await evaluate(`$('#digits').textContent`), '129');
    for (const digit of '456') await touch.on(`[data-digit="${digit}"]`);
    await evaluate('pause(40)');
    assert.deepEqual(await evaluate(`[$('#digits').textContent, $('#digits').classList.contains('wrong'), $('#pair').classList.contains('show')]`), ['', true, true]);
    await evaluate(`mac.fail = {}; for (const key of '740867') document.dispatchEvent(new KeyboardEvent('keydown', { key })); pause(60)`);
    assert.deepEqual(await evaluate(`({ codes: mac.sent.filter(s => s.path === '/pair').map(s => s.body.code), open: $('#pair').classList.contains('show'), key })`),
      { codes: ['129456', '740867'], open: false, key: 'b'.repeat(64) });
  },
};

withRemote(mock, async remote => {
  const { evaluate, call, resize, load, errors, delay } = remote;
  await resize(412, 731);
  const box = selector => evaluate(`(() => { const e = document.querySelector(${JSON.stringify(selector)}); e.scrollIntoView({ block: 'nearest' }); const { left, top, width, height } = e.getBoundingClientRect(); return { left, top, width, height }; })()`);
  const point = ([x, y]) => [{ x: Math.round(x), y: Math.round(y), id: 1 }];
  const touch = async (points, { hold = false } = {}) => {
    await delay(60);
    await call('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: point(points[0]) });
    for (const next of points.slice(1)) await call('Input.dispatchTouchEvent', { type: 'touchMove', touchPoints: point(next) });
    if (!hold) await touch.end();
  };
  touch.end = async () => { await call('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] }); await delay(80); };
  touch.on = async selector => {
    // Wait for it to stop moving, as a finger would.
    await evaluate(`document.getAnimations().forEach(a => { try { if (a.effect.getTiming().iterations !== Infinity) a.finish(); } catch {} })`);
    const { left, top, width, height } = await box(selector);
    await touch([[left + width / 2, top + height / 2]]);
  };
  for (const [name, flow] of Object.entries(flows)) {
    await load();
    await evaluate('mac.sent = []');
    try { await flow({ ...remote, touch, box }); } catch (error) { error.message = `${name}: ${error.message}`; throw error; }
    assert.deepEqual(errors, [], `${name}: no script errors`);
    console.log(`PASS ${name}`);
  }
}).catch(error => { console.error(error); process.exitCode = 1; });
