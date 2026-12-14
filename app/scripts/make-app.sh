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
	<key>NSAppleEventsUsageDescription</key>
	<string>When you say "this", Beluga reads the selected Finder files, the front browser tab or the terminal's last output.</string>
$ICON_KEY</dict>
</plist>
EOF

# ------------------------------------------------------ 4b. whisper.cpp
# Parakeet and Whisper run in whisper.cpp's command-line tools. Beluga carries
# its own copy in Contents/Helpers/whisper (no dot in the name, or codesign
# takes the folder for a bundle; licences in Contents/Resources/Licenses), so users need no Homebrew.
# The copy comes from the Homebrew install on this Mac (`brew install
# whisper-cpp`) and is pinned in the app: a release only changes it when this
# version changes. Library paths are rewritten to point inside the bundle.
WHISPER_CPP_VERSION="1.9.6"
HELPERS="$CONTENTS/Helpers/whisper"
LICENSES="$CONTENTS/Resources/Licenses"
WHISPER_PREFIX="$(brew --prefix whisper-cpp 2>/dev/null || true)"
GGML_PREFIX="$(brew --prefix ggml 2>/dev/null || true)"
OMP_PREFIX="$(brew --prefix libomp 2>/dev/null || true)"
if [ -x "$WHISPER_PREFIX/bin/parakeet-cli" ] && [ -d "$GGML_PREFIX/libexec" ]; then
  FOUND_VERSION="$(basename "$(readlink -f "$WHISPER_PREFIX/lib/libwhisper.dylib")" | sed 's/libwhisper\.\(.*\)\.dylib/\1/')"
  echo "==> [4b] Bundling whisper.cpp $FOUND_VERSION ..."
  if [ "$FOUND_VERSION" != "$WHISPER_CPP_VERSION" ]; then
    echo "    Note: expected $WHISPER_CPP_VERSION. Test Parakeet and Whisper, then update WHISPER_CPP_VERSION."
  fi
  rm -rf "$HELPERS" "$LICENSES"
  mkdir -p "$HELPERS" "$LICENSES"
  cp "$WHISPER_PREFIX/bin/whisper-cli" "$WHISPER_PREFIX/bin/parakeet-cli" "$HELPERS/"
  cp "$WHISPER_PREFIX/lib/libwhisper.1.dylib" "$WHISPER_PREFIX/lib/libparakeet.1.dylib" "$HELPERS/"
  cp "$GGML_PREFIX/lib/libggml.1.dylib" "$GGML_PREFIX/lib/libggml-base.1.dylib" "$HELPERS/"
  # ggml loads its CPU and Metal backends from the tool's own folder.
  cp "$GGML_PREFIX"/libexec/libggml-*.so "$HELPERS/"
  cp "$OMP_PREFIX/lib/libomp.dylib" "$HELPERS/"
  cp "$WHISPER_PREFIX/LICENSE" "$LICENSES/whisper.cpp.txt"
  cp "$GGML_PREFIX/LICENSE" "$LICENSES/ggml.txt"
  cp "$OMP_PREFIX/LICENSE.TXT" "$LICENSES/libomp.txt"
  chmod u+w "$HELPERS"/*
  # ggml looks for its backends in Homebrew's folder first (a path built into
  # libggml), then next to the tool. Blank out that path (same length) so the
  # bundled backends are always used, even with another ggml in Homebrew.
  perl -pi -e 's{(/opt/homebrew/Cellar/ggml/[0-9.]+/libexec)}{"/dev/null/" . ("x" x (length($1) - 10))}ge' "$HELPERS/libggml.1.dylib"
  for file in "$HELPERS"/*-cli "$HELPERS"/*.dylib "$HELPERS"/*.so; do
    name="$(basename "$file")"
    case "$name" in *.dylib) install_name_tool -id "@rpath/$name" "$file" 2>/dev/null ;; esac
    # Every non-system library becomes @rpath/<name>, found next to the file.
    otool -L "$file" | tail -n +2 | awk '{print $1}' | grep -v '^/usr/lib\|^/System' | while read -r dep; do
      install_name_tool -change "$dep" "@rpath/$(basename "$dep")" "$file" 2>/dev/null
    done
    otool -l "$file" | awk '/LC_RPATH/{getline; getline; print $2}' | while read -r rpath; do
      install_name_tool -delete_rpath "$rpath" "$file" 2>/dev/null
    done
    install_name_tool -add_rpath "@loader_path" "$file" 2>/dev/null
  done
else
  echo "==> [4b] whisper.cpp not found (brew install whisper-cpp): Parakeet and Whisper will use the system's copy, if any."
fi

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
# Nested code first: loose tools and libraries are not signed by --deep.
if [ -d "$HELPERS" ]; then
  for file in "$HELPERS"/*-cli "$HELPERS"/*.dylib "$HELPERS"/*.so; do
    codesign --force --sign "${SIGN_IDENTITY:--}" "$file"
  done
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