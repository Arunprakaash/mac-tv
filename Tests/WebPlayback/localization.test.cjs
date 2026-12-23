// Every language has all of the phone remote's text, with the same {0} placeholders.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { keys } = require('../../scripts/remote-strings.cjs');
const { strings } = JSON.parse(fs.readFileSync(path.join(__dirname, '../../Localization/Remote.xcstrings'), 'utf8'));
const placeholders = text => (text.match(/\{\d\}/g) || []).sort().join();
const page = keys();
assert.ok(page.length > 150, 'found the page\'s text');
assert.deepEqual(page.filter(key => !strings[key]), [], 'run scripts/update-strings.sh: text missing from Remote.xcstrings');
const languages = new Set(Object.values(strings).flatMap(entry => Object.keys(entry.localizations || {})));
assert.ok(languages.has('zh-Hans'));
for (const language of languages) {
  for (const key of page) {
    if (strings[key].shouldTranslate === false) continue;
    const text = strings[key].localizations?.[language]?.stringUnit.value;
    assert.ok(text, `${language} has no translation of "${key}"`);
    assert.equal(placeholders(text), placeholders(key), `${language} changes the placeholders in "${key}"`);
  }
}
console.log('localization ok');
