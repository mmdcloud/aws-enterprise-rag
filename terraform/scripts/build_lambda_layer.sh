#!/usr/bin/env bash
set -euo pipefail

# Builds a Linux x86_64 Python 3.12 AWS Lambda layer containing runtime dependencies.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
BUILD_DIR="${ROOT_DIR}/terraform/build/layer"
OUT_ZIP="${ROOT_DIR}/terraform/files/dependencies_layer.zip"
REQ_FILE="${ROOT_DIR}/requirements-lambda.txt"

if [ ! -f "${REQ_FILE}" ]; then
  REQ_FILE="${ROOT_DIR}/requirements.txt"
fi

rm -rf "${BUILD_DIR}"
mkdir -p "${BUILD_DIR}/python"

python3 -m pip install \
  --platform manylinux2014_x86_64 \
  --implementation cp \
  --python-version 3.12 \
  --only-binary=:all: \
  --upgrade \
  -r "${REQ_FILE}" \
  -t "${BUILD_DIR}/python"

find "${BUILD_DIR}/python" -type d -name "__pycache__" -prune -exec rm -rf {} +

mkdir -p "$(dirname "${OUT_ZIP}")"
rm -f "${OUT_ZIP}"

if command -v zip >/dev/null 2>&1; then
  (cd "${BUILD_DIR}" && zip -rq "${OUT_ZIP}" python)
else
  python3 -c '
import os, sys, zipfile
build_dir, out_zip = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(out_zip, "w", zipfile.ZIP_DEFLATED) as zf:
    for root, _, files in os.walk(os.path.join(build_dir, "python")):
        for f in files:
            full = os.path.join(root, f)
            zf.write(full, os.path.relpath(full, build_dir))
' "${BUILD_DIR}" "${OUT_ZIP}"
fi

echo "Built Lambda dependencies layer at ${OUT_ZIP}"
