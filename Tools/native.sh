#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
Tools/codecs.sh
HB=${HOMEBREW_PREFIX:-/opt/homebrew}
export MACOSX_DEPLOYMENT_TARGET=14.0
for file in Native/*.c; do
  object=".build/$(basename "$file" .c).o"
  if [ "$file" -nt "$object" ] || [ Native/Glass.h -nt "$object" ] || [ Tools/native.sh -nt "$object" ]; then
    xcrun clang -arch arm64 -mcpu=apple-m1 -mtune=native -O3 -fblocks -Wall -Wextra -Wno-unused-parameter -std=gnu17 -I"$HB/opt/hdf5/include" -I"$HB/opt/zstd/include" -I.work/src/libdeflate-1.24 -I.work/src/c-blosc-1.21.6/blosc -c "$file" -o "$object"
  fi
done
/usr/bin/libtool -no_warning_for_no_symbols -static -o .build/libGlass.a .build/H5.o .build/Kernels.o .build/Columns.o .work/lib/libblosc.a "$HB/opt/hdf5/lib/libhdf5.a" "$HB/opt/libaec/lib/libsz.a" "$HB/opt/lz4/lib/liblz4.a" "$HB/opt/zstd/lib/libzstd.a"
