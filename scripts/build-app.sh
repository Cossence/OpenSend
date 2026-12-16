#!/bin/bash
# Builds OpenSend.app as one universal app for Intel and Apple Silicon Macs.
#
#   scripts/build-app.sh            # release build into build/OpenSend.app
#   SIGN_IDENTITY="Developer ID Application: …" scripts/build-app.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/OpenSend.app"
VERSION="${VERSION:-0.1.1}"
# macOS remembers folder permissions per signature. Ad hoc ("-") changes on
# every build, so each rebuild is asked again; a fixed identity is remembered.
# scripts/make-local-signing-identity.sh creates one for this Mac.
if [[ -z "${SIGN_IDENTITY:-}" ]] && security find-certificate -c "OpenSend Local Signing" >/dev/null 2>&1; then
  SIGN_IDENTITY="OpenSend Local Signing"
fi
SIGN_IDENTITY="${SIGN_IDENTITY:--}"

cd "$ROOT"
echo "Building universal binary (arm64 + x86_64)…"
swift build -c release --arch arm64 --arch x86_64 --product OpenSend
BIN_DIR="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"
BIN="$BIN_DIR/OpenSend"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN" "$APP/Contents/MacOS/OpenSend"
# Sparkle installs updates; ditto keeps the framework's symlinks.
ditto "$BIN_DIR/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP/Contents/MacOS/OpenSend"

if [[ -f "$ROOT/Engine/build/kalam.dylib" ]]; then
  cp "$ROOT/Engine/build/kalam.dylib" "$APP/Contents/Frameworks/"
  echo "Included the phone engine."
else
  echo "Note: Engine/build/kalam.dylib not found; the app will offer the demo phone only."
fi

if [[ -f "$ROOT/Resources/AppIcon.icns" ]]; then
  cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/"
fi

cp "$ROOT/LICENSE" "$ROOT/THIRD_PARTY_NOTICES.md" "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>OpenSend</string>
  <key>CFBundleDisplayName</key><string>OpenSend</string>
  <key>CFBundleIdentifier</key><string>com.cossence.OpenSend</string>
  <key>CFBundleExecutable</key><string>OpenSend</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>SUFeedURL</key><string>https://github.com/Cossence/OpenSend/releases/latest/download/appcast.xml</string>
  <key>SUPublicEDKey</key><string>++Z7jQGIreRkjpK5tVWe0X6VmHT1YbZjH4lA8RlQ9IA=</string>
  <key>SUEnableAutomaticChecks</key><true/>
  <key>SUAutomaticallyUpdate</key><true/>
  <key>SUVerifyUpdateBeforeExtraction</key><true/>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSDesktopFolderUsageDescription</key><string>OpenSend shows your Desktop so you can copy files between it and your phone.</string>
  <key>NSDocumentsFolderUsageDescription</key><string>OpenSend shows your Documents folder so you can copy files between it and your phone.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>OpenSend shows your Downloads folder so you can copy files between it and your phone.</string>
  <key>NSRemovableVolumesUsageDescription</key><string>OpenSend can copy files between your phone and external drives.</string>
  <key>NSNetworkVolumesUsageDescription</key><string>OpenSend can copy files between your phone and network drives.</string>
  <key>NSHumanReadableCopyright</key><string>Copyright © 2026 Cossence. MIT licence.</string>
</dict>
</plist>
PLIST

# Sign the engine first, then the app. The hardened runtime (needed for
# notarization) only allows libraries signed by the same team, so it is turned
# on only for a real identity; an ad hoc build for this Mac goes without it.
if [[ -f "$APP/Contents/Frameworks/kalam.dylib" ]]; then
  codesign --force --sign "$SIGN_IDENTITY" "$APP/Contents/Frameworks/kalam.dylib"
fi
# Sparkle's helpers are signed one by one, inside out.
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
FLAGS=()
[[ "$SIGN_IDENTITY" != "-" ]] && FLAGS=(--options runtime --timestamp)
for part in Versions/B/XPCServices/Installer.xpc Versions/B/XPCServices/Downloader.xpc Versions/B/Autoupdate Versions/B/Updater.app; do
  codesign --force ${FLAGS[@]+"${FLAGS[@]}"} --preserve-metadata=entitlements --sign "$SIGN_IDENTITY" "$SPARKLE/$part"
done
codesign --force ${FLAGS[@]+"${FLAGS[@]}"} --sign "$SIGN_IDENTITY" "$SPARKLE"

if [[ "$SIGN_IDENTITY" == "-" ]]; then
  codesign --force --sign - "$APP"
else
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP"
fi

echo "Built $APP"
lipo -info "$APP/Contents/MacOS/OpenSend"
