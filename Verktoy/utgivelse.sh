#!/bin/zsh
# ============================================================
#  Lager utgaven som deles offentlig og legger den ut på GitHub:
#
#    zsh Verktoy/utgivelse.sh
#
#    bygg/Fonem.zip (+ .sha256)  → GitHub-utgaven v<VERSJON> i thirmoen-coder/fonem
#    NOTICE.md                   → nettside/public/licenses.txt
#
#  Installasjonslinja på fonem.app (nettside/public/install.sh) henter alltid
#  den nyeste utgaven. Finnes samme versjonsnummer fra før, byttes filene ut.
#  Finnes det et «Developer ID Application»-sertifikat, brukes det. Ellers
#  signeres utgaven ad hoc — aldri med et personlig «Apple Development»-sertifikat.
# ============================================================
set -euo pipefail
cd "${0:A:h}/.."

REPO="thirmoen-coder/fonem"
VERSJON="$(sed -n 's/^VERSJON="\(.*\)"$/\1/p' bygg.sh)"

if [[ -z "${FONEM_SIGNER:-}" ]]; then
  if security find-identity -v -p codesigning 2>/dev/null | grep -q "Developer ID Application"; then
    unset FONEM_SIGNER
  else
    export FONEM_SIGNER="-"
  fi
fi

zsh bygg.sh app
rm -f bygg/Fonem.zip bygg/Fonem.zip.sha256
ditto -c -k --keepParent bygg/Fonem.app bygg/Fonem.zip
(cd bygg && shasum -a 256 Fonem.zip > Fonem.zip.sha256)
cp NOTICE.md nettside/public/licenses.txt

if gh release view "v$VERSJON" -R "$REPO" >/dev/null 2>&1; then
  gh release upload "v$VERSJON" bygg/Fonem.zip bygg/Fonem.zip.sha256 -R "$REPO" --clobber
else
  gh release create "v$VERSJON" bygg/Fonem.zip bygg/Fonem.zip.sha256 -R "$REPO" --target main \
    --title "Fonem $VERSJON" \
    --notes "Install with one line in Terminal: \`curl -fsSL https://fonem.app/install.sh | zsh\`. Needs a Mac with Apple Silicon and macOS 26 or later."
fi
echo "✓ Fonem $VERSJON ligger ute ($(cut -c1-12 bygg/Fonem.zip.sha256)…)"
