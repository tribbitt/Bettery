#!/usr/bin/env bash
set -euo pipefail

APP="Bettery.app"
BINARY="Bettery"
BUNDLE_ID="com.bettery.bettery"

# Pass --universal to build a fat arm64+x86_64 binary (~11 MB vs ~6 MB).
UNIVERSAL=false
for arg in "$@"; do [[ "$arg" == "--universal" ]] && UNIVERSAL=true; done

# GOTCHA: never hardcode the SwiftPM output path. Swift 6.4 moved it to
# .build/out/Products/Release, and the previously hardcoded
# .build/<arch>-apple-macosx/release still held a months-old binary — so every
# build compiled the current source and then shipped the stale one.
# Always ask the toolchain where it put the product.
BUILD_ARGS=(-c release -Xswiftc -Osize -Xlinker -dead_strip)
$UNIVERSAL && BUILD_ARGS+=(--arch arm64 --arch x86_64)

swift build "${BUILD_ARGS[@]}"
BUILD_DIR="$(swift build "${BUILD_ARGS[@]}" --show-bin-path)"

if [ ! -x "$BUILD_DIR/$BINARY" ]; then
    echo "error: no $BINARY at $BUILD_DIR" >&2
    exit 1
fi
# Fail loudly rather than silently packaging a stale artifact. An unchanged
# mtime is fine (SwiftPM skips relinking when nothing changed) — what is never
# fine is output older than the code it was built from. SwiftPM copies the PNGs
# without relinking, so only Swift files count.
STALE="$(find Sources Package.swift -name '*.swift' -newer "$BUILD_DIR/$BINARY" -print -quit)"
if [ -n "$STALE" ]; then
    echo "error: $BUILD_DIR/$BINARY is older than $STALE — stale build output" >&2
    exit 1
fi

# Assemble bundle
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BUILD_DIR/$BINARY" "$APP/Contents/MacOS/$BINARY"
strip -x "$APP/Contents/MacOS/$BINARY"

# SwiftPM resource bundle (Package name _ Target name)
RESOURCE_BUNDLE="${BINARY}_${BINARY}.bundle"
if [ -d "$BUILD_DIR/$RESOURCE_BUNDLE" ]; then
    cp -r "$BUILD_DIR/$RESOURCE_BUNDLE" "$APP/Contents/Resources/$RESOURCE_BUNDLE"
fi

# App icon
TEMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TEMP_DIR"' EXIT
ICONSET_DIR="$TEMP_DIR/Bettery.iconset"
swift icons/make_icns.swift icons/betterywhiteicon.png "$ICONSET_DIR"
iconutil -c icns "$ICONSET_DIR" -o "$APP/Contents/Resources/AppIcon.icns"

# Info.plist
cat > "$APP/Contents/Info.plist" << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>${BINARY}</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleName</key>
    <string>${BINARY}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSUserNotificationAlertStyle</key>
    <string>banner</string>
</dict>
</plist>
PLIST

# Re-sign with the correct bundle identifier so the code signature matches
# Info.plist — macOS uses the signature identifier (not Info.plist) to
# register apps with UNUserNotificationCenter and other system services.
codesign --force --deep --sign - --identifier "$BUNDLE_ID" "$APP"

echo "Built $APP"
