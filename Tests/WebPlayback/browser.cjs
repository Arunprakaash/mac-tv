// Opens the real remote in an isolated headless browser, against a Mac made up by the test.
// No app or user profile is touched. Set BROWSER_BIN to choose the browser.
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const http = require('node:http');
const { spawn } = require('node:child_process');
const { html } = require('./page.cjs');
const candidates = [process.env.BROWSER_BIN, '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
  '/Applications/Brave Browser.app/Contents/MacOS/Brave Browser', '/usr/bin/google-chrome', '/usr/bin/chromium', '/usr/bin/chromium-browser'];
const delay = ms => new Promise(resolve => setTimeout(resolve, ms));
const tile = colour => `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 60" width="400" height="240"><path fill="${colour}" d="M0 0h100v60H0z"/><circle cx="50" cy="30" r="13" fill="#fff" fill-opacity=".9"/></svg>`;
const colours = ['#b1060f', '#ff0033', '#0a78ff', '#5b2be0', '#3a3a3d', '#12873f', '#d01050', '#1590c4', '#c98a0a', '#7a3cf0'];

// `mock` runs in the page before its script. `run` gets { evaluate, resize, screenshot, load }.
async function withRemote(mock, run) {
  const browser = candidates.find(file => file && fs.existsSync(file));
  if (!browser) { console.log('SKIP remote page: set BROWSER_BIN or install Chrome/Brave'); return; }
  if (!globalThis.WebSocket) throw new Error('The remote page tests require Node 22 or newer');
  const profile = fs.mkdtempSync(path.join(os.tmpdir(), 'mactv-remote-'));
  fs.chmodSync(profile, 0o700);
  const server = http.createServer((req, res) => {
    const [, kind, name = ''] = req.url.split('?')[0].split('/');
    if (kind === 'appicon.png') { res.writeHead(200, { 'Content-Type': 'image/png' }); res.end(fs.readFileSync('Assets/PhoneIcon.png')); return; }
    if (kind === 'tile') {
      res.writeHead(200, { 'Content-Type': 'image/svg+xml' });
      res.end(tile(colours[[...name].reduce((sum, c) => sum + c.charCodeAt(0), 0) % colours.length]));
      return;
    }
    res.writeHead(200, { 'Content-Type': 'text/html' }); res.end(html);
  });
  let child, socket, call;
  try {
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
    let seq = 0; const pending = new Map(), errors = [];
    socket.onmessage = e => {
      const m = JSON.parse(e.data);
      if (m.id && pending.has(m.id)) { pending.get(m.id)(m); pending.delete(m.id); }
      if (m.method === 'Runtime.exceptionThrown') errors.push(m.params.exceptionDetails.exception?.description || m.params.exceptionDetails.text);
    };
    call = (method, params = {}) => new Promise((resolve, reject) => {
      const id = ++seq;
      const timer = setTimeout(() => { pending.delete(id); reject(new Error(`CDP ${method} timed out`)); }, 15000);
      pending.set(id, m => { clearTimeout(timer); m.error ? reject(new Error(m.error.message)) : resolve(m.result); });
      socket.send(JSON.stringify({ id, method, params }));
    });
    const evaluate = async expression => {
      const result = await call('Runtime.evaluate', { expression, returnByValue: true, awaitPromise: true });
      if (result.exceptionDetails) throw new Error(result.exceptionDetails.exception?.description || result.exceptionDetails.text);
      return result.result.value;
    };
    await call('Page.enable'); await call('Runtime.enable');
    await call('Emulation.setTouchEmulationEnabled', { enabled: true });
    await call('Page.addScriptToEvaluateOnNewDocument', { source: `(${mock})();` });
    await run({
      evaluate, call, errors, delay,
      resize: (width, height, scale = 1) => call('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: scale, mobile: true }),
      load: async () => {
        await call('Page.navigate', { url: `http://127.0.0.1:${server.address().port}/` }); 
        // The last page's script goes first, then this one's arrives with the Mac's first answer.
        for (let tries = 0; tries < 200; tries++) {
          await delay(15);
          try { if (await evaluate('document.readyState === "complete" && typeof paint === "function" && !stateInFlight')) break; } catch { /* Between pages. */ }
        }
      },
      screenshot: async file => {
        const result = await call('Page.captureScreenshot', { format: 'png', captureBeyondViewport: false });
        fs.mkdirSync(path.dirname(file), { recursive: true });
        fs.writeFileSync(file, Buffer.from(result.data, 'base64'));
      },
    });
  } finally {
    // Graceful browser shutdown lets its helpers flush and close the profile too.
    // Killing only the parent can leave a helper recreating files during removal.
    const running = () => child && child.exitCode === null && child.signalCode === null;
    if (call && running()) {
      try { await call('Browser.close'); } catch { /* The browser can close CDP before replying. */ }
      if (running()) await Promise.race([new Promise(resolve => child.once('exit', resolve)), delay(3000)]);
    }
    if (socket) socket.close();
    if (running()) {
      child.kill('SIGTERM');
      await Promise.race([new Promise(resolve => child.once('exit', resolve)), delay(3000)]);
      if (running()) { child.kill('SIGKILL'); await new Promise(resolve => child.once('exit', resolve)); }
    }
    await new Promise(resolve => server.close(resolve));
    await fs.promises.rm(profile, { recursive: true, force: true, maxRetries: 20, retryDelay: 150 });
  }
}
module.exports = { withRemote, delay };
