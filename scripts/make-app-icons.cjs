#!/usr/bin/env node
// Redraws Mac TV's app icons from their sources:
//   Assets/AppIcon.icon           the main icon, editable in Icon Composer
//   scripts/app-icons/scenes.html the remote in other scenes
// into Assets/AppIcon.icns and Assets.car (the main icon), AppIcons/*.png (the Settings choices) and
// PhoneIcon.png (the phone remote). They're committed, so building Mac TV needs none of this.
// Needs Xcode 26 or later, and Chrome or Brave (or BROWSER_BIN).
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { execFileSync, spawn } = require('node:child_process');

const assets = path.join(__dirname, '..', 'Assets');
const source = path.join(assets, 'AppIcon.icon');
const page = path.join(__dirname, 'app-icons', 'scenes.html');
const browser = [process.env.BROWSER_BIN, '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
  '/Applications/Brave Browser.app/Contents/MacOS/Brave Browser'].find(file => file && fs.existsSync(file));
const delay = ms => new Promise(resolve => setTimeout(resolve, ms));

function compileMainIcon(work) {
  const compiled = path.join(work, 'compiled');
  fs.mkdirSync(compiled);
  execFileSync('xcrun', ['actool', source, '--compile', compiled, '--platform', 'macosx', '--minimum-deployment-target', '14.0',
    '--app-icon', 'AppIcon', '--output-partial-info-plist', path.join(work, 'icon.plist')], { stdio: 'pipe' });
  for (const file of ['AppIcon.icns', 'Assets.car']) fs.copyFileSync(path.join(compiled, file), path.join(assets, file));
}

// The main icon edge to edge, drawn by Icon Composer's own renderer.
function renderMainIcon(work) {
  const developer = execFileSync('xcode-select', ['-p'], { encoding: 'utf8' }).trim();
  const tool = path.join(developer, '../Applications/Icon Composer.app/Contents/Executables/ictool');
  const file = path.join(work, 'main.png');
  execFileSync(tool, [source, '--export-image', '--output-file', file, '--platform', 'macOS', '--rendition', 'Default',
    '--width', '1024', '--height', '1024', '--scale', '1'], { stdio: 'pipe' });
  return `data:image/png;base64,${fs.readFileSync(file, 'base64')}`;
}

// The background's two colours, as CSS.
function backgroundColours() {
  const { fill } = JSON.parse(fs.readFileSync(path.join(source, 'icon.json'), 'utf8'));
  return fill['linear-gradient'].map(colour => {
    const [red, green, blue] = colour.split(':')[1].split(',').map(part => Math.round(part * 255));
    return `rgb(${red}, ${green}, ${blue})`;
  });
}

// Opens the scenes in a headless browser and passes `run` a way to evaluate code there.
async function withScenes(work, run) {
  if (!browser) throw new Error('Set BROWSER_BIN or install Chrome or Brave');
  const child = spawn(browser, ['--headless=new', '--enable-unsafe-swiftshader', '--no-first-run', '--remote-debugging-port=0',
    `--user-data-dir=${path.join(work, 'profile')}`, `file://${page}`], { stdio: ['ignore', 'ignore', 'pipe'] });
  try {
    const port = await new Promise((resolve, reject) => {
      let output = '';
      const timer = setTimeout(() => reject(new Error('The browser did not start')), 15000);
      child.on('error', reject);
      child.stderr.on('data', data => {
        const found = (output += data).match(/127\.0\.0\.1:(\d+)/);
        if (found) { clearTimeout(timer); resolve(found[1]); }
      });
    });
    let target;
    for (let tries = 0; !target && tries < 50; tries++) {
      const targets = await (await fetch(`http://127.0.0.1:${port}/json`)).json();
      target = targets.find(({ type, url }) => type === 'page' && url.endsWith('scenes.html'));
      if (!target) await delay(100);
    }
    const socket = new WebSocket(target.webSocketDebuggerUrl);
    await new Promise(resolve => { socket.onopen = resolve; });
    const waiting = new Map();
    socket.onmessage = ({ data }) => { const message = JSON.parse(data); waiting.get(message.id)?.(message); };
    const evaluate = async expression => {
      const id = waiting.size + 1;
      const { result } = await new Promise(resolve => {
        waiting.set(id, resolve);
        socket.send(JSON.stringify({ id, method: 'Runtime.evaluate', params: { expression, awaitPromise: true, returnByValue: true } }));
      });
      if (result.exceptionDetails) throw new Error(result.exceptionDetails.exception?.description ?? result.exceptionDetails.text);
      return result.result.value;
    };
    for (let tries = 0; await evaluate('document.readyState') !== 'complete' && tries < 50; tries++) await delay(100);
    await run(evaluate);
    socket.close();
  } finally {
    if (child.exitCode === null) { child.kill(); await new Promise(resolve => child.once('exit', resolve)); }
  }
}

async function main() {
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'mactv-icons-'));
  const save = (file, dataURL) => fs.writeFileSync(path.join(assets, file), Buffer.from(dataURL.split(',')[1], 'base64'));
  try {
    compileMainIcon(work);
    const icon = JSON.stringify(renderMainIcon(work));
    await withScenes(work, async evaluate => {
      for (const name of ['clicker', ...await evaluate('scenes')]) {
        save(`AppIcons/${name}.png`, await evaluate(`compose('${name}', ${icon})`));
      }
      save('PhoneIcon.png', await evaluate(`composePhone(${icon}, ${JSON.stringify(backgroundColours())})`));
    });
  } finally {
    fs.rmSync(work, { recursive: true, force: true, maxRetries: 5 });
  }
  console.log('Redrew the app icons in Assets');
}

main().catch(error => { console.error(error.message); process.exit(1); });
