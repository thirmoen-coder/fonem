#!/bin/zsh
# Builds only the test program (the engine without windows), for quick runs from the command line.
set -euo pipefail
cd "${0:A:h}"
mkdir -p build/obj
clang -fobjc-arc -O2 -target arm64-apple-macos15.0 -c Sources/ObjCCatch.m -o build/obj/ObjCCatch.o
test_dir=$(mktemp -d "$PWD/build/obj/fonem-test.XXXXXXXX")
trap 'rm -rf "$test_dir"' EXIT
swiftc -swift-version 5 -O -target arm64-apple-macos15.0 -F Frameworks -framework whisper \
  -Xlinker -rpath -Xlinker "$PWD/Frameworks" -import-objc-header Sources/ObjCCatch.h build/obj/ObjCCatch.o Sources/*.swift -o "$test_dir/fonem-test"
mv -f "$test_dir/fonem-test" build/obj/fonem-test
