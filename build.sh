#!/bin/zsh
# ============================================================
#  Builds the Mac app "Fonem" and the DMG file, without Xcode (swiftc).
#
#    zsh build.sh            the app + Fonem.dmg in build/
#    zsh build.sh app        just the app (faster, for testing)
#    zsh build.sh installer  the app, and puts it in /Applications
#
#  The app is self-contained: the speech engine (whisper.framework), the
#  model that finds speech in the audio and the background images are in
#  the bundle. The interface is SwiftUI and is compiled with the rest.
#  The speech model (1 GB) is downloaded once on first launch and is
#  kept in ~/Library/Application Support/Fonem/Modeller.
#
#  Signing (controlled with FONEM_SIGNER):
#    not set       a "Developer ID Application" or "Apple Development"
#                  certificate on this Mac when there is one, otherwise
#                  a local (ad hoc) signature. With a certificate, macOS
#                  remembers the permissions (microphone, accessibility)
#                  from build to build.
#    FONEM_SIGNER=-            always ad hoc.
#    FONEM_SIGNER="<name>"     exactly this certificate (or SHA-1 fingerprint).
#
#  Set FONEM_NOTAR to a notarytool keychain profile for Developer ID builds
#  in build/apple/. The app and, if built, DMG must both pass notarization.
#  Tools/release.sh notarize also prepares the downloadable ZIP.
# ============================================================
set -euo pipefail
cd "${0:A:h}"

NAME="Fonem"
BUNDLE_ID="app.fonem.Fonem"
VERSION="1.3.4"
BUILD_NUMBER="$(date +%Y%m%d%H%M)"
MIN_MACOS="15.0"
# Built with the tools from macOS 26 or later, which know Liquid Glass and the language model in macOS.
MIN_SDK="26.0"
OUT="build"
source Tools/apple-signing.sh
REQUESTED="${FONEM_SIGNER:-}"
if [[ -v FONEM_NOTAR ]]; then
  REQUESTED="$(fonem_developer_id)"
  fonem_check_profile
  OUT="$OUT/apple"
fi
APP="$OUT/$NAME.app"
TARGET="${1:-all}"

# What a fresh clone needs before it can build.
if ! command -v swiftc >/dev/null 2>&1; then
  echo "✗ swiftc was not found. Install the Xcode Command Line Tools: xcode-select --install" >&2
  exit 1
fi
if [[ "$(uname -m)" != "arm64" ]]; then
  echo "✗ Fonem needs a Mac with Apple Silicon (M1 or later)." >&2
  exit 1
fi
MACOS_VERSION="$(sw_vers -productVersion)"
if (( ${MACOS_VERSION%%.*} < ${MIN_MACOS%%.*} )); then
  echo "✗ Fonem needs macOS ${MIN_MACOS%%.*} or later. This Mac runs macOS $MACOS_VERSION." >&2
  exit 1
fi
SDK_VERSION="$(xcrun --show-sdk-version 2>/dev/null || echo 0)"
# The selected tools may be an old Xcode or old Command Line Tools while a newer
# set is installed next to them. Use the first one that has a new enough SDK.
if (( ${SDK_VERSION%%.*} < ${MIN_SDK%%.*} )); then
  for CANDIDATE in /Library/Developer/CommandLineTools /Applications/Xcode*.app/Contents/Developer(N); do
    V="$(DEVELOPER_DIR="$CANDIDATE" xcrun --show-sdk-version 2>/dev/null || echo 0)"
    if (( ${V%%.*} >= ${MIN_SDK%%.*} )); then
      export DEVELOPER_DIR="$CANDIDATE"
      echo "▸ Using the build tools in $CANDIDATE (macOS SDK $V)"
      SDK_VERSION="$V"
      break
    fi
  done
fi
if (( ${SDK_VERSION%%.*} < ${MIN_SDK%%.*} )); then
  echo "✗ Your Command Line Tools are too old (macOS SDK $SDK_VERSION, Fonem needs ${MIN_SDK%%.*} or later)." >&2
  echo "  Update them in System Settings → General → Software Update, or reinstall them:" >&2
  echo "    sudo rm -rf /Library/Developer/CommandLineTools" >&2
  echo "    xcode-select --install" >&2
  echo "  If you use Xcode, update it in the App Store instead." >&2
  echo "  Then run this command again." >&2
  exit 1
