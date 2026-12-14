#!/bin/bash
# Release flags for benchmarks. The capture build alone enables image readback.
set -euo pipefail
cd "$(dirname "$0")/.."
Tools/native.sh
HB=${HOMEBREW_PREFIX:-/opt/homebrew}
all=(Sources/*.swift)
common=()
for file in "${all[@]}"; do
    if [ "$file" != Sources/Application.swift ]; then common+=("$file"); fi
done
libs=(.build/libGlass.a .work/lib/libdeflate.a -lcompression -lz -framework Accelerate)
build() {
    target="$1"
    shift
    echo "Compiling $target"
    Tools/swift.sh -O -whole-module-optimization "$@" "${libs[@]}" \
        -framework Metal -framework MetalKit -framework AppKit -framework SwiftUI \
        -Xlinker -dead_strip -o ".build/$target"
}
if [ $# -eq 0 ]; then set -- harness checks measure launch windows; fi
for job in "$@"; do
    case "$job" in
    harness) build harness -D CAPTURE "${common[@]}" Tests/Harness.swift Tests/GridCheck.swift ;;
    measure) build measure "${common[@]}" Tests/Harness.swift ;;
    paired) build paired "${common[@]}" Tests/Paired.swift ;;
    gridtime) build gridtime -D CAPTURE "${common[@]}" Tests/GridTiming.swift ;;
    smoke)   build smoke "${common[@]}" Tests/Smoke.swift ;;
    launch)  build launch -D LATENCY "${all[@]}" Tests/Launch.swift ;;
    windows) build windows -D WINDOW_TEST "${all[@]}" Tests/WindowCheck.swift ;;
    checks)
        flags=(-O1 -g -fblocks -fsanitize=address,undefined -fno-omit-frame-pointer)
        xcrun clang "${flags[@]}" -I"$HB/opt/hdf5/include" -I.work/src/libdeflate-1.24 \
            Tests/NativeCheck.c Native/H5.c "${libs[@]}" -o .build/native-check
        xcrun clang "${flags[@]}" Tests/IndexCheck.c Native/Columns.c "${libs[@]}" -o .build/index-check
        xcrun clang "${flags[@]}" -I"$HB/opt/zstd/include" -I.work/src/libdeflate-1.24 \
            -I.work/src/c-blosc-1.21.6/blosc Tests/GeometryCheck.c Native/Kernels.c "${libs[@]}" -o .build/geometry-check ;;
    *) echo "Unknown target $job" >&2; exit 1 ;;
    esac
done
