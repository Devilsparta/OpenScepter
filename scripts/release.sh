#!/bin/bash
set +x
set -euo pipefail
umask 077

APP=OpenScepter
SLUG=open-scepter
REPO=Devilsparta/$APP
fail() { echo "$1" >&2; exit 1; }
usage() { fail "Usage: ./scripts/release.sh <version> [--yes] [--env-file <path>] [--skip-tap]"; }

# 1. Pre-flight. Resolve a relative env file against the caller's directory.
[[ $# -gt 0 ]] || usage
VERSION=${1#v}
shift
[[ $VERSION =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || usage
tag=v$VERSION
yes=0
skip_tap=0
config=${RELEASE_ENV_FILE:-$HOME/.config/devilsparta-release/$SLUG.env}
explicit=0
while (( $# )); do
  case "$1" in
    --yes) yes=1 ;;
    --skip-tap) skip_tap=1 ;;
    --env-file) [[ $# -ge 2 && -n $2 ]] || usage; config=$2; explicit=1; shift ;;
    *) usage ;;
  esac
  shift
done
[[ $config == /* ]] || config=$PWD/$config
cd "$(dirname "$0")/.."
unset GH_DEBUG
export GH_PROMPT_DISABLED=1 GH_NO_UPDATE_NOTIFIER=1
for tool in git gh swift codesign xcrun shasum ruby jq security spctl python3 curl ditto; do
  command -v "$tool" >/dev/null || fail "Missing tool: $tool"
done

# Fail closed on API/auth/network errors. Repeat just before changing remote refs.
unpublished() {
  local result
  if result=$(gh release view "$tag" --repo "$REPO" --json id 2>&1); then
    fail "Release $tag already exists. Refusing to overwrite it."
  fi
  [[ $result == "release not found" ]] || fail "Cannot confirm release availability on GitHub."
}
unpublished
gh repo view "$REPO" --json visibility -q .visibility | grep -qx PUBLIC || fail "Expected a public repository."

# Parse literal assignments only. Check the opened file, never execute it.
if [[ -e $config || -L $config || $explicit == 1 ]]; then
  [[ -f $config && ! -L $config ]] || fail "Missing or symlinked env file."
  settings=$(ruby -rshellwords -e '
    File.open(ARGV.fetch(0), File::RDONLY | File::NOFOLLOW) do |f|
      st = f.stat
      abort unless st.file? && st.owned? && (st.mode & 0077).zero?
      f.each_line do |line|
        next if line.match?(/\A\s*(#|$)/)
        words = Shellwords.split(line)
        words.shift if words.first == "export"
        abort unless words.length == 1 && !words.first.include?("\0")
        puts words.first
      end
    end
  ' "$config" 2>/dev/null) || fail "Invalid env file. Use owner-only permissions (chmod 600) and literal assignments."
  while IFS= read -r entry; do
    case "$entry" in
      APPLE_SIGNING_IDENTITY=*|CODESIGN_IDENTITY=*|APPLE_NOTARY_KEY_PATH=*|APPLE_NOTARY_KEY_ID=*|APPLE_NOTARY_ISSUER_ID=*|NOTARY_KEYCHAIN_PROFILE=*|HOMEBREW_TAP_DIR=*)
        printf -v "${entry%%=*}" '%s' "${entry#*=}" ;;
      '') ;;
      *) fail "Unsupported env file setting." ;;
    esac
  done <<< "$settings"
  unset settings entry
fi
# Keep credentials out of unrelated subprocesses.
export -n APPLE_SIGNING_IDENTITY CODESIGN_IDENTITY APPLE_NOTARY_KEY_PATH APPLE_NOTARY_KEY_ID APPLE_NOTARY_ISSUER_ID NOTARY_KEYCHAIN_PROFILE
developer=${DEVELOPER_DIR:-$(xcode-select -p 2>/dev/null || true)}
testing=Platforms/MacOSX.platform/Developer/Library/Frameworks/Testing.framework
if [[ $developer != *.app/Contents/Developer || ! -d $developer/$testing ]] || ! xcrun --find notarytool >/dev/null 2>&1; then
  developer=/Applications/Xcode.app/Contents/Developer
fi
export DEVELOPER_DIR=$developer
[[ -d $developer/$testing ]] && xcrun --find notarytool >/dev/null 2>&1 &&
  xcrun --find stapler >/dev/null 2>&1 || fail "Full Xcode with Swift Testing and notarization tools required."

check_tree() {
  local dir=$1 repo=$2 url state mode
  [[ -d $dir/.git || -f $dir/.git ]] || fail "Missing checkout for $repo."
  for mode in fetch push; do
    if [[ $mode == push ]]; then url=$(git -C "$dir" remote get-url --push --all origin)
    else url=$(git -C "$dir" remote get-url origin); fi
    case "${url%.git}" in
      "git@github.com:$repo"|"https://github.com/$repo"|"ssh://git@github.com/$repo") ;;
      *) fail "Unexpected origin for $repo." ;;
    esac
  done
  [[ $(git -C "$dir" branch --show-current) == main ]] || fail "$repo must be on main."
  state=$(git -C "$dir" status --porcelain)
  [[ -z $state ]] || fail "$repo has uncommitted changes."
}
check_tree . "$REPO"
git fetch origin main --tags
head=$(git rev-parse HEAD)
git merge-base --is-ancestor origin/main "$head" || fail "Local main is behind or diverged."
ahead=$(git rev-list --count origin/main..HEAD)
source_version=$(cat VERSION)
[[ $source_version == "$VERSION" ]] || fail "Source version mismatch."
[[ -n ${APPLE_SIGNING_IDENTITY:-} ]] || fail "Set APPLE_SIGNING_IDENTITY."
security find-identity -v -p codesigning 2>/dev/null |
  SIGN_ID="$APPLE_SIGNING_IDENTITY" ruby -e '
    id = ENV.fetch("SIGN_ID")
    exit STDIN.readlines.one? { |l|
      m = l.match(/^\s*\d+\)\s+(\h{40}) "(Developer ID Application: .+)"$/)
      m && (m[1].casecmp?(id) || m[2] == id)
    }
  ' 2>/dev/null || fail "Matching Developer ID Application identity unavailable."
if [[ -n ${NOTARY_KEYCHAIN_PROFILE:-} ]]; then
  unset APPLE_NOTARY_KEY_PATH APPLE_NOTARY_KEY_ID APPLE_NOTARY_ISSUER_ID
else
  [[ -s ${APPLE_NOTARY_KEY_PATH:-} && -r $APPLE_NOTARY_KEY_PATH &&
     $APPLE_NOTARY_KEY_PATH == /* && -n ${APPLE_NOTARY_KEY_ID:-} &&
     -n ${APPLE_NOTARY_ISSUER_ID:-} ]] || fail "Missing notarization credentials or unreadable key."
fi

base=$APP-v$VERSION-macos-arm64
dmg=$base.dmg
assets=("$dmg" "$base.zip" SHA256SUMS.txt)
out=dist/release
tap=${HOMEBREW_TAP_DIR:-}
cask=Casks/$SLUG.rb
tap_update=no
check_tap() {
  check_tree "$tap" Devilsparta/homebrew-tap
  [[ -f $tap/$cask && ! -L $tap/$cask ]] || fail "Missing tap cask."
  git -C "$tap" fetch origin main
  git -C "$tap" merge-base --is-ancestor HEAD origin/main || fail "Tap has divergent or unpushed changes."
}
if [[ $skip_tap == 0 && -n $tap ]]; then
  check_tap
  tap_update=yes
fi

# 2. Confirmation.
printf 'Repo: %s\nVersion: %s\nHEAD: %s\nMain commits to push: %s\nAssets: %s\nUpdate tap: %s\n' \
  "$REPO" "$tag" "$head" "$ahead" "${assets[*]}" "$tap_update"
if [[ $yes == 0 ]]; then
  read -r -p 'Proceed? [y/N] ' answer || exit 1
  case "$answer" in [Yy]|[Yy][Ee][Ss]) ;; *) echo "Cancelled."; exit 1 ;; esac
fi
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# 3. Keep raw signing, notary and Gatekeeper diagnostics out of logs.
echo "Testing with warnings as errors..."
swift test -Xswiftc -warnings-as-errors 2>&1 | awk '
  /warning:/ { warnings++ }
  /Executed [0-9]+ tests?[,]? with|Test run with [0-9]+ tests?.* passed/ { summary=$0 }
  END { if (summary) print summary; if (warnings) { print warnings " warnings"; exit 1 } }
' || fail "Tests failed or emitted warnings. Run swift test -Xswiftc -warnings-as-errors for details."
echo "Building and signing with Hardened Runtime..."
export RELEASE_REQUIRE_DEVELOPER_ID=1
APP_VERSION="$VERSION" CODESIGN_IDENTITY="$APPLE_SIGNING_IDENTITY" ./scripts/bundle-app.sh >/dev/null 2>&1 || fail "Signed build failed."
# Verify both executables directly in addition to the bundle signature.
(
  source scripts/release-signing.sh
  verify_release "dist/$APP.app/Contents/MacOS/openscepter-hook"
  verify_release "dist/$APP.app/Contents/MacOS/$APP" scripts/OpenScepter.entitlements
) >/dev/null 2>&1 || fail "Invalid executable signature, runtime, timestamp or entitlements."
echo "Submitting app and DMG to Apple..."
(
  export APPLE_SIGNING_IDENTITY APPLE_NOTARY_KEY_PATH APPLE_NOTARY_KEY_ID APPLE_NOTARY_ISSUER_ID NOTARY_KEYCHAIN_PROFILE
  NOTARIZE_RELEASE=1 CODESIGN_IDENTITY="$APPLE_SIGNING_IDENTITY" ./scripts/package-release.sh "$VERSION"
) >/dev/null 2>&1 || fail "Packaging, notarization or stapling failed."
echo "Apple notarization Accepted for app and DMG."
verify_item() {
  local file=$1
  codesign --verify --deep --strict "$file" >/dev/null 2>&1 || fail "Invalid signature."
  xcrun stapler validate "$file" >/dev/null 2>&1 || fail "Invalid notarization ticket."
  if [[ $file == *.dmg ]]; then
    spctl --assess --type open --context context:primary-signature -vv "$file" >/dev/null 2>&1 || fail "DMG rejected."
  else
    spctl --assess --type execute -vv "$file" >/dev/null 2>&1 || fail "App rejected."
  fi
  echo "${file##*/}: codesign, stapler and Gatekeeper passed."
}
# The packager staples its staging copy. Validate the shipped ZIP and staple the build too.
ditto -x -k "$out/$base.zip" "$tmp/unpacked"
verify_item "$tmp/unpacked/$APP.app"
xcrun stapler staple "dist/$APP.app" >/dev/null 2>&1 || fail "Could not staple the local app."
verify_item "dist/$APP.app"
verify_item "$out/$dmg"
(cd "$out" && shasum -a 256 -c SHA256SUMS.txt)
files=()
for asset in "${assets[@]}"; do
  [[ -s $out/$asset ]] || fail "Missing $asset."
  files+=("$out/$asset")
done

# 4. Publish only the tested commit. Never edit an existing GitHub release.
notes=docs/RELEASE-$VERSION.md
if [[ ! -s $notes ]]; then
  notes=$tmp/notes.md
  cat > "$notes" <<EOF
$APP $tag is Developer ID signed and notarized by Apple.
$APP $tag 已使用 Developer ID 签名并通过 Apple 公证。

Install with Homebrew / 通过 Homebrew 安装

    brew install --cask devilsparta/tap/$SLUG

Download all assets into one folder and verify SHA-256.
将全部附件下载到同一目录后校验 SHA-256。

    shasum -a 256 -c SHA256SUMS.txt
EOF
fi
check_tree . "$REPO"
[[ $(git rev-parse HEAD) == "$head" ]] || fail "HEAD changed during build."
git fetch origin main
git merge-base --is-ancestor origin/main "$head" || fail "Remote main changed during build."
unpublished
if [[ $(git rev-parse origin/main) != "$head" ]]; then git push origin main; fi
unpublished
git tag -fa "$tag" -m "$APP $tag" "$head"
git push --force origin "refs/tags/$tag"
gh release create "$tag" "${files[@]}" --repo "$REPO" --verify-tag --title "$APP $tag" --notes-file "$notes"
echo "Checking public release downloads..."
gh release view "$tag" --repo "$REPO" --json isDraft,isPrerelease |
  jq -e '(.isDraft or .isPrerelease) | not' >/dev/null
gh release download "$tag" --repo "$REPO" --dir "$tmp"
cmp "$out/SHA256SUMS.txt" "$tmp/SHA256SUMS.txt"
(cd "$tmp" && shasum -a 256 -c SHA256SUMS.txt)
verify_item "$tmp/$dmg"

# 5. Update only this cask after the public download passes.
[[ $tap_update == yes ]] || exit 0
digest=$(awk -v file="$dmg" '$2 == file {print $1}' "$out/SHA256SUMS.txt")
[[ $digest =~ ^[0-9a-f]{64}$ ]] || fail "Invalid DMG checksum."
check_tap
cd "$tap"
git pull --ff-only origin main
check_tree . Devilsparta/homebrew-tap
url="https://github.com/$REPO/releases/download/$tag/$dmg"
code=$(curl -fsSLI -o /dev/null -w '%{http_code}' "$url") || fail "Public DMG unavailable."
[[ $code == 200 ]] || fail "Expected HTTP 200 for the public DMG."
echo "Public DMG URL: HTTP 200."
PATH=/usr/bin:/bin ruby - "$cask" "$VERSION" "$digest" "$APP" "$url" <<'RUBY'
path, version, sha, app, url = ARGV
abort if File.symlink?(path)
text = File.read(path)
template = text[/^  url "([^"]+)"$/, 1]
abort "Unexpected cask URL" unless template && template.gsub('#{version}', version) == url
abort unless text.sub!(/^  version "[^"]+"$/, %{  version "#{version}"})
abort unless text.sub!(/^  sha256 "[0-9a-f]{64}"$/, %{  sha256 "#{sha}"})
# Preserve the app-specific paragraphs after the signing notice.
abort unless text.sub!(/^    #{Regexp.escape(app)} is Developer ID signed[^\n]*(?:\n    [^\n]+)*/,
                       "    #{app} is Developer ID signed and notarized by Apple.")
abort if text.match?(/has not been notarized|Open Anyway/i)
File.write(path, text)
RUBY
PATH=/usr/bin:/bin ruby -c "$cask"
git diff --check -- "$cask"
git add -- "$cask"
git commit -m "Update $APP to $VERSION (Apple notarized)" -- "$cask"
git push origin main
