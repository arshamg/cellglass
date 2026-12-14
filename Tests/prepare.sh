#!/bin/bash
# Optional test tools. Neither the release build nor the app invokes Python.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .work
export UV_CACHE_DIR="$PWD/.work/uv-cache"
export PLAYWRIGHT_BROWSERS_PATH="$PWD/.work/browsers"
py=.work/bench/bin/python
if [ $# -eq 0 ]; then set -- env small; fi
for step in "$@"; do
    case "$step" in
    env)
        if [ ! -x "$py" ]; then uv venv --python 3.12 .work/bench; fi
        uv --system-certs pip install --python "$py" -r Tests/requirements.txt ;;
    chromium) "$py" -m playwright install chromium ;;
    small) "$py" Tests/fixtures.py ;;
    scale)
        "$py" Tests/fixtures.py --scale 100000 1000000 10000000
        "$py" Tests/zarr_cases.py ;;
    heart)
        # The full atlas takes 2.95 GB. It is optional except for the full comparison.
        sum=e0489ee764d2e5430dc26320afe4feeb4b92e5287c0fe05124b3cc4631871230
        if [ ! -f .work/heart.h5ad ]; then
            curl -fLsS --retry 2 -C - -o .work/heart.h5ad.partial \
                https://datasets.cellxgene.cziscience.com/49312f8c-a75a-4672-9c8a-9078acd35bdb.h5ad
            echo "$sum  .work/heart.h5ad.partial" | shasum -a 256 --check
            mv .work/heart.h5ad.partial .work/heart.h5ad
        fi
        echo "$sum  .work/heart.h5ad" | shasum -a 256 --check ;;
    *) echo 'Usage: Tests/prepare.sh [env] [small] [scale] [heart] [chromium]' >&2; exit 1;;
    esac
done
