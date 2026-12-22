#!/usr/bin/env bash
set -euo pipefail
root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
output="${CODEFOLIO_MAC_OUTPUT_DIR:-$root/dist}"
app="$output/Codefolio.app"
name=CodefolioMac
bundle=app.codefolio.native.mac
version="${CODEFOLIO_MAC_VERSION:-2.11.0}"
build="${CODEFOLIO_MAC_BUILD:-48}"
identity="${CODEFOLIO_CODESIGN_IDENTITY:--}"
feed="${CODEFOLIO_UPDATE_FEED_URL:-}"
public_key="${CODEFOLIO_UPDATE_PUBLIC_KEY:-$(cat "$root/resources/UpdatePublicKey.txt")}"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ || ! "$build" =~ ^[1-9][0-9]*$ ]]; then
  printf '%s\n' 'Expected a version such as 2.2.0 and a positive integer build number.' >&2
  exit 2
fi
if [[ "$(printf '%s' "$public_key" | /usr/bin/base64 -D | wc -c | tr -d ' ')" != 32 ]]; then
  printf '%s\n' 'Expected a base64-encoded Sparkle Ed25519 public key.' >&2
  exit 2
fi
if [[ -n "$feed" && ! "$feed" =~ ^https://[^/?#@[:space:]]+(/[^#[:space:]]*)?$ ]]; then
  printf '%s\n' 'Expected an HTTPS appcast URL.' >&2
  exit 2
fi

build_args=(--package-path "$root" -c release --arch arm64 --arch x86_64)
swift build "${build_args[@]}"
bin="$(swift build "${build_args[@]}" --show-bin-path)/$name"
framework="$(find "$root/.build/artifacts" -name Sparkle.framework -type d -print -quit)"
if [[ ! -f "$framework/Versions/B/Sparkle" ]]; then
  printf '%s\n' 'The Sparkle framework is missing from the SwiftPM build.' >&2
  exit 1
fi

mkdir -p "$output"
stage="$(mktemp -d "$output/.build-codefolio.XXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
staged_app="$stage/Codefolio.app"
mkdir -p "$staged_app/Contents/"{MacOS,Resources,Frameworks,Helpers}
install -m 0644 "$root/resources/Codefolio.icns" "$staged_app/Contents/Resources/"
install -m 0755 "$bin" "$staged_app/Contents/MacOS/$name"
install -m 0755 "$(dirname "$bin")/codefolio" "$staged_app/Contents/Helpers/"
ditto "$(dirname "$bin")/ZIPFoundation_ZIPFoundation.bundle" "$staged_app/Contents/Resources/ZIPFoundation_ZIPFoundation.bundle"
ditto "$root/plugins" "$staged_app/Contents/Resources/Plugins"
bash "$root/script/package_launchers.sh" "$staged_app/Contents/Resources/Launchers"
embedded="$staged_app/Contents/Frameworks/Sparkle.framework"
ditto "$framework" "$embedded"
for binary in "$staged_app/Contents/MacOS/$name" "$staged_app/Contents/Helpers/codefolio" \
    "$embedded/Versions/B/Sparkle" "$embedded/Versions/B/Autoupdate" \
    "$embedded/Versions/B/Updater.app/Contents/MacOS/Updater" \
    "$embedded"/Versions/B/XPCServices/*.xpc/Contents/MacOS/*; do
  slices=" $(lipo -archs "$binary") "
  if [[ "$slices" != *" arm64 "* || "$slices" != *" x86_64 "* ]]; then
    printf 'Missing universal architecture in %s (%s)\n' "$binary" "$slices" >&2
    exit 1
  fi
done
plist="$staged_app/Contents/Info.plist"
cat >"$plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Codefolio</string>
  <key>CFBundleExecutable</key><string>$name</string>
  <key>CFBundleIdentifier</key><string>$bundle</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleIconFile</key><string>Codefolio</string>
  <key>CFBundleVersion</key><string>$build</string>
  <key>CFBundleURLTypes</key>
  <array><dict>
    <key>CFBundleURLName</key><string>app.codefolio.snippet</string>
    <key>CFBundleURLSchemes</key><array><string>codefolio</string></array>
  </dict></array>
  <key>CFBundleDocumentTypes</key>
  <array><dict>
    <key>CFBundleTypeName</key><string>Codefolio Library</string>
    <key>CFBundleTypeRole</key><string>Editor</string>
    <key>LSHandlerRank</key><string>Owner</string>
    <key>LSItemContentTypes</key><array><string>app.codefolio.library</string></array>
  </dict><dict>
    <key>CFBundleTypeName</key><string>Codefolio Library Backup</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>Owner</string>
    <key>LSItemContentTypes</key><array><string>app.codefolio.library-backup</string></array>
  </dict></array>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSLocalNetworkUsageDescription</key><string>Codefolio 通过本地网络连接您配置的 WebDAV 或模型服务。</string>
  <!-- WebDAV endpoints can use user-supplied HTTP hostnames. -->
  <key>NSAppTransportSecurity</key>
  <dict><key>NSAllowsArbitraryLoads</key><true/></dict>
  <key>SUEnableAutomaticChecks</key><true/>
  <key>SUAllowsAutomaticUpdates</key><false/>
  <key>SUVerifyUpdateBeforeExtraction</key><true/>
  <key>SURequireSignedFeed</key><true/>
  <key>SUSignedFeedFailureExpirationInterval</key><integer>0</integer>
  <key>UTExportedTypeDeclarations</key>
  <array><dict>
    <key>UTTypeIdentifier</key><string>app.codefolio.snippet-identifiers</string>
    <key>UTTypeConformsTo</key><array><string>public.data</string></array>
    <key>UTTypeDescription</key><string>Codefolio snippet identifiers</string>
  </dict><dict>
    <key>UTTypeIdentifier</key><string>app.codefolio.library</string>
    <key>UTTypeConformsTo</key><array><string>public.data</string></array>
    <key>UTTypeDescription</key><string>Codefolio Library</string>
    <key>UTTypeTagSpecification</key><dict>
      <key>public.filename-extension</key><array><string>codefoliodb</string></array>
    </dict>
  </dict><dict>
    <key>UTTypeIdentifier</key><string>app.codefolio.library-backup</string>
    <key>UTTypeConformsTo</key><array><string>public.zip-archive</string></array>
    <key>UTTypeDescription</key><string>Codefolio Library Backup</string>
    <key>UTTypeTagSpecification</key><dict>
      <key>public.filename-extension</key><array><string>codefoliolibrary</string></array>
    </dict>
  </dict></array>
</dict></plist>
PLIST
plutil -insert SUPublicEDKey -string "$public_key" "$plist"
if [[ -n "$feed" ]]; then plutil -insert SUFeedURL -string "$feed" "$plist"; fi
plutil -lint "$plist"

if [[ "$identity" == "-" ]]; then
  codesign --force --sign - "$staged_app/Contents/Helpers/codefolio"
  codesign --force --sign - "$staged_app"
else
  # Sign code from the inside out so hardened runtime can load its own team’s framework.
  sign=(codesign --force --timestamp --options runtime --sign "$identity")
  sparkle_version="$embedded/Versions/B"
  for helper in "$sparkle_version"/XPCServices/*.xpc "$sparkle_version/Autoupdate" "$sparkle_version/Updater.app"; do
    "${sign[@]}" --preserve-metadata=entitlements,flags "$helper"
  done
  "${sign[@]}" "$sparkle_version"
  "${sign[@]}" "$staged_app/Contents/Helpers/codefolio"
  "${sign[@]}" "$staged_app"
fi
codesign --verify --deep --strict "$staged_app"

if [[ -e "$app" ]] && pid="$(pgrep -f "^$app/Contents/MacOS/$name( |$)" || true)" && [[ -n "$pid" ]]; then
  kill -TERM "$pid"
fi
if [[ -e "$app" ]]; then mv "$app" "$stage/previous.app"; fi
if ! mv "$staged_app" "$app"; then
  if [[ -e "$stage/previous.app" ]]; then mv "$stage/previous.app" "$app"; fi
  exit 1
fi
case "${1:-run}" in
  run) open -n "$app" ;;
  --build) codesign --verify --strict "$app" ;;
  --debug) lldb -- "$app/Contents/MacOS/$name" ;;
  --logs|--telemetry)
    open -n "$app"
    log stream --style compact --predicate "process == \"$name\""
    ;;
  --verify)
    codesign --verify --strict "$app"
    open -n "$app"
    sleep 2
    pgrep -f "^$app/Contents/MacOS/$name( |$)"
    ;;
  *) printf '%s\n' 'usage: build_and_run.sh [--build|--debug|--logs|--telemetry|--verify]' >&2; exit 2 ;;
esac
