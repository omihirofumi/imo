#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STAGING_DIR="/tmp/imo-app-staging"
STAGING_APP="${STAGING_DIR}/Imo.app"
DEST_DIR="/Library/Input Methods"
DEST_APP="${DEST_DIR}/Imo.app"
LEGACY_USER_APP="${HOME}/Library/Input Methods/Imo.app"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
RELEASE_DIR="${REPO_ROOT}/.build/arm64-apple-macosx/release"
if [[ ! -d "${RELEASE_DIR}" ]]; then
  RELEASE_DIR="${REPO_ROOT}/.build/release"
fi

# Build and sign as the normal user so codesign can read the login keychain.
"${REPO_ROOT}/scripts/build-app.sh"

OLD_SIGN_INFO=""
OLD_CDHASH=""
if [[ -d "${DEST_APP}" ]]; then
  OLD_SIGN_INFO="$(codesign -dvvv "${DEST_APP}" 2>&1 || true)"
  OLD_CDHASH="$(printf '%s\n' "${OLD_SIGN_INFO}" | awk -F= '/^CDHash=/{print $2; exit}' || true)"
elif [[ -d "${LEGACY_USER_APP}" ]]; then
  OLD_SIGN_INFO="$(codesign -dvvv "${LEGACY_USER_APP}" 2>&1 || true)"
  OLD_CDHASH="$(printf '%s\n' "${OLD_SIGN_INFO}" | awk -F= '/^CDHash=/{print $2; exit}' || true)"
fi

if [[ -d "${LEGACY_USER_APP}" ]]; then
  "${LSREGISTER}" -u "${LEGACY_USER_APP}" 2>/dev/null || true
  rm -rf "${LEGACY_USER_APP}"
fi

LEGACY_HM_APP="${HOME}/Applications/Home Manager Apps/Imo.app"
if [[ -d "${LEGACY_HM_APP}" ]]; then
  "${LSREGISTER}" -u "${LEGACY_HM_APP}" 2>/dev/null || true
  rm -rf "${LEGACY_HM_APP}"
fi

pkill -x Imo 2>/dev/null || true

# HIToolbox sets TSMInputSourcePropertyIsSecure=1 only for bundles under /Library/Input Methods/.
if [[ -w "${DEST_DIR}" ]]; then
  mkdir -p "${DEST_DIR}"
  rm -rf "${DEST_APP}"
  cp -R "${STAGING_APP}" "${DEST_APP}"
else
  sudo mkdir -p "${DEST_DIR}"
  sudo rm -rf "${DEST_APP}"
  sudo cp -R "${STAGING_APP}" "${DEST_APP}"
  sudo chown -R root:wheel "${DEST_APP}"
fi

"${LSREGISTER}" -u "${STAGING_APP}" 2>/dev/null || true
rm -rf "${STAGING_DIR}"

codesign --verify --deep --strict "${DEST_APP}"
# Register before tccutil reset so LaunchServices can resolve the bundle identifier.
"${LSREGISTER}" -f "${DEST_APP}"
NEW_SIGN_INFO="$(codesign -dvvv "${DEST_APP}" 2>&1 || true)"
NEW_CDHASH="$(printf '%s\n' "${NEW_SIGN_INFO}" | awk -F= '/^CDHash=/{print $2; exit}' || true)"
if { printf '%s\n' "${OLD_SIGN_INFO}" | grep -q "Signature=adhoc" \
     || printf '%s\n' "${NEW_SIGN_INFO}" | grep -q "Signature=adhoc"; } \
   && [[ -n "${OLD_CDHASH}" ]] \
   && [[ "${OLD_CDHASH}" != "${NEW_CDHASH}" ]]; then
  echo "Ad-hoc signature changed (${OLD_CDHASH} -> ${NEW_CDHASH}); resetting stale Accessibility approval..."
  tccutil reset Accessibility io.github.omihirofumi.inputmethod.Imo
fi
"${DEST_APP}/Contents/MacOS/Imo" --self-check

open -g "${DEST_APP}"
sleep 0.5
"${RELEASE_DIR}/ImoCtl" register "${DEST_APP}" --select
"${RELEASE_DIR}/ImoCtl" doctor
