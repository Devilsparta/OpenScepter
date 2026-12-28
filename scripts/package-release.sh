#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RAW_VERSION="${1:-${APP_VERSION:-1.0.0}}"
VERSION="${RAW_VERSION#v}"

APP_NAME="OpenScepter"
APP_BUNDLE="${ROOT_DIR}/dist/${APP_NAME}.app"
RELEASE_DIR="${ROOT_DIR}/dist/release"

if [[ ! -d "${APP_BUNDLE}" ]]; then
    echo "Error: Built app bundle not found at ${APP_BUNDLE}. Run ./scripts/bundle-app.sh first." >&2
    exit 1
fi

# Keep dist intact. Seal a staged helper first when packaging a development
# build with an explicit distribution identity. Preserve already signed bundles.
SIGN_ID="${CODESIGN_IDENTITY:-${APPLE_SIGNING_IDENTITY:-}}"
STAGING_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGING_DIR"' EXIT
ditto "$APP_BUNDLE" "$STAGING_DIR/$APP_NAME.app"
APP_BUNDLE="$STAGING_DIR/$APP_NAME.app"
HOOK="$APP_BUNDLE/Contents/MacOS/openscepter-hook"
test -x "$HOOK"
codesign --verify --strict "$HOOK"
codesign --verify --deep --strict "$APP_BUNDLE"
if [[ -n "$SIGN_ID" && "$SIGN_ID" != "-" ]]; then
    if codesign -dv "$APP_BUNDLE" 2>&1 | grep -q '^Signature=adhoc'; then
        codesign --force --sign "$SIGN_ID" --timestamp "$HOOK"
        codesign --force --sign "$SIGN_ID" --timestamp "$APP_BUNDLE"
    fi
    codesign --verify --strict "$HOOK"
    codesign --verify --deep --strict "$APP_BUNDLE"
    for item in "$HOOK" "$APP_BUNDLE"; do
        codesign -dv "$item" 2>&1 | grep -Fx "Authority=$SIGN_ID" >/dev/null
    done
fi

ZIP_NAME="${APP_NAME}-v${VERSION}-macos-arm64.zip"
DMG_NAME="${APP_NAME}-v${VERSION}-macos-arm64.dmg"
ZIP_PATH="${RELEASE_DIR}/${ZIP_NAME}"
DMG_PATH="${RELEASE_DIR}/${DMG_NAME}"
SHA_PATH="${RELEASE_DIR}/SHA256SUMS.txt"

rm -rf "${RELEASE_DIR}"
mkdir -p "${RELEASE_DIR}"

echo "==> Packaging ${ZIP_NAME}..."
ditto -c -k --sequesterRsrc --keepParent "${APP_BUNDLE}" "${ZIP_PATH}"

ln -s /Applications "${STAGING_DIR}/Applications"

cat > "${STAGING_DIR}/首次打开说明.txt" <<EOF
OpenScepter v${VERSION} 安装与首次打开说明
========================================

官方发布的 OpenScepter.app 和 DMG 均使用 Developer ID Application（AK9547694P）签名，
尚未通过 Apple 公证。请从项目发布页下载，并用同一版本的 SHA256SUMS.txt 核对 DMG。
若校验不符，或系统报告文件损坏或含恶意软件，请停止安装。

1. 将 OpenScepter.app 拖入 Applications（应用程序），再从那里打开。
2. 若 Gatekeeper 提示 Apple 无法检查此应用，仅在确认来源可信、校验一致后，
   前往「系统设置」→「隐私与安全性」，点「仍要打开」并确认。
3. 按首页向导授予「麦克风」与「辅助功能」权限。
   使用 WhisPrompt 手持设备时，额外授予「输入监控」权限以读取实体按键与电量。

项目发布页：https://github.com/Devilsparta/OpenScepter/releases
EOF

echo "==> Creating ${DMG_NAME}..."
hdiutil create \
    -volname "${APP_NAME} v${VERSION}" \
    -srcfolder "${STAGING_DIR}" \
    -ov \
    -format UDZO \
    "${DMG_PATH}"

if [[ -n "${SIGN_ID}" && "${SIGN_ID}" != "-" ]]; then
    echo "==> Signing and verifying ${DMG_NAME}..."
    codesign --force --sign "${SIGN_ID}" --timestamp "${DMG_PATH}"
    codesign --verify --strict "${DMG_PATH}"
fi

echo "==> Generating SHA256SUMS.txt..."
(
    cd "${RELEASE_DIR}"
    shasum -a 256 "${DMG_NAME}" "${ZIP_NAME}" > "$(basename "${SHA_PATH}")"
)

echo "==> Release artifacts created in ${RELEASE_DIR}:"
ls -lh "${RELEASE_DIR}"
cat "${SHA_PATH}"
