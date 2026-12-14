#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
HB=${HOMEBREW_PREFIX:-/opt/homebrew}
mkdir -p .build dist
stage=$(mktemp -d .build/bundle.XXXXXX)
bundle="$stage/Cellglass.app"
app="$bundle/Contents"
out="$app/Resources"
mkdir -p "$app/MacOS" "$out"
Tools/native.sh
if [ ! -f .build/Cellglass.icns ] || [ Tools/Icon.swift -nt .build/Cellglass.icns ]; then
    Tools/swift.sh Tools/Icon.swift -o .build/icon
    .build/icon
fi
Tools/swift.sh -O -whole-module-optimization Sources/*.swift .build/libGlass.a .work/lib/libdeflate.a -lcompression -lz -framework Accelerate -framework Metal -framework MetalKit -framework AppKit -framework SwiftUI -Xlinker -dead_strip -o .build/Cellglass
cp Resources/Info.plist "$app/"
cp .build/Cellglass "$app/MacOS/"
cp Resources/Heart.h5ad Resources/Catalog.json Resources/Previews.json Resources/Cells.metal .build/Cellglass.icns "$out/"
if xcrun -find metal >/dev/null 2>&1 && xcrun -find metallib >/dev/null 2>&1; then
    xcrun -sdk macosx metal -fno-fast-math -c Resources/Cells.metal -o .build/Cells.air
    xcrun -sdk macosx metallib .build/Cells.air -o "$out/Cells.metallib"
fi
cat Resources/Credits.txt > "$out/Notices.txt"
for license in "$HB"/opt/{hdf5,lz4,zstd}/LICENSE "$HB/opt/libaec/LICENSE.txt" .work/src/libdeflate-1.24/COPYING .work/src/c-blosc-1.21.6/LICENSE.txt .work/src/c-blosc-1.21.6/LICENSES/*.txt; do
    printf '\n------ %s ------\n' "$(basename "$(dirname "$license")")/$(basename "$license")" >> "$out/Notices.txt"
    cat "$license" >> "$out/Notices.txt"
done
plutil -lint "$app/Info.plist"
codesign --force --sign - --timestamp=none "$bundle"
codesign --verify --deep --strict "$bundle"
if otool -L "$app/MacOS/Cellglass" | tail -n +2 | grep -Ev '^[[:space:]]*(/System/Library/|/usr/lib/|@rpath/libswift)'; then
    echo 'Unexpected external library' >&2; exit 1
fi
if [ "$(lipo -archs "$app/MacOS/Cellglass")" != arm64 ]; then
    echo 'Expected an Apple Silicon executable' >&2; exit 1
fi
if [ -d dist/Cellglass.app ]; then mv dist/Cellglass.app "$stage/previous.app"; fi
if ! mv "$bundle" dist/Cellglass.app; then
    if [ -d "$stage/previous.app" ]; then mv "$stage/previous.app" dist/Cellglass.app; fi
    exit 1
fi
echo "Built $(pwd)/dist/Cellglass.app"
