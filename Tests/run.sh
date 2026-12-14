#!/bin/bash
# Run after Tests/prepare.sh env small. No network in the default mode.
set -euo pipefail
cd "$(dirname "$0")/.."
py=.work/bench/bin/python
if [ $# -eq 0 ]; then set -- unit; fi
run_local() {
    home="$PWD/.work/$1-home"
    shift
    mkdir -p "$home"
    CFFIXED_USER_HOME="$home" "$@"
}
for job in "$@"; do
    case "$job" in
    unit)
        Tests/compile.sh harness checks
        run_local unit .build/harness
        .build/native-check Resources/Heart.h5ad
        if [ -f .work/heart.h5ad ]; then .build/native-check .work/heart.h5ad; fi
        .build/index-check
        .build/geometry-check
        run_local index .build/harness index .work/fixtures/csr.h5ad ;;
    ui)
        Tests/compile.sh windows
        run_local unit .build/harness
        run_local fresh .build/harness grid
        run_local fresh .build/harness ui
        "$py" Tests/export_check.py
        run_local win .build/windows ;;
    network)
        scratch=$(mktemp -d "$PWD/.work/transfer.XXXXXX")
        CFFIXED_USER_HOME="$scratch" .build/harness transfer
        run_local gallery .build/harness network
        run_local preview .build/harness previews | tee .work/previews.log
        "$py" Tests/catalog_report.py ;;
    *) echo 'Usage: Tests/run.sh [unit] [ui] [network]' >&2; exit 1 ;;
    esac
done
