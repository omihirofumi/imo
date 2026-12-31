#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${1:-0.1.0}"
VERSION="${VERSION#v}"
OUT_DIR="${IMO_RELEASE_DIR:-/tmp/imo-release}"
APP_STAGE="/tmp/imo-app-staging"
RELEASE_STAGE="/tmp/imo-release-staging"
ARCHIVE_NAME="imo-v${VERSION}-aarch64-apple-darwin.tar.gz"
ARCHIVE_PATH="${OUT_DIR}/${ARCHIVE_NAME}"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

cleanup() {
  "${LSREGISTER}" -u "${APP_STAGE}/Imo.app" 2>/dev/null || true
  "${LSREGISTER}" -u "${RELEASE_STAGE}/Imo.app" 2>/dev/null || true
  rm -rf "${APP_STAGE}" "${RELEASE_STAGE}"
  if [[ -d "/Library/Input Methods/Imo.app" ]]; then
    "${LSREGISTER}" -f "/Library/Input Methods/Imo.app" 2>/dev/null || true
  elif [[ -d "${HOME}/Library/Input Methods/Imo.app" ]]; then
    "${LSREGISTER}" -f "${HOME}/Library/Input Methods/Imo.app" 2>/dev/null || true
  fi
}
trap cleanup EXIT

CODESIGN_IDENTITY="-" "${REPO_ROOT}/scripts/build-app.sh"

IMOCTL_BIN="${REPO_ROOT}/.build/arm64-apple-macosx/release/ImoCtl"
if [[ ! -x "${IMOCTL_BIN}" ]]; then
  IMOCTL_BIN="${REPO_ROOT}/.build/release/ImoCtl"
fi
if [[ ! -x "${IMOCTL_BIN}" ]]; then
  echo "ImoCtl release binary not found" >&2
  exit 1
fi

rm -rf "${RELEASE_STAGE}"
mkdir -p "${RELEASE_STAGE}/bin" "${OUT_DIR}"
cp -R "${APP_STAGE}/Imo.app" "${RELEASE_STAGE}/Imo.app"
cp "${IMOCTL_BIN}" "${RELEASE_STAGE}/bin/ImoCtl"
chmod 755 "${RELEASE_STAGE}/bin/ImoCtl"

COPYFILE_DISABLE=1 tar -C "${RELEASE_STAGE}" -czf "${ARCHIVE_PATH}" Imo.app bin/ImoCtl
(
  cd "${OUT_DIR}"
  shasum -a 256 "${ARCHIVE_NAME}" > "${ARCHIVE_PATH}.sha256"
)
SHA256="$(awk '{print $1}' "${ARCHIVE_PATH}.sha256")"

echo "ARCHIVE=${ARCHIVE_PATH}"
echo "SHA256=${SHA256}"
