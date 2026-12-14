#!/bin/bash
# Produce a portable, locally signed zip and verify the unpacked copy.
set -euo pipefail
cd "$(dirname "$0")/.."
./build.sh
stage=$(mktemp -d .build/archive.XXXXXX)
archive=Cellglass-macOS-arm64.zip
ditto -c -k --keepParent --norsrc dist/Cellglass.app "$stage/$archive"
ditto -x -k "$stage/$archive" "$stage/verify"
codesign --verify --deep --strict "$stage/verify/Cellglass.app"
cmp "$stage/verify/Cellglass.app/Contents/Resources/Heart.h5ad" Resources/Heart.h5ad
mv "$stage/$archive" "dist/$archive"
cd dist
shasum -a 256 "$archive" > "$archive.sha256"
cat "$archive.sha256"
