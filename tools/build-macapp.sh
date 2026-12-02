#!/bin/bash
# Builds the Mac app: dist/Install-Haint-Blue-<version>.dmg, holding "Install Haint Blue.app".
# Runs on macOS (Xcode command-line tools). Needs, from tools/build-iso.sh:
#   dist/carrel-os-<version>.iso.sha256       the app checks the download against it
#   dist/carrel-mac-payload-<version>.tar.gz  the installer partition's boot files (inside the app)
# The image itself isn't inside: the app asks haintblue.app for a download link to it (stored in
# Haint Blue's private R2 bucket) and checks what arrives against the fingerprint above.
#
# The app is unsigned (ad-hoc signature only) until there's an Apple Developer ID:
# the first time, open it with right-click → Open.
set -euo pipefail
cd "$(dirname "$0")/.."
V=$(cat VERSION)
OUT=build/macapp
APP="$OUT/Install Haint Blue.app"
die() { printf 'build-macapp: %s\n' "$*" >&2; exit 1; }
sha=$(awk '{print $1}' "dist/carrel-os-$V.iso.sha256" 2>/dev/null) || true
[[ ${#sha} == 64 ]] || die "dist/carrel-os-$V.iso.sha256 missing (build the image first)"
[[ -f dist/carrel-mac-payload-$V.tar.gz ]] || die "dist/carrel-mac-payload-$V.tar.gz missing"

rm -rf "$OUT"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/payload"
sed -e "s/@VERSION@/$V/g" -e "s/@ISO_SHA256@/$sha/" macapp/Info.plist.in > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null

echo "== Compiling (macOS 10.13+, Intel and Apple silicon)"
clang -fobjc-arc -O2 -Wall -mmacosx-version-min=10.13 -arch x86_64 -arch arm64 \
  -framework Cocoa -o "$APP/Contents/MacOS/Install Haint Blue" macapp/main.m

echo "== Resources"
install -m 0755 macapp/carrel-mac-helper "$APP/Contents/Resources/carrel-mac-helper"
cp package/usr/share/plymouth/themes/carrel/logo.png "$APP/Contents/Resources/logo.png"
tar -xzf "dist/carrel-mac-payload-$V.tar.gz" -C "$APP/Contents/Resources/payload"
iconset="$OUT/AppIcon.iconset"; mkdir -p "$iconset"
for s in 16 32 128 256 512; do
  sips -z $s $s macapp/icon.png --out "$iconset/icon_${s}x${s}.png" >/dev/null
  sips -z $((s * 2)) $((s * 2)) macapp/icon.png --out "$iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$APP/Contents/Resources/AppIcon.icns"
# The same ghost on the installer partition, for the Mac's startup-disk picker.
cp "$APP/Contents/Resources/AppIcon.icns" "$APP/Contents/Resources/payload/.VolumeIcon.icns"
codesign --force --deep --sign - "$APP"

echo "== Self-test (checks this Mac, changes nothing)"
"$APP/Contents/MacOS/Install Haint Blue" --selftest > "$OUT/selftest.txt" 2>&1 &
pid=$!
for _ in $(seq 1 120); do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
kill "$pid" 2>/dev/null || true
out=$(cat "$OUT/selftest.txt")
echo "$out"
grep -q '^selftest ok' <<<"$out" || die "self-test failed"
check=$(bash macapp/carrel-mac-helper check)
echo "$check"
for k in model macos supported reason filevault store fs free_gb power existing; do
  grep -q "^$k=" <<<"$check" || die "helper check is missing $k"
done

echo "== Screens (drawn to build/macapp/screens)"
mkdir -p "$OUT/screens"
"$APP/Contents/MacOS/Install Haint Blue" --screenshots "$PWD/$OUT/screens" > "$OUT/screens.txt" 2>&1 &
pid=$!
for _ in $(seq 1 60); do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
kill "$pid" 2>/dev/null || true
ls "$OUT/screens"

echo "== Disk image"
stage="$OUT/dmg"; mkdir -p "$stage"
cp -R "$APP" "$stage/"
cat > "$stage/Read me first.txt" <<EOF
Install Haint Blue $V

Haint Blue turns an Intel MacBook (2011-2017) into a writing machine: Google Docs,
Microsoft Word for the web and LibreOffice Writer, nothing else. Installing it REPLACES macOS: copy anything you want
to keep off this Mac first.

1. Drag "Install Haint Blue" to your Applications folder (or open it from here).
2. The first time, right-click it and choose Open, then Open again
   (it isn't signed by an Apple-registered developer yet).
3. Follow the steps. Keep the Mac plugged in.

https://haintblue.app

Haint Blue is free software, made almost entirely of other people's free software. Its
source code, and the complete source code of everything on the installer it downloads
(with each version's open-source notices), are at
https://github.com/austinallenfoster/haint-blue/releases
EOF
ln -s /Applications "$stage/Applications"
rm -f "dist/Install-Haint-Blue-$V.dmg"
hdiutil create -volname "Install Haint Blue $V" -srcfolder "$stage" -ov -format UDZO "dist/Install-Haint-Blue-$V.dmg" >/dev/null
ls -l "dist/Install-Haint-Blue-$V.dmg"
