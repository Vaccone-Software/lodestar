#!/bin/bash
# ./tools/health/fetch-datasets.sh
# LODESTAR_DATASETS=/somewhere ./tools/health/fetch-datasets.sh
set -euo pipefail
ROOT="${LODESTAR_DATASETS:-$HOME/.cache/lodestar-datasets}"
mkdir -p "$ROOT"
cd "$ROOT"
NQ="neuroqwerty-mit-csxpd-dataset-1.0.0"
NQ_SHA256="552f6d6e9ae72bf9f24604c741f148522f776640b90f7b8ac26c51c139c54dda"
whole() { [ -f "$NQ/MIT-CS1PD/GT_DataPD_MIT-CS1PD.csv" ] && [ -f "$NQ/MIT-CS2PD/GT_DataPD_MIT-CS2PD.csv" ]; }
if ! whole; then
    echo "→ fetching neuroQWERTY MIT-CSXPD into $ROOT"
    rm -rf "$NQ"
    curl -fsSL --retry 3 --retry-delay 5 -o nq.zip "https://physionet.org/static/published-projects/nqmitcsxpd/$NQ.zip"
    got=$(shasum -a 256 nq.zip | cut -d' ' -f1)
    if [ "$got" != "$NQ_SHA256" ]; then
        echo "✕ nq.zip is not the published archive (sha256 $got, expected $NQ_SHA256)" >&2
        rm -f nq.zip
        exit 1
    fi
    unzip -q -o nq.zip
    rm -f nq.zip
    whole || { echo "✕ the archive did not hold both ground-truth files" >&2; exit 1; }
fi
echo "✓ $ROOT/$NQ"
echo "  Tappy (optional): https://physionet.org/content/tappy/1.0.0/"
echo "  run: LODESTAR_DATASETS=$ROOT swift test --filter ReplayTests"
