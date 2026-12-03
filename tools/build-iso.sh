#!/bin/bash
# Builds the Haint Blue installer image and the Mac app's installer files:
#
#   dist/carrel-os-<version>.iso              Flash to a USB stick (balenaEtcher), boot holding Option.
#   dist/carrel-mac-payload-<version>.tar.gz  What the Mac app copies to its installer partition
#                                             (CARRELINST, FAT), together with the .iso renamed
#                                             to carrel-os.iso.
#
# How: the official Debian 13 netinst image, unchanged except for
#   /preseed.cfg + /carrel/*.sh   automatic answers, the erase question, disk choice (iso/)
#   /carrel/repo                  every package Haint Blue needs, so no internet is needed:
#                                 Haint Blue, sway, Chromium, and the compiler and kernel headers
#                                 the Wi-Fi driver is built with on the Mac
#   /carrel/wifi                  Broadcom's Wi-Fi driver (broadcom-sta-dkms), unmodified, in a
#                                 folder of its own: it's under Broadcom's license, not a free
#                                 one (see /LICENSES.txt and /carrel/notices on the image)
#   /LICENSES.txt                 the open-source notices, and Broadcom's agreement
#   /carrel/udeb                  the partition tool the Mac-app install uses inside the installer
#   /boot/grub/grub.cfg           a one-line menu: "Erase this Mac and install Haint Blue"
#
# The packages come from the same Debian release as the image (no -updates or -security), so
# the kernel headers match the kernel the installer puts on the Mac exactly. Security updates
# arrive later, online, through unattended-upgrades.
#
# Needs: docker, xorriso, curl, file. Run after
# tools/build-deb.sh. Downloads are kept in $WORK (default: build/iso) between runs.
set -euo pipefail
cd "$(dirname "$0")/.."
V=$(cat VERSION)
DEB=dist/carrel_${V}_all.deb
SWAY_DEB=dist/sway-haint-blue_${V}_amd64.deb   # tools/build-sway.sh
WLROOTS_DEB=dist/libwlroots-haint-blue_${V}_amd64.deb   # tools/build-wlroots.sh
WORK=${WORK:-$PWD/build/iso}
CD_BASE=${CD_BASE:-https://cdimage.debian.org/debian-cd/current/amd64/iso-cd}
MIRROR=${MIRROR:-https://deb.debian.org/debian}
log() { printf '\n== %s\n' "$*"; }
die() { printf 'build-iso: %s\n' "$*" >&2; exit 1; }
[[ -f $DEB ]] || die "$DEB missing (run tools/build-deb.sh first)"
mkdir -p "$WORK" dist

log "Debian netinst image"
curl -fsSL "$CD_BASE/SHA512SUMS" -o "$WORK/SHA512SUMS"
line=$(grep -E ' debian-[0-9.]+-amd64-netinst\.iso$' "$WORK/SHA512SUMS" | head -n 1)
[[ -n $line ]] || die "no netinst image listed at $CD_BASE"
netinst=${line##* }
if ! (cd "$WORK" && grep -F " $netinst" SHA512SUMS | sha512sum -c --quiet - 2>/dev/null); then
  curl -fsSL --retry 3 -o "$WORK/$netinst" "$CD_BASE/$netinst"
  (cd "$WORK" && grep -F " $netinst" SHA512SUMS | sha512sum -c --quiet -) || die "$netinst checksum mismatch"
fi
echo "$netinst (checksum ok)"

log "The image's kernel"
kernel_deb=$(xorriso -indev "$WORK/$netinst" -find /pool -name 'linux-image-*-amd64_*.deb' 2>/dev/null \
  | tr -d "'" | grep -v -e -dbg -e -unsigned | head -n 1)
[[ -n $kernel_deb ]] || die "no kernel package in $netinst"
abi=$(basename "$kernel_deb"); abi=${abi#linux-image-}; abi=${abi%%_*}
echo "kernel $abi ($kernel_deb)"
rm -rf "$WORK/iso-kernel"; mkdir -p "$WORK/iso-kernel"
xorriso -osirrox on -indev "$WORK/$netinst" -extract /install.amd/vmlinuz "$WORK/iso-kernel/vmlinuz" >/dev/null 2>&1
iso_kver=$(file -b "$WORK/iso-kernel/vmlinuz" | grep -o 'version [^ ]*' | cut -d' ' -f2)

log "Packages for the offline install (Debian container)"
rm -rf "$WORK/repo" "$WORK/wifi" "$WORK/udeb" "$WORK/hd-media" "$WORK/notices" "$WORK/ui"
mkdir -p "$WORK/repo" "$WORK/wifi" "$WORK/udeb" "$WORK/hd-media" "$WORK/notices" "$WORK/ui"
cp "$DEB" "$WORK/carrel.deb"
[[ -f $SWAY_DEB ]] || die "no $SWAY_DEB (tools/build-sway.sh builds it)"
cp "$SWAY_DEB" "$WORK/sway.deb"
[[ -f $WLROOTS_DEB ]] || die "no $WLROOTS_DEB (tools/build-wlroots.sh builds it)"
cp "$WLROOTS_DEB" "$WORK/wlroots.deb"
cp iso/carrel-ui/src/carrel-screen.c "$WORK/carrel-screen.c"
cp iso/grub-app-embedded.cfg "$WORK/grub-app-embedded.cfg"
docker run --rm -e ABI="$abi" -e MIRROR="$MIRROR" -e HOST_UID="$(id -u)" \
  -v "$WORK:/work" debian:trixie bash -euo pipefail -c '
  rm -f /etc/apt/sources.list /etc/apt/sources.list.d/*
  # The release itself only: no -updates, no -security (those match the image, not today).
  # apt checks Debian'"'"'s signatures itself, so plain http is fine here (this container has
  # no certificates until ca-certificates is installed).
  printf "Types: deb\nURIs: %s\nSuites: trixie\nComponents: main contrib non-free non-free-firmware\nSigned-By: /usr/share/keyrings/debian-archive-keyring.gpg\n" \
    "${MIRROR/https:/http:}" > /etc/apt/sources.list.d/debian.sources
  apt-get -qq update
  apt-get -qq install -y --no-install-recommends dpkg-dev xz-utils curl ca-certificates file >/dev/null
  # Everything Haint Blue needs, worked out from nothing installed, so whatever the installer
  # has already put on the Mac, the rest is here.
  mkdir -p /tmp/state /work/repo/partial
  : > /tmp/state/status
  apt-get -qq -o Dir::State::status=/tmp/state/status -o Dir::Cache::archives=/work/repo/ \
    -o APT::Install-Recommends=false --download-only -y install /work/carrel.deb /work/sway.deb /work/wlroots.deb "linux-headers-$ABI" broadcom-sta-dkms >/dev/null
  rm -rf /work/repo/partial /work/repo/lock
  cp /work/carrel.deb "/work/repo/carrel_$(dpkg-deb -f /work/carrel.deb Version)_all.deb"
  cp /work/sway.deb "/work/repo/sway_$(dpkg-deb -f /work/sway.deb Version)_amd64.deb"   # Haint Blue'"'"'s sway
  cp /work/wlroots.deb "/work/repo/libwlroots-0.18_$(dpkg-deb -f /work/wlroots.deb Version)_amd64.deb"   # and its wlroots
  ls /work/repo/sway_*.deb /work/repo/libwlroots-0.18_*.deb
  # Broadcom'"'"'s driver goes in its own folder, with its license (from the package, unmodified).
  mv /work/repo/broadcom-sta-dkms_*.deb /work/wifi/
  dpkg-deb --fsys-tarfile /work/wifi/broadcom-sta-dkms_*.deb \
    | tar -xO ./usr/share/doc/broadcom-sta-dkms/copyright > /work/notices/broadcom-sta-copyright
  for d in /work/repo /work/wifi; do
    (cd "$d" && dpkg-scanpackages --multiversion . /dev/null 2>/dev/null | gzip -9 > Packages.gz)
  done
  # The driver isn'"'"'t a dependency of Haint Blue any more (it'"'"'s installed only on Macs with a
  # Broadcom Wi-Fi chip), so check that the two folders alone can install and build it.
  mkdir -p /tmp/off/lists/partial
  printf "deb [trusted=yes] file:/work/repo ./\ndeb [trusted=yes] file:/work/wifi ./\n" > /tmp/off/offline.list
  off=(-o Dir::Etc::SourceList=/dev/null -o Dir::Etc::SourceParts=/tmp/off -o Dir::State::Lists=/tmp/off/lists)
  apt-get -qq "${off[@]}" update
  apt-get -qq "${off[@]}" -s --no-install-recommends install /work/carrel.deb broadcom-sta-dkms "linux-headers-$ABI" >/dev/null \
    || { echo "the image'"'"'s package folders can'"'"'t install the Wi-Fi driver"; exit 1; }
  echo "Wi-Fi driver installable from the image'"'"'s folders"
  # Every package'"'"'s name, version and source package, for the open-source notices.
  for f in /work/repo/*.deb /work/wifi/*.deb; do
    dpkg-deb -f "$f" Package Version Source | paste -sd"|"
  done | sort > /work/notices/packages.txt
  echo "$(ls /work/repo/*.deb | wc -l) packages, $(du -sh /work/repo | cut -f1); Wi-Fi driver: $(ls /work/wifi/*.deb | xargs -n1 basename)"
  ls /work/repo | grep -E "^(broadcom-sta-dkms|linux-headers|dkms|gcc-[0-9]|chromium|sway)_" || true
  # The partition tool for Mac-app installs, as an installer package.
  curl -fsSL "$MIRROR/dists/trixie/main/debian-installer/binary-amd64/Packages.xz" | xz -d > /tmp/udebs
  f=$(awk "/^Package: parted-udeb\$/{p=1} p && /^Filename:/{print \$2; exit}" /tmp/udebs)
  [ -n "$f" ] || { echo "parted-udeb not found"; exit 1; }
  curl -fsSL -o "/work/udeb/$(basename "$f")" "$MIRROR/$f"
  # The installer kernel and starter that read the image from a disk partition (Mac app).
  base="$MIRROR/dists/trixie/main/installer-amd64/current/images"
  curl -fsSL "$base/SHA256SUMS" -o /tmp/SHA256SUMS
  for x in vmlinuz initrd.gz; do
    curl -fsSL -o "/work/hd-media/$x" "$base/hd-media/$x"
    sum=$(grep " ./hd-media/$x\$" /tmp/SHA256SUMS | cut -d" " -f1)
    echo "$sum  /work/hd-media/$x" | sha256sum -c --quiet -
  done
  # The install screen (iso/carrel-ui): carrel-screen, built here against the release'"'"'s own
  # C library, libpng and zlib, statically, so it runs inside the installer as it is.
  apt-get -qq install -y --no-install-recommends gcc libc6-dev libpng-dev zlib1g-dev grub-efi-amd64-bin grub-common >/dev/null 2>&1
  # The Mac app'"'"'s boot loader and the boot menu'"'"'s font, from the same Debian release (so the
  # image'"'"'s source bundle covers them; the build machine'"'"'s own GRUB may be another distribution'"'"'s).
  grub-mkstandalone -O x86_64-efi -o /work/ui/BOOTX64.EFI \
    --modules="part_gpt part_msdos fat search search_label normal configfile linux all_video efi_gop efi_uga echo halt gfxterm gfxmenu png font test" \
    "boot/grub/grub.cfg=/work/grub-app-embedded.cfg"
  cp /usr/share/grub/unicode.pf2 /work/ui/unicode.pf2
  gcc -O2 -Wall -static -o /work/ui/carrel-screen /work/carrel-screen.c -lpng16 -lz -lm 2>&1 \
    | grep -v "statically linked applications requires" || true
  [ -x /work/ui/carrel-screen ] || { echo "carrel-screen did not build"; exit 1; }
  # What went into it, for the notices and the source bundle.
  dpkg-query -W -f "Package: \${Package}\nVersion: \${Version}\nSource: \${source:Package} (\${source:Version})\n\n" libc6-dev libpng-dev zlib1g-dev grub-efi-amd64-bin grub-common \
    | gzip -9 > /work/ui/Packages-ui.gz
  dpkg-query -W -f "\${Package}|\${Version}|\${source:Package}\n" libc6-dev libpng-dev zlib1g-dev grub-efi-amd64-bin grub-common >> /work/notices/packages.txt
  sort -u -o /work/notices/packages.txt /work/notices/packages.txt
  echo "install screen: carrel-screen $(du -h /work/ui/carrel-screen | cut -f1)"
  chown -R "$HOST_UID" /work/repo /work/wifi /work/notices /work/udeb /work/hd-media /work/ui
'
compgen -G "$WORK/repo/linux-headers-${abi}_*.deb" >/dev/null || die "no linux-headers-$abi in the release: the image and the archive disagree (a new point release?)"
compgen -G "$WORK/wifi/broadcom-sta-dkms_*.deb" >/dev/null || die "broadcom-sta-dkms missing from the Wi-Fi driver folder"
grep -qi broadcom "$WORK/notices/broadcom-sta-copyright" || die "Broadcom's license text missing"
hd_kver=$(file -b "$WORK/hd-media/vmlinuz" | grep -o 'version [^ ]*' | cut -d' ' -f2)
[[ $hd_kver == "$iso_kver" ]] || die "installer kernels differ: image $iso_kver, hd-media $hd_kver"
echo "installer kernel $iso_kver (image and hd-media match)"

log "Open-source notices"
{
  cat package/usr/share/doc/carrel/LICENSES.txt
  printf '\n\n==============================================================================\n'
  printf 'Packages on this image (name | version | Debian source package)\n'
  printf '==============================================================================\n\n'
  cat "$WORK/notices/packages.txt"
} > "$WORK/notices/LICENSES.txt"
echo "$(wc -l < "$WORK/notices/packages.txt") packages listed"

# The boot menu's font (GRUB's Unifont), for the paper theme.
FONT=$WORK/ui/unicode.pf2   # Debian's, from the container above
[[ -s $FONT ]] || die "no GRUB font from the Debian container"

# Haint Blue's install screen from the installer's first moments: an extra piece for the
# installer's own start-up (iso/carrel-ui/early.sh, with carrel-screen and its pictures),
# added to the end of both installers' start-up files (Linux reads them one after another).
log "Install screen from the start"
# An extra piece appended to the installer's start-up file (the kernel unpacks it over the
# installer's own). It must not contain any directory the installer already has: the kernel
# would replace whatever is there (in Debian 13's installer /lib is a link to /usr/lib, and an
# entry "lib" wipes it out, so the installer can't start). So it holds only its new files and
# its own new folders, placed by where the installer's start-up scripts really are.
xorriso -osirrox on -indev "$WORK/$netinst" -extract /install.amd/initrd.gz "$WORK/initrd-usb.gz" >/dev/null 2>&1
chmod u+w "$WORK/initrd-usb.gz"
early_overlay() {   # base initrd, output overlay
  local base=$1 out=$2 listing startup e
  listing=$(zcat "$base" | cpio -t -v --quiet 2>/dev/null)
  if grep -qE ' (\./)?lib -> (/?usr/lib)$' <<<"$listing"; then startup=usr/lib/debian-installer-startup.d
  else startup=lib/debian-installer-startup.d; fi
  grep -qE " (\./)?$startup\$" <<<"$listing" || die "the installer has no $startup"
  grep -qE ' (\./)?usr/lib$' <<<"$listing" || die "the installer has no usr/lib"
  e=$WORK/early-$(basename "$out" .cpio.gz)
  rm -rf "$e"; mkdir -p "$e/$startup" "$e/usr/lib/carrel-ui"
  install -m 0644 iso/carrel-ui/early.sh "$e/$startup/S03carrel-screen"
  install -m 0755 "$WORK/ui/carrel-screen" "$e/usr/lib/carrel-ui/carrel-screen"
  cp -R iso/carrel-ui/theme "$e/usr/lib/carrel-ui/theme"
  # Files, and only the folders that are new; never an existing one or a link's name.
  (cd "$e" && { echo "$startup/S03carrel-screen"; find usr/lib/carrel-ui; } | LC_ALL=C sort \
     | cpio -o -H newc --quiet -R 0:0 | gzip -9 -n) > "$out"
  local entry
  while read -r entry; do
    if grep -qE "^(d|l)[^ ]* .* (\./)?${entry//./\\.}( -> .*)?\$" <<<"$listing"; then die "early screen overlay would replace the installer's $entry"; fi
  done < <(zcat "$out" | cpio -t --quiet)
  echo "early install screen: $(du -h "$out" | cut -f1), startup script in /$startup"
}
early_overlay "$WORK/initrd-usb.gz" "$WORK/early-usb.cpio.gz"
early_overlay "$WORK/hd-media/initrd.gz" "$WORK/early-app.cpio.gz"
cat "$WORK/early-usb.cpio.gz" >> "$WORK/initrd-usb.gz"
cat "$WORK/hd-media/initrd.gz" "$WORK/early-app.cpio.gz" > "$WORK/initrd-app.gz"

log "carrel-os-$V.iso"
out=dist/carrel-os-$V.iso
rm -f "$out"
xorriso -indev "$WORK/$netinst" -outdev "$out" \
  -map iso/preseed.cfg /preseed.cfg \
  -map iso/carrel /carrel \
  -map carrel-setup.sh /carrel/carrel-setup.sh \
  -map "$WORK/repo" /carrel/repo \
  -map "$WORK/wifi" /carrel/wifi \
  -map "$WORK/notices/LICENSES.txt" /LICENSES.txt \
  -map "$WORK/notices/broadcom-sta-copyright" /carrel/notices/broadcom-sta-copyright \
  -map "$WORK/udeb" /carrel/udeb \
  -map iso/carrel-ui/ui.sh /carrel/ui/ui.sh \
  -map iso/carrel-ui/watch.sh /carrel/ui/watch.sh \
  -map iso/carrel-ui/theme /carrel/ui/theme \
  -map "$WORK/ui/carrel-screen" /carrel/ui/carrel-screen \
  -map "$WORK/ui/Packages-ui.gz" /carrel/ui/Packages-ui.gz \
  -map "$WORK/initrd-usb.gz" /install.amd/initrd.gz \
  -map iso/grub-usb.cfg /boot/grub/grub.cfg \
  -map iso/grub-theme /boot/grub/carrel \
  -map "$FONT" /boot/grub/carrel/font.pf2 \
  -boot_image any replay 2>&1 | grep -vE '^(xorriso : UPDATE|Drive current|Media current|Media status|Media summary|Added to ISO image)' || true
[[ -s $out ]] || die "xorriso made no image"
(cd dist && sha256sum "$(basename "$out")" > "$(basename "$out").sha256")
echo "$(du -h "$out" | cut -f1)  $out"

log "carrel-mac-payload-$V.tar.gz"
p=$WORK/payload
rm -rf "$p"; mkdir -p "$p/EFI/BOOT" "$p/boot/grub" "$p/install"
cp "$WORK/ui/BOOTX64.EFI" "$p/EFI/BOOT/BOOTX64.EFI"
cp iso/grub-app.cfg "$p/boot/grub/grub.cfg"
cp -R iso/grub-theme "$p/boot/grub/carrel"
cp "$FONT" "$p/boot/grub/carrel/font.pf2"
cp "$WORK/hd-media/vmlinuz" "$p/install/"
cp "$WORK/initrd-app.gz" "$p/install/initrd.gz"
cat > "$p/README.txt" <<EOF
Haint Blue $V installer partition. Copy these files to a FAT partition labelled CARRELINST,
together with carrel-os-$V.iso renamed to carrel-os.iso, then restart holding Option
and pick "EFI Boot".
EOF
tar -C "$p" -czf "dist/carrel-mac-payload-$V.tar.gz" .
echo "$(du -h "dist/carrel-mac-payload-$V.tar.gz" | cut -f1)  dist/carrel-mac-payload-$V.tar.gz"
