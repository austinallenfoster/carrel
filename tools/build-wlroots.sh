#!/bin/bash
# Builds Debian 13's wlroots 0.18 (sway's graphics library) with Haint Blue's one change
# (tools/wlroots/keep-max-bpc.py: no needless "max bpc" change as sway takes the screen over,
# which switched a laptop's panel off and on for about a second):
#
#   tools/build-wlroots.sh         → dist/libwlroots-haint-blue_<Haint Blue version>_amd64.deb
#
# From Debian's current trixie source, in a debian:trixie container, versioned
# <Debian's version>+carrel<Haint Blue version>; only the library package (libwlroots-0.18) is
# kept. carrel-setup.sh installs it with Haint Blue, and /etc/apt/preferences.d/carrel-sway keeps
# Debian's unchanged one from replacing it. Needs: docker.
set -euo pipefail
cd "$(dirname "$0")/.."
V=$(cat VERSION)
mkdir -p dist
rm -f dist/libwlroots-haint-blue_*_amd64.deb
docker run --rm -v "$PWD:/src" -e V="$V" -e HOST_UID="$(id -u)" debian:trixie bash -c '
  set -euo pipefail
  printf "Types: deb deb-src\nURIs: http://deb.debian.org/debian\nSuites: trixie trixie-updates\nComponents: main\nSigned-By: /usr/share/keyrings/debian-archive-keyring.gpg\n\nTypes: deb deb-src\nURIs: http://security.debian.org/debian-security\nSuites: trixie-security\nComponents: main\nSigned-By: /usr/share/keyrings/debian-archive-keyring.gpg\n" \
    > /etc/apt/sources.list.d/debian.sources
  rm -f /etc/apt/sources.list
  apt-get -qq update
  apt-get -qq install -y --no-install-recommends dpkg-dev devscripts build-essential fakeroot quilt python3 >/dev/null
  mkdir -p /build && cd /build
  apt-get -qq source libwlroots-0.18 >/dev/null
  cd wlroots*/
  deb_version=$(dpkg-parsechangelog -S Version)
  echo "Debian wlroots $deb_version ($(dpkg-parsechangelog -S Source))"
  apt-get -qq build-dep -y . >/dev/null
  export QUILT_PATCHES=debian/patches
  mkdir -p debian/patches; touch debian/patches/series
  quilt push -a >/dev/null 2>&1 || true
  quilt new haint-blue-keep-max-bpc.patch >/dev/null
  quilt add backend/drm/atomic.c >/dev/null
  python3 /src/tools/wlroots/keep-max-bpc.py backend/drm/atomic.c
  quilt refresh >/dev/null
  DEBEMAIL=ci@haintblue.app DEBFULLNAME="Haint Blue" dch -b -v "${deb_version}+carrel${V}" \
    "Haint Blue $V: keep a connector max bpc at or above the one wanted (no needless full mode set)."
  DEB_BUILD_OPTIONS="nocheck noddebs parallel=$(nproc)" dpkg-buildpackage -b -uc -us > /tmp/build.log 2>&1 \
    || { tail -n 60 /tmp/build.log; exit 1; }
  grep -q "Haint Blue" backend/drm/atomic.c
  cp ../libwlroots-0.18_*+carrel*_amd64.deb "/src/dist/libwlroots-haint-blue_${V}_amd64.deb"
  chown "$HOST_UID" "/src/dist/libwlroots-haint-blue_${V}_amd64.deb"
  dpkg-deb -f "/src/dist/libwlroots-haint-blue_${V}_amd64.deb" Package Version Depends
'
ls -l "dist/libwlroots-haint-blue_${V}_amd64.deb"
