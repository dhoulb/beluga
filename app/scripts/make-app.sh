#!/bin/bash
#
# make-app.sh -- build the Beluga voice assistant and package it as a
# launchable macOS .app bundle.
#
# Usage:   ./scripts/make-app.sh          (from anywhere)
# Output:  app/build/Beluga.app
#
# The bundle is code signed (see step 5) (no hardened runtime, no sandbox) so that
# microphone + speech-recognition TCC prompts work for local use.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
BUILD_DIR="$APP_DIR/build"
APP_BUNDLE="$BUILD_DIR/Beluga.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RESOURCES_DIR="$CONTENTS/Resources"

EXEC_NAME="Beluga"
BUNDLE_ID="ai.beluga.app"
VERSION_SHORT="0.1.0"
VERSION_BUILD="1"

cd "$APP_DIR"

# ------------------------------------------------------------- 1. build
echo "==> [1/5] Building $EXEC_NAME ..."
if swift build -c release; then
  CONFIG="release"
else
  echo "    release build failed; falling back to debug build" >&2
  swift build
  CONFIG="debug"
fi

BIN_PATH="$(swift build -c "$CONFIG" --show-bin-path 2>/dev/null || true)"
EXECUTABLE=""
for candidate in "$BIN_PATH/$EXEC_NAME" \
                 "$APP_DIR/.build/release/$EXEC_NAME" \
                 "$APP_DIR/.build/debug/$EXEC_NAME"; do
  if [ -n "$candidate" ] && [ -x "$candidate" ]; then
    EXECUTABLE="$candidate"
    break
  fi
done
if [ -z "$EXECUTABLE" ]; then
  echo "error: could not locate the $EXEC_NAME executable after build" >&2
  exit 1
fi
echo "    executable: $EXECUTABLE ($CONFIG)"

# ----------------------------------------------------------- 2. assemble
echo "==> [2/5] Assembling bundle at $APP_BUNDLE ..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp "$EXECUTABLE" "$MACOS_DIR/$EXEC_NAME"
printf 'APPL????' > "$CONTENTS/PkgInfo"

# Menu bar image, rendered as a template image at runtime.
for candidate in "$APP_DIR/menubar.png" "$APP_DIR/../menubar.png"; do
  if [ -f "$candidate" ]; then
    cp "$candidate" "$RESOURCES_DIR/menubar.png"
    break
  fi
done

# --------------------------------------------------------------- 3. icon
# Optional. If a source PNG exists (app/icon.png or the repo-root icon.png)
# it is converted to Beluga.icns; otherwise the bundle simply uses the
# generic icon. Never fails the build.
echo "==> [3/5] Preparing icon (optional) ..."
ICON_SOURCE=""
for candidate in "$APP_DIR/icon.png" "$APP_DIR/../icon.png"; do
  if [ -f "$candidate" ]; then
    ICON_SOURCE="$candidate"
    break
  fi
done

ICON_FILE=""
if [ -n "$ICON_SOURCE" ] && command -v iconutil >/dev/null 2>&1; then
  TMP_ICONSET="$(mktemp -d)/Beluga.iconset"
  mkdir -p "$TMP_ICONSET"
  icon_ok=1
  for spec in \
    "16:icon_16x16.png"      "32:icon_16x16@2x.png" \
    "32:icon_32x32.png"      "64:icon_32x32@2x.png" \
    "128:icon_128x128.png"   "256:icon_128x128@2x.png" \
    "256:icon_256x256.png"   "512:icon_256x256@2x.png" \
    "512:icon_512x512.png"   "1024:icon_512x512@2x.png"; do
    size="${spec%%:*}"
    name="${spec##*:}"
    sips -z "$size" "$size" "$ICON_SOURCE" --out "$TMP_ICONSET/$name" >/dev/null 2>&1 || icon_ok=0
  done
  if [ "$icon_ok" = "1" ] && iconutil -c icns "$TMP_ICONSET" -o "$RESOURCES_DIR/Beluga.icns" >/dev/null 2>&1; then
    ICON_FILE="Beluga"
    echo "    icon: $ICON_SOURCE -> Contents/Resources/Beluga.icns"
  else
    rm -f "$RESOURCES_DIR/Beluga.icns"
    echo "    warning: icon generation failed; bundle will use the generic icon" >&2
  fi
else
  echo "    no icon source found; bundle will use the generic icon"
fi

# ------------------------------------------------------------- 4. plist
echo "==> [4/5] Writing Info.plist ..."
ICON_KEY=""
if [ -n "$ICON_FILE" ]; then
  ICON_KEY="	<key>CFBundleIconFile</key>
	<string>$ICON_FILE</string>
"
fi
cat > "$CONTENTS/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleName</key>
	<string>$EXEC_NAME</string>
	<key>CFBundleDisplayName</key>
	<string>$EXEC_NAME</string>
	<key>CFBundleIdentifier</key>
	<string>$BUNDLE_ID</string>
	<key>CFBundleExecutable</key>
	<string>$EXEC_NAME</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>$VERSION_SHORT</string>
	<key>CFBundleVersion</key>
	<string>$VERSION_BUILD</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>LSMinimumSystemVersion</key>
	<string>13.0</string>
	<key>LSUIElement</key>
	<true/>
	<key>NSMicrophoneUsageDescription</key>
	<string>Beluga uses the microphone to listen for your voice commands.</string>
	<key>NSSpeechRecognitionUsageDescription</key>
	<string>Beluga converts your spoken words to text so it can understand your request.</string>
$ICON_KEY</dict>
</plist>
EOF

# ------------------------------------------------------ 5. sign + verify
# A stable identity keeps macOS's microphone and speech permissions across
# rebuilds; ad-hoc signing changes the signature every build, so macOS asks
# again. Order: $BELUGA_SIGN_IDENTITY, then the first "Apple Development"
# identity in the keychain, then ad-hoc.
SIGN_IDENTITY="${BELUGA_SIGN_IDENTITY:-}"
if [ -z "$SIGN_IDENTITY" ]; then
  SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
    | sed -n 's/.*"\(Apple Development: .*\)"$/\1/p' | head -1)"
fi
if [ -n "$SIGN_IDENTITY" ]; then
  echo "==> [5/5] Signing with \"$SIGN_IDENTITY\" and verifying ..."
  codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
else
  echo "==> [5/5] Ad-hoc code signing and verification ..."
  codesign --force --deep --sign - "$APP_BUNDLE"
fi
plutil -lint "$CONTENTS/Info.plist"
codesign --verify --deep --strict "$APP_BUNDLE"

echo ""
echo "Done: $APP_BUNDLE"
echo "Launch with: open \"$APP_BUNDLE\""