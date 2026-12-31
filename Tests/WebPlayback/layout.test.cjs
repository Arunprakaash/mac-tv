// Run with Node 22+: node Tests/WebPlayback/layout.test.cjs
// The remote is a slim body in the middle of any phone, upright or on its side, and its sheets fit.
// states.test.cjs looks at each state in detail.
const assert = require('node:assert/strict');
const path = require('node:path');
const { withRemote } = require('./browser.cjs');
const { mock } = require('./fakemac.cjs');
const { html, text } = require('./page.cjs');
const ids = [...html.matchAll(/\bid="([^"]+)"/g)].map(match => match[1]);
assert.equal(new Set(ids).size, ids.length, 'remote controls have unique IDs');
for (const [, icon] of html.matchAll(/(?:href="#i-|icon\(')([a-z0-9-]+)['"]/g)) assert.ok(ids.includes('i-' + icon), `the ${icon} icon is there`);
const shots = process.env.MACTV_LAYOUT_SCREENSHOTS;

const sizes = [[320, 568], [375, 667], [390, 844], [412, 731], [430, 932], [568, 320], [844, 390]];
const modes = {
  nothing: '', movie: 'mac.movie()', website: 'mac.app("netflix", { externalBrowser: { name: "Brave", service: "Netflix", accessibilityAllowed: true } })', problem: 'mac.notice("closed")',
};
const check = async ({ evaluate, resize, load, screenshot, errors }, [width, height]) => {
  const at = `${width}x${height}`;
  await resize(width, height);
  await load();
  for (const [mode, set] of Object.entries(modes)) {
    const label = `${at} ${mode}`;
    const look = await evaluate(`(async () => {
      mac.reset(); ${set}; await refresh();
      document.getAnimations().forEach(a => { try { a.finish(); } catch {} });
      const r = e => { const x = e.getBoundingClientRect(); return { left: x.left, right: innerWidth - x.right, w: x.width, h: x.height, top: x.top, bottom: x.bottom }; };
      const all = s => [...document.querySelectorAll(s)].map(r);
      mac.sent = [];
      const home = document.querySelector('.keys [data-a="home"]');
      home.click();
      await pause(0);
      return { ring: all('.ring')[0], keys: all('.keys .key'), arrows: all('.dir, .ok'), volume: all('.volume button'), body: all('main')[0], bar: all('.bar')[0],
        scroll: document.documentElement.scrollWidth, page: document.documentElement.scrollHeight, viewport: innerWidth, height: innerHeight,
        home: home.getAttribute('aria-label'), sent: mac.sent[0]?.action };
    })()`);
    assert.ok(Math.abs(look.ring.w - look.ring.h) < 1 && look.ring.w >= 130, `${label}: circular D-pad`);
    assert.equal(look.keys.length, 4);
    for (const key of look.keys) assert.ok(Math.abs(key.w - key.h) < 1 && key.w >= 44, `${label}: circular 44px keys`);
    for (const arrow of look.arrows) assert.ok(arrow.w >= 44 && arrow.h >= 44, `${label}: 44px D-pad target`);
    assert.equal(look.volume.length, 2);
    for (const key of look.volume) assert.ok(key.w >= 44 && key.h >= 44, `${label}: 44px volume`);
    assert.ok(Math.abs(look.body.left - look.body.right) <= 1 && look.body.w <= 300 && look.body.left >= 20, `${label}: a slim remote in the middle`);
    assert.ok(look.scroll <= look.viewport + 1, `${label}: no horizontal overflow`);
    assert.equal(!!look.bar, mode !== 'nothing', `${label}: a bar only when there's something in it`);
    if (height > width) assert.ok(look.body.top >= 0 && look.body.bottom <= look.height && look.page <= look.height + 1, `${label}: fits the phone`);
    else assert.ok(look.page >= look.body.bottom, `${label}: scrolls into view on its side`);
    assert.deepEqual([look.home, look.sent], [text.t('Home'), 'home'], `${label}: Home stays available`);
  }
  // Pairing and every sheet: in the middle and inside the screen, whatever its height.
  const covers = await evaluate(`(() => {
    const box = e => { const x = e.getBoundingClientRect(); return { left: x.left, right: innerWidth - x.right, w: x.width, h: x.height, top: x.top, bottom: x.bottom }; };
    const rest = () => document.getAnimations().forEach(a => { try { a.finish(); } catch {} });
    const cover = document.querySelector('#pair');
    cover.classList.add('show');
    const pairing = { body: box(document.querySelector('.pair-body')), keys: [...document.querySelectorAll('.pad button')].map(box),
      digits: [...document.querySelectorAll('#digits span')].map(box), scroll: cover.scrollHeight, height: innerHeight };
    cover.classList.remove('show');
    const sheets = [...document.querySelectorAll('.scrim')].map(scrim => {
      showSheet(scrim.id); rest();
      const result = { id: scrim.id, sheet: box(scrim.querySelector('.sheet')) };
      closeSheets();
      return result;
    });
    return { pairing, sheets, height: innerHeight };
  })()`);
  const { body: card, keys: pad, digits, scroll } = covers.pairing;
  assert.ok(Math.abs(card.left - card.right) <= 1 && card.left >= 20, `${at}: pairing sits in the middle`);
  assert.ok(height < width ? scroll > covers.height : scroll <= covers.height + 1, `${at}: pairing fits, or scrolls on its side`);
  assert.ok(digits.length === 6 && digits.every(box => box.w >= 28 && Math.abs(box.w - digits[0].w) < 1 && box.top === digits[0].top), `${at}: six even code boxes`);
  assert.ok(pad.length === 11 && pad.every(key => key.w >= 44 && key.h >= 44 && key.bottom <= Math.max(covers.height, scroll)), `${at}: the whole keypad`);
  for (const { id, sheet } of covers.sheets) {
    assert.ok(Math.abs(sheet.left - sheet.right) <= 1 && sheet.left >= 11 && sheet.top >= 0 && sheet.bottom <= covers.height, `${at}: ${id} fits`);
    assert.ok(sheet.w >= Math.min(width - 24, 388) - 1, `${at}: ${id} is full size`);
  }
  if (shots) await screenshot(path.join(shots, `${at}.png`));
  assert.deepEqual(errors, [], `${at}: no script errors`);
  console.log(`PASS remote layout ${at}`);
};
const share = [0, 1, 2].map(n => sizes.filter((_, index) => index % 3 === n));
Promise.all(share.map(some => withRemote(mock, async remote => { for (const size of some) await check(remote, size); })))
  .catch(error => { console.error(error); process.exitCode = 1; });
