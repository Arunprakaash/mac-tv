// Run with Node 22+: node Tests/WebPlayback/layout.test.cjs
// Render the real remote in an isolated headless browser; no app or user profile is touched.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const http = require('node:http');
const { spawn } = require('node:child_process');
const candidates = [process.env.BROWSER_BIN, '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
  '/Applications/Brave Browser.app/Contents/MacOS/Brave Browser', '/usr/bin/google-chrome', '/usr/bin/chromium', '/usr/bin/chromium-browser'];
const browser = candidates.find(file => file && fs.existsSync(file));
if (!browser) { console.log('SKIP remote layout: set BROWSER_BIN or install Chrome/Brave'); process.exit(0); }
if (!globalThis.WebSocket) { console.error('Remote layout test requires Node 22 or newer'); process.exit(1); }
const { html, text } = require('./page.cjs');
const ids = [...html.matchAll(/\bid="([^"]+)"/g)].map(match => match[1]);
assert.equal(new Set(ids).size, ids.length, 'remote controls have unique IDs');
const screenshotDir = process.env.MACTV_LAYOUT_SCREENSHOTS;
if (screenshotDir) fs.mkdirSync(screenshotDir, { recursive: true });
const profile = fs.mkdtempSync(path.join(os.tmpdir(), 'mactv-layout-'));
fs.chmodSync(profile, 0o700);
const server = http.createServer((req, res) => {
  if (req.url === '/appicon.png') { res.writeHead(200, { 'Content-Type': 'image/png' }); res.end(fs.readFileSync('Assets/AppIcon.png')); return; }
  res.writeHead(200, { 'Content-Type': 'text/html' }); res.end(html);
});
let child, socket, closeBrowser;
// A one-pixel picture, standing in for a poster.
const pixel = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';
const delay = ms => new Promise(resolve => setTimeout(resolve, ms));
async function run() {
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  child = spawn(browser, ['--headless=new', '--disable-gpu', '--no-first-run', '--no-default-browser-check',
    '--disable-background-networking', '--remote-debugging-address=127.0.0.1', '--remote-debugging-port=0',
    `--user-data-dir=${profile}`, 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe'] });
  const port = await new Promise((resolve, reject) => {
    let data = ''; const timer = setTimeout(() => reject(new Error('Browser did not start')), 15000);
    child.on('error', error => { clearTimeout(timer); reject(error); });
    child.on('exit', code => { clearTimeout(timer); reject(new Error(`Browser exited: ${code}`)); });
    child.stderr.on('data', chunk => { data += chunk; const m = data.match(/DevTools listening on ws:\/\/127\.0\.0\.1:(\d+)\//); if (m) { clearTimeout(timer); resolve(m[1]); } });
  });
  const target = await (await fetch(`http://127.0.0.1:${port}/json/new?about:blank`, { method: 'PUT' })).json();
  socket = new WebSocket(target.webSocketDebuggerUrl);
  await new Promise((resolve, reject) => { socket.onopen = resolve; socket.onerror = reject; });
  let seq = 0; const pending = new Map();
  socket.onmessage = e => { const m = JSON.parse(e.data); if (m.id && pending.has(m.id)) { pending.get(m.id)(m); pending.delete(m.id); } };
  const call = (method, params = {}) => new Promise((resolve, reject) => {
    const id = ++seq;
    const timer = setTimeout(() => { pending.delete(id); reject(new Error(`CDP ${method} timed out`)); }, 5000);
    pending.set(id, m => { clearTimeout(timer); m.error ? reject(new Error(m.error.message)) : resolve(m.result); });
    socket.send(JSON.stringify({ id, method, params }));
  });
  closeBrowser = () => call('Browser.close');
  const screenshot = async name => {
    if (!screenshotDir) return;
    const result = await call('Page.captureScreenshot', { format: 'png', captureBeyondViewport: false });
    fs.writeFileSync(path.join(screenshotDir, name), Buffer.from(result.data, 'base64'));
  };
  const evaluate = async expression => {
    const result = await call('Runtime.evaluate', { expression, returnByValue: true, awaitPromise: true });
    if (result.exceptionDetails) throw new Error(result.exceptionDetails.text);
    return result.result.value;
  };
  await call('Page.enable'); await call('Runtime.enable');
  await call('Page.addScriptToEvaluateOnNewDocument', { source: `
    localStorage.setItem('mactvKey', 'a'.repeat(64));
    window.testState = { apps: [], autoSkip: false, autoNext: false,
      keepMacAwake: false, lidOverride: false, displaySetup: { displays: [] } };
    window.sentCommands = []; window.artworkKeys = [];
    window.fetch = async (path, options) => {
      if (path === '/artwork') {
        window.artworkKeys.push(options.headers['X-Couch-Key']);
        const png = Uint8Array.from(atob('${pixel}'), c => c.charCodeAt(0));
        return { status: 200, ok: true, blob: async () => new Blob([png], { type: 'image/png' }) };
      }
      if (path === '/cmd') window.sentCommands.push(JSON.parse(options.body).a);
      return { status: 200, ok: true, json: async () => path === '/state' ? window.testState : [] };
    };
  ` });
  await call('Page.navigate', { url: `http://127.0.0.1:${server.address().port}/` });
  await delay(500);
  const sizes = [[320,568],[375,667],[390,844],[412,731],[430,932],[568,320],[844,390]];
  for (const [width, height] of sizes) {
    await call('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: 1, mobile: true });
    for (const mode of ['none', 'embedded', 'brave', 'iina']) {
      const geometry = await evaluate(`(async () => {
        testState.mode = ${mode === 'none' ? "'launcher'" : "'player'"};
        testState.externalBrowser = ${mode === 'brave' ? "{name:'Brave',service:'Video',accessibilityAllowed:true}" : 'null'};
        testState.externalPlayer = ${mode === 'iina' ? "{name:'IINA',status:'Playing'}" : 'null'};
        await refresh();
        const r = e => { const x=e.getBoundingClientRect(); return {w:x.width,h:x.height,top:x.top,bottom:x.bottom}; };
        return { ring:r(document.querySelector('#clickpad .ring')), keys:[...document.querySelectorAll('.key')].map(r),
          arrows:[...document.querySelectorAll('#clickpad .dir, #clickpad .ok')].map(r),
          volume:[...document.querySelectorAll('.volume button')].map(r), corners:[...document.querySelectorAll('.corner')].map(r),
          tool:r(document.querySelector('.transport')), transport:[...document.querySelectorAll('.transport button')].map(r),
          body:(x => ({ left:x.left, right:innerWidth - x.right, w:x.width }))(document.querySelector('main').getBoundingClientRect()), scroll:document.documentElement.scrollWidth,
          viewport:innerWidth, height:innerHeight, page:document.documentElement.scrollHeight,
          controls: ${mode === 'brave' ? "!document.querySelector('#browser-controls').hidden" : mode === 'iina' ? "!document.querySelector('#iina-controls').hidden" : 'true'} };
      })()`);
      const label = `${width}x${height} ${mode}`;
      assert.ok(Math.abs(geometry.ring.w - geometry.ring.h) < 1 && geometry.ring.w >= 100, `${label}: circular D-pad`);
      for (const key of geometry.keys) assert.ok(Math.abs(key.w-key.h) < 1 && key.w >= 44 && key.h >= 44, `${label}: circular 44px media key`);
      for (const arrow of geometry.arrows) assert.ok(arrow.w >= 44 && arrow.h >= 44, `${label}: 44px D-pad target`);
      assert.equal(geometry.volume.length, 2, `${label}: volume up and down`);
      for (const target of [...geometry.volume, ...geometry.corners, ...geometry.transport]) assert.ok(target.w >= 44 && target.h >= 44, `${label}: 44px volume, corner and playback targets`);
      assert.ok(Math.abs(geometry.body.left - geometry.body.right) <= 1 && geometry.body.w <= 310 && geometry.body.left >= 30, `${label}: a slim remote in the middle`);
      assert.ok(geometry.scroll <= geometry.viewport + 1, `${label}: no horizontal overflow`);
      assert.ok(geometry.controls, `${label}: active controls visible`);
      const home = await evaluate(`(async () => {
        const button = document.querySelector('[data-a="home"]');
        const before = sentCommands.length;
        const rect = button.getBoundingClientRect();
        button.click();
        await new Promise(resolve => setTimeout(resolve, 0));
        return { label: button.getAttribute('aria-label'), width: rect.width, height: rect.height,
          displayed: getComputedStyle(button).display !== 'none', action: sentCommands[before] };
      })()`);
      assert.equal(home.label, text.t('Home'), `${label}: Home has its name`);
      assert.ok(home.displayed && home.width >= 44 && home.height >= 44, `${label}: Home stays available`);
      assert.equal(home.action, 'home', `${label}: Home sends its command`);
      if (width === 320 && height === 568 && (mode === 'none' || mode === 'brave')) await screenshot(`320x568-${mode}.png`);
      if (mode === 'none' && height > width) assert.ok(geometry.tool.bottom <= geometry.height + 1, `${label}: portrait controls fit`);
      if (mode === 'none' && height < width) assert.ok(geometry.page >= geometry.tool.bottom, `${label}: landscape controls scroll into view`);
    }
    const sheet = await evaluate(`(() => {
      document.querySelector('#open-text').click();
      const visible = s => { const e=document.querySelector(s), r=e.getBoundingClientRect(); return !!r.width && !!r.height && getComputedStyle(e).visibility !== 'hidden'; };
      const result = { visible: visible('#text-sheet'), website: visible('#website-address'), typing: visible('#typed'),
        websiteLabel: document.querySelector('#website-address').getAttribute('aria-label'),
        typingLabel: document.querySelector('#typed').getAttribute('aria-label'),
        width: document.documentElement.scrollWidth, viewport: innerWidth };
      return result;
    })()`);
    assert.ok(sheet.visible && sheet.website && sheet.typing && sheet.websiteLabel && sheet.typingLabel, `${width}x${height}: accessible text sheet`);
    assert.ok(sheet.width <= sheet.viewport + 1, `${width}x${height}: sheet does not overflow`);
    if (width === 390 && height === 844) await screenshot('390x844-text-sheet.png');
    await evaluate(`document.querySelector('#text-sheet [data-close]').click()`);
    if (width === 390 && height === 844) {
      await evaluate(`document.querySelector('#open-power').click()`);
      await delay(400);
      await screenshot('390x844-settings.png');
      await evaluate(`document.querySelector('#power-sheet [data-close]').click()`);
      await delay(400);
    }
    // Pairing and every sheet: laid out in one column, inside the screen, whatever its height.
    const covers = await evaluate(`(() => {
      const box = e => { const x = e.getBoundingClientRect(); return { left: x.left, right: innerWidth - x.right, w: x.width, h: x.height, top: x.top, bottom: x.bottom }; };
      const pair = document.querySelector('#pair');
      pair.classList.add('show');
      const pairing = { body: box(document.querySelector('.pair-body')), keys: [...document.querySelectorAll('.pad button')].map(box),
        digits: [...document.querySelectorAll('#digits span')].map(box), scroll: pair.scrollHeight - pair.clientHeight };
      pair.classList.remove('show');
      const sheets = [...document.querySelectorAll('.scrim')].map(scrim => {
        scrim.classList.add('show');
        const result = { id: scrim.id, sheet: box(scrim.querySelector('.sheet')), direction: getComputedStyle(scrim).flexDirection };
        scrim.classList.remove('show');
        return result;
      });
      return { pairing, sheets, height: innerHeight };
    })()`);
    const { body: card, keys: pad, digits, scroll } = covers.pairing;
    assert.ok(Math.abs(card.left - card.right) <= 1 && card.left >= 20 && scroll <= 1, `${width}x${height}: pairing fits, in the middle`);
    assert.ok(digits.length === 6 && digits.every(box => box.w >= 30 && Math.abs(box.w - digits[0].w) < 1 && box.top === digits[0].top), `${width}x${height}: six even code boxes`);
    assert.ok(pad.length === 11 && pad.every(key => key.w >= 44 && key.h >= 44 && key.bottom <= covers.height), `${width}x${height}: the whole keypad in reach`);
    for (const { id, sheet, direction } of covers.sheets) {
      assert.ok(direction === 'column' && Math.abs(sheet.left - sheet.right) <= 1 && sheet.left >= 11 && sheet.top >= 0 && sheet.bottom <= covers.height, `${width}x${height}: ${id} fits`);
      assert.ok(sheet.w >= Math.min(width - 24, 400) - 1, `${width}x${height}: ${id} is full size`);
    }
    const code = await evaluate(`(async () => {
      const real = window.fetch, sent = [];
      let accept = false;
      window.fetch = async (path, options) => {
        if (path !== '/pair') return real(path, options);
        sent.push(JSON.parse(options.body));
        return accept ? { status: 200, ok: true, json: async () => ({ token: 'b'.repeat(64) }) }
          : { status: 401, ok: false, json: async () => ({ error: 'Wrong or expired pairing code' }) };
      };
      const press = digits => { for (const digit of digits) document.querySelector('[data-digit="' + digit + '"]').click(); };
      const boxes = () => [...document.querySelectorAll('#digits span')].map(box => box.textContent).join('');
      const settle = () => new Promise(resolve => setTimeout(resolve, 30));
      showPair();
      press('1299');
      document.querySelector('#erase').click();
      const typed = boxes(), early = sent.length;
      press('456');
      await settle();
      const wrong = { boxes: boxes(), error: document.querySelector('#pair-err').textContent, open: document.querySelector('#pair').classList.contains('show') };
      accept = true;
      for (const key of '740867') document.dispatchEvent(new KeyboardEvent('keydown', { key }));
      await settle();
      const paired = !document.querySelector('#pair').classList.contains('show');
      window.fetch = real;
      key = 'a'.repeat(64);
      return { typed, early, wrong, paired, codes: sent.map(body => body.code), named: sent.every(body => body.name) };
    })()`);
    assert.deepEqual(code, { typed: '129', early: 0, wrong: { boxes: '', error: 'Wrong or expired pairing code', open: true },
      paired: true, codes: ['129456', '740867'], named: true }, `${width}x${height}: the keypad enters a code and pairs on its last digit`);
    const playing = await evaluate(`(async () => {
      const look = () => ({ art: !document.querySelector('#now-art').hidden, asked: artworkKeys.length,
        title: document.querySelector('#now-title').textContent, times: document.querySelector('.times').innerText.trim().split(/\\s+/).join(),
        bar: document.querySelector('#now-bar').style.width, pause: document.querySelector('#now-play').classList.contains('playing'),
        bottom: document.querySelector('.now').getBoundingClientRect().bottom, height: innerHeight });
      artworkKeys.length = 0;
      Object.assign(testState, { mode: 'player', externalBrowser: null, externalPlayer: null, current: { id: 'movies', name: 'A Film' },
        movie: { time: 1051, duration: 4204, playing: true, artwork: true } });
      await refresh();
      await new Promise(resolve => setTimeout(resolve, 150));
      await refresh();
      const movie = look();
      testState.guest = true;
      await refresh();
      await new Promise(resolve => setTimeout(resolve, 50));
      const guest = look();
      Object.assign(testState, { mode: 'launcher', guest: false, current: undefined, movie: undefined });
      await refresh();
      return { movie, guest, key: artworkKeys[0], over: document.querySelector('#now').hidden && !document.body.classList.contains('art') };
    })()`);
    assert.ok(playing.movie.art && playing.movie.asked === 1 && playing.key === 'a'.repeat(64), `${width}x${height}: the poster is asked for once, with the phone's key`);
    assert.deepEqual([playing.movie.title, playing.movie.times, playing.movie.bar, playing.movie.pause], ['A Film', '17:31,1:10:04', '25%', true], `${width}x${height}: what's on`);
    // The smallest phone scrolls a little while something plays.
    if (height > width && height > 600) assert.ok(playing.movie.bottom <= playing.movie.height + 1, `${width}x${height}: playback fits`);
    assert.ok(!playing.guest.art && playing.guest.asked === 1 && playing.over, `${width}x${height}: no poster for guests, nor once the film is over`);
    const grid = await evaluate(`(async () => {
      testState.apps = ['One','Two','A much longer app name than fits','Four','Five'].map((name, i) => ({ id: 'app' + i, name, icon: false }));
      await refresh();
      document.querySelector('#tab-apps').click();
      await refresh();
      const tiles = [...document.querySelectorAll('#apps .app')].map(e => { const x = e.querySelector('.art').getBoundingClientRect(); return { left: Math.round(x.left), w: x.width, h: x.height }; });
      const view = document.querySelector('#apps-view');
      const result = { tiles, remoteHidden: document.querySelector('#remote-view').hidden, wide: view.scrollWidth <= view.clientWidth + 1,
        page: document.documentElement.scrollWidth <= innerWidth + 1, tabs: document.querySelector('.tabs').getBoundingClientRect().height };
      const before = sentCommands.length;
      document.querySelector('#apps [data-app-id="app1"]').click();
      await new Promise(resolve => setTimeout(resolve, 0));
      return { ...result, action: sentCommands[before], back: !document.querySelector('#remote-view').hidden && view.hidden };
    })()`);
    assert.equal(grid.tiles.length, 8, `${width}x${height}: five apps, then files, add and edit`);
    assert.equal(new Set(grid.tiles.map(tile => tile.left)).size, 2, `${width}x${height}: apps in two columns`);
    for (const tile of grid.tiles) assert.ok(tile.h >= 44 && Math.abs(tile.w / tile.h - 5 / 3) < 0.05, `${width}x${height}: wide app tiles`);
    assert.ok(grid.remoteHidden && grid.wide && grid.page && grid.tabs >= 44, `${width}x${height}: apps fit under the tabs`);
    assert.ok(grid.action === 'launch' && grid.back, `${width}x${height}: opening an app returns to the remote`);
    const touchpad = await evaluate(`(async () => {
      document.querySelector('#open-power').click();
      showPage('page-touchpad');
      testState.systemPointerAllowed = false;
      await refresh();
      const panel = document.querySelector('#touchpad-permission');
      const visible = !panel.hidden && panel.getBoundingClientRect().height > 0;
      const button = document.querySelector('#touchpad-settings').getBoundingClientRect();
      const surface = document.querySelector('#touchpad').getBoundingClientRect();
      return { visible, fits: button.bottom <= surface.bottom && button.height >= 44 };
    })()`);
    assert.ok(touchpad.visible && touchpad.fits, `${width}x${height}: touchpad permission fits its surface`);
    if (width === 320 && height === 568) await screenshot('320x568-touchpad-permission.png');
    const touchpadResumed = await evaluate(`(async () => {
      testState.systemPointerAllowed = true;
      await refresh();
      const recovered = document.querySelector('#touchpad-permission').hidden && !document.querySelector('#touchpad-hint').hidden;
      document.querySelector('#power-sheet [data-close]').click();
      return recovered;
    })()`);
    assert.ok(touchpadResumed, `${width}x${height}: touchpad recovers after permission is granted`);
    console.log(`PASS remote layout ${width}x${height}`);
  }
}
(async () => {
  try { await run(); }
  catch (error) { console.error(error); process.exitCode = 1; }
  finally {
    // Graceful browser shutdown lets its helpers flush and close the profile too.
    // Killing only the parent can leave a helper recreating files during removal.
    if (closeBrowser && child?.exitCode === null && child?.signalCode === null) {
      try { await closeBrowser(); } catch { /* The browser can close CDP before replying. */ }
      if (child.exitCode === null && child.signalCode === null) {
        await Promise.race([new Promise(resolve => child.once('exit', resolve)), delay(3000)]);
      }
    }
    if (socket) socket.close();
    if (child && child.exitCode === null && child.signalCode === null) {
      child.kill('SIGTERM');
      await Promise.race([new Promise(resolve => child.once('exit', resolve)), delay(3000)]);
      if (child.exitCode === null && child.signalCode === null) { child.kill('SIGKILL'); await new Promise(resolve => child.once('exit', resolve)); }
    }
    await new Promise(resolve => server.close(resolve));
    await fs.promises.rm(profile, { recursive: true, force: true, maxRetries: 20, retryDelay: 150 });
  }
})();
