#!/bin/bash
set +x
set -euo pipefail
umask 077

fail() { echo "$1" >&2; exit 1; }
[[ $# == 2 ]] || fail "Usage: notarize-release.sh notarize-app App.app | notarize-dmg File.dmg"
item=$2
case "$1" in
  notarize-app)
    [[ -d "$item" && "$item" == *.app ]] || fail "Expected an app bundle."
    codesign --verify --deep --strict --verbose=2 "$item"
    ;;
  notarize-dmg)
    [[ -f "$item" && "$item" == *.dmg ]] || fail "Expected a disk image."
    codesign --verify --strict --verbose=2 "$item"
    ;;
  *) fail "Unknown notarization target." ;;
esac

if [[ "${GITHUB_ACTIONS:-}" == true || -n "${APPLE_NOTARY_KEY_PATH:-}" ]]; then
  [[ -s "${APPLE_NOTARY_KEY_PATH:-}" && -n "${APPLE_NOTARY_KEY_ID:-}" &&
     -n "${APPLE_NOTARY_ISSUER_ID:-}" ]] || fail "Incomplete notary API credentials."
  auth=(--key "$APPLE_NOTARY_KEY_PATH" --key-id "$APPLE_NOTARY_KEY_ID" --issuer "$APPLE_NOTARY_ISSUER_ID")
elif [[ -n "${NOTARY_KEYCHAIN_PROFILE:-}" ]]; then
  auth=(--keychain-profile "$NOTARY_KEYCHAIN_PROFILE")
else
  fail "A notary API key or local keychain profile is required."
fi
unset APPLE_SIGNING_IDENTITY CODESIGN_IDENTITY APPLE_NOTARY_KEY_ID APPLE_NOTARY_ISSUER_ID NOTARY_KEYCHAIN_PROFILE

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
payload=$item
if [[ "$1" == notarize-app ]]; then
  payload="$work/app.zip"
  ditto -c -k --keepParent "$item" "$payload"
fi

# Even a nonzero exit can include a submission ID. Never print raw service responses.
result="$work/result.json"
rc=0
xcrun notarytool submit "$payload" "${auth[@]}" --wait --output-format json > "$result" 2>/dev/null || rc=$?
if [[ "$rc" != 0 ]] || ! jq -se 'length == 1 and .[0].status == "Accepted"' "$result" >/dev/null 2>&1; then
  if id=$(jq -er '.id | strings | select(test("^[a-zA-Z0-9-]+$"))' "$result" 2>/dev/null); then
    xcrun notarytool log "$id" "${auth[@]}" 2>/dev/null |
      jq -r '"Notary issues: \((.issues // []) | length)",
        (.issues[]? |
          if (.message // "" | test("timestamp"; "i")) then "Check secure timestamp"
          elif (.message // "" | test("hardened runtime"; "i")) then "Check Hardened Runtime"
          elif (.message // "" | test("entitlement"; "i")) then "Check entitlements"
          elif (.message // "" | test("signature|signed"; "i")) then "Check code signature"
          else "Issue code: \((.code | tonumber?) // "unavailable")" end)' >&2 2>/dev/null || true
  fi
  fail "Notarization failed or Apple did not return Accepted."
fi

xcrun stapler staple -v "$item"
xcrun stapler validate -v "$item"
if [[ "$1" == notarize-app ]]; then
  spctl --assess --type execute -vv "$item"
else
  spctl --assess --type open --context context:primary-signature -vv "$item"
fi
