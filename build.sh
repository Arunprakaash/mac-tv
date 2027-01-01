#!/bin/bash
# Builds "Mac TV.app" into ./build
set -euo pipefail
cd "$(dirname "$0")"

# One universal binary: Apple silicon and Intel Macs.
ARCHS=(--arch arm64 --arch x86_64)
BUILD_LOCATION=(--scratch-path "${MACTV_BUILD_DIR:-.build}")
swift build -c release "${ARCHS[@]}" "${BUILD_LOCATION[@]}"
BIN="$(swift build -c release "${ARCHS[@]}" "${BUILD_LOCATION[@]}" --show-bin-path)"

APP="build/Mac TV.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/MacTV" "$APP/Contents/MacOS/MacTV"
cp Info.plist "$APP/Contents/Info.plist"
cp -R Icons "$APP/Contents/Resources/Icons"
# The main icon (Assets.car has its light, dark and tinted versions), the ones to choose in Settings,
# and the phone remote's. scripts/make-app-icons.cjs redraws them.
cp Assets/AppIcon.icns Assets/Assets.car Assets/PhoneIcon.png "$APP/Contents/Resources/"
cp -R Assets/AppIcons "$APP/Contents/Resources/AppIcons"
# The plug-in that keeps the chosen icon in the Dock while Mac TV is closed.
PLUGIN="$APP/Contents/PlugIns/DockTile.docktileplugin"
mkdir -p "$PLUGIN/Contents/MacOS"
cp "$BIN/libDockTile.dylib" "$PLUGIN/Contents/MacOS/DockTile"
cp Sources/DockTile/Info.plist "$PLUGIN/Contents/Info.plist"
# Translations: one .lproj folder per language in the catalogs.
for catalog in Localization/*.xcstrings; do
    xcrun xcstringstool compile "$catalog" --output-directory "$APP/Contents/Resources"
done
# Swift packages' resource bundles (TelemetryDeck's privacy manifest).
for bundle in "$BIN"/*.bundle; do [ -e "$bundle" ] && cp -R "$bundle" "$APP/Contents/Resources/"; done
# Sign with the local certificate when it exists (scripts/make-signing-cert.sh), so macOS keeps
# permissions like Accessibility across builds; otherwise sign ad hoc.
IDENTITY="${MACTV_SIGN_IDENTITY:-Mac TV Local Signing}"
security find-identity -p codesigning 2>/dev/null | grep -q "\"$IDENTITY\"" || IDENTITY=-
# What's inside is signed first: the app's signature covers it.
codesign --force --sign "$IDENTITY" "$PLUGIN" >/dev/null
codesign --force --entitlements Assets/MacTV.entitlements --sign "$IDENTITY" "$APP" >/dev/null

echo "Built $(pwd)/$APP"
