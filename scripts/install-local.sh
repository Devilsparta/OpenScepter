#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TARGET_APP="/Applications/OpenScepter.app"

cd "${ROOT_DIR}"

./scripts/bundle-app.sh

if [[ -d "${TARGET_APP}" ]]; then
    if codesign -dr - "${TARGET_APP}" 2>&1 | grep -q "cdhash"; then
        echo "==> Detected legacy ad-hoc (cdhash) signature on ${TARGET_APP}; resetting stale Accessibility TCC entry once..."
        /usr/bin/tccutil reset Accessibility com.openscepter.app || true
    fi
fi

echo "==> Installing OpenScepter.app to ${TARGET_APP}..."
pkill -x OpenScepter || true
sleep 0.3
rm -rf "${TARGET_APP}"
ditto "${ROOT_DIR}/dist/OpenScepter.app" "${TARGET_APP}"

echo "==> Launching ${TARGET_APP}..."
open "${TARGET_APP}"
