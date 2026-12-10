#!/bin/zsh
# ============================================================
#  Builds the release that is shared publicly and publishes it on GitHub:
#
#    zsh Tools/release.sh           build and publish
#    zsh Tools/release.sh publish   publish what "build" made
#    zsh Tools/release.sh build     build without publishing
#
#    build/Fonem.zip (+ .sha256)  → the GitHub release v<VERSION> in thirmoen-coder/fonem
#    build/Fonem.dmg (+ .sha256)  → the same app as a disk image, kept beside it on this Mac
#    NOTICE.md                   → nettside/public/licenses.txt
#
#  The install line on fonem.app (nettside/public/install.sh) always fetches
#  the latest release. If the same version number already exists, its files are
#  replaced.
#
#  Every release is signed with the same self-made certificate, "Fonem". macOS knows an
#  app by its signature, so Accessibility and the microphone stay allowed when people
#  update. The certificate is not from Apple and does not notarize the app. The private
#  key is not in this repo, so only the maintainer can run this script to the end.
# ============================================================
set -euo pipefail
cd "${0:A:h}/.."

REPO="thirmoen-coder/fonem"
VERSION="$(sed -n 's/^VERSION="\(.*\)"$/\1/p' build.sh)"

# The fingerprint of the certificate. A release signed with anything else is stopped.
FONEM_KEY="2F9F9513EDD6BCAAED00FF42618ED71B3012F244"
[[ -f Tools/signing-key.sh ]] && source Tools/signing-key.sh
if [[ "${FONEM_SIGNER:-}" != "$FONEM_KEY" ]]; then
  echo "✗ The signing key for Fonem is not on this Mac. Use build.sh to build your own copy." >&2
  exit 1
fi

if [[ "${1:-}" != "publish" ]]; then
# The app and the DMG come from one and the same build, so the zip on GitHub and the DMG hold the same app.
zsh build.sh
fi
codesign -d -r- build/Fonem.app 2>&1 | grep -qi "designated => identifier \"app.fonem.Fonem\" and certificate leaf = H\"$FONEM_KEY\"" \
  || { echo "✗ build/Fonem.app is not signed with the Fonem certificate." >&2; exit 1; }
rm -f build/Fonem.zip build/Fonem.zip.sha256 build/Fonem.dmg.sha256
ditto -c -k --keepParent build/Fonem.app build/Fonem.zip
(cd build && shasum -a 256 Fonem.zip > Fonem.zip.sha256 && shasum -a 256 Fonem.dmg > Fonem.dmg.sha256)
cp NOTICE.md nettside/public/licenses.txt

if [[ "${1:-}" == "build" ]]; then
  echo "✓ Fonem $VERSION is built, not published"
  exit 0
fi

if gh release view "v$VERSION" -R "$REPO" >/dev/null 2>&1; then
  gh release upload "v$VERSION" build/Fonem.zip build/Fonem.zip.sha256 -R "$REPO" --clobber
else
  gh release create "v$VERSION" build/Fonem.zip build/Fonem.zip.sha256 -R "$REPO" --target main \
    --title "Fonem $VERSION" \
    --notes "Install with one line in Terminal: \`curl -fsSL https://fonem.app/install.sh | zsh\`. Needs a Mac with Apple Silicon and macOS 15 or later."
fi
echo "✓ Fonem $VERSION is published ($(cut -c1-12 build/Fonem.zip.sha256)…)"
