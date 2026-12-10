#!/usr/bin/env bash
set -euo pipefail
root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
output="${1:?Provide the output folder for the launcher plugins}"
for launcher in ztools utools; do
  mkdir -p "$output/$launcher"
  cp "$root/launchers/common/"* "$root/launchers/$launcher/plugin.json" "$output/$launcher/"
  sips -s format png -z 96 96 "$root/resources/Codefolio.icns" --out "$output/$launcher/logo.png" >/dev/null
done
mkdir -p "$output/alfred" "$output/raycast"
/usr/bin/plutil -lint "$root/launchers/alfred/info.plist" >/dev/null
workflow="$(mktemp -d "$output/alfred/.bundle.XXXXXX")"
trap 'rm -rf -- "$workflow"' EXIT
cp "$root/launchers/alfred/info.plist" "$workflow/"
cp "$output/ztools/logo.png" "$workflow/icon.png"
ditto -c -k "$workflow" "$output/alfred/Codefolio.alfredworkflow"
install -m 0755 "$root"/launchers/raycast/*.sh "$output/raycast/"
