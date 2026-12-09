#!/bin/zsh
# ============================================================
#  Bygger Mac-appen «Fonem» og DMG-fila — uten Xcode (swiftc).
#
#    zsh bygg.sh            appen + Fonem.dmg i bygg/
#    zsh bygg.sh app        bare appen (raskere, til testing)
#    zsh bygg.sh installer  appen, og legger den i /Applications
#
#  Appen er selvstendig: talemotoren (whisper.framework), modellen
#  som finner tale i lyden og bakgrunnsbildene ligger i bunten.
#  Grensesnittet er SwiftUI og kompileres sammen med resten.
#  Talemodellen (1 GB) lastes ned én gang ved første oppstart og
#  ligger i ~/Library/Application Support/Fonem/Modeller.
#
#  Signering (styres med FONEM_SIGNER):
#    ikke satt     et «Developer ID Application»- eller «Apple
#                  Development»-sertifikat på denne Macen når det
#                  finnes, ellers lokal (ad hoc) signatur. Med et
#                  sertifikat husker macOS tillatelsene (mikrofon,
#                  tilgjengelighet) fra bygg til bygg.
#    FONEM_SIGNER=-            alltid ad hoc. Slik bygges utgaven som
#                              legges ut til nedlasting når det ikke
#                              finnes et Developer ID-sertifikat.
#    FONEM_SIGNER="<navn>"     akkurat dette sertifikatet.
#
#  Notarisering: er appen signert med «Developer ID Application» og
#  FONEM_NOTAR er navnet på en nøkkelringprofil laget med
#  «xcrun notarytool store-credentials», sendes DMG-fila til Apple
#  og stiftes. Uten det er fila ikke notarisert: på en annen Mac må
#  den godkjennes første gang (Personvern og sikkerhet → Åpne likevel).
# ============================================================
set -euo pipefail
cd "${0:A:h}"

NAVN="Fonem"
BUNT="app.fonem.Fonem"
VERSJON="1.0.3"
BYGGNR="$(date +%Y%m%d%H%M)"
MIN_MACOS="26.0"
UT="bygg"
APP="$UT/$NAVN.app"
HVA="${1:-alt}"

# What a fresh clone needs before it can build.
if ! command -v swiftc >/dev/null 2>&1; then
  echo "✗ swiftc was not found. Install the Xcode Command Line Tools: xcode-select --install" >&2
  exit 1
fi
if [[ "$(uname -m)" != "arm64" ]]; then
  echo "✗ Fonem needs a Mac with Apple Silicon (M1 or later)." >&2
  exit 1
fi
MACOS_NAA="$(sw_vers -productVersion)"
if (( ${MACOS_NAA%%.*} < ${MIN_MACOS%%.*} )); then
  echo "✗ Fonem needs macOS ${MIN_MACOS%%.*} or later. This Mac runs macOS $MACOS_NAA." >&2
  exit 1
fi
SDK_NAA="$(xcrun --show-sdk-version 2>/dev/null || echo 0)"
# The selected tools may be an old Xcode or old Command Line Tools while a newer
# set is installed next to them. Use the first one that has a new enough SDK.
if (( ${SDK_NAA%%.*} < ${MIN_MACOS%%.*} )); then
  for KANDIDAT in /Library/Developer/CommandLineTools /Applications/Xcode*.app/Contents/Developer(N); do
    V="$(DEVELOPER_DIR="$KANDIDAT" xcrun --show-sdk-version 2>/dev/null || echo 0)"
    if (( ${V%%.*} >= ${MIN_MACOS%%.*} )); then
      export DEVELOPER_DIR="$KANDIDAT"
      echo "▸ Using the build tools in $KANDIDAT (macOS SDK $V)"
      SDK_NAA="$V"
      break
    fi
  done
