#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_APP="${REPO_ROOT}/build/Imo.app"
DEST_DIR="${HOME}/Library/Input Methods"
DEST_APP="${DEST_DIR}/Imo.app"
RELEASE_DIR="${REPO_ROOT}/.build/arm64-apple-macosx/release"
if [[ ! -d "${RELEASE_DIR}" ]]; then
  RELEASE_DIR="${REPO_ROOT}/.build/release"
fi

if [[ ! -d "${BUILD_APP}" ]]; then
  "${REPO_ROOT}/scripts/build-app.sh"
fi

mkdir -p "${DEST_DIR}"
pkill -x Imo 2>/dev/null || true
rm -rf "${DEST_APP}"
cp -R "${BUILD_APP}" "${DEST_APP}"
codesign --verify --deep --strict "${DEST_APP}"

"${DEST_APP}/Contents/MacOS/Imo" --self-check
"${RELEASE_DIR}/ImoCtl" register "${DEST_APP}"
"${RELEASE_DIR}/ImoCtl" doctor
