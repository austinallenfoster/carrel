#!/usr/bin/env bash
# =============================================================================
#  carrel-setup.sh — install or update Haint Blue: a locked-down writerdeck. Turns a
#  fresh Debian 13 install into a laptop that opens Google Docs and nothing else.
#
#    sudo bash carrel-setup.sh install       Install Haint Blue (or update it).
#
#  After that, the `carrel` command does the rest:
#    sudo carrel lock      Keyholder sets the passwords. Run last.
#    sudo carrel doctor    Health check.
#    sudo carrel update    Download and install the newest Haint Blue.
#
#  Haint Blue itself is a Debian package (carrel_<version>_all.deb) published with
#  each release at https://github.com/austinallenfoster/haint-blue/releases
# =============================================================================
set -euo pipefail

CARREL_VERSION="1.61"
RELEASES="https://github.com/austinallenfoster/haint-blue/releases/download"
DEB_NAME="carrel_${CARREL_VERSION}_all.deb"
CACHE=/var/cache/carrel
# For testing: CARREL_DEB=/path/to/carrel.deb installs that file instead of downloading.
CARREL_DEB=${CARREL_DEB:-}
# Haint Blue's own build of Debian's sway (one patch: the startup logo stays on screen while
# sway takes over; tools/build-sway.sh), published with each release. CARREL_SWAY_DEB: a file.
SWAY_NAME="sway-haint-blue_${CARREL_VERSION}_amd64.deb"
CARREL_SWAY_DEB=${CARREL_SWAY_DEB:-}
# And Haint Blue's build of sway's graphics library, wlroots (no needless panel off-and-on as
# sway takes over; tools/build-wlroots.sh). CARREL_WLROOTS_DEB: a file.
WLROOTS_NAME="libwlroots-haint-blue_${CARREL_VERSION}_amd64.deb"
CARREL_WLROOTS_DEB=${CARREL_WLROOTS_DEB:-}
# The Haint Blue installer image: CARREL_OFFLINE_REPO="/dir [/dir...]" installs everything from the
# package folders it carries (no internet needed: the main folder, plus the Wi-Fi driver folder,
# which is kept separate), and CARREL_ADMIN_USER names the keyholder account.
CARREL_OFFLINE_REPO=${CARREL_OFFLINE_REPO:-}

