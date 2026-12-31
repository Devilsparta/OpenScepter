#!/usr/bin/env bash
set +x
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="OpenScepter"
APP_VERSION="${APP_VERSION:-$(cat "$ROOT_DIR/VERSION")}"
APP_BUILD_NUMBER="${APP_BUILD_NUMBER:-36}"
APP_BUNDLE="${ROOT_DIR}/dist/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"
SIGNER_NAME="OpenScepter Local Signer"
SIGNING_KEYCHAIN="${HOME}/Library/Keychains/openscepter-signing.keychain-db"

cd "${ROOT_DIR}"
source scripts/release-signing.sh
identity=${CODESIGN_IDENTITY:-${APPLE_SIGNING_IDENTITY:-}}
unset CODESIGN_IDENTITY APPLE_SIGNING_IDENTITY
if [[ "${RELEASE_REQUIRE_DEVELOPER_ID:-0}" == 1 ]]; then
    require_identity "$identity"
    # SwiftPM embeds the resource bundle lookup path in the executable.
    RELEASE_SCRATCH="$(mktemp -d /private/tmp/openscepter-build.XXXXXXXX)"
    export SWIFTPM_BUILD_DIR="$RELEASE_SCRATCH"
    trap 'rm -rf "$RELEASE_SCRATCH"' EXIT
fi

build_via_swiftc_fallback() {
    echo "==> Falling back to direct swiftc compilation with stable CLT SDK..."
    local FALLBACK_SDK=""
    for pattern in "MacOSX26" "MacOSX15" "MacOSX14"; do
        for candidate in /Library/Developer/CommandLineTools/SDKs/${pattern}*.sdk; do
            if [[ -d "${candidate}" ]]; then
                FALLBACK_SDK="${candidate}"
                break 2
            fi
        done
    done
    if [[ -z "${FALLBACK_SDK}" ]]; then
        FALLBACK_SDK="$(xcrun --show-sdk-path)"
    fi
    echo "==> Using SDK: ${FALLBACK_SDK}"

    local FALLBACK_OUT="${ROOT_DIR}/.build/fallback-release"
    rm -rf "${FALLBACK_OUT}"
    mkdir -p "${FALLBACK_OUT}"

    local CORE_SOURCES=()
    while IFS= read -r file; do
        CORE_SOURCES+=("${file}")
    done < <(find "${ROOT_DIR}/Sources/OpenScepterCore" -name '*.swift' | sort)

    local APP_SOURCES=()
    while IFS= read -r file; do
        APP_SOURCES+=("${file}")
    done < <(find "${ROOT_DIR}/Sources/OpenScepter" -name '*.swift' | sort)

    echo "==> Compiling OpenScepterCore static library..."
    swiftc -swift-version 5 -O \
        -sdk "${FALLBACK_SDK}" \
        -target arm64-apple-macosx14.0 \
        -module-name OpenScepterCore \
        -emit-module -emit-module-path "${FALLBACK_OUT}/OpenScepterCore.swiftmodule" \
        -emit-library -static \
        -o "${FALLBACK_OUT}/libOpenScepterCore.a" \
        "${CORE_SOURCES[@]}"

    echo "==> Compiling OpenScepter executable..."
    swiftc -swift-version 5 -O \
        -sdk "${FALLBACK_SDK}" \
        -target arm64-apple-macosx14.0 \
        -I "${FALLBACK_OUT}" \
        -L "${FALLBACK_OUT}" \
        -lOpenScepterCore \
        -lz \
        -lsqlite3 \
        -lcompression \
        -framework Cocoa \
        -framework SwiftUI \
        -framework WebKit \
        -framework Accelerate \
        -framework AVFoundation \
        -framework CoreAudio \
        -framework AudioToolbox \
        -framework CoreMedia \
        -framework Speech \
        -framework Security \
        -framework ApplicationServices \
        -framework Carbon \
        -framework IOKit \
        -o "${FALLBACK_OUT}/${APP_NAME}" \
        "${APP_SOURCES[@]}"

    swiftc -swift-version 5 -O -sdk "$FALLBACK_SDK" -target arm64-apple-macosx14.0 \
        -o "$FALLBACK_OUT/openscepter-hook" "$ROOT_DIR/Sources/openscepter-hook/main.swift"
    BIN_PATH="$FALLBACK_OUT/$APP_NAME"
}

BIN_PATH=""
echo "==> Building ${APP_NAME} (release)..."
if [[ "${OPENSCEPTER_FORCE_SWIFTC:-0}" == "1" ]]; then
    build_via_swiftc_fallback
elif swift build -c release; then
    BIN_PATH="$(swift build -c release --show-bin-path)/${APP_NAME}"
else
    echo "Warning: 'swift build -c release' failed (likely CLT beta SDK incompatibility)."
    build_via_swiftc_fallback
fi

