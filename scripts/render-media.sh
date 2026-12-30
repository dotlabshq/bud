#!/bin/bash
# Renders the README images into docs/images.
set -euo pipefail
cd "$(dirname "$0")/.."
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos14.0" -o "$TMP/media" \
  Sources/Bud/Engine/*.swift Sources/Bud/Render/*.swift Sources/Bud/Drop/DropDirector.swift \
  Sources/Bud/Permission/PermissionRequest.swift Sources/Bud/Agents/SessionStore.swift Sources/Bud/Agents/AgentEvent.swift Sources/Bud/Support/Language.swift \
  scripts/media/main.swift
mkdir -p docs/images
"$TMP/media" docs/images
