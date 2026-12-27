#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Imo.app"
STAGING_DIR="/tmp/imo-app-staging"
BUILD_OUT="${STAGING_DIR}/${APP_NAME}"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
RELEASE_DIR="${REPO_ROOT}/.build/release"
ARCH_RELEASE_DIR="${REPO_ROOT}/.build/arm64-apple-macosx/release"
BIN_DIR="${ARCH_RELEASE_DIR}"
if [[ ! -d "${BIN_DIR}" ]]; then
  BIN_DIR="${RELEASE_DIR}"
fi

BUNDLE_ID="io.github.omihirofumi.inputmethod.Imo"
DEFAULT_CERT_NAME="Imo Local Code Signing"
if [[ -n "${CODESIGN_IDENTITY+x}" ]]; then
  SIGN_IDENTITY="${CODESIGN_IDENTITY}"
elif security find-identity -v -p codesigning 2>/dev/null | grep -q "${DEFAULT_CERT_NAME}"; then
  SIGN_IDENTITY="${DEFAULT_CERT_NAME}"
else
  SIGN_IDENTITY="-"
fi
echo "Using code-signing identity: ${SIGN_IDENTITY}"

if [[ -d "${REPO_ROOT}/build/${APP_NAME}" ]]; then
  "${LSREGISTER}" -u "${REPO_ROOT}/build/${APP_NAME}" 2>/dev/null || true
  rm -rf "${REPO_ROOT}/build"
fi

swift build -c release --product Imo
swift build -c release --product ImoCtl

if [[ -d "${BUILD_OUT}" ]]; then
  "${LSREGISTER}" -u "${BUILD_OUT}" 2>/dev/null || true
fi
rm -rf "${STAGING_DIR}"
mkdir -p "${BUILD_OUT}/Contents/MacOS"
mkdir -p "${BUILD_OUT}/Contents/Resources/en.lproj"
mkdir -p "${BUILD_OUT}/Contents/Resources/ja.lproj"
mkdir -p "${BUILD_OUT}/Contents/Frameworks"

cp "${BIN_DIR}/Imo" "${BUILD_OUT}/Contents/MacOS/Imo"
chmod +x "${BUILD_OUT}/Contents/MacOS/Imo"

cp "${REPO_ROOT}/Resources/Info.plist" "${BUILD_OUT}/Contents/Info.plist"
cp "${REPO_ROOT}/Resources/en.lproj/InfoPlist.strings" "${BUILD_OUT}/Contents/Resources/en.lproj/InfoPlist.strings"
cp "${REPO_ROOT}/Resources/ja.lproj/InfoPlist.strings" "${BUILD_OUT}/Contents/Resources/ja.lproj/InfoPlist.strings"

"${BIN_DIR}/ImoCtl" generate-icon "${BUILD_OUT}/Contents/Resources/MenuIcon.tiff"

shopt -s nullglob
for bundle in "${BIN_DIR}"/*.bundle; do
  cp -R "${bundle}" "${BUILD_OUT}/Contents/Resources/"
done

for framework in "${BIN_DIR}"/*.framework; do
  cp -R "${framework}" "${BUILD_OUT}/Contents/Frameworks/"
done
shopt -u nullglob

for framework in "${BUILD_OUT}/Contents/Frameworks/"*.framework; do
  [[ -e "${framework}" ]] || continue
  codesign --force --sign "${SIGN_IDENTITY}" "${framework}"
done

codesign --force --deep --sign "${SIGN_IDENTITY}" --identifier "${BUNDLE_ID}" "${BUILD_OUT}"
plutil -lint "${BUILD_OUT}/Contents/Info.plist"
codesign --verify --deep --strict -vv "${BUILD_OUT}"
echo "Built ${BUILD_OUT}"