fi
if (( ${SDK_NAA%%.*} < ${MIN_MACOS%%.*} )); then
  echo "✗ Your Command Line Tools are too old (macOS SDK $SDK_NAA, Fonem needs ${MIN_MACOS%%.*} or later)." >&2
  echo "  Update them in System Settings → General → Software Update, or reinstall them:" >&2
  echo "    sudo rm -rf /Library/Developer/CommandLineTools" >&2
  echo "    xcode-select --install" >&2
  echo "  If you use Xcode, update it in the App Store instead." >&2
  echo "  Then run this command again." >&2
  exit 1
fi
if [[ ! -f Rammeverk/whisper.framework/Versions/A/whisper ]]; then
  echo "✗ Rammeverk/whisper.framework is missing. See NOTICE.md for where it comes from." >&2
  exit 1
fi

mkdir -p "$UT/obj"

echo "▸ Ikon"
nice -n 15 swiftc -swift-version 5 -O -target "arm64-apple-macos$MIN_MACOS" Verktoy/ikon.swift -o "$UT/obj/ikon"
rm -rf "$UT/$NAVN.iconset"
"$UT/obj/ikon" "$UT/$NAVN.iconset" >/dev/null
iconutil -c icns "$UT/$NAVN.iconset" -o "$UT/obj/$NAVN.icns"

echo "▸ $NAVN.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"

