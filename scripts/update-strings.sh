#!/bin/bash
# Refreshes Localization/Localizable.xcstrings from the text marked for translation in the code.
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
python3 - "$CATALOG" <<'PY'
import json, sys
path = sys.argv[1]
catalog = json.load(open(path))
strings = {k: v for k, v in catalog["strings"].items() if v.get("extractionState") != "stale"}
dropped = len(catalog["strings"]) - len(strings)
catalog["strings"] = dict(sorted(strings.items()))
open(path, "w").write(json.dumps(catalog, ensure_ascii=False, indent=2) + "\n")
languages = {l for v in strings.values() for l in v.get("localizations", {})} - {"en"}
print(f"{len(strings)} strings, {dropped} dropped")
for language in sorted(languages):
    missing = [k for k, v in strings.items() if v.get("shouldTranslate", True) and language not in v.get("localizations", {})]
    print(f"{language}: {len(missing)} to translate" + "".join(f"\n  {k!r}" for k in missing))
PY
