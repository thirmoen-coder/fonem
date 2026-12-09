#!/bin/zsh
# Bygger bare testprogrammet (motoren uten vinduer), til raske kjøringer fra kommandolinja.
set -euo pipefail
cd "${0:A:h}"
mkdir -p bygg/obj
swiftc -swift-version 5 -O -target arm64-apple-macos26.0 -F Rammeverk -framework whisper \
  -Xlinker -rpath -Xlinker "$PWD/Rammeverk" Kilde/*.swift -o bygg/obj/fonem-test 2>&1 | grep -E "error" -A6 || true
