#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STAGING_DIR="/tmp/imo-app-staging"
STAGING_APP="${STAGING_DIR}/Imo.app"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
RELEASE_DIR="${REPO_ROOT}/.build/arm64-apple-macosx/release"
if [[ ! -d "${RELEASE_DIR}" ]]; then
  RELEASE_DIR="${REPO_ROOT}/.build/release"
fi

trap '"${LSREGISTER}" -u "${STAGING_APP}" 2>/dev/null || true; rm -rf "${STAGING_DIR}"' EXIT

"${REPO_ROOT}/scripts/build-app.sh"
"${RELEASE_DIR}/ImoCtl" install "${STAGING_APP}" --select
"${RELEASE_DIR}/ImoCtl" doctor