fi
if [[ ! -f Frameworks/whisper.framework/Versions/A/whisper ]]; then
  echo "✗ Frameworks/whisper.framework is missing. See NOTICE.md for where it comes from." >&2
  exit 1
fi

mkdir -p "$OUT/obj"

echo "▸ Icon"
nice -n 15 swiftc -swift-version 5 -O -target "arm64-apple-macos$MIN_MACOS" Tools/icon.swift -o "$OUT/obj/icon"
rm -rf "$OUT/$NAME.iconset"
"$OUT/obj/icon" "$OUT/$NAME.iconset" >/dev/null
iconutil -c icns "$OUT/$NAME.iconset" -o "$OUT/obj/$NAME.icns"

echo "▸ $NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"

# The bridge that catches Objective-C exceptions from the audio engine (see Sources/ObjCCatch.h).
nice -n 15 clang -fobjc-arc -O2 -target "arm64-apple-macos$MIN_MACOS" -c Sources/ObjCCatch.m -o "$OUT/obj/ObjCCatch.o"
nice -n 15 swiftc -swift-version 5 -O -wmo -target "arm64-apple-macos$MIN_MACOS" \
  -F Frameworks -framework whisper \
  -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
  -import-objc-header Sources/ObjCCatch.h "$OUT/obj/ObjCCatch.o" \
  Sources/*.swift -o "$APP/Contents/MacOS/$NAME"

# The speech engine: only the Apple Silicon slice is included.
ditto Frameworks/whisper.framework "$APP/Contents/Frameworks/whisper.framework"
ENGINE="$APP/Contents/Frameworks/whisper.framework/Versions/A/whisper"
lipo -thin arm64 "$ENGINE" -output "$ENGINE.arm64" && mv "$ENGINE.arm64" "$ENGINE"
rm -rf "$APP/Contents/Frameworks/whisper.framework/Versions/A/Headers" "$APP/Contents/Frameworks/whisper.framework/Headers" \
  "$APP/Contents/Frameworks/whisper.framework/Versions/A/Modules" "$APP/Contents/Frameworks/whisper.framework/Modules"

# The English text: Localization/en/*.strings is checked against the code and merged into one table.
python3 Tools/l10n-lint.py --build "$APP/Contents/Resources/en.strings"
plutil -lint -s "$APP/Contents/Resources/en.strings"

cp Resources/ggml-silero-v6.2.0.bin Resources/Ink.metal "$APP/Contents/Resources/"
# The licenses of what the app builds on are included in the bundle.
cp NOTICE.md "$APP/Contents/Resources/Licenses.txt"
cp Resources/bak-*.jpg "$APP/Contents/Resources/"
cp "$OUT/obj/$NAME.icns" "$APP/Contents/Resources/$NAME.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleDisplayName</key><string>$NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>$NAME</string>
  <key>CFBundleIconFile</key><string>$NAME</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>nb</string></array>
  <key>LSMinimumSystemVersion</key><string>$MIN_MACOS</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSSupportsAutomaticTermination</key><false/>
  <key>NSSupportsSuddenTermination</key><false/>
  <key>NSMicrophoneUsageDescription</key><string>Fonem records what you say while you hold the shortcut and turns it into text here on your Mac. The audio is never sent anywhere.</string>
  <key>NSAudioCaptureUsageDescription</key><string>When you take meeting notes, Fonem listens to the sound from your Mac to write down what the others in the call say. The audio is not saved and never sent anywhere.</string>
  <key>NSHumanReadableCopyright</key><string>Free. Dictation that stays on your Mac.</string>
</dict>
</plist>
EOF

# The texts macOS itself shows (the prompts for microphone and system audio), in English and Norwegian.
mkdir -p "$APP/Contents/Resources/en.lproj" "$APP/Contents/Resources/nb.lproj"
cat > "$APP/Contents/Resources/en.lproj/InfoPlist.strings" <<EOF
"CFBundleDisplayName" = "$NAME";
"NSMicrophoneUsageDescription" = "Fonem records what you say while you hold the shortcut and turns it into text here on your Mac. The audio is never sent anywhere.";
"NSAudioCaptureUsageDescription" = "When you take meeting notes, Fonem listens to the sound from your Mac to write down what the others in the call say. The audio is not saved and never sent anywhere.";
"NSHumanReadableCopyright" = "Free. Dictation that stays on your Mac.";
EOF
cat > "$APP/Contents/Resources/nb.lproj/InfoPlist.strings" <<EOF
"CFBundleDisplayName" = "$NAME";
"NSMicrophoneUsageDescription" = "Fonem tar opp det du sier mens du holder hurtigtasten, og gjør det om til tekst her på Macen. Lyden sendes ikke noe sted.";
"NSAudioCaptureUsageDescription" = "Når du tar møtenotat, lytter Fonem til lyden fra Macen for å skrive ned hva de andre i samtalen sier. Lyden lagres ikke og sendes ikke noe sted.";
"NSHumanReadableCopyright" = "Gratis. Diktering som skjer på Macen.";
EOF
plutil -lint -s "$APP/Contents/Resources/en.lproj/InfoPlist.strings" "$APP/Contents/Resources/nb.lproj/InfoPlist.strings"

# Sign from the inside out: the framework first, then the app.
# Developer ID is preferred (can be notarized), then Apple Development, otherwise ad hoc.
if [[ "$REQUESTED" == "-" ]]; then
  SIGNER_ID=""
elif [[ -n "$REQUESTED" ]]; then
  SIGNER_ID="$REQUESTED"
else
  IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
  SIGNER_ID="$(print -r -- "$IDENTITIES" | awk -F'"' '/Developer ID Application/ {print $2; exit}')"
  [[ -z "$SIGNER_ID" ]] && SIGNER_ID="$(print -r -- "$IDENTITIES" | awk -F'"' '/Apple Development/ {print $2; exit}')"
fi
# With Developer ID: hardened runtime and a timestamp, which notarization requires.
DEVELOPER_ID=0
if [[ -v FONEM_NOTAR || "$SIGNER_ID" == Developer\ ID\ Application* ]]; then
  DEVELOPER_ID=1
elif [[ "$SIGNER_ID" =~ '^[[:xdigit:]]{40}$' ]] && fonem_developer_id >/dev/null 2>&1; then
  DEVELOPER_ID=1
fi
EXTRA=(--timestamp=none)
APP_EXTRA=()
if (( DEVELOPER_ID )); then
  EXTRA=(--timestamp --options runtime)
  APP_EXTRA=(--entitlements Tools/Fonem.entitlements)
fi
sign() {
  if [[ -n "$SIGNER_ID" ]]; then
    if codesign --force "${EXTRA[@]}" --sign "$SIGNER_ID" "$@"; then return 0; fi
    if [[ -n "$REQUESTED" ]]; then
      echo "✗ Could not sign with \"$SIGNER_ID\" (FONEM_SIGNER)." >&2
      exit 1
    fi
  fi
  SIGNER_ID=""
  codesign --force --sign - "${@[-1]}"
}
sign "$APP/Contents/Frameworks/whisper.framework/Versions/A"
sign "${APP_EXTRA[@]}" "$APP"
codesign --verify --strict --deep "$APP"
if [[ -v FONEM_NOTAR ]]; then
  fonem_verify_developer_id "$APP/Contents/Frameworks/whisper.framework/Versions/A" "$SIGNER_ID"
  fonem_verify_developer_id "$APP" "$SIGNER_ID"
  fonem_notarize "$APP"
fi
if [[ -n "$SIGNER_ID" ]]; then echo "  signed with certificate (${SIGNER_ID%% \(*})"; else echo "  signed locally (ad hoc)"; fi
echo "  $(du -sh "$APP" | cut -f1)"

if [[ "$TARGET" == "app" ]]; then
  echo "✓ $APP"
  exit 0
fi

if [[ "$TARGET" == "installer" ]]; then
  echo "▸ Putting the app in /Applications"
  osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
  sleep 1
  pkill -x "$NAME" 2>/dev/null || true
  rm -rf "/Applications/$NAME.app"
  ditto "$APP" "/Applications/$NAME.app"
  echo "✓ /Applications/$NAME.app"
  exit 0
fi

echo "▸ $NAME.dmg"
DMG="$OUT/$NAME.dmg"
rm -rf "$OUT/dmg" "$DMG"
mkdir -p "$OUT/dmg/.background"
ditto "$APP" "$OUT/dmg/$NAME.app"
ln -s /Applications "$OUT/dmg/Applications"
nice -n 15 swiftc -swift-version 5 -O -target "arm64-apple-macos$MIN_MACOS" Tools/dmg-background.swift -o "$OUT/obj/dmg-background"
"$OUT/obj/dmg-background" "$OUT/obj/bak1.png" 1
"$OUT/obj/dmg-background" "$OUT/obj/bak2.png" 2
tiffutil -cathidpicheck "$OUT/obj/bak1.png" "$OUT/obj/bak2.png" -out "$OUT/dmg/.background/bakgrunn.tiff" >/dev/null 2>&1

# First a writable image, so Finder can lay out the window.
RW="$OUT/obj/rw.dmg"
rm -f "$RW"
[[ ! -e "/Volumes/$NAME" ]] || { echo "✗ Eject /Volumes/$NAME before creating the disk image." >&2; exit 1; }
hdiutil create -quiet -volname "$NAME" -srcfolder "$OUT/dmg" -fs HFS+ -format UDRW -ov "$RW"
rm -rf "$OUT/dmg"
hdiutil attach "$RW" -quiet -noautoopen
# The window: icon view, 660 × 400, the app on the left and Applications on the right.
# If the script is not allowed to control Finder, the DMG file is still correct, just without the layout.
osascript <<EOF2 >/dev/null 2>&1 || echo "  (Finder could not be controlled; the window gets the default layout)"
with timeout of 30 seconds
  tell application "Finder"
    tell disk "$NAME"
      open
      set current view of container window to icon view
      set toolbar visible of container window to false
      set statusbar visible of container window to false
      set bounds of container window to {240, 180, 900, 608}
      set viewOptions to icon view options of container window
      set arrangement of viewOptions to not arranged
      set icon size of viewOptions to 112
      set text size of viewOptions to 13
      set background picture of viewOptions to file ".background:bakgrunn.tiff"
      set position of item "$NAME.app" of container window to {180, 190}
      set position of item "Applications" of container window to {480, 190}
      update without registering applications
      delay 1.5
      close
    end tell
  end tell
end timeout
EOF2
# The volume icon is added last: Finder removes it if it is there while the window is being set up.
cp "$OUT/obj/$NAME.icns" "/Volumes/$NAME/.VolumeIcon.icns"
[[ -x /usr/bin/SetFile ]] && SetFile -a C "/Volumes/$NAME" || true
sync
hdiutil detach "/Volumes/$NAME" -quiet || { sleep 2; hdiutil detach "/Volumes/$NAME" -force -quiet; }
hdiutil convert "$RW" -quiet -format UDZO -imagekey zlib-level=9 -ov -o "$DMG"
rm -f "$RW"
if [[ -n "$SIGNER_ID" ]]; then
  if (( DEVELOPER_ID )); then
    codesign --force --timestamp --sign "$SIGNER_ID" "$DMG"
  else
    codesign --force --timestamp=none --sign "$SIGNER_ID" "$DMG" 2>/dev/null || true
  fi
fi
hdiutil verify -quiet "$DMG"

if [[ -v FONEM_NOTAR ]]; then
  fonem_verify_developer_id "$DMG" "$SIGNER_ID"
  fonem_notarize "$DMG"
  hdiutil verify -quiet "$DMG"
fi
shasum -a 256 "$DMG" | awk '{print "  sha256 " $1}'
echo "✓ $DMG  ($(du -sh "$DMG" | cut -f1))"
