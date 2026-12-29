#!/usr/bin/env bash
set +x
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/scripts/release-signing.sh"
RAW_VERSION="${1:-${APP_VERSION:-$(cat "$ROOT_DIR/VERSION")}}"
VERSION="${RAW_VERSION#v}"

APP_NAME="OpenScepter"
APP_BUNDLE="${ROOT_DIR}/dist/${APP_NAME}.app"
RELEASE_DIR="${ROOT_DIR}/dist/release"

if [[ ! -d "${APP_BUNDLE}" ]]; then
    echo "Error: Built app bundle not found at ${APP_BUNDLE}. Run ./scripts/bundle-app.sh first." >&2
    exit 1
fi

if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ||
      "$(plutil -extract CFBundleShortVersionString raw "$APP_BUNDLE/Contents/Info.plist")" != "$VERSION" ]]; then
    echo "Bundle version mismatch." >&2
    exit 1
fi

SIGN_ID="${CODESIGN_IDENTITY:-${APPLE_SIGNING_IDENTITY:-}}"
unset CODESIGN_IDENTITY APPLE_SIGNING_IDENTITY
strict=${RELEASE_REQUIRE_DEVELOPER_ID:-0}
if [[ "${NOTARIZE_RELEASE:-0}" == 1 ]]; then strict=1; fi
if [[ "$strict" == 1 ]]; then require_identity "$SIGN_ID"; fi

rm -rf "$RELEASE_DIR"
mkdir -p "$RELEASE_DIR"
# Staple the staged copy once so the ZIP and DMG contain the same app.
STAGING_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGING_DIR"' EXIT
ditto "$APP_BUNDLE" "$STAGING_DIR/$APP_NAME.app"
APP_BUNDLE="$STAGING_DIR/$APP_NAME.app"
HOOK="$APP_BUNDLE/Contents/MacOS/openscepter-hook"
test -x "$HOOK"
codesign --verify --strict "$HOOK"
codesign --verify --deep --strict "$APP_BUNDLE"
if [[ -n "$SIGN_ID" && "$SIGN_ID" != - ]]; then
    # Local packaging may upgrade an ad-hoc build. CI must already be signed.
    if [[ "$strict" != 1 ]] && codesign -dv "$APP_BUNDLE" 2>&1 | grep -q '^Signature=adhoc'; then
        sign_release "$SIGN_ID" "$HOOK" --options runtime
        sign_release "$SIGN_ID" "$APP_BUNDLE" --options runtime \
            --entitlements "$ROOT_DIR/scripts/OpenScepter.entitlements"
    fi
    verify_release "$HOOK"
    verify_release "$APP_BUNDLE" "$ROOT_DIR/scripts/OpenScepter.entitlements"
    codesign --verify --deep --strict "$APP_BUNDLE"
fi
if [[ "${NOTARIZE_RELEASE:-0}" == 1 ]]; then
    "$ROOT_DIR/scripts/notarize-release.sh" notarize-app "$APP_BUNDLE"
    status="此版本的 OpenScepter.app 和 DMG 均使用 Developer ID Application（AK9547694P）签名并通过 Apple 公证。"
else
    status="此本地构建未执行 Apple 公证。"
fi

ZIP_NAME="${APP_NAME}-v${VERSION}-macos-arm64.zip"
DMG_NAME="${APP_NAME}-v${VERSION}-macos-arm64.dmg"
ZIP_PATH="${RELEASE_DIR}/${ZIP_NAME}"
DMG_PATH="${RELEASE_DIR}/${DMG_NAME}"
SHA_PATH="${RELEASE_DIR}/SHA256SUMS.txt"

echo "==> Packaging ${ZIP_NAME}..."
ditto -c -k --sequesterRsrc --keepParent "${APP_BUNDLE}" "${ZIP_PATH}"

ln -s /Applications "${STAGING_DIR}/Applications"

cat > "${STAGING_DIR}/首次打开说明.txt" <<EOF
OpenScepter v${VERSION} 安装与首次打开说明
========================================

$status
请用同一版本的 SHA256SUMS.txt 核对 DMG。若校验不符或系统报告文件损坏或含恶意软件，请停止安装。

1. 将 OpenScepter.app 拖入 Applications（应用程序），再从那里打开。
2. 按首页向导授予「麦克风」与「辅助功能」权限。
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
    sign_release "$SIGN_ID" "$DMG_PATH"
    verify_release "$DMG_PATH"
fi
if [[ "${NOTARIZE_RELEASE:-0}" == 1 ]]; then
    "$ROOT_DIR/scripts/notarize-release.sh" notarize-dmg "$DMG_PATH"
fi

echo "==> Generating SHA256SUMS.txt..."
(
    cd "${RELEASE_DIR}"
    shasum -a 256 "${DMG_NAME}" "${ZIP_NAME}" > SHA256SUMS.txt
    shasum -a 256 -c SHA256SUMS.txt
)

echo "==> Release artifacts created in ${RELEASE_DIR}:"
ls -lh "${RELEASE_DIR}"
cat "${SHA_PATH}"
