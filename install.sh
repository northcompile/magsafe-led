#!/bin/bash
# Builds "MagSafe LED.app", puts it into /Applications and opens it.
# The app itself installs the background service (asks for the password once).
set -euo pipefail
cd "$(dirname "$0")"
[ "$(id -u)" -ne 0 ] || { echo "Run without sudo: ./install.sh"; exit 1; }

APP="build/MagSafe LED.app"
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
clang -O2 -Wall -Wextra -mmacosx-version-min=14.0 magsafe-led.c \
    -framework IOKit -framework CoreFoundation -o "$APP/Contents/Resources/magsafe-led"
swiftc -O -parse-as-library -import-objc-header app/Bridging.h -target arm64-apple-macos14.0 app/MagsafeLED.swift -o "$APP/Contents/MacOS/MagsafeLED"
cp app/Info.plist "$APP/Contents/"
cp app/AppIcon.icns app/install-service.sh app/local.magsafe-led.plist "$APP/Contents/Resources/"
codesign --force --sign - "$APP/Contents/Resources/magsafe-led"
codesign --force --sign - "$APP"

pkill -x MagsafeLED || true
rm -rf "/Applications/MagSafe LED.app"
cp -R "$APP" /Applications/
open "/Applications/MagSafe LED.app"
echo "Done. If the app is set to hide in the menu bar, look for the light bulb there."
