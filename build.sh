#!/bin/sh
# Builds Glide.app and the Claude Code plugin into build/. Needs only Apple's Command Line Tools (xcode-select --install).
#   ./build.sh            build into build/
#   ./build.sh install    also copy the app to ~/Applications and point the plugin at that copy
set -e
cd "$(dirname "$0")"
swift build -c release
APP=build/Glide.app
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Glide "$APP/Contents/MacOS/Glide"
cp Info.plist "$APP/Contents/Info.plist"
cp assets/AppIcon.icns assets/MenuIcon.png assets/MenuIcon@2x.png "$APP/Contents/Resources/"
# resource bundles of the packages Glide uses, if they have any
for b in .build/release/*.bundle; do [ -e "$b" ] && cp -R "$b" "$APP/Contents/Resources/"; done
# Signed with the "Glide Dev" certificate when the keychain has one, so macOS keeps the Accessibility switch across rebuilds.
# Without one it is signed for this Mac only (ad hoc), and the switch has to be turned on again after every rebuild.
codesign --force --sign "${SIGN_ID:-Glide Dev}" "$APP" 2>/dev/null || codesign --force --sign - "$APP"

if [ "$1" = install ]; then
    mkdir -p "$HOME/Applications"
    rm -rf "$HOME/Applications/Glide.app"
    cp -R "$APP" "$HOME/Applications/Glide.app"
    APP="$HOME/Applications/Glide.app"
else
    APP="$PWD/$APP"
fi
cp -R plugin build/plugin
sed -i '' "s|__GLIDE_BINARY__|$APP/Contents/MacOS/Glide|" build/plugin/.mcp.json
if [ "$1" = install ]; then
    # a copy beside Glide's settings, so the menu's "Claude Code with voice" can find the launcher wherever this folder goes
    rm -rf "$HOME/Library/Application Support/Glide/plugin"
    mkdir -p "$HOME/Library/Application Support/Glide"
    cp -R build/plugin "$HOME/Library/Application Support/Glide/plugin"
fi
echo "App:    $APP"
echo "Plugin: $PWD/build/plugin"
