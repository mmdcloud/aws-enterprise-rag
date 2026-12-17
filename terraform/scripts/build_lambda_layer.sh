#!/usr/bin/env bash
set -euo pipefail

# Builds a Linux x86_64 Python 3.12 AWS Lambda layer containing runtime dependencies.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
BUILD_DIR="${ROOT_DIR}/terraform/build/layer"
OUT_ZIP="${ROOT_DIR}/terraform/files/dependencies_layer.zip"

rm -rf "${BUILD_DIR}"
mkdir -p "${BUILD_DIR}/python"

python3 -m pip install \
  --platform manylinux2014_x86_64 \
  --implementation cp \
  --python-version 3.12 \
  --only-binary=:all: \
  --upgrade \
  -r "${ROOT_DIR}/requirements.txt" \
  -t "${BUILD_DIR}/python"

mkdir -p "$(dirname "${OUT_ZIP}")"
(cd "${BUILD_DIR}" && zip -rq "${OUT_ZIP}" python)
echo "Built Lambda dependencies layer at ${OUT_ZIP}"
