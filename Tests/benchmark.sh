#!/bin/bash
# First run Tests/prepare.sh env scale heart chromium
set -euo pipefail
cd "$(dirname "$0")/.."
py=.work/bench/bin/python
files=(Resources/Heart.h5ad .work/fixtures/scale{100000,1000000,10000000}.h5ad
       .work/heart.h5ad .work/fixtures/linked.h5ad .work/fixtures/{linked,excerpt,million}-v{2,3}.zarr)
windows=(scale100000.h5ad scale1000000.h5ad scale10000000.h5ad atlas.h5ad)
if [ ! -e .work/fixtures/atlas.h5ad ]; then ln .work/heart.h5ad .work/fixtures/atlas.h5ad; fi
if [ ! .work/fixtures/atlas.h5ad -ef .work/heart.h5ad ]; then
    echo 'The browser fixture does not point to the same atlas.' >&2; exit 1
fi
if [ $# -eq 0 ]; then set -- compile reference native paired gridtime window pan report; fi
for step in "$@"; do
    case "$step" in
    compile) Tests/compile.sh measure launch paired gridtime ;;
    gridtime)
        maps=(.work/fixtures/scale{1000000,10000000}.h5ad)
        for id in 5f863718-02a6-46cb-83e7-52be988b915b 1c88f927-bcbb-4bb1-9881-281842945a2d; do
            map=".work/preview-home/Library/Application Support/Cellglass/Atlases/$id.zarr"
            if [ -f "$map/.cellglass-ready" ]; then maps+=("$map"); fi
        done
        .build/gridtime "${maps[@]}" ;;
    paired) "$py" Tests/paired.py "${files[@]}" ;;
    reference)
        for file in "${files[@]}"; do
            count=7
            if [ "$file" = .work/heart.h5ad ]; then count=3; fi
            "$py" Tests/ann_reference.py "$file" "$count"
        done
        "$py" Tests/ann_links.py ;;
    native)
        for file in "${files[@]}"; do .build/measure benchmark "$file"; done
        .build/measure rows
        .build/measure search
        xcrun clang -O3 -mcpu=apple-m1 -mtune=native -fblocks Tests/GeometryCheck.c .build/libGlass.a \
            .work/lib/libdeflate.a -lcompression -lz -framework Accelerate -o .build/geometry-time
        .build/geometry-time time | tee .work/geometry.log
        mkdir -p .work/index-home
        CFFIXED_USER_HOME="$PWD/.work/index-home" .build/measure index .work/heart.h5ad ;;
    window)
        "$py" Tests/window.py "${windows[@]}"
        "$py" Tests/ann_window.py "${windows[@]}" ;;
    pan)
        DRAGS=21 "$py" Tests/pan.py
        QUEUE_DRAGS=1 DRAGS=21 "$py" Tests/pan.py
        HEADED=1 TRACE=1 DRAGS=21 "$py" Tests/ann_pan.py
        COLOR=1 HEADED=1 TRACE=1 DRAGS=21 "$py" Tests/ann_pan.py
        "$py" Tests/compositor.py ;;
    report) "$py" Tests/report.py ;;
    *) echo "Unknown step $step" >&2; exit 1 ;;
    esac
done
