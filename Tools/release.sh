#!/bin/zsh
# ============================================================
#  Builds the release that is shared publicly and publishes it on GitHub:
#
#    zsh Tools/release.sh
#
#    build/Fonem.zip (+ .sha256)  → the GitHub release v<VERSION> in thirmoen-coder/fonem
#    build/Fonem.dmg (+ .sha256)  → the same app as a disk image, kept beside it on this Mac
#    NOTICE.md                   → nettside/public/licenses.txt
#
#  The install line on fonem.app (nettside/public/install.sh) always fetches
#  the latest release. If the same version number already exists, its files are
#  replaced. If there is a "Developer ID Application" certificate, it is used.
#  Otherwise the release is signed ad hoc, never with a personal "Apple Development" certificate.
# ============================================================
set -euo pipefail
cd "${0:A:h}/.."

REPO="thirmoen-coder/fonem"
VERSION="$(sed -n 's/^VERSION="\(.*\)"$/\1/p' build.sh)"

if [[ -z "${FONEM_SIGNER:-}" ]]; then
  if security find-identity -v -p codesigning 2>/dev/null | grep -q "Developer ID Application"; then
    unset FONEM_SIGNER
  else
    export FONEM_SIGNER="-"
  fi
fi

# The app and the DMG come from one and the same build, so the zip on GitHub and the DMG hold the same app.
zsh build.sh
rm -f build/Fonem.zip build/Fonem.zip.sha256 build/Fonem.dmg.sha256
ditto -c -k --keepParent build/Fonem.app build/Fonem.zip
(cd build && shasum -a 256 Fonem.zip > Fonem.zip.sha256 && shasum -a 256 Fonem.dmg > Fonem.dmg.sha256)
cp NOTICE.md nettside/public/licenses.txt

if gh release view "v$VERSION" -R "$REPO" >/dev/null 2>&1; then
  gh release upload "v$VERSION" build/Fonem.zip build/Fonem.zip.sha256 -R "$REPO" --clobber
else
  gh release create "v$VERSION" build/Fonem.zip build/Fonem.zip.sha256 -R "$REPO" --target main \
    --title "Fonem $VERSION" \
    --notes "Install with one line in Terminal: \`curl -fsSL https://fonem.app/install.sh | zsh\`. Needs a Mac with Apple Silicon and macOS 26 or later."
fi
echo "✓ Fonem $VERSION is published ($(cut -c1-12 build/Fonem.zip.sha256)…)"
