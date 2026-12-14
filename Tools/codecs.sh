#!/bin/bash
# Build pinned static codecs into the project only. No changes to Homebrew.
set -eu
cd "$(dirname "$0")/.."
mkdir -p .work/src .work/lib
export MACOSX_DEPLOYMENT_TARGET=14.0
cmake=${CMAKE:-cmake}
if ! command -v "$cmake" >/dev/null ; then cmake=.work/bench/bin/cmake; fi
fetch() {
  if [ ! -f ".work/$1.tar.gz" ]; then curl -fLsS --retry 2 "$2" -o ".work/$1.tar.gz"; fi
  echo "$3  .work/$1.tar.gz" | shasum -a 256 --check
  tar xzf ".work/$1.tar.gz" -C .work/src
}
if [ ! -f .work/lib/libdeflate.a ]; then
  fetch libdeflate https://codeload.github.com/ebiggers/libdeflate/tar.gz/refs/tags/v1.24 ad8d3723d0065c4723ab738be9723f2ff1cb0f1571e8bfcf0301ff9661f475e8
  "$cmake" -S .work/src/libdeflate-1.24 -B .work/deflate -DCMAKE_BUILD_TYPE=Release -DLIBDEFLATE_BUILD_SHARED_LIB=OFF -DLIBDEFLATE_BUILD_GZIP=OFF
  "$cmake" --build .work/deflate -j 8
  cp .work/deflate/libdeflate.a .work/lib/
fi
if [ ! -f .work/lib/libblosc.a ]; then
  fetch c-blosc https://codeload.github.com/Blosc/c-blosc/tar.gz/refs/tags/v1.21.6 9fcd60301aae28f97f1301b735f966cc19e7c49b6b4321b839b4579a0c156f38
  "$cmake" -S .work/src/c-blosc-1.21.6 -B .work/blosc -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED=OFF -DBUILD_TESTS=OFF -DBUILD_BENCHMARKS=OFF -DPREFER_EXTERNAL_ZLIB=ON -DPREFER_EXTERNAL_ZSTD=ON -DPREFER_EXTERNAL_LZ4=ON -DCMAKE_PREFIX_PATH="${HOMEBREW_PREFIX:-/opt/homebrew}" -DDEACTIVATE_SNAPPY=ON
  "$cmake" --build .work/blosc -j 8
  cp .work/blosc/blosc/libblosc.a .work/lib/
fi
