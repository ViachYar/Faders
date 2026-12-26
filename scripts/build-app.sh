#!/bin/zsh
# Builds build/Faders.app. "debug" builds quicker; "install" also replaces the copy in /Applications and opens it.
set -euo pipefail
cd "${0:A:h}/.."
config=release
[[ ${1:-} == debug ]] && config=debug
swift build -c $config --product Faders
app=build/Faders.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/AppIcon.icns "$app/Contents/Resources/"
cp "$(swift build -c $config --show-bin-path)/Faders" "$app/Contents/MacOS/"
cp Resources/Info.plist "$app/Contents/"
# Without a certificate macOS would tie the audio permission to this exact build. Naming the identifier as the
# requirement keeps the permission across rebuilds.
codesign --force --sign - --requirements '=designated => identifier "local.faders.app"' "$app"
echo "Built $PWD/$app"
if [[ ${1:-} == install ]]; then
  pkill -x Faders && sleep 1 || true
  rm -rf /Applications/Faders.app
  cp -R "$app" /Applications/
  open /Applications/Faders.app
  echo "Installed /Applications/Faders.app"
fi
