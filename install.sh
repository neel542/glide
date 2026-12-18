#!/bin/sh
# Installs Glide into ~/Applications from the latest GitHub release. No sudo, no admin password.
#   curl -fsSL https://raw.githubusercontent.com/neel542/glide/main/install.sh | sh
# GLIDE_URL points it at another folder of release files, for testing.
set -eu
URL="${GLIDE_URL:-https://github.com/neel542/glide/releases/latest/download}"
APP="$HOME/Applications/Glide.app"

[ "$(uname -m)" = arm64 ] || { echo "Glide needs a Mac with Apple silicon."; exit 1; }
[ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ] || { echo "Glide needs macOS 14 or later."; exit 1; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
echo "Downloading Glide..."
curl -fsSL "$URL/Glide-mac.zip" -o "$tmp/Glide-mac.zip"
curl -fsSL "$URL/SHA256SUMS" -o "$tmp/SHA256SUMS"

want=$(awk '$2 == "Glide-mac.zip" { print $1 }' "$tmp/SHA256SUMS")
got=$(shasum -a 256 "$tmp/Glide-mac.zip" | awk '{ print $1 }')
if [ -z "$want" ] || [ "$want" != "$got" ]; then
    echo "The download does not match its SHA-256 checksum, so nothing was installed."
    exit 1
fi
echo "Checksum OK."

ditto -x -k "$tmp/Glide-mac.zip" "$tmp/out"
mkdir -p "$HOME/Applications"
rm -rf "$APP"
mv "$tmp/out/Glide.app" "$APP"
xattr -dr com.apple.quarantine "$APP" 2>/dev/null || true

cat <<EOF

Glide is installed in $APP

Next:
  1. Open it:  open ~/Applications/Glide.app
     (If an older Glide was running, quit it from its menu first.)
  2. A bird appears in the menu bar. Open its menu and turn on Accessibility.
     Glide cannot click or type without it. Microphone is for speaking to it.
  3. Press Alt+7 (Option+7) in any app and say or type what you want done.
EOF