say()  { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
ok()   { printf '  \033[32m✓\033[0m %s\n' "$*"; }
warn() { printf '\033[33mWARNING:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }
need_root() { [[ $EUID -eq 0 ]] || die "Run this with sudo."; }
is_locked() { [[ -f /etc/grub.d/01_carrel_password || -f /etc/grub.d/01_writerdeck_password ]]; }

admin_user() {
  local f
  [[ -n ${CARREL_ADMIN_USER:-} ]] && { echo "$CARREL_ADMIN_USER"; return; }
  for f in /var/lib/carrel/admin-user /etc/writerdeck/admin-user; do
    [[ -s $f ]] && { cat "$f"; return; }
  done
  local u="${SUDO_USER:-}"
  [[ -n $u && $u != root ]] || die "Run this with sudo from the admin account you made during install (not as root directly)."
  [[ $u != writer ]] || die "Run this from the admin account, not 'writer'."
  echo "$u"
}

# Which Wi-Fi driver this machine needs: "broadcom" when it has a Broadcom Wi-Fi chip (PCI
# vendor 14e4, class "network controller, other"; not Broadcom's Ethernet or card reader),
# "none" otherwise. CARREL_WIFI_DRIVER=broadcom|none overrides it (tests, unusual hardware).
wifi_driver() {
  case ${CARREL_WIFI_DRIVER:-auto} in broadcom|none) echo "$CARREL_WIFI_DRIVER"; return ;; esac
  local d
  for d in "${CARREL_SYSFS:-/sys}"/bus/pci/devices/*; do
    [[ $(cat "$d/vendor" 2>/dev/null) == 0x14e4 && $(cat "$d/class" 2>/dev/null) == 0x0280* ]] && { echo broadcom; return; }
  done
  echo none
}

download() {   # url file
  python3 -I - "$1" "$2" <<'PY'
import shutil, sys, urllib.request
url, out = sys.argv[1], sys.argv[2]
with urllib.request.urlopen(url, timeout=60) as resp, open(out + ".part", "wb") as fh:
    shutil.copyfileobj(resp, fh)
import os
os.replace(out + ".part", out)
PY
}

cmd_install() {
  need_root
  local admin; admin=$(admin_user)
  # shellcheck disable=SC1091
  . /etc/os-release
  [[ ${ID:-} == debian ]] || die "Haint Blue expects Debian (found: ${ID:-unknown})."
  local codename=${VERSION_CODENAME:-trixie}
  [[ $codename == trixie ]] || warn "Written for Debian 13 (trixie); you have '$codename'. Continuing anyway."
  # Temporary files (the startup image is built in one) on the disk, in a folder of Haint
  # Blue's: /tmp and /var/tmp can be a sandbox's that goes away mid-install (up to 1.50 the
  # panel's maintenance terminal ran in the panel's, which an update restarts).
  mkdir -p "$CACHE/tmp" && export TMPDIR=$CACHE/tmp
  if [[ -z $CARREL_OFFLINE_REPO ]]; then
    getent hosts deb.debian.org >/dev/null || die "No internet. Plug in the USB Ethernet adapter (or tether a phone), or join Wi-Fi with: sudo nmtui"
  else
    local r
    for r in $CARREL_OFFLINE_REPO; do
      [[ -f $r/Packages.gz ]] || die "No package folder at $r"
      [[ -f $r/carrel_${CARREL_VERSION}_all.deb ]] && CARREL_DEB=$r/carrel_${CARREL_VERSION}_all.deb
    done
    [[ -n $CARREL_DEB ]] || die "The package folders don't have Haint Blue $CARREL_VERSION"
  fi

  say "1/4  Turning on Debian's software sources (with non-free, for the MacBook Wi-Fi driver)"
  if [[ -f /etc/apt/sources.list ]] && grep -qE '^\s*deb ' /etc/apt/sources.list; then
    mv /etc/apt/sources.list /etc/apt/sources.list.carrel-backup
  fi
  cat > /etc/apt/sources.list.d/debian.sources <<EOF
Types: deb
URIs: http://deb.debian.org/debian
Suites: $codename $codename-updates
Components: main contrib non-free non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg

Types: deb
URIs: http://security.debian.org/debian-security
Suites: $codename-security
Components: main contrib non-free non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
EOF

  say "2/4  Getting Haint Blue $CARREL_VERSION"
  mkdir -p "$CACHE"
  local deb="$CACHE/$DEB_NAME"
  if [[ -n $CARREL_DEB ]]; then
    cp "$CARREL_DEB" "$deb"
  else
    download "$RELEASES/v$CARREL_VERSION/$DEB_NAME" "$deb" || die "Couldn't download Haint Blue $CARREL_VERSION. Check the internet connection and try again."
  fi
  [[ $(dpkg-deb -f "$deb" Package 2>/dev/null) == carrel && $(dpkg-deb -f "$deb" Version) == "$CARREL_VERSION" ]] \
    || die "That download isn't the Haint Blue $CARREL_VERSION package. Nothing changed."
  ok "Haint Blue $CARREL_VERSION package (fingerprint $(sha256sum "$deb" | cut -c1-12))"
  # Haint Blue's sway (from the image's package folder when installing from it).
  local sway=()
  if [[ -z $CARREL_OFFLINE_REPO ]]; then
    sway=("$CACHE/$SWAY_NAME")
    if [[ -n $CARREL_SWAY_DEB ]]; then
      cp "$CARREL_SWAY_DEB" "${sway[0]}"
    else
      download "$RELEASES/v$CARREL_VERSION/$SWAY_NAME" "${sway[0]}" || die "Couldn't download Haint Blue $CARREL_VERSION's sway. Check the internet connection and try again."
    fi
    [[ $(dpkg-deb -f "${sway[0]}" Package 2>/dev/null) == sway && $(dpkg-deb -f "${sway[0]}" Version) == *+carrel"$CARREL_VERSION" ]] \
      || die "That download isn't Haint Blue $CARREL_VERSION's sway. Nothing changed."
    sway+=("$CACHE/$WLROOTS_NAME")
    if [[ -n $CARREL_WLROOTS_DEB ]]; then
      cp "$CARREL_WLROOTS_DEB" "${sway[1]}"
    else
      download "$RELEASES/v$CARREL_VERSION/$WLROOTS_NAME" "${sway[1]}" || die "Couldn't download Haint Blue $CARREL_VERSION's wlroots. Check the internet connection and try again."
    fi
    [[ $(dpkg-deb -f "${sway[1]}" Package 2>/dev/null) == libwlroots-0.18 && $(dpkg-deb -f "${sway[1]}" Version) == *+carrel"$CARREL_VERSION" ]] \
      || die "That download isn't Haint Blue $CARREL_VERSION's wlroots. Nothing changed."
  fi

  say "3/4  Installing (10-20 minutes the first time; the Wi-Fi driver gets compiled)"
  export DEBIAN_FRONTEND=noninteractive
  export CARREL_ADMIN_USER="$admin"
  local apt_opts=(-y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)
  local offline_parts=""
  if [[ -n $CARREL_OFFLINE_REPO ]]; then
    # Only the image's own package folder: the internet sources stay written down for later updates.
    offline_parts=$(mktemp -d)
    local r
    for r in $CARREL_OFFLINE_REPO; do echo "deb [trusted=yes] file:$r ./"; done > "$offline_parts/carrel-offline.list"
    apt_opts+=(-o "Dir::Etc::SourceList=/dev/null" -o "Dir::Etc::SourceParts=$offline_parts")
  fi
  # Don't let newly installed services (like the login screen) start while we're working.
  printf '#!/bin/sh\nexit 101\n' > /usr/sbin/policy-rc.d
  chmod 0755 /usr/sbin/policy-rc.d
  trap 'rm -f /usr/sbin/policy-rc.d' EXIT
  # Kernel updates stay held on an existing install (keyholder: sudo carrel update-kernel).
  apt-get "${apt_opts[@]}" update
  [[ -n $CARREL_OFFLINE_REPO ]] || apt-get "${apt_opts[@]}" full-upgrade
  # Same version already installed (a test build that was rebuilt): install it over itself.
  local again=()
  [[ $(dpkg-query -W -f='${Version}' carrel 2>/dev/null) == "$CARREL_VERSION" ]] && again=(--reinstall)
  apt-get "${apt_opts[@]}" install --no-install-recommends --allow-downgrades "${again[@]}" "$deb" "${sway[@]}"
  # Driver build support for the kernel that's running right now (optional).
  apt-get "${apt_opts[@]}" install --no-install-recommends "linux-headers-$(uname -r)" >/dev/null 2>&1 || true
  # Broadcom's Wi-Fi driver, only on a Mac with a Broadcom Wi-Fi chip: Broadcom's license
  # allows it only for use with their chips. (Older versions installed it everywhere.)
  if [[ $(wifi_driver) == broadcom ]]; then
    apt-get "${apt_opts[@]}" install --no-install-recommends broadcom-sta-dkms
    apt-mark manual broadcom-sta-dkms >/dev/null
    ok "Broadcom Wi-Fi driver installed"
  elif dpkg-query -W -f='${Status}' broadcom-sta-dkms 2>/dev/null | grep -q 'ok installed'; then
    apt-get "${apt_opts[@]}" purge broadcom-sta-dkms >/dev/null || warn "Couldn't remove Broadcom's Wi-Fi driver"
    ok "No Broadcom Wi-Fi chip here: Broadcom's driver removed"
  fi
  # Plymouth's text (label) plugins and the extra themes that bring them (older Haint Blue
  # installs got them): with one, the boot screen shows the kernel's log as it starts.
  local label=()
  for p in plymouth-themes plymouth-label plymouth-label-ft; do
    dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q 'ok installed' && label+=("$p")
  done
  if (( ${#label[@]} )); then
    apt-get "${apt_opts[@]}" purge "${label[@]}" >/dev/null && update-initramfs -u >/dev/null 2>&1 \
      && ok "Boot screen: the kernel's log no longer shows as it starts" || warn "Couldn't remove ${label[*]}"
  fi
  rm -f /usr/sbin/policy-rc.d
  trap - EXIT

  say "4/4  Finishing"
  /usr/sbin/carrel finish
  # Keep this version and the one before it, for `carrel rollback`.
  # (An install from the image has no sway download here: nothing to tidy, and not an error.)
  ls -1 "$CACHE"/carrel_*_all.deb 2>/dev/null | sort -V | head -n -2 | xargs -r rm -f || true
  ls -1 "$CACHE"/sway-haint-blue_*_amd64.deb 2>/dev/null | sort -V | head -n -2 | xargs -r rm -f || true
  ls -1 "$CACHE"/libwlroots-haint-blue_*_amd64.deb 2>/dev/null | sort -V | head -n -2 | xargs -r rm -f || true

  say "Done."
  if is_locked; then
    printf '\n  Haint Blue %s installed. Still locked. Reboot to use it:  sudo reboot\n\n' "$CARREL_VERSION"
    return
  fi
  cat <<EOF

  Next:
    1. Reboot:  sudo reboot
    2. Pick Google Docs or Microsoft Word, and sign in.
    3. Press Cmd+Option+W to open the panel. Join your home Wi-Fi
       (and your phone's hotspot while its Personal Hotspot screen is open).
    4. Unplug the Ethernet adapter and make sure Docs still works.
    5. With your keyholder: reboot, pick "Haint Blue maintenance" in the boot
       menu, log in as '$admin', and run:  sudo carrel lock

EOF
}

case "${1:-}" in
  install) cmd_install ;;
  wifi-driver) wifi_driver ;;   # which Wi-Fi driver this machine gets (broadcom or none)
  *)
    # Older habits (`sudo bash carrel-setup.sh doctor`, etc.) go to the carrel command.
    if [[ -n ${1:-} && -x /usr/sbin/carrel ]]; then exec /usr/sbin/carrel "$@"; fi
    sed -n '2,15p' "${BASH_SOURCE[0]}"; exit 1 ;;
esac
