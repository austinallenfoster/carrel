#!/bin/bash
# The source code for everything on the installer image, as the GPL asks of anyone who
# hands out copies: every Debian source package behind every package on carrel-os-<v>.iso
# (the Debian base system and installer, and Haint Blue's own folders), at the exact versions on
# the image, plus Haint Blue's own source. Published next to the image with each release.
#
#   dist/carrel-os-<v>-source.tar.part-aa, -ab, ...   join with: cat carrel-os-<v>-source.tar.part-* > source.tar
#   dist/carrel-os-<v>-SOURCES.txt                     what's inside, one source package per line
#
# Needs: docker, xorriso; dist/carrel-os-<v>.iso (tools/build-iso.sh). Mostly from
# deb.debian.org; anything the archive no longer has comes from snapshot.debian.org.
set -euo pipefail
cd "$(dirname "$0")/.."
V=$(cat VERSION)
ISO=dist/carrel-os-$V.iso
WORK=${WORK:-$PWD/build/sources}
MIRROR=${MIRROR:-http://deb.debian.org/debian}
die() { printf 'build-sources: %s\n' "$*" >&2; exit 1; }
[[ -f $ISO ]] || die "$ISO missing (run tools/build-iso.sh first)"
rm -rf "$WORK"; mkdir -p "$WORK/idx" "$WORK/src"

# The package lists on the image: Debian's own (base system and installer), Haint Blue's folders,
# and the install screen's (Packages-ui.gz).
n=0
while IFS= read -r f; do
  f=${f//\'/}
  n=$((n + 1))
  xorriso -osirrox on -indev "$ISO" -extract "$f" "$WORK/idx/$n-$(basename "$f")" >/dev/null 2>&1
done < <(xorriso -indev "$ISO" -find / -name 'Packages.gz' 2>/dev/null; \
         xorriso -indev "$ISO" -find / -name 'Packages-ui.gz' 2>/dev/null)
[[ $n -gt 0 ]] || die "no package lists found on the image"
echo "$n package lists"

docker run --rm -e MIRROR="$MIRROR" -e HOST_UID="$(id -u)" -v "$WORK:/work" debian:trixie bash -euo pipefail -c '
  rm -f /etc/apt/sources.list /etc/apt/sources.list.d/*
  printf "Types: deb deb-src\nURIs: %s\nSuites: trixie\nComponents: main contrib non-free non-free-firmware\nSigned-By: /usr/share/keyrings/debian-archive-keyring.gpg\n" "$MIRROR" \
    > /etc/apt/sources.list.d/debian.sources
  apt-get -qq update
  apt-get -qq install -y --no-install-recommends dpkg-dev devscripts ca-certificates libjson-perl libwww-perl liblwp-protocol-https-perl >/dev/null 2>&1
  # Source package and version for every binary package on the image, plus the sources a
  # package was built with (Built-Using: the signed kernel and boot loader name the real ones).
  for f in /work/idx/*; do zcat "$f"; echo; done | awk "
    /^Package: /{p=\$2; s=\"\"; v=\"\"; sv=\"\"}
    /^Version: /{v=\$2}
    /^Source: /{s=\$2; if (\$3 != \"\") { sv=\$3; gsub(/[()]/, \"\", sv) } }
    /^Built-Using: /{ sub(/^Built-Using: /, \"\"); n=split(\$0, bu, /, */); for (i=1;i<=n;i++) { split(bu[i], x, / \\(= /); gsub(/\\)/, \"\", x[2]); print x[1] \" \" x[2] } }
    /^\$/{ if (p != \"\") { if (sv == \"\") { sv = v; sub(/\\+b[0-9]+\$/, \"\", sv) }; print (s != \"\" ? s : p) \" \" sv }; p=\"\" }
  " | sort -u > /work/SOURCES.list
  echo "$(wc -l < /work/SOURCES.list) source packages"
  cd /work/src
  : > /work/missing
  while read -r src ver; do
    [ "$src" = carrel ] && continue   # Haint Blue'"'"'s own source is added below, from this repository
    # Haint Blue'"'"'s own build of a Debian package (version ...+carrel<v>): Debian'"'"'s source at the
    # version it was built from, plus Haint Blue'"'"'s patch (in Haint Blue'"'"'s own source, tools/).
    case $ver in *+carrel*) ver=${ver%%+carrel*} ;; esac
    apt-get -qq source --download-only "$src=$ver" >/dev/null 2>&1 && continue
    # No longer in the archive at that version: Debian keeps every version on snapshot.
    debsnap -d /work/src -f "$src" "$ver" >/dev/null 2>&1 || echo "$src $ver" >> /work/missing
  done < /work/SOURCES.list
  echo "$(ls /work/src/*.dsc 2>/dev/null | wc -l) source packages downloaded; $(wc -l < /work/missing) missing"
  chown -R "$HOST_UID" /work
'
if [[ -s $WORK/missing ]]; then
  echo "Missing sources:"; cat "$WORK/missing"
  die "some source packages couldn't be downloaded"
fi

# Haint Blue's own source, at this commit.
git archive --format=tar.gz --prefix="carrel-$V/" HEAD > "$WORK/src/carrel-$V.tar.gz"
{
  echo "Source code for carrel-os-$V.iso: one Debian source package per line (name version),"
  echo "then Haint Blue's own source (carrel-$V.tar.gz). Every Debian package is unmodified, except"
  echo "sway: Debian's sway built with Haint Blue's patch tools/sway/startup-background.patch (in"
  echo "carrel-$V.tar.gz; tools/build-sway.sh builds it)."
  echo
  cat "$WORK/SOURCES.list"
} > "dist/carrel-os-$V-SOURCES.txt"
rm -f dist/carrel-os-"$V"-source.tar.part-*
tar -C "$WORK" -cf - src | split -b 1900M - "dist/carrel-os-$V-source.tar.part-"
ls -l dist/carrel-os-"$V"-source.tar.part-*
du -sh "$WORK/src"
