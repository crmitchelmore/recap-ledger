#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mode="${1:-run}"
app="$PWD/dist/Recap Ledger.app"
id="org.recapledger.desktop"
if [[ "$mode" != --build ]]; then
  if pgrep -x RecapLedger >/dev/null; then
    echo "Quit the running Recap Ledger app before relaunching." >&2
    exit 1
  fi
fi
swift build --package-path macOS -c release -j 4
bin="$(swift build --package-path macOS -c release --show-bin-path)/RecapLedger"
mkdir -p dist
stage="$(mktemp -d "$PWD/dist/package.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
dest="$stage/Recap Ledger.app/Contents"
mkdir -p "$dest/MacOS" "$dest/Resources/recap_ledger"
install -m 755 "$bin" "$dest/MacOS/RecapLedger"
for module in __init__ __main__ desktop destinations ledger notion private_io provenance recaps schedule; do
  install -m 644 "recap_ledger/$module.py" "$dest/Resources/recap_ledger/"
done
cp LICENSE "$dest/Resources/"
mkdir "$stage/Icon.iconset"
xcrun swift script/icon.swift "$stage/Icon.iconset"
iconutil -c icns "$stage/Icon.iconset" -o "$dest/Resources/RecapLedger.icns"
cat >"$dest/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleURLTypes</key><array><dict><key>CFBundleURLSchemes</key><array><string>org.recapledger.desktop</string></array></dict></array>
<key>CFBundleIconFile</key><string>RecapLedger</string>
<key>CFBundleExecutable</key><string>RecapLedger</string>
<key>CFBundleIdentifier</key><string>$id</string>
<key>CFBundleName</key><string>Recap Ledger</string>
<key>CFBundleShortVersionString</key><string>2.2.0</string>
<key>CFBundleVersion</key><string>220</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
codesign -s - --force "$stage/Recap Ledger.app"
codesign --verify --strict "$stage/Recap Ledger.app"
if [[ -d "$app" ]]; then mv "$app" "$stage/Previous.app"; fi
mv "$stage/Recap Ledger.app" "$app"

launch_app="$app"
if [[ -z "${CI:-}" ]]; then
  if [[ -w "/Applications" ]]; then
    apps_dir="/Applications"
  else
    apps_dir="$HOME/Applications"
    mkdir -p "$apps_dir"
  fi
  installed="$apps_dir/Recap Ledger.app"
  install_tmp="$apps_dir/.Recap Ledger.app.staging.$$"
  rm -rf "$install_tmp"
  ditto "$app" "$install_tmp"
  rm -rf "$installed"
  mv "$install_tmp" "$installed"
  codesign --verify --strict "$installed"
  # Remove stale duplicate in ~/Applications if we installed into /Applications.
  if [[ "$apps_dir" == "/Applications" && -d "$HOME/Applications/Recap Ledger.app" ]]; then
    rm -rf "$HOME/Applications/Recap Ledger.app"
  fi
  launch_app="$installed"
fi

case "$mode" in
  --build) echo "$launch_app";;
  run) open "$launch_app";;
  --verify) open -n "$launch_app" --args --demo; sleep 2; pgrep -x RecapLedger >/dev/null;;
  --demo) open -n "$launch_app" --args --demo;;
  --debug) lldb -- "$launch_app/Contents/MacOS/RecapLedger";;
  --telemetry|--logs) open "$launch_app"; /usr/bin/log stream --info --style compact --predicate 'process == "RecapLedger"';;
  *) exit 2;;
esac