# Broen som fanger Objective-C-unntak fra lydmotoren (se Kilde/Unntak.h).
nice -n 15 clang -fobjc-arc -O2 -target "arm64-apple-macos$MIN_MACOS" -c Kilde/Unntak.m -o "$UT/obj/Unntak.o"
nice -n 15 swiftc -swift-version 5 -O -wmo -target "arm64-apple-macos$MIN_MACOS" \
  -F Rammeverk -framework whisper \
  -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
  -import-objc-header Kilde/Unntak.h "$UT/obj/Unntak.o" \
  Kilde/*.swift -o "$APP/Contents/MacOS/$NAVN"

# Talemotoren: bare Apple Silicon-delen følger med.
ditto Rammeverk/whisper.framework "$APP/Contents/Frameworks/whisper.framework"
MOTOR="$APP/Contents/Frameworks/whisper.framework/Versions/A/whisper"
lipo -thin arm64 "$MOTOR" -output "$MOTOR.arm64" && mv "$MOTOR.arm64" "$MOTOR"
rm -rf "$APP/Contents/Frameworks/whisper.framework/Versions/A/Headers" "$APP/Contents/Frameworks/whisper.framework/Headers" \
  "$APP/Contents/Frameworks/whisper.framework/Versions/A/Modules" "$APP/Contents/Frameworks/whisper.framework/Modules"

# Den engelske teksten: Sprak/en/*.strings sjekkes mot koden og samles i én tabell.
python3 Verktoy/sprak-lint.py --bygg "$APP/Contents/Resources/en.strings"
plutil -lint -s "$APP/Contents/Resources/en.strings"

cp Ressurser/ggml-silero-v6.2.0.bin "$APP/Contents/Resources/"
# Lisensene til det appen bygger på følger med i bunten.
cp NOTICE.md "$APP/Contents/Resources/Licenses.txt"
cp Ressurser/bak-*.jpg "$APP/Contents/Resources/"
cp "$UT/obj/$NAVN.icns" "$APP/Contents/Resources/$NAVN.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$NAVN</string>
  <key>CFBundleDisplayName</key><string>$NAVN</string>
  <key>CFBundleIdentifier</key><string>$BUNT</string>
  <key>CFBundleExecutable</key><string>$NAVN</string>
  <key>CFBundleIconFile</key><string>$NAVN</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSJON</string>
  <key>CFBundleVersion</key><string>$BYGGNR</string>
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

# Tekstene macOS selv viser (spørsmålene om mikrofon og systemlyd), på engelsk og norsk.
mkdir -p "$APP/Contents/Resources/en.lproj" "$APP/Contents/Resources/nb.lproj"
cat > "$APP/Contents/Resources/en.lproj/InfoPlist.strings" <<EOF
"CFBundleDisplayName" = "$NAVN";
"NSMicrophoneUsageDescription" = "Fonem records what you say while you hold the shortcut and turns it into text here on your Mac. The audio is never sent anywhere.";
"NSAudioCaptureUsageDescription" = "When you take meeting notes, Fonem listens to the sound from your Mac to write down what the others in the call say. The audio is not saved and never sent anywhere.";
"NSHumanReadableCopyright" = "Free. Dictation that stays on your Mac.";
EOF
cat > "$APP/Contents/Resources/nb.lproj/InfoPlist.strings" <<EOF
"CFBundleDisplayName" = "$NAVN";
"NSMicrophoneUsageDescription" = "Fonem tar opp det du sier mens du holder hurtigtasten, og gjør det om til tekst her på Macen. Lyden sendes ikke noe sted.";
"NSAudioCaptureUsageDescription" = "Når du tar møtenotat, lytter Fonem til lyden fra Macen for å skrive ned hva de andre i samtalen sier. Lyden lagres ikke og sendes ikke noe sted.";
"NSHumanReadableCopyright" = "Gratis. Diktering som skjer på Macen.";
EOF
plutil -lint -s "$APP/Contents/Resources/en.lproj/InfoPlist.strings" "$APP/Contents/Resources/nb.lproj/InfoPlist.strings"

# Signer innenfra og ut: rammeverket først, så appen.
# Developer ID foretrekkes (kan notariseres), så Apple Development, ellers ad hoc.
ONSKET="${FONEM_SIGNER:-}"
if [[ "$ONSKET" == "-" ]]; then
  HVEM=""
elif [[ -n "$ONSKET" ]]; then
  HVEM="$ONSKET"
else
  IDENTER="$(security find-identity -v -p codesigning 2>/dev/null || true)"
  HVEM="$(print -r -- "$IDENTER" | awk -F'"' '/Developer ID Application/ {print $2; exit}')"
  [[ -z "$HVEM" ]] && HVEM="$(print -r -- "$IDENTER" | awk -F'"' '/Apple Development/ {print $2; exit}')"
fi
# Med Developer ID: herdet kjøretid og tidsstempel, som notarisering krever.
EKSTRA=(--timestamp=none)
[[ "$HVEM" == Developer\ ID\ Application* ]] && EKSTRA=(--timestamp --options runtime --entitlements Verktoy/Fonem.entitlements)
signer() {
  if [[ -n "$HVEM" ]]; then
    if codesign --force "${EKSTRA[@]}" --sign "$HVEM" "$@" 2>/dev/null; then return 0; fi
    if [[ -n "$ONSKET" ]]; then
      echo "✗ Fikk ikke signert med «$HVEM» (FONEM_SIGNER)." >&2
      exit 1
    fi
  fi
  HVEM=""
  codesign --force --sign - "$@"
}
signer "$APP/Contents/Frameworks/whisper.framework/Versions/A"
signer "$APP"
codesign --verify --strict --deep "$APP"
if [[ -n "$HVEM" ]]; then echo "  signert med sertifikat (${HVEM%% \(*})"; else echo "  signert lokalt (ad hoc)"; fi
echo "  $(du -sh "$APP" | cut -f1)"

if [[ "$HVA" == "app" ]]; then
  echo "✓ $APP"
  exit 0
fi

if [[ "$HVA" == "installer" ]]; then
  echo "▸ Legger appen i /Applications"
  osascript -e "tell application id \"$BUNT\" to quit" >/dev/null 2>&1 || true
  sleep 1
  pkill -x "$NAVN" 2>/dev/null || true
  rm -rf "/Applications/$NAVN.app"
  ditto "$APP" "/Applications/$NAVN.app"
  echo "✓ /Applications/$NAVN.app"
  exit 0
fi

echo "▸ $NAVN.dmg"
DMG="$UT/$NAVN.dmg"
rm -rf "$UT/dmg" "$DMG"
mkdir -p "$UT/dmg/.background"
ditto "$APP" "$UT/dmg/$NAVN.app"
ln -s /Applications "$UT/dmg/Applications"
nice -n 15 swiftc -swift-version 5 -O -target "arm64-apple-macos$MIN_MACOS" Verktoy/dmg-bakgrunn.swift -o "$UT/obj/dmg-bakgrunn"
"$UT/obj/dmg-bakgrunn" "$UT/obj/bak1.png" 1
"$UT/obj/dmg-bakgrunn" "$UT/obj/bak2.png" 2
tiffutil -cathidpicheck "$UT/obj/bak1.png" "$UT/obj/bak2.png" -out "$UT/dmg/.background/bakgrunn.tiff" >/dev/null 2>&1

# Først en skrivbar utgave, så Finder kan legge vinduet til rette.
RW="$UT/obj/rw.dmg"
rm -f "$RW"
hdiutil detach "/Volumes/$NAVN" -quiet 2>/dev/null || true
hdiutil create -quiet -volname "$NAVN" -srcfolder "$UT/dmg" -fs HFS+ -format UDRW -ov "$RW"
rm -rf "$UT/dmg"
hdiutil attach "$RW" -quiet -noautoopen
# Vinduet: ikonvisning, 660 × 400, appen til venstre og Applications til høyre.
# Får ikke skriptet styre Finder, blir DMG-fila likevel riktig — bare uten oppsettet.
osascript <<EOF2 >/dev/null 2>&1 || echo "  (Finder kunne ikke styres — vinduet får standardoppsett)"
with timeout of 30 seconds
  tell application "Finder"
    tell disk "$NAVN"
      open
      set current view of container window to icon view
      set toolbar visible of container window to false
      set statusbar visible of container window to false
      set bounds of container window to {240, 180, 900, 608}
      set valg to icon view options of container window
      set arrangement of valg to not arranged
      set icon size of valg to 112
      set text size of valg to 13
      set background picture of valg to file ".background:bakgrunn.tiff"
      set position of item "$NAVN.app" of container window to {180, 190}
      set position of item "Applications" of container window to {480, 190}
      update without registering applications
      delay 1.5
      close
    end tell
  end tell
end timeout
EOF2
# Volumikonet legges på til slutt: Finder fjerner det hvis det står der mens vinduet settes opp.
cp "$UT/obj/$NAVN.icns" "/Volumes/$NAVN/.VolumeIcon.icns"
[[ -x /usr/bin/SetFile ]] && SetFile -a C "/Volumes/$NAVN" || true
sync
hdiutil detach "/Volumes/$NAVN" -quiet || { sleep 2; hdiutil detach "/Volumes/$NAVN" -force -quiet; }
hdiutil convert "$RW" -quiet -format UDZO -imagekey zlib-level=9 -ov -o "$DMG"
rm -f "$RW"
if [[ -n "$HVEM" ]]; then
  if [[ "$HVEM" == Developer\ ID\ Application* ]]; then
    codesign --force --timestamp --sign "$HVEM" "$DMG"
  else
    codesign --force --timestamp=none --sign "$HVEM" "$DMG" 2>/dev/null || true
  fi
fi
hdiutil verify -quiet "$DMG"

# Notarisering hos Apple — bare med Developer ID og en lagret profil.
if [[ "$HVEM" == Developer\ ID\ Application* && -n "${FONEM_NOTAR:-}" ]]; then
  echo "▸ Notariserer hos Apple (kan ta noen minutter)"
  xcrun notarytool submit "$DMG" --keychain-profile "$FONEM_NOTAR" --wait
  xcrun stapler staple "$DMG"
  echo "  notarisert og stiftet"
fi
shasum -a 256 "$DMG" | awk '{print "  sha256 " $1}'
echo "✓ $DMG  ($(du -sh "$DMG" | cut -f1))"
