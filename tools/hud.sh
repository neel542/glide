#!/bin/sh
# Reviews the overlay offscreen: no window, no app, nothing on the real screen.
#   tools/hud.sh          renders every scene to contact sheets in build/hud/
#   tools/hud.sh test     checks the overlay's geometry and timing maths
# It compiles the overlay's own sources (Sources/GlideHUD) with tools/hud/main.swift, so what it draws is the real layer tree.
set -e
cd "$(dirname "$0")/.."
mkdir -p build/hud
swiftc -swift-version 5 -module-name HUDTool Sources/GlideHUD/*.swift tools/hud/main.swift -o build/hud/hudtool
build/hud/hudtool "${1:-frames}" build/hud
