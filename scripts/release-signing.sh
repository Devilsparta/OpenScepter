#!/bin/bash
# Sourced by the build and packaging scripts. Never log the supplied identity.
set +x
set -euo pipefail

require_identity() {
  if [[ -z "$1" || "$1" == - ]]; then
    echo "Developer ID signing identity required." >&2
    exit 1
  fi
}

sign_release() {
  local identity=$1 item=$2
  shift 2
  require_identity "$identity"
  local args=(--force --sign "$identity" --timestamp)
  if [[ -n "${SIGNING_KEYCHAIN_PATH:-}" ]]; then
    args+=(--keychain "$SIGNING_KEYCHAIN_PATH")
  fi
  codesign "${args[@]}" "$@" "$item" >/dev/null 2>&1 || {
    echo "Developer ID signing failed for $item" >&2
    exit 1
  }
}

verify_release() {
  local item=$1 expected=${2:-} details
  codesign --verify --strict --verbose=2 "$item"
  details=$(codesign -dvv "$item" 2>&1)
  if ! grep -q '^Authority=Developer ID Application:' <<< "$details" ||
     ! grep -Fxq 'TeamIdentifier=AK9547694P' <<< "$details" ||
     ! grep -q '^Timestamp=.' <<< "$details"; then
    echo "Expected a timestamped Developer ID Application signature for $item" >&2
    exit 1
  fi
  [[ "$item" != *.dmg ]] || return 0
  grep -Fq 'flags=0x10000(runtime)' <<< "$details" || {
    echo "Hardened Runtime missing for $item" >&2
    exit 1
  }
  # Require exactly the audited set, including no get-task-allow on any executable.
  codesign -d --entitlements - --xml "$item" 2>/dev/null | python3 -c '
import plistlib, sys
raw = sys.stdin.buffer.read()
actual = plistlib.loads(raw) if raw else {}
expected = plistlib.load(open(sys.argv[1], "rb")) if sys.argv[1] else {}
if "com.apple.security.get-task-allow" in actual or actual != expected:
    sys.exit("Unexpected release entitlements")
' "$expected"
}
