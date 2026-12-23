#!/bin/bash
# Refreshes the String Catalogs in Localization from the text in the code: Localizable for the app, and
# Remote for the phone remote's page.
# Existing translations stay; text no longer in the code is dropped. Then fill in what's new.
set -euo pipefail
cd "$(dirname "$0")/.."
CATALOG=Localization/Localizable.xcstrings
WORK=.build/strings
# A fresh build folder, so every file is compiled and none of its text is missed.
rm -rf "$WORK"
mkdir -p "$WORK/data"
swift build --scratch-path "$WORK/build" --product MacTV \
    -Xswiftc -emit-localized-strings -Xswiftc -emit-localized-strings-path -Xswiftc "$PWD/$WORK/data" > "$WORK/build.log" 2>&1 \
    || { grep "error:" "$WORK/build.log"; exit 1; }
xcrun xcstringstool sync "$CATALOG" $(find "$WORK/data" -name '*.stringsdata' -exec printf -- '--stringsdata %s ' {} +)
node scripts/remote-strings.cjs > "$WORK/remote.json"
python3 - "$WORK/remote.json" <<'PY'
import json, sys

def save(path, catalog, strings):
    dropped = len(catalog["strings"]) - len([k for k in catalog["strings"] if k in strings])
    catalog["strings"] = dict(sorted(strings.items()))
    open(path, "w").write(json.dumps(catalog, ensure_ascii=False, indent=2) + "\n")
    print(f"{path}: {len(strings)} strings, {dropped} dropped")
    for language in sorted({l for v in strings.values() for l in v.get("localizations", {})} - {"en"}):
        missing = [k for k, v in strings.items() if v.get("shouldTranslate", True) and language not in v.get("localizations", {})]
        print(f"  {language}: {len(missing)} to translate" + "".join(f"\n    {k!r}" for k in missing))

# The app: xcstringstool has just synced it, and marks text that's gone as stale.
path = "Localization/Localizable.xcstrings"
app = json.load(open(path))
save(path, app, {k: v for k, v in app["strings"].items() if v.get("extractionState") != "stale"})

# The phone remote's page.
path = "Localization/Remote.xcstrings"
remote = json.load(open(path))
save(path, remote, {k: remote["strings"].get(k, {"extractionState": "manual"}) for k in json.load(open(sys.argv[1]))})
PY
