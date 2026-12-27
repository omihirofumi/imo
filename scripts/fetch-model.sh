#!/usr/bin/env bash
set -euo pipefail

MODEL_URL="https://huggingface.co/Miwa-Keita/zenz-v3.1-small-gguf/resolve/main/ggml-model-Q5_K_M.gguf"
EXPECTED_SHA256="4de930c06bef8c263aa1aa40684af206db4ce1b96375b3b8ed0ea508e0b14f6c"
DEST_DIR="${HOME}/Library/Application Support/Imo/Models"
DEST_PATH="${DEST_DIR}/zenz-v3.1-small.gguf"
PART_PATH="${DEST_PATH}.part"

mkdir -p "${DEST_DIR}"

verify_file() {
  local target="$1"
  local magic
  magic=$(xxd -p -l 4 "${target}")
  if [[ "${magic}" != "47475546" ]]; then
    echo "Invalid GGUF magic header: ${magic}" >&2
    return 1
  fi
  local actual_sha
  actual_sha=$(shasum -a 256 "${target}" | awk '{print $1}')
  if [[ "${actual_sha}" != "${EXPECTED_SHA256}" ]]; then
    echo "SHA-256 mismatch: expected ${EXPECTED_SHA256}, got ${actual_sha}" >&2
    return 1
  fi
  return 0
}

if [[ -f "${DEST_PATH}" ]]; then
  if verify_file "${DEST_PATH}"; then
    echo "Model already present and verified: ${DEST_PATH}"
    exit 0
  fi
  echo "Existing model failed verification; re-downloading..."
  rm -f "${DEST_PATH}"
fi

rm -f "${PART_PATH}"
echo "Downloading zenz-v3.1-small Q5_K_M GGUF..."
curl -fL --retry 3 --progress-bar "${MODEL_URL}" -o "${PART_PATH}"
verify_file "${PART_PATH}"
mv "${PART_PATH}" "${DEST_PATH}"
echo "Saved verified model to ${DEST_PATH}"
