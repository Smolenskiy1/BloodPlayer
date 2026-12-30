#!/bin/bash
# Builds out/bloodPlayer.app: the program, its fonts, its icon, and a stable ad-hoc signature.
set -e
cd "$(dirname "$0")/../.."; [ -f env.sh ] && source env.sh
if [ "$1" = swap ]; then
  [ -d out/bloodPlayer-next.app ] || { echo "nothing waits to be put in place"; exit 1; }
  if pgrep -x bloodPlayer > /dev/null; then echo "bloodPlayer is still running"; exit 1; fi
  rm -rf out/bloodPlayer.app; mv out/bloodPlayer-next.app out/bloodPlayer.app; echo "out/bloodPlayer.app is the new one"; exit
fi
id=com.bloodplayer.macos; version=1.0.0; new=out/.bloodPlayer.app; app=out/bloodPlayer.app; tmp=$(mktemp -d); trap 'rm -rf "$tmp" "$new"' EXIT
rm -rf "$new"; mkdir -p "$new/Contents/MacOS" "$new/Contents/Resources/fonts"
blood build --release --opt z --lto full bloodplayer.main -o "$new/Contents/MacOS/bloodPlayer"
chmod 755 "$new/Contents/MacOS/bloodPlayer"
cp app/bloodplayer/fonts/*.ttf app/bloodplayer/fonts/*.txt "$new/Contents/Resources/fonts/"

# Bundle licences of included components.
{ [ -f NOTICE ] && cat NOTICE; for f in LICENSE vorbis/NOTICE app/bloodplayer/NOTICE app/bloodplayer/fonts/*-OFL.txt licenses/*; do [ -f "$f" ] && { printf '\n\n======== %s ========\n\n' "$f"; cat "$f"; }; done; } > "$new/Contents/Resources/NOTICES.txt"
[ -f app/bloodplayer/mac/Credits.rtf ] && cp app/bloodplayer/mac/Credits.rtf "$new/Contents/Resources/"

# Reuse existing icon if present.
icon=app/bloodplayer/icon.icns
if [ -f "$icon" ]; then
  cp "$icon" "$new/Contents/Resources/bloodPlayer.icns"
fi

cat > "$new/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$id</string>
  <key>CFBundleName</key><string>bloodPlayer</string>
  <key>CFBundleDisplayName</key><string>bloodPlayer</string>
  <key>CFBundleExecutable</key><string>bloodPlayer</string>
  <key>CFBundleIconFile</key><string>bloodPlayer</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSEnvironment</key><dict><key>MallocSpaceEfficient</key><string>1</string></dict>
  <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
  <key>LSMultipleInstancesProhibited</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>© 2026 bloodPlayer. MIT License.</string>
</dict></plist>
P

xattr -cr "$new" 2>/dev/null || true
sign() {
  if security find-identity -p codesigning | grep -q '"bloodPlayer Local"'; then codesign --force --deep --sign "bloodPlayer Local" --identifier "$1" "$2"
  else codesign --force --deep --sign - --identifier "$1" -r="designated => identifier \"$1\"" "$2"; fi
}
sign "$id" "$new"
codesign --verify --strict --deep "$new"
if pgrep -x bloodPlayer > /dev/null; then
  rm -rf out/bloodPlayer-next.app; mv "$new" out/bloodPlayer-next.app
  echo "bloodPlayer is running: the new one is out/bloodPlayer-next.app. Close bloodPlayer and run: $0 swap"; exit
fi
rm -rf "$app" out/bloodPlayer-next.app; mv "$new" "$app"
echo "$app  $(du -sh "$app" | cut -f1)"
