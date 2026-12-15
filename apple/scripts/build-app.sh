#!/usr/bin/env bash
# Builds apple/build/OpenDex.app: the Swift shell + the bundled agent host + a
# private Node runtime, signed for local use (ad-hoc unless SIGN_IDENTITY is set).
#
#   apple/scripts/build-app.sh            # release build
#   SIGN_IDENTITY="Developer ID Application: …" apple/scripts/build-app.sh
#   OPENDEX_NODE=/path/to/node apple/scripts/build-app.sh   # skip the Node download
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
APPLE="$ROOT/apple"
OUT="$APPLE/build"
APP="$OUT/OpenDex.app"
NODE_VERSION="${NODE_VERSION:-22.11.0}"
ARCH="$(uname -m)"; [ "$ARCH" = "x86_64" ] && NODE_ARCH="x64" || NODE_ARCH="arm64"

echo "==> Building the agent host"
(cd "$ROOT" && pnpm build:host)

echo "==> Building the Swift app"
(cd "$APPLE" && swift build -c release)
BIN_DIR="$(cd "$APPLE" && swift build -c release --show-bin-path)"

echo "==> Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/agent-host"
cp "$BIN_DIR/OpenDex" "$APP/Contents/MacOS/OpenDex"
VERSION="$(node -p "require('$ROOT/package.json').version")"
sed "s/\$(MARKETING_VERSION)/$VERSION/g" "$APPLE/Bundle/Info.plist" > "$APP/Contents/Info.plist"
cp "$ROOT/out/host/host.mjs" "$APP/Contents/Resources/agent-host/host.mjs"

# Node runtime. Homebrew's node links against Homebrew dylibs and isn't
# portable, so by default fetch the official self-contained build once.
if [ -n "${OPENDEX_NODE:-}" ]; then
  cp "$OPENDEX_NODE" "$APP/Contents/Resources/node"
else
  CACHE="$OUT/cache/node-v$NODE_VERSION-darwin-$NODE_ARCH"
  if [ ! -x "$CACHE/bin/node" ]; then
    echo "==> Downloading Node $NODE_VERSION ($NODE_ARCH)"
    mkdir -p "$OUT/cache"
    curl -fsSL "https://nodejs.org/dist/v$NODE_VERSION/node-v$NODE_VERSION-darwin-$NODE_ARCH.tar.gz" \
      | tar -xz -C "$OUT/cache"
  fi
  cp "$CACHE/bin/node" "$APP/Contents/Resources/node"
fi
chmod +x "$APP/Contents/Resources/node"

# App icon from build/icon.png (1024px).
if [ -f "$ROOT/build/icon.png" ]; then
  ICONSET="$OUT/AppIcon.iconset"
  rm -rf "$ICONSET"; mkdir -p "$ICONSET"
  for size in 16 32 128 256 512; do
    sips -z $size $size "$ROOT/build/icon.png" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    sips -z $((size*2)) $((size*2)) "$ROOT/build/icon.png" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
fi

echo "==> Signing (${SIGN_IDENTITY:-ad-hoc})"
IDENTITY="${SIGN_IDENTITY:--}"
ENT="$APPLE/Bundle/OpenDex.entitlements"
# Inner executable first (Node needs JIT under the hardened runtime), then the app.
codesign --force --options runtime --entitlements "$ENT" --sign "$IDENTITY" "$APP/Contents/Resources/node"
codesign --force --options runtime --entitlements "$ENT" --sign "$IDENTITY" "$APP"
codesign --verify --strict "$APP"

echo "==> Done: $APP"
echo "    open \"$APP\""
