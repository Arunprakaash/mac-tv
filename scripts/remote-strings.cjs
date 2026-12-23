// The phone remote's text: everything a person reads in remote.html, and every t('…') in remote.js.
const fs = require('node:fs');
const path = require('node:path');
const page = path.join(__dirname, '../Sources/MacTV/Features/Remote/Page');

function keys() {
  const html = fs.readFileSync(path.join(page, 'remote.html'), 'utf8').replace(/^[\s\S]*<body>/, '').replace(/<(svg|script)[\s\S]*?<\/\1>/g, '');
  const script = fs.readFileSync(path.join(page, 'remote.js'), 'utf8');
  const decode = text => text.replace(/&amp;/g, '&').replace(/&lt;/g, '<').replace(/&gt;/g, '>');
  const found = new Set();
  for (const [, text] of html.matchAll(/>([^<]+)</g)) found.add(decode(text.trim()));
  for (const [, text] of html.matchAll(/ (?:aria-label|placeholder)="([^"]+)"/g)) found.add(decode(text));
  for (const [, single, double] of script.matchAll(/\bt\((?:'((?:[^'\\]|\\.)*)'|"((?:[^"\\]|\\.)*)")/g)) found.add(single ?? double);
  return [...found].filter(text => /[A-Za-z]/.test(text)).sort();
}
module.exports = { keys };
if (require.main === module) console.log(JSON.stringify(keys()));
