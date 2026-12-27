#!/usr/bin/env bash
# Run on the build Mac, either directly or with iOS/scripts/mini.
set -euo pipefail
cd "$(dirname "$0")/.."
mode=${1:-sim}
version=$(cat ../VERSION)
base="$(cd .. && pwd)/build"
number=${2:-}
usage() {
  echo "usage: $0 sim | test SIMULATOR-ID | performance SIMULATOR-ID | profile | archive [BUILD] | validate BUILD | upload BUILD | status [BUILD]" >&2
  exit 64
}

case "$mode" in
  sim|test|performance|archive) xcodegen generate --quiet ;;
  profile|validate|upload|status) ;;
  *) usage ;;
esac
common=(-project Angl.xcodeproj -scheme Angl -derivedDataPath "$base/DerivedData" MARKETING_VERSION="$version")
case "$mode" in
  sim) exec xcodebuild "${common[@]}" -destination 'generic/platform=iOS Simulator' build ;;
  performance)
    [[ -n "$number" ]] || usage
    exec xcodebuild "${common[@]}" -destination "platform=iOS Simulator,id=$number" \
      -configuration Release ONLY_ACTIVE_ARCH=YES ENABLE_TESTABILITY=YES -parallel-testing-enabled NO \
      -only-testing:AnglTests/BrowserPerformanceTests test ;;
  test)
    [[ -n "$number" ]] || usage
    exec xcodebuild "${common[@]}" -destination "platform=iOS Simulator,id=$number" \
      -parallel-testing-enabled NO test ;;
esac
signing=${SIGNING_DIR:-"$HOME/.herdwick-signing"}
if [[ -z ${ASC_KEY_ID:-} || -z ${ASC_ISSUER_ID:-} ]]; then
  # shellcheck disable=SC1091
  source "$signing/asc.env"
fi
export ASC_KEY_ID ASC_ISSUER_ID
case "$mode" in
  profile|status) exec node scripts/asc.mjs "$mode" "$number" ;;
  archive) number=${number:-$(date -u +%Y%m%d%H%M)} ;;
esac
[[ "$number" =~ ^[0-9]+$ ]] || usage
folder="$base/signed/$number"
ipa="$folder/export/Angl.ipa"
if [[ "$mode" == archive ]]; then
  node scripts/asc.mjs profile
  if [[ -e "$folder" ]]; then echo "Build directory already exists at $folder" >&2; exit 1; fi
  mkdir -p "$folder"
  if [[ -f "$signing/keychain-pass" ]]; then
    security unlock-keychain -p "$(<"$signing/keychain-pass")" \
      "${SIGNING_KEYCHAIN:-$HOME/Library/Keychains/herdwick-build.keychain-db}"
  fi
  xcodebuild "${common[@]}" -destination 'generic/platform=iOS' -configuration Release \
    -archivePath "$folder/Angl.xcarchive" CURRENT_PROJECT_VERSION="$number" archive
  app="$folder/Angl.xcarchive/Products/Applications/Angl.app"
  codesign --verify --strict "$app"
  [[ $(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist") == dev.btuckerc.angl ]]
  [[ $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Info.plist") == "$version" ]]
  [[ $(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Info.plist") == "$number" ]]
  # Apple rsync launches a second rsync via PATH. Both must support -E.
  PATH="/usr/bin:/bin:/usr/sbin:/sbin:$PATH" xcodebuild -exportArchive -archivePath "$folder/Angl.xcarchive" \
    -exportOptionsPlist ExportOptions.plist -exportPath "$folder/export"
  (cd "$folder" && shasum -a 256 export/Angl.ipa > Angl.sha256)
  echo "Signed build $number at $ipa"
  exit
fi
(cd "$folder" && shasum -a 256 -c Angl.sha256)
auth=(--api-key "$ASC_KEY_ID" --api-issuer "$ASC_ISSUER_ID")
case "$mode" in
  validate) exec xcrun altool --validate-app "$ipa" "${auth[@]}" ;;
  upload) exec xcrun altool --upload-package "$ipa" "${auth[@]}" ;;
esac
