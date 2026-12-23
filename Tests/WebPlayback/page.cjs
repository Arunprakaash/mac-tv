// The phone remote's page as the Mac serves it: remote.html with remote.css and remote.js inline.
const fs = require('node:fs');
const path = require('node:path');
const dir = path.join(__dirname, '../../Sources/MacTV/Features/Remote/Page');
const read = name => fs.readFileSync(path.join(dir, name), 'utf8');
const script = read('remote.js');
// MACTV_LANGUAGE=zh-Hans serves the page in that language, as the Mac does (RemotePage.swift).
const language = process.env.MACTV_LANGUAGE;
const catalog = JSON.parse(fs.readFileSync(path.join(__dirname, '../../Localization/Remote.xcstrings'), 'utf8')).strings;
const strings = language && Object.fromEntries(Object.entries(catalog)
  .filter(([, entry]) => entry.localizations?.[language]).map(([key, entry]) => [key, entry.localizations[language].stringUnit.value]));
const html = read('remote.html')
  .replace('<link rel="stylesheet" href="remote.css">', '<style>\n' + read('remote.css') + '</style>')
  .replace('<script src="remote.js"></script>', (strings ? `<script>window.macTVStrings = ${JSON.stringify(strings)};</script>\n` : '') + '<script>\n' + script + '</script>');
// The page's own text helper, in English, for tests that run a piece of the script by itself.
const helper = script.slice(script.indexOf('const strings = '), script.indexOf('if (window.macTVStrings)'));
const text = new Function('window', helper + 'return { t, timedOut };')({ macTVStrings: strings || undefined });
module.exports = { html, script, text };
