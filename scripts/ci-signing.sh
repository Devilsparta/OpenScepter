#!/bin/bash
set +x
set -euo pipefail
umask 077

fail() { echo "$1" >&2; exit 1; }
base=${RUNNER_TEMP:-/tmp}

cleanup() {
  local dir=${CI_SIGNING_TEMP_DIR:-} kc=${SIGNING_KEYCHAIN_PATH:-}
  [[ -n "$dir" ]] || return 0
  # Never recursively remove an arbitrary path supplied via the environment.
  [[ "$dir" == "$base"/ci-signing-* && "${dir##*/}" =~ ^ci-signing-[0-9]+$ &&
     "${dir%/*}" == "$base" && ! -L "$dir" ]] || return 1
  if [[ "$kc" == "$dir/release.keychain-db" && -f "$kc" && ! -L "$kc" ]]; then
    security delete-keychain "$kc" >/dev/null 2>&1 || true
  fi
  rm -rf "$dir"
}

case "${1:-}" in
  cleanup) cleanup; exit 0 ;;
  setup) ;;
  *) fail "Usage: ci-signing.sh setup|cleanup" ;;
esac

for var in APPLE_DEVELOPER_ID_P12_BASE64 APPLE_DEVELOPER_ID_P12_PASSWORD \
           APPLE_SIGNING_IDENTITY APPLE_NOTARY_API_KEY_P8_BASE64 \
           APPLE_NOTARY_KEY_ID APPLE_NOTARY_ISSUER_ID; do
  [[ -n "${!var:-}" ]] || fail "Missing required signing configuration: $var"
  export -n "$var"
done
[[ "$APPLE_SIGNING_IDENTITY" =~ ^[[:xdigit:]]{40}$ ]] || fail "Expected a SHA-1 identity."
[[ "$base" == /* && "$base" != *$'\n'* && "$base" != *$'\r'* ]] || fail "Invalid temporary root."
if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
  : "${GITHUB_ENV:?Missing Actions environment file}"
fi

CI_SIGNING_TEMP_DIR="$base/ci-signing-$$"
dir=$CI_SIGNING_TEMP_DIR
SIGNING_KEYCHAIN_PATH="$dir/release.keychain-db"
APPLE_NOTARY_KEY_PATH="$dir/notary.p8"
kc=$SIGNING_KEYCHAIN_PATH
mkdir -m 700 "$dir"
trap cleanup EXIT
chmod 700 "$dir"
KC_PW=$(openssl rand -hex 32)
if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
  printf '::add-mask::%s\n' "$KC_PW"
fi
[[ "${#KC_PW}" == 64 ]] || fail "Keychain password generation failed."

printf '%s' "$APPLE_DEVELOPER_ID_P12_BASE64" | base64 -D > "$dir/cert.p12" 2>/dev/null
printf '%s' "$APPLE_NOTARY_API_KEY_P8_BASE64" | base64 -D > "$APPLE_NOTARY_KEY_PATH" 2>/dev/null
unset APPLE_DEVELOPER_ID_P12_BASE64 APPLE_NOTARY_API_KEY_P8_BASE64
[[ -s "$dir/cert.p12" && -s "$APPLE_NOTARY_KEY_PATH" ]] || fail "Empty signing material."
chmod 600 "$dir/cert.p12" "$APPLE_NOTARY_KEY_PATH"

# Capture before creation. Keep each quoted path (including spaces) as one argument.
existing=$(security list-keychains -d user 2>/dev/null)
search=("$kc")
while IFS= read -r line; do
  [[ -n "$line" ]] || continue
  [[ "$line" =~ ^[[:space:]]*\"(.*)\"[[:space:]]*$ ]] || fail "Unexpected keychain list format."
  search+=("${BASH_REMATCH[1]}")
done <<< "$existing"

# Suppress native diagnostics, which can repeat arguments or certificate metadata.
secure() {
  security "$@" >/dev/null 2>&1 || fail "Keychain operation failed: $1"
}
secure create-keychain -p "$KC_PW" "$kc"
secure set-keychain-settings -lut 3600 "$kc"
secure unlock-keychain -p "$KC_PW" "$kc"
secure list-keychains -d user -s "${search[@]}"
secure import "$dir/cert.p12" -k "$kc" -P "$APPLE_DEVELOPER_ID_P12_PASSWORD" -T /usr/bin/codesign
unset APPLE_DEVELOPER_ID_P12_PASSWORD
secure set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KC_PW" "$kc"
rm -f "$dir/cert.p12"
unset KC_PW

if ! security find-identity -v -p codesigning "$kc" 2>/dev/null |
  EXPECTED="$APPLE_SIGNING_IDENTITY" awk '
    toupper($2) == toupper(ENVIRON["EXPECTED"]) { found = 1 }
    END { exit !found }'; then
  fail "Valid signing identity missing from ephemeral keychain."
fi

for var in SIGNING_KEYCHAIN_PATH APPLE_NOTARY_KEY_PATH CI_SIGNING_TEMP_DIR; do
  if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
    printf '%s=%s\n' "$var" "${!var}" >> "$GITHUB_ENV"
  else
    printf 'export %s=%q\n' "$var" "${!var}"
  fi
done
trap - EXIT