if [[ ! -f "${BIN_PATH}" ]]; then
    echo "Error: Release binary not found at ${BIN_PATH}" >&2
    exit 1
fi

echo "==> Assembling ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

cp -R Sources/OpenScepterCore/ASR/QwenRuntime "${RESOURCES_DIR}/"
cp "${BIN_PATH}" "${MACOS_DIR}/${APP_NAME}"
HOOK="$MACOS_DIR/openscepter-hook"
install -m 755 "$(dirname "$BIN_PATH")/openscepter-hook" "$HOOK"
chmod +x "$MACOS_DIR/$APP_NAME"
if [[ "${RELEASE_REQUIRE_DEVELOPER_ID:-0}" == 1 ]]; then
    for executable in "$MACOS_DIR/$APP_NAME" "$HOOK"; do
        xcrun strip -S "$executable"
        if LC_ALL=C grep -aFq "$HOME/" "$executable"; then
            echo "Release executable contains a private build path." >&2
            exit 1
        fi
    done
    rm -rf "$RELEASE_SCRATCH"
    trap - EXIT
fi

# Generate AppIcon.icns via CoreGraphics script + iconutil
echo "==> Generating AppIcon.icns..."
ICON_TMP="$(mktemp -d)"
trap 'rm -rf "$ICON_TMP"' EXIT
ICONSET_TMP="$ICON_TMP/AppIcon.iconset"
swift "${ROOT_DIR}/scripts/generate-icon.swift" "${ICONSET_TMP}"
iconutil -c icns "${ICONSET_TMP}" -o "${RESOURCES_DIR}/AppIcon.icns"
rm -rf "$ICON_TMP"
trap - EXIT

cat > "${CONTENTS_DIR}/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>OpenScepter</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.openscepter.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>OpenScepter</string>
    <key>CFBundleDisplayName</key>
    <string>OpenScepter</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${APP_BUILD_NUMBER}</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSAppTransportSecurity</key>
    <dict><key>NSAllowsLocalNetworking</key><true/></dict>
    <key>NSLocalNetworkUsageDescription</key>
    <string>使用自定义局域网语音识别端点时，OpenScepter 需要连接你指定的转写服务。</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>OpenScepter 需要访问麦克风（优先锁定 WhisPrompt USB 声卡）以采集 16kHz PCM 实时语音用于转写与智能嘴替。</string>
    <key>NSSpeechRecognitionUsageDescription</key>
    <string>当您选择 macOS 原生语音识别作为免 Key 兜底引擎时，OpenScepter 需要访问系统语音识别服务。</string>
</dict>
</plist>
EOF

