#!/bin/zsh
# ============================================================
#  Builds the release that is shared publicly and publishes it on GitHub:
#
#    zsh Tools/release.sh           build and publish
#    zsh Tools/release.sh publish   publish what "build" made
#    zsh Tools/release.sh build     build without publishing
#    zsh Tools/release.sh check     check Developer ID and the notarytool profile
#    zsh Tools/release.sh notarize  build with Apple in build/apple/, never publish
#    FONEM_NOTAR=Fonem zsh Tools/release.sh publish   publish the checked Apple build
#
#    build/Fonem.zip (+ .sha256)  → the GitHub release v<VERSION> in thirmoen-coder/fonem
#    build/Fonem.dmg (+ .sha256)  → the same app as a disk image, kept beside it on this Mac
#    NOTICE.md                   → nettside/public/licenses.txt
#
#  The install line on fonem.app (nettside/public/install.sh) always fetches
#  the latest release. Apple builds always require a new version number.
#
#  Without FONEM_NOTAR, existing releases use the maintainer's local "Fonem"
#  certificate. An Apple build must never fall back to that signing key.
# ============================================================
set -euo pipefail
cd "${0:A:h}/.."

REPO="thirmoen-coder/fonem"
VERSION="$(sed -n 's/^VERSION="\(.*\)"$/\1/p' build.sh)"

source Tools/apple-signing.sh
ACTION="${1:-all}"
case "$ACTION" in
  check|notarize) export FONEM_NOTAR="${FONEM_NOTAR-Fonem}" ;;
  build|publish|all) ;;
  *) echo "Usage: zsh Tools/release.sh [check|notarize|build|publish]" >&2; exit 2 ;;
esac

OUT=build
if [[ -v FONEM_NOTAR ]]; then
  OUT=build/apple
  if [[ "$ACTION" == check ]]; then
    errors=0
    fonem_developer_id >/dev/null || errors=1
    fonem_check_profile || errors=1
    (( errors == 0 )) || exit 1
    echo "✓ Developer ID Application and notarytool are ready"
    exit 0
  fi
  FONEM_SIGNER="$(fonem_developer_id)"
  export FONEM_SIGNER
else
  FONEM_KEY="2F9F9513EDD6BCAAED00FF42618ED71B3012F244"
  [[ -f Tools/signing-key.sh ]] && source Tools/signing-key.sh
  if [[ "${FONEM_SIGNER:-}" != "$FONEM_KEY" ]]; then
    echo "✗ The signing key for Fonem is not on this Mac. Use build.sh to build your own copy." >&2
    exit 1
  fi
fi

if [[ "$ACTION" != publish ]]; then
  zsh build.sh
fi
APP="$OUT/Fonem.app"
DMG="$OUT/Fonem.dmg"
ZIP="$OUT/Fonem.zip"
[[ "$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")" == "$VERSION" ]] ||
  { echo "✗ The built app does not match version $VERSION." >&2; exit 1; }
if [[ -v FONEM_NOTAR ]]; then
  fonem_verify_developer_id "$APP" "$FONEM_SIGNER"
  fonem_verify_developer_id "$DMG" "$FONEM_SIGNER"
else
  codesign --verify --strict --deep -R="identifier \"app.fonem.Fonem\" and certificate leaf = H\"$FONEM_KEY\"" "$APP"
fi

# Keep the exact Apple archive checked at build time when publishing later.
if [[ "$ACTION" == publish && -v FONEM_NOTAR ]]; then
  (cd "$OUT" && shasum -a 256 -c Fonem.zip.sha256 && shasum -a 256 -c Fonem.dmg.sha256)
  fonem_verify_ticket "$DMG"
  fonem_verify_archive "$ZIP" "$FONEM_SIGNER" "$VERSION"
else
  rm -f "$ZIP" "$ZIP.sha256" "$DMG.sha256"
  ditto -c -k --keepParent "$APP" "$ZIP"
  if [[ -v FONEM_NOTAR ]]; then fonem_verify_archive "$ZIP" "$FONEM_SIGNER" "$VERSION"; fi
  (cd "$OUT" && shasum -a 256 Fonem.zip > Fonem.zip.sha256 && shasum -a 256 Fonem.dmg > Fonem.dmg.sha256)
fi
if [[ -d nettside/public && "$ACTION" != notarize ]]; then cp NOTICE.md nettside/public/licenses.txt; fi

if [[ "$ACTION" == build || "$ACTION" == notarize ]]; then
  echo "✓ Fonem $VERSION is built in $OUT, not published"
  exit 0
fi

if gh release view "v$VERSION" -R "$REPO" >/dev/null 2>&1; then
  if [[ -v FONEM_NOTAR ]]; then
    echo "✗ v$VERSION already exists. Use a new version for the Apple update." >&2
    exit 1
  fi
  gh release upload "v$VERSION" "$ZIP" "$ZIP.sha256" -R "$REPO" --clobber
else
  gh release create "v$VERSION" "$ZIP" "$ZIP.sha256" -R "$REPO" --target main \
    --title "Fonem $VERSION" \
    --notes "Install with one line in Terminal: \`curl -fsSL https://fonem.app/install.sh | zsh\`. Needs a Mac with Apple Silicon and macOS 15 or later."
fi
echo "✓ Fonem $VERSION is published ($(cut -c1-12 "$ZIP.sha256")…)"
