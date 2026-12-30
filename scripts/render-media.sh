#!/bin/bash
# Renders the README images into docs/images and the app icon into Resources.
set -euo pipefail
cd "$(dirname "$0")/.."
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos14.0" -o "$TMP/media" \
  Sources/Bud/Engine/*.swift Sources/Bud/Render/*.swift Sources/Bud/Drop/DropDirector.swift \
  Sources/Bud/Permission/PermissionRequest.swift Sources/Bud/Agents/SessionStore.swift Sources/Bud/Agents/AgentEvent.swift Sources/Bud/Support/Language.swift \
  scripts/media/main.swift scripts/media/icon.swift
mkdir -p docs/images
"$TMP/media" docs/images Resources/AppIcon-1024.png

ICONSET="$TMP/AppIcon.iconset"
mkdir "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s Resources/AppIcon-1024.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s * 2)) $((s * 2)) Resources/AppIcon-1024.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o Resources/AppIcon.icns