ensure_persistent_local_signer() {
    local CERT_SHA1="" KEYCHAIN_PASSWORD=""
    local service="OpenScepter Local Signer"
    # Keep local development credentials in the user's default keychain.
    KEYCHAIN_PASSWORD="$(security find-generic-password -s "$service" -a "$USER" -w 2>/dev/null || true)"
    if [[ -f "${SIGNING_KEYCHAIN}" ]]; then
        # Legacy keychains can still be unlocked manually.
        if [[ -n "$KEYCHAIN_PASSWORD" ]]; then
            security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$SIGNING_KEYCHAIN" >/dev/null 2>&1 || return 1
        fi
        CERT_SHA1="$(security find-identity -p codesigning "${SIGNING_KEYCHAIN}" 2>/dev/null \
            | awk -v name="${SIGNER_NAME}" '$0 ~ name { print $2; exit }')"
        if [[ -z "${CERT_SHA1}" ]]; then
            CERT_SHA1="$(security find-certificate -c "${SIGNER_NAME}" -Z "${SIGNING_KEYCHAIN}" 2>/dev/null \
                | awk '/SHA-1 hash:/ { print $3; exit }')"
        fi
    fi

    if [[ -n "${CERT_SHA1}" ]]; then
        echo "${CERT_SHA1}"
        return 0
    fi

    if [[ -z "$KEYCHAIN_PASSWORD" ]]; then
        [[ ! -f "$SIGNING_KEYCHAIN" ]] || return 1
        KEYCHAIN_PASSWORD="$(openssl rand -hex 32)" || return 1
        security add-generic-password -s "$service" -a "$USER" -w "$KEYCHAIN_PASSWORD" >/dev/null 2>&1 || return 1
    fi

    echo "==> Provisioning persistent 10-year local signing certificate (${SIGNER_NAME})..." >&2
    local TMP_CERT_DIR
    TMP_CERT_DIR="$(mktemp -d)"
    trap 'rm -rf "${TMP_CERT_DIR}"' RETURN

    cat > "${TMP_CERT_DIR}/openssl.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = codesign_ext
prompt = no

[dn]
CN = ${SIGNER_NAME}
O = OpenScepter Local Development

[codesign_ext]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
EOF

    openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
        -keyout "${TMP_CERT_DIR}/key.pem" \
        -out "${TMP_CERT_DIR}/cert.pem" \
        -config "${TMP_CERT_DIR}/openssl.cnf" >/dev/null 2>&1

    if ! openssl pkcs12 -export -legacy \
        -inkey "${TMP_CERT_DIR}/key.pem" \
        -in "${TMP_CERT_DIR}/cert.pem" \
        -out "${TMP_CERT_DIR}/signer.p12" \
        -passout "pass:${KEYCHAIN_PASSWORD}" >/dev/null 2>&1; then
        openssl pkcs12 -export \
            -inkey "${TMP_CERT_DIR}/key.pem" \
            -in "${TMP_CERT_DIR}/cert.pem" \
            -out "${TMP_CERT_DIR}/signer.p12" \
            -passout "pass:${KEYCHAIN_PASSWORD}" >/dev/null 2>&1
    fi

    mkdir -p "$(dirname "${SIGNING_KEYCHAIN}")"
    if [[ ! -f "${SIGNING_KEYCHAIN}" ]]; then
        security create-keychain -p "${KEYCHAIN_PASSWORD}" "${SIGNING_KEYCHAIN}" >/dev/null 2>&1
        security set-keychain-settings -lut 21600 "${SIGNING_KEYCHAIN}" >/dev/null 2>&1 || true
    fi
    security unlock-keychain -p "${KEYCHAIN_PASSWORD}" "${SIGNING_KEYCHAIN}" >/dev/null 2>&1

    # Add signing keychain to user search list without dropping existing keychains
    local EXISTING_KCS=()
    while IFS= read -r kc; do
        kc="${kc//\"/}"
        kc="${kc#"${kc%%[![:space:]]*}"}"
        [[ -n "${kc}" ]] && EXISTING_KCS+=("${kc}")
    done < <(security list-keychains -d user)

    local ALREADY_LISTED=0
    for kc in "${EXISTING_KCS[@]}"; do
        if [[ "${kc}" == "${SIGNING_KEYCHAIN}" ]]; then
            ALREADY_LISTED=1
            break
        fi
    done
    if [[ "${ALREADY_LISTED}" -eq 0 ]]; then
        security list-keychains -d user -s "${EXISTING_KCS[@]}" "${SIGNING_KEYCHAIN}" >/dev/null 2>&1 || true
    fi

    security import "${TMP_CERT_DIR}/signer.p12" \
        -k "${SIGNING_KEYCHAIN}" \
        -P "${KEYCHAIN_PASSWORD}" \
        -T /usr/bin/codesign \
        -T /usr/bin/security >/dev/null 2>&1

    security set-key-partition-list \
        -S apple-tool:,apple:,codesign: \
        -s -k "${KEYCHAIN_PASSWORD}" \
        "${SIGNING_KEYCHAIN}" >/dev/null 2>&1 || true

    CERT_SHA1="$(security find-identity -v -p codesigning "${SIGNING_KEYCHAIN}" 2>/dev/null \
        | awk -v name="${SIGNER_NAME}" '$0 ~ name { print $2; exit }')"
    if [[ -z "${CERT_SHA1}" ]]; then
        CERT_SHA1="$(security find-certificate -c "${SIGNER_NAME}" -Z "${SIGNING_KEYCHAIN}" 2>/dev/null \
            | awk '/SHA-1 hash:/ { print $3; exit }')"
    fi

    echo "${CERT_SHA1}"
}

sign_bundle() {
    codesign --force "$@" "$HOOK" &&
        codesign --verify --strict "$HOOK" &&
        codesign --force "$@" "$APP_BUNDLE"
}

if [[ "$identity" == - ]]; then
    sign_bundle --sign - --timestamp=none
elif [[ -n "$identity" ]]; then
    sign_release "$identity" "$HOOK" --options runtime
    sign_release "$identity" "$APP_BUNDLE" --options runtime \
        --entitlements "${ROOT_DIR}/scripts/OpenScepter.entitlements"
    verify_release "$HOOK"
    verify_release "$APP_BUNDLE" "$ROOT_DIR/scripts/OpenScepter.entitlements"
else
    CERT_SHA1="$(ensure_persistent_local_signer || true)"
    if [[ -n "${CERT_SHA1}" ]]; then
        echo "==> Signing ${APP_BUNDLE} with persistent certificate (${SIGNER_NAME})..."
        if ! sign_bundle --keychain "$SIGNING_KEYCHAIN" --sign "$CERT_SHA1"; then
            echo "Warning: Persistent certificate signing failed; falling back to ad-hoc signature."
            sign_bundle --sign -
        fi
    else
        echo "Warning: Could not provision local signing certificate; falling back to ad-hoc signature."
        sign_bundle --sign -
    fi
fi

echo "==> Verifying code signature..."
codesign --verify --deep --strict --verbose=2 "${APP_BUNDLE}"

echo "==> Done! App bundle created at: ${APP_BUNDLE}"
