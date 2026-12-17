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

ZIP_NAME="${APP_NAME}-v${VERSION}-macos-arm64.zip"
DMG_NAME="${APP_NAME}-v${VERSION}-macos-arm64.dmg"
ZIP_PATH="${RELEASE_DIR}/${ZIP_NAME}"
DMG_PATH="${RELEASE_DIR}/${DMG_NAME}"
SHA_PATH="${RELEASE_DIR}/SHA256SUMS.txt"

rm -rf "${RELEASE_DIR}"
mkdir -p "${RELEASE_DIR}"

echo "==> Packaging ${ZIP_NAME}..."
ditto -c -k --sequesterRsrc --keepParent "${APP_BUNDLE}" "${ZIP_PATH}"

echo "==> Preparing DMG staging directory..."
STAGING_DIR="$(mktemp -d)"
trap 'rm -rf "${STAGING_DIR}"' EXIT

ditto "${APP_BUNDLE}" "${STAGING_DIR}/${APP_NAME}.app"
ln -s /Applications "${STAGING_DIR}/Applications"

cat > "${STAGING_DIR}/首次打开说明.txt" <<EOF
OpenScepter v${VERSION} 安装与首次打开说明
========================================

1. 将 OpenScepter.app 拖拽到右侧的 Applications（应用程序）文件夹中。
2. 由于本项目为社区开源软件、暂未购买 Apple 付费公证签名，首次从浏览器下载打开时
   macOS Gatekeeper 可能会提示“已损坏”或“无法验证开发者”。
   请在「终端」中执行以下一行命令清除下载隔离属性后即可正常打开：

   xattr -cr /Applications/OpenScepter.app

3. 打开后按首页向导授予「麦克风」与「辅助功能」权限即可使用：
   - 纯键盘免硬件模式：仅需上述两项权限（推荐触发键：右 Option ⌥，会话切换：⌥ + S）。
   - USB 手持硬件模式：额外授予「输入监控」权限即可实时读取实体按键与电量。

4. 若希望后续升级无需重复授权辅助功能，也可克隆源码运行：
   ./scripts/install-local.sh
   （会自动在本机签发 10 年期本地代码签名证书并安装到 /Applications）。

项目主页：https://github.com/Devilsparta/OpenScepter
EOF

echo "==> Creating ${DMG_NAME}..."
hdiutil create \
    -volname "${APP_NAME} v${VERSION}" \
    -srcfolder "${STAGING_DIR}" \
    -ov \
    -format UDZO \
    "${DMG_PATH}"

echo "==> Generating SHA256SUMS.txt..."
(
    cd "${RELEASE_DIR}"
    shasum -a 256 "${DMG_NAME}" "${ZIP_NAME}" > "$(basename "${SHA_PATH}")"
)

echo "==> Release artifacts created in ${RELEASE_DIR}:"
ls -lh "${RELEASE_DIR}"
cat "${SHA_PATH}"
