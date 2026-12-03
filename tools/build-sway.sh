#!/bin/bash
# Builds Debian 13's sway with Haint Blue's patch (tools/sway/startup-background.patch: the boot
# splash's last picture stays on screen while sway takes over, instead of black frames):
#
#   tools/build-sway.sh            → dist/sway-haint-blue_<Haint Blue version>_amd64.deb
#
# From Debian's current trixie source (security and point-release updates included), in a
# debian:trixie container, versioned <Debian's version>+carrel<Haint Blue version> so every Haint
# Blue release carries its own build. carrel-setup.sh installs it with Haint Blue, and
# /etc/apt/preferences.d/carrel-sway keeps Debian's unpatched sway from replacing it.
# Needs: docker.
set -euo pipefail
cd "$(dirname "$0")/.."
V=$(cat VERSION)
mkdir -p dist
rm -f dist/sway-haint-blue_*_amd64.deb
docker run --rm -v "$PWD:/src" -e V="$V" -e HOST_UID="$(id -u)" debian:trixie bash -c '
  set -euo pipefail
  printf "Types: deb deb-src\nURIs: http://deb.debian.org/debian\nSuites: trixie trixie-updates\nComponents: main\nSigned-By: /usr/share/keyrings/debian-archive-keyring.gpg\n\nTypes: deb deb-src\nURIs: http://security.debian.org/debian-security\nSuites: trixie-security\nComponents: main\nSigned-By: /usr/share/keyrings/debian-archive-keyring.gpg\n" \
    > /etc/apt/sources.list.d/debian.sources
  rm -f /etc/apt/sources.list
  apt-get -qq update
  apt-get -qq install -y --no-install-recommends dpkg-dev devscripts build-essential fakeroot quilt >/dev/null
  mkdir -p /build && cd /build
  apt-get -qq source sway >/dev/null
  cd sway-*/
  deb_version=$(dpkg-parsechangelog -S Version)
  echo "Debian sway $deb_version"
  apt-get -qq build-dep -y . >/dev/null
  cp /src/tools/sway/startup-background.patch debian/patches/haint-blue-startup-background.patch
  echo haint-blue-startup-background.patch >> debian/patches/series
  QUILT_PATCHES=debian/patches quilt push -a >/dev/null || { echo "the patch does not apply to Debian sway $deb_version"; exit 1; }
  DEBEMAIL=ci@haintblue.app DEBFULLNAME="Haint Blue" dch -b -v "${deb_version}+carrel${V}" \
    "Haint Blue $V: the startup picture under everything from the first frame (SWAY_STARTUP_BACKGROUND)."
  DEB_BUILD_OPTIONS="nocheck noddebs parallel=$(nproc)" dpkg-buildpackage -b -uc -us > /tmp/build.log 2>&1 \
    || { tail -n 60 /tmp/build.log; exit 1; }
  grep -c "startup_background" sway/config/output.c >/dev/null
  cp ../sway_*+carrel*_amd64.deb "/src/dist/sway-haint-blue_${V}_amd64.deb"
  chown "$HOST_UID" "/src/dist/sway-haint-blue_${V}_amd64.deb"
  dpkg-deb -f "/src/dist/sway-haint-blue_${V}_amd64.deb" Package Version Depends
'
ls -l "dist/sway-haint-blue_${V}_amd64.deb"
