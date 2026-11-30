#!/usr/bin/env bash
# =============================================================================
#  carrel-setup.sh — Carrel: turn a fresh Debian 13 install into a locked-down
#  writerdeck. One writing app (Google Docs) and nothing else; a keyholder holds the keys.
#
#  Built for: MacBook Air (11-inch, Early 2015). Works on most Intel laptops.
#
#  Commands:
#    sudo bash carrel-setup.sh install       Build everything. Run this first.
#    sudo carrel lock                        Keyholder sets the passwords. Run last.
#    sudo carrel doctor                      Health check (keyholder, maintenance mode).
#    sudo carrel update-kernel               Keyholder: install a held-back kernel update.
#    sudo carrel update                      Keyholder: download and install the newest Carrel.
#    sudo carrel rollback                    Keyholder: go back to the version before the last update.
#
#  What you get:
#    * Boots straight into Google Docs, full screen. No desktop, no other apps.
#    * The browser can only open Google Docs (and Google sign-in).
#    * Cmd+Option+W opens a small panel: Wi-Fi, Bluetooth keyboards/mice, shortcuts, shut down.
#    * Public Wi-Fi login pages open in a limited window that closes itself.
#    * Low-battery warning at 10%.
#    * Only the keyholder can get to a terminal, change settings or install anything.
# =============================================================================
set -euo pipefail

CARREL_VERSION="1.4"

# ---------- Settings you can change before running `install` -----------------
# Where `sudo carrel update` downloads the newest version (must be https). Empty = USB only.
UPDATE_URL="https://raw.githubusercontent.com/austinallenfoster/carrel/main/carrel-setup.sh"
WRITER_USER="writer"
DOCS_URL="https://docs.google.com/document/u/0/"
PANEL_PORT=8099      # keep 8099: the paper-mode add-on is built to talk to this port
MAC_SHORTCUTS=1      # 1 = Command key acts as Ctrl (Cmd+C, Cmd+V, Cmd+Z work in Docs)
PAPER_AT_STARTUP=1   # 1 = paper mode is on every time it starts (Cmd+Option+E still turns it off for that session)
ALLOWED_SITES=(      # the only sites the browser may open
  "docs.google.com"            # Docs, incl. Google's sign-in steps there; other apps blocked below
  "www.google.com/accounts"    # a Google sign-in step on some accounts
  "accounts.google.com"
  "accounts.youtube.com"   # used for a moment during Google sign-in, nothing else
  "www.google.com/recaptcha"   # the "I'm not a robot" check Google sometimes shows at sign-in
)
BLOCK_WEB_PICTURES=1  # 1 = no pictures from the internet anywhere, including inside Docs
PICTURE_HOSTS=(       # blocked by name, every subdomain included
  "googleusercontent.com"    # pictures in docs, Google Photos/Drive pickers, link previews, avatars
  "ggpht.com"                # older Google photo server
  "encrypted-tbn0.gstatic.com" "encrypted-tbn1.gstatic.com"   # Google Images thumbnails
  "encrypted-tbn2.gstatic.com" "encrypted-tbn3.gstatic.com"
  "t0.gstatic.com" "t1.gstatic.com" "t2.gstatic.com" "t3.gstatic.com"
  "images.google.com"
  "ytimg.com"                # YouTube thumbnails
)
BLOCKED_PATHS=(      # the other apps on docs.google.com (a longer, more specific rule wins)
  "docs.google.com/spreadsheets" "docs.google.com/presentation" "docs.google.com/forms"
  "docs.google.com/drawings" "docs.google.com/viewer" "docs.google.com/viewerng"
  "docs.google.com/gview" "docs.google.com/a/"
)
# -----------------------------------------------------------------------------

CONF_DIR=/etc/writerdeck
LIB_DIR=/usr/local/lib/writerdeck
BIN_DIR=/usr/local/bin
KERNEL_PKGS=(linux-image-amd64 linux-headers-amd64)

say()  { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
ok()   { printf '  \033[32m✓\033[0m %s\n' "$*"; }
bad()  { printf '  \033[31m✗\033[0m %s\n' "$*"; }
warn() { printf '\033[33mWARNING:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }
need_root() { [[ $EUID -eq 0 ]] || die "Run this with sudo."; }

admin_user() {
  if [[ -f $CONF_DIR/admin-user ]]; then cat "$CONF_DIR/admin-user"; return; fi
  local u="${SUDO_USER:-}"
  [[ -n $u && $u != root ]] || die "Run this with sudo from the admin account you made during install (not as root directly)."
  [[ $u != "$WRITER_USER" ]] || die "Run this from the admin account, not '$WRITER_USER'."
  echo "$u"
}

# =============================================================================
#  install
# =============================================================================
cmd_install() {
  need_root
  local admin; admin=$(admin_user)
  # shellcheck disable=SC1091
  . /etc/os-release
  [[ ${ID:-} == debian ]] || die "This script expects Debian (found: ${ID:-unknown})."
  local codename=${VERSION_CODENAME:-trixie}
  [[ $codename == trixie ]] || warn "Written for Debian 13 (trixie); you have '$codename'. Continuing anyway."
  getent hosts deb.debian.org >/dev/null || die "No internet. Plug in the USB Ethernet adapter (or tether a phone) and try again."

  say "1/9  Turning on the software sources the Wi-Fi driver needs (contrib, non-free)"
  if [[ -f /etc/apt/sources.list ]] && grep -qE '^\s*deb ' /etc/apt/sources.list; then
    mv /etc/apt/sources.list /etc/apt/sources.list.writerdeck-backup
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

  say "2/9  Installing packages (10-20 minutes; the Wi-Fi driver gets compiled)"
  export DEBIAN_FRONTEND=noninteractive
  local apt_opts=(-y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)
  # Don't let newly installed services (like the login screen) start while we're working.
  printf '#!/bin/sh\nexit 101\n' > /usr/sbin/policy-rc.d
  chmod 0755 /usr/sbin/policy-rc.d
  trap 'rm -f /usr/sbin/policy-rc.d' EXIT
  apt-mark unhold "${KERNEL_PKGS[@]}" >/dev/null 2>&1 || true   # re-runs: let apt touch them
  apt-get update
  apt-get "${apt_opts[@]}" full-upgrade
  local pkgs=(
    sway swaybg greetd dbus-user-session libgl1-mesa-dri libegl-mesa0
    chromium fonts-liberation2 fonts-noto-color-emoji fonts-dejavu-core
    network-manager network-manager-config-connectivity-debian wpasupplicant wireless-regdb dnsmasq-base
    ca-certificates python3 python3-gi gir1.2-gtk-3.0 gir1.2-webkit2-4.1
    brightnessctl brightness-udev
    linux-headers-amd64 gcc make dkms broadcom-sta-dkms
    unattended-upgrades
  )
  apt-get "${apt_opts[@]}" install --no-install-recommends "${pkgs[@]}"
  # Nice-to-haves: don't fail the whole install if one is missing.
  local extra
  for extra in "linux-headers-$(uname -r)" mbpfan gammastep plymouth bluez; do
    if apt-get "${apt_opts[@]}" install --no-install-recommends "$extra" >/dev/null 2>&1; then
      ok "Installed $extra"
    else
      warn "Skipped $extra (optional)."
    fi
  done
  rm -f /usr/sbin/policy-rc.d
  trap - EXIT

  say "3/9  Loading the MacBook Wi-Fi driver"
  modprobe -r b43 bcma ssb brcmsmac 2>/dev/null || true
  if modprobe wl; then ok "Broadcom 'wl' driver loaded"; else warn "The Wi-Fi driver didn't load yet. It should after the reboot; 'sudo carrel doctor' will tell you."; fi
  apt-mark hold "${KERNEL_PKGS[@]}" >/dev/null
  ok "Kernel updates held back so they can't break Wi-Fi (keyholder: sudo carrel update-kernel)"
  mkdir -p /usr/lib/systemd/system-sleep
  cat > /usr/lib/systemd/system-sleep/writerdeck-wifi <<'EOF'
#!/bin/sh
# Reload the Broadcom Wi-Fi driver around sleep; it's flaky on resume otherwise.
case "$1" in
  pre)  modprobe -r wl 2>/dev/null || true ;;
  post) modprobe wl 2>/dev/null || true ;;
esac
EOF
  chmod 0755 /usr/lib/systemd/system-sleep/writerdeck-wifi

  say "4/9  Creating the '$WRITER_USER' account (no admin rights, no password login)"
  if ! id "$WRITER_USER" >/dev/null 2>&1; then
    useradd --create-home --shell /bin/bash --comment "Writer" "$WRITER_USER"
  fi
  passwd -l "$WRITER_USER" >/dev/null
  usermod -aG video "$WRITER_USER"                  # screen brightness keys
  gpasswd -d "$WRITER_USER" sudo >/dev/null 2>&1 || true
  mkdir -p "$CONF_DIR" "$LIB_DIR"
  echo "$admin" > "$CONF_DIR/admin-user"
  echo "$WRITER_USER" > "$CONF_DIR/writer-user"
  echo "$PANEL_PORT" > "$CONF_DIR/panel-port"

  say "5/9  Locking the browser to Google Docs"
  local allow="" site
  for site in "${ALLOWED_SITES[@]}"; do allow+="\"$site\", "; done
  allow+="\"http://127.0.0.1:$PANEL_PORT\""
  local block='"*", "chrome://*", "file://*", "view-source:*", "javascript://*"' path
  for path in "${BLOCKED_PATHS[@]}"; do block+=", \"$path\""; done
  mkdir -p /etc/chromium/policies/managed
  cat > /etc/chromium/policies/managed/writerdeck.json <<EOF
{
  "URLBlocklist": [$block],
  "URLAllowlist": [$allow],
  "ExtensionInstallBlocklist": ["*"],
  "ExtensionInstallAllowlist": ["ghbmnnjooekpmoecnnnilnnbdlolhkhi", "ehcgponipmpiacffpejjhfacobbbnkoi"],
  "ExtensionInstallForcelist": ["ghbmnnjooekpmoecnnnilnnbdlolhkhi;https://clients2.google.com/service/update2/crx", "ehcgponipmpiacffpejjhfacobbbnkoi;http://127.0.0.1:$PANEL_PORT/paper-update.xml"],
  "DeveloperToolsAvailability": 2,
  "IncognitoModeAvailability": 1,
  "BrowserGuestModeEnabled": false,
  "BrowserAddPersonEnabled": false,
  "BrowserSignin": 0,
  "SyncDisabled": true,
  "DownloadRestrictions": 3,
  "AllowFileSelectionDialogs": false,
  "BookmarkBarEnabled": false,
  "DefaultSearchProviderEnabled": false,
  "SearchSuggestEnabled": false,
  "TranslateEnabled": false,
  "TaskManagerEndProcessEnabled": false,
  "BackgroundModeEnabled": false,
  "DefaultBrowserSettingEnabled": false,
  "MetricsReportingEnabled": false,
  "PromotionalTabsEnabled": false,
  "HttpsUpgradesEnabled": false,
  "DnsOverHttpsMode": "off",
  "BuiltInDnsClientEnabled": false,
  "PasswordManagerEnabled": true,
  "PrintingEnabled": false,
  "AllowDinosaurEasterEgg": false,
  "SpellcheckEnabled": true,
  "SpellcheckLanguage": ["en-US"]
}
EOF
  chmod 0644 /etc/chromium/policies/managed/writerdeck.json
  ok "Allowed: ${ALLOWED_SITES[*]} (plus the local Wi-Fi panel)"
  mkdir -p /etc/NetworkManager/conf.d /etc/NetworkManager/dnsmasq.d
  if [[ $BLOCK_WEB_PICTURES == 1 ]]; then
    # NetworkManager runs a small local name server; it answers "nowhere" for picture servers.
    printf '[main]\ndns=dnsmasq\n' > /etc/NetworkManager/conf.d/10-writerdeck-dns.conf
    {
      echo "# Managed by Carrel: no pictures from the internet."
      local host
      for host in "${PICTURE_HOSTS[@]}"; do
        echo "address=/$host/0.0.0.0"
        echo "address=/$host/::"
      done
    } > /etc/NetworkManager/dnsmasq.d/writerdeck-no-pictures.conf
    ok "Pictures from the internet blocked (${#PICTURE_HOSTS[@]} picture servers)"
  else
    rm -f /etc/NetworkManager/conf.d/10-writerdeck-dns.conf /etc/NetworkManager/dnsmasq.d/writerdeck-no-pictures.conf
  fi

  say "6/9  Installing the Docs kiosk, Wi-Fi panel and login-page window"
  install_files
  ok "Kiosk session, panel and helpers installed"

  say "7/9  Boot straight into Docs as '$WRITER_USER'"
  cat > /etc/greetd/config.toml <<EOF
# Managed by writerdeck. Boots straight into the Docs kiosk as '$WRITER_USER'.
[terminal]
vt = 1

[initial_session]
command = "$BIN_DIR/writerdeck-session"
user = "$WRITER_USER"

[default_session]
command = "$BIN_DIR/writerdeck-session"
user = "$WRITER_USER"
EOF
  mkdir -p /etc/systemd/system/greetd.service.d
  cat > /etc/systemd/system/greetd.service.d/writerdeck.conf <<'EOF'
[Unit]
Conflicts=getty@tty1.service
After=getty@tty1.service plymouth-quit.service plymouth-quit-wait.service
[Service]
Restart=always
EOF
  # Handoff from the boot screen to the Carrel screen: the boot screen leaves its
  # last frame up as it exits, and the text console behind it is first wiped and
  # turned white-on-white, so the moment in between is plain white instead of
  # black with leftover startup text. Only on a normal (splash) boot: the
  # keyholder's maintenance login keeps its ordinary readable console.
  mkdir -p /etc/systemd/system/plymouth-quit.service.d
  cat > /etc/systemd/system/plymouth-quit.service.d/carrel.conf <<'EOF'
[Service]
ExecStartPre=-/bin/sh -c 'grep -qw splash /proc/cmdline && printf "\\033]P7ffffff\\033]Pfffffff\\033[0;37;47m\\033[2J\\033[3J\\033[H" > /dev/tty1'
ExecStart=
ExecStart=-/usr/bin/plymouth quit --retain-splash
EOF
  systemctl set-default graphical.target >/dev/null
  systemctl enable greetd.service writerdeck-panel.service NetworkManager.service >/dev/null
  systemctl enable mbpfan.service >/dev/null 2>&1 || true
  systemctl enable bluetooth.service >/dev/null 2>&1 || true   # keyboards and mice, paired from the panel
  ok "Auto-login to the kiosk enabled"

  say "8/9  Closing the side doors (other consoles, SysRq, Ctrl+Alt+Del, power key)"
  local t
  for t in 2 3 4 5 6; do systemctl mask "getty@tty$t.service" >/dev/null 2>&1; done
  systemctl mask ctrl-alt-del.target >/dev/null 2>&1
  mkdir -p /etc/systemd/logind.conf.d
  cat > /etc/systemd/logind.conf.d/writerdeck.conf <<'EOF'
[Login]
NAutoVTs=0
ReserveVT=0
HandleLidSwitch=suspend
# The MacBook power key sits right above Delete: a tap does nothing, hold it to shut down.
HandlePowerKey=ignore
HandlePowerKeyLongPress=poweroff
EOF
  echo "kernel.sysrq = 0" > /etc/sysctl.d/90-writerdeck.conf
  mkdir -p /var/log/journal          # keep logs across reboots for the keyholder
  systemd-tmpfiles --create --prefix /var/log/journal >/dev/null 2>&1 || true
  cat > /etc/apt/apt.conf.d/20auto-upgrades <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
EOF
  ok "Security updates install automatically (browser included)"

  say "9/9  Boot screen and boot menu"
  mkdir -p /usr/share/plymouth/themes/writerdeck /etc/plymouth
  cat > /usr/share/plymouth/themes/writerdeck/writerdeck.plymouth <<'WD_EOF'
[Plymouth Theme]
Name=Carrel
Description=Carrel: a quiet white boot screen
ModuleName=script

[script]
ImageDir=/usr/share/plymouth/themes/writerdeck
ScriptFile=/usr/share/plymouth/themes/writerdeck/writerdeck.script
WD_EOF
  cat > /usr/share/plymouth/themes/writerdeck/writerdeck.script <<'WD_EOF'
# Carrel boot screen: white page, pixel-script logo that fades in.
Window.SetBackgroundTopColor(1, 1, 1);
Window.SetBackgroundBottomColor(1, 1, 1);

logo.image = Image("logo.png");
# Shrink the logo if a screen is ever too narrow for it.
max_width = Window.GetWidth() * 0.9;
if (logo.image.GetWidth() > max_width)
  logo.image = logo.image.Scale(max_width, logo.image.GetHeight() * max_width / logo.image.GetWidth());

logo.sprite = Sprite(logo.image);
logo.sprite.SetX(Window.GetX() + (Window.GetWidth() - logo.image.GetWidth()) / 2);
logo.sprite.SetY(Window.GetY() + (Window.GetHeight() - logo.image.GetHeight()) / 2);
logo.sprite.SetOpacity(0);

fade = 0;
fun refresh_callback ()
{
  if (fade < 1)
  {
    fade = fade + 0.03;
    if (fade > 1) fade = 1;
    logo.sprite.SetOpacity(fade);
  }
}
Plymouth.SetRefreshFunction(refresh_callback);

# Keep any boot messages and prompts off the screen (they're still logged).
fun message_callback (text) { }
Plymouth.SetMessageFunction(message_callback);
WD_EOF
  base64 -d > /usr/share/plymouth/themes/writerdeck/logo.png <<'WD_EOF'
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
7XeeAAAAAElFTkSuQmCC
WD_EOF
  printf '[Daemon]\nTheme=writerdeck\nShowDelay=0\n' > /etc/plymouth/plymouthd.conf
  if command -v plymouth-set-default-theme >/dev/null; then
    plymouth-set-default-theme writerdeck >/dev/null 2>&1 || true
  fi
  if command -v update-initramfs >/dev/null; then
    update-initramfs -u >/dev/null 2>&1 && ok "Carrel boot screen installed" || warn "Couldn't rebuild the boot image; the boot screen may not show."
  fi
  mkdir -p /etc/default/grub.d
  cat > /etc/default/grub.d/writerdeck.cfg <<'EOF'
GRUB_TIMEOUT=2
GRUB_TIMEOUT_STYLE=menu
GRUB_DISABLE_RECOVERY=true
GRUB_DISABLE_SUBMENU=y
GRUB_DISABLE_OS_PROBER=true
# s2idle = light sleep: MacBooks won't wake from deep sleep (S3) except via the power button.
# splash + quiet: the Carrel boot screen instead of scrolling startup text (still logged).
GRUB_CMDLINE_LINUX_DEFAULT="quiet splash loglevel=3 systemd.show_status=false rd.udev.log_level=3 vt.global_cursor_default=0 mem_sleep_default=s2idle"
EOF
  cat > /etc/grub.d/42_writerdeck_maintenance <<'EOF'
#!/bin/sh
# Carrel maintenance entry: boots to a text login instead of the Docs kiosk.
# Once `carrel lock` has run, choosing it needs the keyholder's boot password.
set -e
. /usr/share/grub/grub-mkconfig_lib
KERNEL=$(ls -1 /boot/vmlinuz-* 2>/dev/null | sort -V | tail -n 1)
[ -n "$KERNEL" ] || exit 0
VERSION=${KERNEL#/boot/vmlinuz-}
INITRD=/boot/initrd.img-$VERSION
ROOT_UUID=$(grub-probe --target=fs_uuid /)
BOOT_DEVICE=$(grub-probe --target=device /boot)
echo "menuentry 'Carrel maintenance (keyholder only)' --class debian {"
prepare_grub_to_access_device "$BOOT_DEVICE" | sed 's/^/\t/'
echo "	linux $(make_system_path_relative_to_its_root "$KERNEL") root=UUID=$ROOT_UUID ro ${GRUB_CMDLINE_LINUX:-} systemd.unit=multi-user.target"
echo "	initrd $(make_system_path_relative_to_its_root "$INITRD")"
echo "}"
EOF
  chmod 0755 /etc/grub.d/42_writerdeck_maintenance
  # Macs reliably boot only from the "removable media" location. Put a copy of the
  # boot loader there, and tell Debian to keep that copy updated from now on.
  if [[ -d /sys/firmware/efi ]]; then
    echo "grub-efi-amd64 grub2/force_efi_extra_removable boolean true" | debconf-set-selections
    if grub-install --target=x86_64-efi --efi-directory=/boot/efi --removable >/dev/null 2>&1; then
      ok "Boot loader copied to the Mac-friendly location"
    else
      warn "Couldn't copy the boot loader to the removable location. If the Mac shows a flashing folder, hold Option at power-on and pick EFI Boot."
    fi
  fi
  update-grub
  [[ -f /etc/grub.d/01_writerdeck_password ]] && chmod 0600 /boot/grub/grub.cfg   # already locked: keep it that way

  # Hand the Ethernet adapter to NetworkManager too (takes effect after reboot).
  if [[ -f /etc/network/interfaces ]] && grep -qE '^\s*(auto|allow-hotplug)\s+[^l]' /etc/network/interfaces; then
    cp -a /etc/network/interfaces /etc/network/interfaces.writerdeck-backup
    printf 'source /etc/network/interfaces.d/*\n\nauto lo\niface lo inet loopback\n' > /etc/network/interfaces
  fi

  if [[ $(realpath "${BASH_SOURCE[0]}") != /usr/local/sbin/carrel ]]; then
    install -m 0755 "${BASH_SOURCE[0]}" /usr/local/sbin/carrel
  fi
  ln -sfn carrel /usr/local/sbin/writerdeck     # the old command name still works
  echo "$CARREL_VERSION" > "$CONF_DIR/version"

  say "Done."
  if [[ -f /etc/grub.d/01_writerdeck_password ]]; then
    printf '\n  Carrel %s installed. Still locked. Reboot to use it:  sudo reboot\n\n' "$CARREL_VERSION"
    return
  fi
  cat <<EOF

  Next:
    1. Reboot:  sudo reboot
    2. It boots into Google Docs. Sign in to your Google account.
    3. Press Cmd+Option+W to open the Wi-Fi panel. Join your home Wi-Fi
       (and your phone's hotspot while its Personal Hotspot screen is open).
    4. Unplug the Ethernet adapter and make sure Docs still works.
    5. With your keyholder: reboot, pick "Carrel maintenance" in the boot
       menu, log in as '$admin', and run:  sudo carrel lock

EOF
}

install_files() {
  local hotkey_opts="srvrkeys:none"
  [[ $MAC_SHORTCUTS == 1 ]] && hotkey_opts="altwin:ctrl_win,srvrkeys:none"

  # --- the session greetd starts ---------------------------------------------
  cat > "$BIN_DIR/writerdeck-session" <<EOF
#!/bin/sh
# Carrel kiosk session (started by greetd as '$WRITER_USER').
export XDG_CURRENT_DESKTOP=sway XDG_SESSION_TYPE=wayland XDG_SESSION_DESKTOP=sway
exec sway --config $CONF_DIR/sway.conf
EOF

  # --- sway: one full-screen window, one hotkey, nothing else ------------------
  cat > "$CONF_DIR/sway.conf" <<EOF
# Managed by writerdeck. Only the bindings below exist: no terminal, no launcher,
# no workspace switching, no exit. Ctrl+Alt+F1..F12 console switching is off.
xwayland disable
default_border none
default_floating_border pixel 2
hide_edge_borders both
focus_follows_mouse no
seat * hide_cursor 4000
# The boot-screen logo stays behind everything (same spot as during startup).
output * bg /usr/share/plymouth/themes/writerdeck/logo.png center #ffffff

input type:keyboard {
    xkb_layout us
    xkb_options $hotkey_opts
    repeat_delay 300
    repeat_rate 30
}
input type:touchpad {
    tap enabled
    natural_scroll enabled
    dwt enabled
    click_method clickfinger
}

for_window [app_id="io.writerdeck.panel"] floating enable, resize set 560 600, move position center
for_window [app_id="io.writerdeck.portal"] floating enable, resize set 1000 700, move position center
# Anything Docs pops open (help pages, "upgrade" offers, blocked links) floats on top,
# so Docs stays full screen. The ✕ in the bar closes it.
for_window [app_id="^chromium"] floating enable, resize set 1000 680, move position center

# Cmd+Option+W (Ctrl+Option+W also works): Wi-Fi / battery / shut down panel
bindsym --to-code Ctrl+Mod1+w exec $BIN_DIR/writerdeck-panel
# Cmd+Option+E: paper mode (warm tint + grayscale Docs) on/off
bindsym --to-code Ctrl+Mod1+e exec $BIN_DIR/writerdeck-paper toggle
bindsym XF86MonBrightnessUp   exec brightnessctl -q set 5%+
bindsym XF86MonBrightnessDown exec brightnessctl -q set 5%-
bindsym XF86KbdBrightnessUp   exec brightnessctl -q -d 'smc::kbd_backlight' set 10%+
bindsym XF86KbdBrightnessDown exec brightnessctl -q -d 'smc::kbd_backlight' set 10%-

# Thin status bar along the top: Wi-Fi, battery, clock. Click it for the Wi-Fi panel.
bar {
    position top
    # Hidden until Docs opens (writerdeck-docs shows it), so startup is just the logo.
    mode invisible
    height 20
    font pango:DejaVu Sans 10
    status_command /usr/bin/python3 -I $BIN_DIR/writerdeck-status
    workspace_buttons no
    binding_mode_indicator no
    tray_output none
    status_edge_padding 10
    colors {
        background #1c1b19
        statusline #ece8df
        separator  #1c1b19
    }
}

exec $BIN_DIR/writerdeck-docs
exec $BIN_DIR/writerdeck-watch
EOF

  # --- Google Docs, restarted if it's ever closed -------------------------------
  cat > "$BIN_DIR/writerdeck-docs" <<EOF
#!/bin/sh
# Keeps Google Docs open. Closing the window just brings it back.
# At startup the logo stays up until Wi-Fi is online (up to 25 seconds), so Docs
# opens ready instead of on a "no internet" page. Still offline after that? The
# Wi-Fi panel opens, and Docs opens behind it (Docs Offline works without Wi-Fi).
online() { case \$(nmcli -t -f CONNECTIVITY general 2>/dev/null) in full|portal) return 0;; esac; return 1; }
if nmcli -t -f TYPE connection show 2>/dev/null | grep -q wireless; then   # only wait if a network is saved
  i=0
  while [ \$i -lt 50 ] && ! online; do sleep 0.5; i=\$((i + 1)); done
fi
swaymsg bar mode dock >/dev/null 2>&1
online || $BIN_DIR/writerdeck-panel
while true; do
  chromium --ozone-platform=wayland --password-store=basic \\
    --no-first-run --no-default-browser-check --start-maximized \\
    --app="$DOCS_URL"
  sleep 1
done
EOF

  # --- the hotkey: toggle the panel ---------------------------------------------
  cat > "$BIN_DIR/writerdeck-panel" <<EOF
#!/bin/sh
# Opens the panel on a tab (wifi, bluetooth or shortcuts). If it's already open:
# the hotkey or the same tab closes it; a different tab switches to that tab.
tab=\${1:-wifi}
state="\${XDG_RUNTIME_DIR:-/tmp}/carrel-panel-tab"
if swaymsg -t get_tree 2>/dev/null | grep -q '"app_id": "io.writerdeck.panel"'; then
  swaymsg '[app_id="io.writerdeck.panel"] kill' >/dev/null
  if [ -z "\$1" ] || [ "\$(cat "\$state" 2>/dev/null)" = "\$tab" ]; then exit 0; fi
  sleep 0.3
fi
echo "\$tab" > "\$state"
/usr/bin/python3 -I $BIN_DIR/writerdeck-panel-window "\$tab" >/dev/null 2>&1 &
EOF

  # --- a tiny font with the Bluetooth symbol for the top bar ----------------------
  mkdir -p /usr/local/share/fonts/carrel
  base64 -d > /usr/local/share/fonts/carrel/carrel-icons.ttf <<'WD_EOF'
AAEAAAAKAIAAAwAgT1MvMtuxWrwAAAEoAAAAYGNtYXAADBclAAABkAAAADRnbHlm8fcNygAAAcwA
AABgaGVhZDAYhMIAAACsAAAANmhoZWEF0gIrAAAA5AAAACRobXR4BJwAUAAAAYgAAAAIbG9jYQAw
AAAAAAHEAAAABm1heHAACAAWAAABCAAAACBuYW1lgDB1WQAAAiwAAABvcG9zdNzq4z4AAAKcAAAA
MAABAAAAAQAA2nvctl8PPPUAAQPoAAAAAOcyoIQAAAAA5zKghABH/7sCVwMfAAAAAwACAAAAAAAA
AAEAAAMg/zgAAAKoAFAASAJgAAEAAAAAAAAAAAAAAAAAAAACAAEAAAACABQABQAAAAAAAgAAAAAA
AAAAAAAAAAAAAAAAAwJOAZAABQAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAgAAAAAAAPz8/PwAAFtIW0gMg/zgAAAMgAMgAAAAAAAAAAAAAAAAAAAAgAAAB9AAAAqgA
UAAAAAIAAAADAAAAFAADAAEAAAAUAAQAIAAAAAQABAABAAAW0v//AAAW0v//6S8AAQAAAAAAAAAA
ADAAAAAFAEf/uwJXAx8AAwAHAAsADwATAAA3ARcBASU3BScRIxEDJRcFNwE3AUcB2Dj+KAGg/vo4
AQbZVBEBBjj++s7+KDgB2MEBqj7+VgFy7D7s2/y+A0L86+w+7LQBqj7+VgAAAAQANgABAAAAAAAB
AAwAAAABAAAAAAACAAcADAADAAEECQABABgAEwADAAEECQACAA4AK0NhcnJlbCBJY29uc1JlZ3Vs
YXIAQwBhAHIAcgBlAGwAIABJAGMAbwBuAHMAUgBlAGcAdQBsAGEAcgAAAgAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAACAAABAglibHVldG9vdGg=
WD_EOF
  chmod 0644 /usr/local/share/fonts/carrel/carrel-icons.ttf
  command -v fc-cache >/dev/null && fc-cache -f /usr/local/share/fonts/carrel >/dev/null 2>&1 || true

  # --- background helper: login-page window + low battery ------------------------
  cat > "$BIN_DIR/writerdeck-watch" <<'EOF'
#!/bin/bash
# Runs inside the writer's session.
#  * Opens the Wi-Fi login window when a network wants you to log in first
#    (once per network, or again when you press the button in the panel).
#  * Warns once when the battery drops to 10% while unplugged.
last_conn="" warned=0 tick=0
last_flag=$(stat -c %Y /run/writerdeck/portal-request 2>/dev/null || echo 0)
BAT=$(ls -d /sys/class/power_supply/BAT* 2>/dev/null | head -n 1)
while sleep 2; do
  /usr/local/bin/writerdeck-paper apply
  (( ++tick % 3 == 0 )) || continue
  conn=$(nmcli -t -f CONNECTIVITY general 2>/dev/null || echo unknown)
  flag=$(stat -c %Y /run/writerdeck/portal-request 2>/dev/null || echo 0)
  if [[ $conn == portal ]] && ! pgrep -u "$(id -u)" -f writerdeck-portal >/dev/null; then
    if [[ $last_conn != portal || $flag -gt $last_flag ]]; then
      /usr/local/bin/writerdeck-portal >/dev/null 2>&1 &
    fi
  fi
  last_conn=$conn last_flag=$flag
  if [[ -n $BAT ]] && (( tick % 30 == 0 )); then
    cap=$(cat "$BAT/capacity" 2>/dev/null || echo 100)
    state=$(cat "$BAT/status" 2>/dev/null || echo Unknown)
    if [[ $state == Discharging && $cap -le 10 && $warned -eq 0 ]]; then
      swaynag -t warning -m "Battery at ${cap}%. Plug in your charger." >/dev/null 2>&1 &
      warned=1
    elif [[ $state != Discharging ]]; then
      warned=0
    fi
  fi
done
EOF

  # --- Wi-Fi login window, panel backend and page ----------------------------------
  cat > "$BIN_DIR/writerdeck-portal" <<'WD_EOF'
#!/usr/bin/env python3
"""Writerdeck Wi-Fi login window.

Public Wi-Fi (coffee shops, airports, hotels) often wants you to click "I agree"
on a login page before you get internet. Those pages live on random websites,
so the Docs-only browser can't show them. This small window can, with limits:

  * it only opens while the network has NOT let you online yet,
  * it has no address bar, no downloads and no pop-up windows,
  * it closes itself the moment the internet works, or after 5 minutes.
"""
import json
import threading
import time
import urllib.request
from urllib.parse import urlsplit

import os

import gi

gi.require_version("Gtk", "3.0")
gi.require_version("WebKit2", "4.1")
from gi.repository import GLib, Gtk, WebKit2  # noqa: E402

START_URL = "http://neverssl.com/"   # plain-HTTP page that login portals intercept
MAX_SECONDS = 300
NOT_ONLINE = {"portal"}


def panel_port():
    try:
        with open("/etc/writerdeck/panel-port") as fh:
            return int(fh.read().strip())
    except (OSError, ValueError):
        return 8099


def connectivity(check=False):
    """Ask the Writerdeck panel service (it runs NetworkManager's online check as root)."""
    port = panel_port()
    url = f"http://127.0.0.1:{port}/api/connectivity" + ("?check=1" if check else "")
    req = urllib.request.Request(url, headers={"X-Writerdeck": "1", "Host": f"127.0.0.1:{port}"})
    try:
        with urllib.request.urlopen(req, timeout=25) as resp:
            return json.load(resp).get("connectivity", "unknown")
    except (OSError, ValueError):
        return "unknown"


class PortalApp(Gtk.Application):
    def __init__(self):
        super().__init__(application_id="io.writerdeck.portal")
        self.started = time.monotonic()
        self.label = None

    def do_activate(self):
        if self.label is not None:
            return  # already open
        if connectivity(check=True) not in NOT_ONLINE:
            self.quit()  # already online (or no network): nothing to log in to
            return
        win = Gtk.ApplicationWindow(application=self, title="Wi-Fi login")
        win.set_default_size(1000, 700)

        bar = Gtk.Box(spacing=12)
        bar.set_border_width(8)
        self.label = Gtk.Label(xalign=0)
        self.label.set_line_wrap(True)
        close = Gtk.Button(label="Close")
        close.connect("clicked", lambda *_: self.quit())
        bar.pack_start(self.label, True, True, 0)
        bar.pack_end(close, False, False, 0)

        context = WebKit2.WebContext.new_ephemeral()
        context.connect("download-started", lambda _ctx, download: download.cancel())
        view = WebKit2.WebView.new_with_context(context)
        # Plain software drawing: avoids blank windows on some graphics setups.
        view.get_settings().set_hardware_acceleration_policy(WebKit2.HardwareAccelerationPolicy.NEVER)
        view.connect("create", self.keep_popups_in_this_window)
        view.connect("decide-policy", self.only_the_login_site)
        view.load_uri(START_URL)

        box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
        box.pack_start(bar, False, False, 0)
        box.pack_start(view, True, True, 0)
        win.add(box)
        self.update_label(MAX_SECONDS)
        win.show_all()
        threading.Thread(target=self.watch, daemon=True).start()

    @staticmethod
    def only_the_login_site(view, decision, decision_type):
        """Redirects and form submits may go anywhere (that's how login pages work),
        but clicking a link to a different website is blocked."""
        if decision_type not in (WebKit2.PolicyDecisionType.NAVIGATION_ACTION,
                                 WebKit2.PolicyDecisionType.NEW_WINDOW_ACTION):
            return False
        action = decision.get_navigation_action()
        if action.get_navigation_type() != WebKit2.NavigationType.LINK_CLICKED:
            return False
        target = urlsplit(action.get_request().get_uri() or "").hostname
        current = urlsplit(view.get_uri() or "").hostname
        if target and current and target != current:
            decision.ignore()
            return True
        return False

    @staticmethod
    def keep_popups_in_this_window(view, action):
        uri = action.get_request().get_uri()
        if uri:
            view.load_uri(uri)
        return None

    def update_label(self, left):
        left = max(0, int(left))
        self.label.set_text(
            "Log in to this Wi-Fi network. This window closes on its own once you're online "
            f"({left // 60}:{left % 60:02d} left)."
        )
        return False

    def watch(self):
        while True:
            time.sleep(4)
            left = MAX_SECONDS - (time.monotonic() - self.started)
            if left <= 0 or connectivity(check=True) not in NOT_ONLINE:
                GLib.idle_add(self.quit)
                return
            GLib.idle_add(self.update_label, left)


if __name__ == "__main__":
    os.environ.setdefault("WEBKIT_DISABLE_COMPOSITING_MODE", "1")
    GLib.set_prgname("io.writerdeck.portal")   # window id the sway rules look for
    PortalApp().run(None)
WD_EOF
  cat > "$BIN_DIR/writerdeck-paper" <<'WD_EOF'
#!/bin/bash
# Writerdeck paper mode: warm screen tint (gammastep) + grayscale Docs (browser add-on).
#   writerdeck-paper toggle   switch on/off (Cmd+Option+E)
#   writerdeck-paper apply    match the screen tint to the saved setting
STATE=/var/lib/writerdeck/paper-mode
PORT=$(cat /etc/writerdeck/panel-port 2>/dev/null || echo 8099)

is_on() { [[ $(cat "$STATE" 2>/dev/null) == on ]]; }

apply() {
  if is_on; then
    if command -v gammastep >/dev/null && ! pgrep -u "$(id -u)" -x gammastep >/dev/null; then
      # Same warm temperature day and night, no fading: a constant paper tone.
      gammastep -m wayland -l 0:0 -t 4300:4300 -r >/dev/null 2>&1 &
    fi
  else
    pkill -u "$(id -u)" -x gammastep 2>/dev/null || true
  fi
}

case "${1:-apply}" in
  toggle)
    if is_on; then new=false; else new=true; fi
    python3 -I - "$PORT" "$new" <<'PY'
import json, sys, urllib.request
port, on = sys.argv[1], sys.argv[2] == "true"
req = urllib.request.Request(
    f"http://127.0.0.1:{port}/api/paper", data=json.dumps({"on": on}).encode(), method="POST",
    headers={"X-Writerdeck": "1", "Content-Type": "application/json"})
urllib.request.urlopen(req, timeout=5).read()
PY
    apply
    ;;
  *) apply ;;
esac
WD_EOF
  # Paper-mode add-on (signed). The browser installs it itself, as named in its policy.
  rm -rf "$LIB_DIR/paper-ext"
  base64 -d > "$LIB_DIR/paper.crx" <<'WD_EOF'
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
WD_EOF
  cat > "$LIB_DIR/paper-update.xml" <<EOF
<?xml version='1.0' encoding='UTF-8'?>
<gupdate xmlns='http://www.google.com/update2/response' protocol='2.0'>
  <app appid='ehcgponipmpiacffpejjhfacobbbnkoi'><updatecheck codebase='http://127.0.0.1:$PANEL_PORT/paper.crx' version='1.0' /></app>
</gupdate>
EOF
  chmod 0644 "$LIB_DIR/paper.crx" "$LIB_DIR/paper-update.xml"
  mkdir -p /var/lib/writerdeck
  if [[ "$PAPER_AT_STARTUP" == 1 ]]; then
    echo on > /var/lib/writerdeck/paper-mode
    cat > /etc/systemd/system/writerdeck-paper-default.service <<'EOF'
[Unit]
Description=Carrel: start in paper mode
Before=greetd.service writerdeck-panel.service

[Service]
Type=oneshot
ExecStart=/bin/sh -c 'mkdir -p /var/lib/writerdeck && echo on > /var/lib/writerdeck/paper-mode && chmod 0644 /var/lib/writerdeck/paper-mode'

[Install]
WantedBy=multi-user.target
EOF
    systemctl enable writerdeck-paper-default.service >/dev/null
  else
    systemctl disable writerdeck-paper-default.service >/dev/null 2>&1 || true
    rm -f /etc/systemd/system/writerdeck-paper-default.service
    [[ -f /var/lib/writerdeck/paper-mode ]] || echo off > /var/lib/writerdeck/paper-mode
  fi
  chmod 0644 /var/lib/writerdeck/paper-mode
  cat > "$BIN_DIR/writerdeck-panel-window" <<'WD_EOF'
#!/usr/bin/env python3
"""Carrel panel window: Wi-Fi, Bluetooth, shortcuts, battery and shut down.

A tiny dedicated window (WebKit), not a second browser: one window, floats over
Docs, can only show the panel page, and closes with Esc.
"""
import os
import sys

import gi

gi.require_version("Gtk", "3.0")
gi.require_version("Gdk", "3.0")
gi.require_version("WebKit2", "4.1")
from gi.repository import Gdk, GLib, Gtk, WebKit2  # noqa: E402


def panel_port():
    try:
        with open("/etc/writerdeck/panel-port") as fh:
            return int(fh.read().strip())
    except (OSError, ValueError):
        return 8099


PANEL_URL = f"http://127.0.0.1:{panel_port()}/"


class PanelApp(Gtk.Application):
    def __init__(self):
        super().__init__(application_id="io.writerdeck.panel")
        self.win = None

    def do_activate(self):
        if self.win is not None:
            self.win.present()
            return
        self.win = Gtk.ApplicationWindow(application=self, title="Carrel")
        self.win.set_default_size(560, 600)
        self.win.connect("key-press-event", self.on_key)

        context = WebKit2.WebContext.new_ephemeral()
        context.connect("download-started", lambda _ctx, download: download.cancel())
        view = WebKit2.WebView.new_with_context(context)
        # Plain software drawing: avoids blank windows on some graphics setups.
        view.get_settings().set_hardware_acceleration_policy(WebKit2.HardwareAccelerationPolicy.NEVER)
        view.connect("decide-policy", self.only_the_panel)
        view.connect("create", lambda *_: None)        # no pop-up windows
        view.connect("close", lambda *_: self.quit())  # page's Esc handler calls window.close()
        tab = sys.argv[1] if len(sys.argv) > 1 and sys.argv[1] in ("wifi", "bluetooth", "shortcuts") else "wifi"
        view.load_uri(PANEL_URL + "#" + tab)

        self.win.add(view)
        self.win.show_all()

    def on_key(self, _win, event):
        if event.keyval == Gdk.KEY_Escape:
            self.quit()
            return True
        return False

    @staticmethod
    def only_the_panel(_view, decision, decision_type):
        if decision_type in (WebKit2.PolicyDecisionType.NAVIGATION_ACTION,
                             WebKit2.PolicyDecisionType.NEW_WINDOW_ACTION):
            uri = decision.get_navigation_action().get_request().get_uri() or ""
            if not uri.startswith(PANEL_URL):
                decision.ignore()
                return True
        return False


if __name__ == "__main__":
    os.environ.setdefault("WEBKIT_DISABLE_COMPOSITING_MODE", "1")
    GLib.set_prgname("io.writerdeck.panel")   # window id the sway rules look for
    PanelApp().run([sys.argv[0]])
WD_EOF
  cat > "$BIN_DIR/writerdeck-status" <<'WD_EOF'
#!/usr/bin/env python3
"""Carrel status bar: ⌘ Shortcuts · Bluetooth · Wi-Fi · battery · clock, across the top.

Feeds sway's built-in bar (i3bar JSON protocol). Clicking anywhere on it opens
the Wi-Fi panel. While a pop-up window is open (something Docs opened, or the
Wi-Fi login window), a "✕ Close" button appears at the left; clicking it closes
the pop-up and leaves Docs alone. Updates every 5 seconds, right away after a
click, and whenever a window opens or closes.
"""
import glob
import json
import os
import subprocess
import sys
import threading
import time
import urllib.request

PANEL = "/usr/local/bin/writerdeck-panel"
# Windows that count as pop-ups: browser windows other than the Docs app window
# (whose app_id starts with "chrome-"), and the Wi-Fi login window.
POPUPS = ['[app_id="^chromium"]', '[app_id="io.writerdeck.portal"]']
# Which panel tab each part of the bar opens.
TABS = {"shortcuts": "shortcuts", "bluetooth": "bluetooth"}


def panel_port():
    try:
        return int(open("/etc/writerdeck/panel-port").read().strip())
    except (OSError, ValueError):
        return 8099


def bluetooth():
    """Bluetooth icon, plus the connected device's name. None if there's no Bluetooth."""
    port = panel_port()
    req = urllib.request.Request(f"http://127.0.0.1:{port}/api/bt",
                                 headers={"X-Writerdeck": "1", "Host": f"127.0.0.1:{port}"})
    try:
        with urllib.request.urlopen(req, timeout=3) as resp:
            s = json.load(resp)
    except (OSError, ValueError):
        return None
    if not s.get("available"):
        return None
    if not s.get("powered"):
        return ("ᛒ", "#8a857b")
    names = [d["name"] for d in s.get("devices", []) if d.get("connected")]
    if names:
        name = names[0] if len(names[0]) <= 16 else names[0][:15] + "…"
        return (f"ᛒ {name}" + (f" +{len(names) - 1}" if len(names) > 1 else ""), None)
    return ("ᛒ", None)
wake = threading.Event()


def run(args):
    try:
        return subprocess.run(args, capture_output=True, text=True, timeout=5).stdout
    except (OSError, subprocess.TimeoutExpired):
        return ""


def wifi():
    ssid = ""
    for line in run(["nmcli", "-t", "-f", "ACTIVE,SSID", "device", "wifi"]).splitlines():
        if line.startswith("yes:"):
            ssid = line[4:].replace("\\:", ":")
            break
    state = run(["nmcli", "-t", "-f", "CONNECTIVITY", "general"]).strip()
    if not ssid:
        wired = any(l.endswith(":connected") for l in
                    run(["nmcli", "-t", "-f", "TYPE,STATE", "device"]).splitlines()
                    if l.startswith("ethernet:"))
        return ("▂▄▆ Wired", None) if wired else ("No Wi-Fi", "#e07a66")
    if state == "portal":
        return (f"▂▄▆ {ssid} · login needed", "#e0b866")
    if state in ("limited", "none"):
        return (f"▂▄▆ {ssid} · no internet", "#e0b866")
    return (f"▂▄▆ {ssid}", None)


def battery():
    for bat in sorted(glob.glob("/sys/class/power_supply/BAT*")):
        try:
            cap = int(open(os.path.join(bat, "capacity")).read().strip())
            state = open(os.path.join(bat, "status")).read().strip()
        except (OSError, ValueError):
            continue
        charging = state in ("Charging", "Full", "Not charging")
        color = "#e07a66" if cap <= 10 and not charging else None
        return (f"{cap}%" + (" ⚡" if charging else ""), color)
    return None


def block(name, text, color=None):
    b = {"name": name, "full_text": f" {text} ", "separator": False, "separator_block_width": 14}
    if color:
        b["color"] = color
    return b


def paper_on():
    try:
        return open("/var/lib/writerdeck/paper-mode").read().strip() == "on"
    except OSError:
        return False


def popup_open():
    try:
        tree = json.loads(run(["swaymsg", "-t", "get_tree"]) or "{}")
    except ValueError:
        return False
    stack = [tree]
    while stack:
        node = stack.pop()
        app = node.get("app_id") or ""
        if node.get("pid") and (app.startswith("chromium") or app == "io.writerdeck.portal"):
            return True
        stack.extend(node.get("nodes", []) + node.get("floating_nodes", []))
    return False


def close_popups():
    for criteria in POPUPS:
        run(["swaymsg", criteria + " kill"])


def line():
    blocks = []
    if popup_open():
        blocks.append(block("close", "✕ Close", "#ffffff"))
    blocks.append(block("shortcuts", "⌘ Shortcuts", "#b8b2a6"))
    if paper_on():
        blocks.append(block("paper", "paper"))
    bt = bluetooth()
    if bt:
        blocks.append(block("bluetooth", *bt))
    text, color = wifi()
    blocks.append(block("wifi", text, color))
    bat = battery()
    if bat:
        blocks.append(block("battery", *bat))
    blocks.append(block("clock", time.strftime("%-I:%M %p")))
    return blocks


def listen_for_clicks():
    for raw in sys.stdin:
        raw = raw.strip().lstrip(",")
        if raw in ("", "["):
            continue
        try:
            click = json.loads(raw)
        except ValueError:
            continue
        if click.get("name") == "close":
            close_popups()
        else:
            tab = TABS.get(click.get("name"), "wifi")
            subprocess.Popen([PANEL, tab], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        wake.set()


def watch_windows():
    """Refresh the bar as soon as a window opens or closes."""
    while True:
        try:
            proc = subprocess.Popen(["swaymsg", "-t", "subscribe", "-m", '["window"]'],
                                    stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
            for _ in proc.stdout:
                wake.set()
        except OSError:
            pass
        time.sleep(5)


def main():
    print(json.dumps({"version": 1, "click_events": True}), flush=True)
    print("[", flush=True)
    threading.Thread(target=listen_for_clicks, daemon=True).start()
    threading.Thread(target=watch_windows, daemon=True).start()
    while True:
        print(json.dumps(line()) + ",", flush=True)
        wake.wait(5)
        wake.clear()


if __name__ == "__main__":
    main()
WD_EOF
  cat > "$LIB_DIR/panel-server.py" <<'WD_EOF'
#!/usr/bin/env python3
"""Carrel control panel backend.

Serves the small Wi-Fi / Bluetooth / battery / power panel on 127.0.0.1 only.
Runs as root (via systemd) so the writer account never needs admin rights:
it can join, switch and forget Wi-Fi networks, and pair keyboards, mice and
trackpads over Bluetooth, through this panel, and nothing else.
"""
import glob
import json
import os
import random
import re
import subprocess
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

PORT = int(os.environ.get("WRITERDECK_PANEL_PORT", "8099"))
HTML_PATH = os.environ.get("WRITERDECK_PANEL_HTML", "/usr/local/lib/writerdeck/panel.html")
LIB_DIR = os.environ.get("WRITERDECK_LIB_DIR", "/usr/local/lib/writerdeck")
# The browser installs the paper-mode add-on from here (named in the browser policy).
STATIC = {"/paper-update.xml": ("paper-update.xml", "text/xml"),
          "/paper.crx": ("paper.crx", "application/x-chrome-extension")}
RUN_DIR = os.environ.get("WRITERDECK_RUN_DIR", "/run/writerdeck")
PORTAL_FLAG = os.path.join(RUN_DIR, "portal-request")
STATE_DIR = os.environ.get("WRITERDECK_STATE_DIR", "/var/lib/writerdeck")
PAPER_FILE = os.path.join(STATE_DIR, "paper-mode")
ALLOWED_HOSTS = {f"127.0.0.1:{PORT}", f"localhost:{PORT}"}


def run(args, timeout=45):
    try:
        p = subprocess.run(args, capture_output=True, text=True, timeout=timeout)
        return p.returncode, p.stdout, p.stderr
    except subprocess.TimeoutExpired:
        return 1, "", "timed out"
    except FileNotFoundError as exc:
        return 1, "", str(exc)


def split_terse(line):
    """Split one line of `nmcli -t` output. nmcli escapes ':' and '\\' with a backslash."""
    fields, cur, escaped = [], [], False
    for ch in line:
        if escaped:
            cur.append(ch)
            escaped = False
        elif ch == "\\":
            escaped = True
        elif ch == ":":
            fields.append("".join(cur))
            cur = []
        else:
            cur.append(ch)
    fields.append("".join(cur))
    return fields


def known_wifi():
    _, out, _ = run(["nmcli", "-t", "-f", "NAME,TYPE", "connection", "show"])
    names = set()
    for line in out.splitlines():
        f = split_terse(line)
        if len(f) >= 2 and f[1] == "802-11-wireless":
            names.add(f[0])
    return names


def wifi_device_present():
    _, out, _ = run(["nmcli", "-t", "-f", "TYPE", "device"])
    return any(line.strip() == "wifi" for line in out.splitlines())


def battery():
    for bat in sorted(glob.glob("/sys/class/power_supply/BAT*")):
        try:
            with open(os.path.join(bat, "capacity")) as fh:
                cap = int(fh.read().strip())
            with open(os.path.join(bat, "status")) as fh:
                state = fh.read().strip()
            return {"battery": cap, "charging": state in ("Charging", "Full", "Not charging")}
        except (OSError, ValueError):
            continue
    return {"battery": None, "charging": False}


def status():
    _, out, _ = run(["nmcli", "-t", "-f", "CONNECTIVITY", "general"])
    connectivity = out.strip() or "unknown"
    _, out, _ = run(["nmcli", "-t", "-f", "ACTIVE,SSID", "device", "wifi"])
    ssid = ""
    for line in out.splitlines():
        f = split_terse(line)
        if len(f) >= 2 and f[0] == "yes":
            ssid = f[1]
            break
    result = {"connectivity": connectivity, "ssid": ssid, "wifi_ok": wifi_device_present()}
    result.update(battery())
    return result


def networks(rescan):
    args = ["nmcli", "-t", "-f", "IN-USE,SSID,SIGNAL,SECURITY", "device", "wifi", "list",
            "--rescan", "yes" if rescan else "auto"]
    _, out, _ = run(args)
    known = known_wifi()
    best = {}
    for line in out.splitlines():
        f = split_terse(line)
        if len(f) < 4 or not f[1].strip():
            continue  # hidden networks have no name
        ssid, security = f[1], f[3].strip()
        try:
            signal = int(f[2] or 0)
        except ValueError:
            signal = 0
        entry = best.setdefault(ssid, {
            "ssid": ssid, "signal": 0, "in_use": False, "known": ssid in known,
            "secure": False, "enterprise": False,
        })
        entry["signal"] = max(entry["signal"], signal)
        entry["in_use"] = entry["in_use"] or f[0].strip() == "*"
        entry["secure"] = entry["secure"] or security not in ("", "--")
        entry["enterprise"] = entry["enterprise"] or "802.1X" in security
    return sorted(best.values(), key=lambda n: (not n["in_use"], not n["known"], -n["signal"]))


def friendly(err):
    text = (err or "").strip()
    low = text.lower()
    if "secrets were required" in low or "psk" in low or "password" in low:
        return "That password didn't work. Check it and try again."
    if "no network with ssid" in low:
        return "That network is out of range right now. Try Rescan."
    if "timed out" in low or "timeout" in low:
        return "The network didn't answer in time. Try again."
    if not text:
        return "Couldn't connect to that network."
    return "Couldn't connect: " + text.splitlines()[-1][:200]


def connect(ssid, password):
    if not ssid or len(ssid) > 64:
        return {"ok": False, "error": "That network name doesn't look right."}
    if len(password) > 128:
        return {"ok": False, "error": "That password is too long."}
    known = known_wifi()
    if ssid in known and not password:
        rc, _, err = run(["nmcli", "--wait", "30", "connection", "up", "id", ssid])
        if rc != 0:
            return {"ok": False, "error": friendly(err), "need_password": True}
        return {"ok": True}
    if ssid in known:
        # New password for a saved network: try it, and put the old one back if it fails.
        _, old, _ = run(["nmcli", "-s", "-g", "802-11-wireless-security.psk", "connection", "show", "id", ssid])
        run(["nmcli", "connection", "modify", "id", ssid, "802-11-wireless-security.psk", password])
        rc, _, err = run(["nmcli", "--wait", "30", "connection", "up", "id", ssid])
        if rc != 0:
            run(["nmcli", "connection", "modify", "id", ssid, "802-11-wireless-security.psk", old.strip()])
            return {"ok": False, "error": friendly(err), "need_password": True}
        return {"ok": True}
    args = ["nmcli", "--wait", "30", "device", "wifi", "connect", ssid]
    if password:
        args += ["password", password]
    rc, _, err = run(args)
    if rc != 0:
        run(["nmcli", "connection", "delete", "id", ssid])  # don't keep a broken profile
        return {"ok": False, "error": friendly(err), "need_password": True}
    return {"ok": True}


def forget(ssid):
    if ssid not in known_wifi():
        return {"ok": False, "error": "That isn't a saved Wi-Fi network."}
    rc, _, err = run(["nmcli", "connection", "delete", "id", ssid])
    return {"ok": rc == 0, "error": "" if rc == 0 else friendly(err)}


def paper_on():
    try:
        with open(PAPER_FILE) as fh:
            return fh.read().strip() == "on"
    except OSError:
        return False


def set_paper(on):
    os.makedirs(STATE_DIR, exist_ok=True)
    with open(PAPER_FILE, "w") as fh:
        fh.write("on\n" if on else "off\n")
    os.chmod(PAPER_FILE, 0o644)
    return {"ok": True, "on": bool(on)}


def request_portal():
    os.makedirs(RUN_DIR, exist_ok=True)
    with open(PORTAL_FLAG, "w") as fh:
        fh.write(str(time.time()))
    os.chmod(PORTAL_FLAG, 0o644)
    return {"ok": True}


# ---------------------------------------------------------------------------
#  Bluetooth: keyboards, mice and trackpads only (talks to BlueZ over D-Bus)
# ---------------------------------------------------------------------------
try:
    import gi
    gi.require_version("Gio", "2.0")
    from gi.repository import Gio, GLib
except (ImportError, ValueError):          # no GObject bindings: the panel still does Wi-Fi
    Gio = GLib = None

BLUEZ = "org.bluez"
HID_UUIDS = {"00001124-0000-1000-8000-00805f9b34fb",   # classic keyboards/mice (HID)
             "00001812-0000-1000-8000-00805f9b34fb"}   # Bluetooth LE keyboards/mice (HOGP)
INPUT_ICONS = ("input-keyboard", "input-mouse", "input-tablet", "input-gaming")
MAC_RE = re.compile(r"^[0-9A-F]{2}(:[0-9A-F]{2}){5}$")
AGENT_PATH = "/io/carrel/agent"
AGENT_XML = """<node><interface name="org.bluez.Agent1">
  <method name="Release"/>
  <method name="RequestPinCode"><arg type="o" direction="in"/><arg type="s" direction="out"/></method>
  <method name="DisplayPinCode"><arg type="o" direction="in"/><arg type="s" direction="in"/></method>
  <method name="RequestPasskey"><arg type="o" direction="in"/><arg type="u" direction="out"/></method>
  <method name="DisplayPasskey"><arg type="o" direction="in"/><arg type="u" direction="in"/><arg type="q" direction="in"/></method>
  <method name="RequestConfirmation"><arg type="o" direction="in"/><arg type="u" direction="in"/></method>
  <method name="RequestAuthorization"><arg type="o" direction="in"/></method>
  <method name="AuthorizeService"><arg type="o" direction="in"/><arg type="s" direction="in"/></method>
  <method name="Cancel"/>
</interface></node>"""
BT_ERRORS = {
    "AuthenticationFailed": "The code didn't match. Try again, type the code exactly, then press Enter.",
    "AuthenticationCanceled": "Pairing was canceled.",
    "AuthenticationRejected": "The device said no. Put it in pairing mode and try again.",
    "AuthenticationTimeout": "It took too long. Try again, and type the code right away.",
    "ConnectionAttemptFailed": "Couldn't reach it. Make sure it's on and in pairing mode, then try again.",
    "InProgress": "Already working on it. Give it a moment.",
    "NotReady": "Bluetooth is still starting. Try again in a few seconds.",
}


def kind_of(icon, dev_class):
    if icon == "input-keyboard":
        return "keyboard"
    if icon == "input-mouse":
        return "mouse"
    if icon == "input-tablet":
        return "trackpad"
    if icon == "input-gaming":
        return "controller"
    if (dev_class >> 8) & 0x1F == 0x05:     # Bluetooth "peripheral" class: keyboards and pointers
        return "keyboard" if dev_class & 0x40 else "mouse" if dev_class & 0x80 else "input device"
    return ""


class Bluetooth:
    """Pairing and connecting input devices. Our pairing helper (a BlueZ "agent")
    only says yes while the panel is pairing that exact device, and only to
    keyboard/mouse services, so nothing else can sneak a connection in."""

    def __init__(self):
        self.bus = None
        self.agent_ok = False
        self.pending = None      # device being paired
        self.prompt = None       # code the writer types on the keyboard
        self.result = None       # last pairing outcome, shown in the panel
        self.names = {}
        self.discover_until = 0
        if Gio is None:
            return
        ready = threading.Event()
        threading.Thread(target=self._loop, args=(ready,), daemon=True).start()
        ready.wait(5)

    def _loop(self, ready):
        try:
            bus_type = Gio.BusType.SESSION if os.environ.get("CARREL_BT_BUS") == "session" else Gio.BusType.SYSTEM
            self.bus = Gio.bus_get_sync(bus_type, None)
            node = Gio.DBusNodeInfo.new_for_xml(AGENT_XML)
            self.bus.register_object(AGENT_PATH, node.interfaces[0], self._agent_call, None, None)
            self.bus.signal_subscribe("org.freedesktop.DBus", "org.freedesktop.DBus", "NameOwnerChanged",
                                      "/org/freedesktop/DBus", BLUEZ, Gio.DBusSignalFlags.NONE,
                                      self._bluez_restarted)
        except Exception:        # no system bus (or no BlueZ): Bluetooth just shows as unavailable
            self.bus = None
        ready.set()
        if self.bus:
            GLib.MainLoop().run()

    def _bluez_restarted(self, *_args):
        self.agent_ok = False

    # --- D-Bus helpers ------------------------------------------------------
    def call(self, path, iface, method, args=None, timeout=10000):
        return self.bus.call_sync(BLUEZ, path, iface, method, args, None,
                                  Gio.DBusCallFlags.NONE, timeout, None)

    def set_prop(self, path, iface, prop, value):
        self.call(path, "org.freedesktop.DBus.Properties", "Set",
                  GLib.Variant("(ssv)", (iface, prop, value)))

    def objects(self):
        reply = self.call("/", "org.freedesktop.DBus.ObjectManager", "GetManagedObjects")
        return reply.unpack()[0]

    def adapter(self, objs=None):
        objs = objs if objs is not None else self.objects()
        for path in sorted(objs):
            if "org.bluez.Adapter1" in objs[path]:
                return path, objs[path]["org.bluez.Adapter1"]
        return None, None

    def device_path(self, address):
        address = str(address).upper()
        if not MAC_RE.match(address):
            return None
        objs = self.objects()
        for path, ifaces in objs.items():
            dev = ifaces.get("org.bluez.Device1")
            if dev and dev.get("Address", "").upper() == address:
                return path
        return None

    def ensure_agent(self):
        if self.agent_ok:
            return
        try:
            self.call("/org/bluez", "org.bluez.AgentManager1", "RegisterAgent",
                      GLib.Variant("(os)", (AGENT_PATH, "KeyboardDisplay")))
        except GLib.Error as exc:
            if "AlreadyExists" not in str(exc):
                raise
        self.call("/org/bluez", "org.bluez.AgentManager1", "RequestDefaultAgent",
                  GLib.Variant("(o)", (AGENT_PATH,)))
        self.agent_ok = True

    @staticmethod
    def friendly(exc):
        text = str(exc)
        for key, message in BT_ERRORS.items():
            if key in text:
                return message
        return "That didn't work. Turn the device off and on, put it in pairing mode, and try again."

    # --- the pairing helper (BlueZ calls these) ------------------------------
    def _agent_call(self, _conn, _sender, _path, _iface, method, params, invocation):
        args = params.unpack()
        dev = args[0] if args else None
        name = self.names.get(dev, "the device")

        def reject():
            invocation.return_dbus_error("org.bluez.Error.Rejected", "Not allowed")

        def new_code():
            return random.SystemRandom().randint(0, 999999)

        if method in ("RequestPinCode", "RequestPasskey", "RequestConfirmation", "RequestAuthorization") \
                and dev != self.pending:
            return reject()                     # only the device the writer chose to pair
        if method == "RequestPinCode":
            code = f"{new_code():06d}"
            self.prompt = {"device": name, "code": code}
            return invocation.return_value(GLib.Variant("(s)", (code,)))
        if method == "RequestPasskey":
            code = new_code()
            self.prompt = {"device": name, "code": f"{code:06d}"}
            return invocation.return_value(GLib.Variant("(u)", (code,)))
        if method == "DisplayPinCode":
            self.prompt = {"device": name, "code": str(args[1])}
        elif method == "DisplayPasskey":
            self.prompt = {"device": name, "code": f"{args[1]:06d}", "typed": int(args[2])}
        elif method == "RequestConfirmation":
            self.prompt = {"device": name, "code": f"{args[1]:06d}", "confirm": True}
        elif method == "AuthorizeService":
            if str(args[1]).lower() not in HID_UUIDS:
                return reject()                 # keyboards and mice only: no audio, files or networking
        elif method == "Cancel":
            self.prompt = None
        elif method == "Release":
            self.agent_ok = False
        invocation.return_value(None)

    # --- what the panel asks for ---------------------------------------------
    def status(self):
        if self.bus is None:
            return {"available": False}
        try:
            objs = self.objects()
        except GLib.Error:
            return {"available": False}
        apath, adapter = self.adapter(objs)
        if not apath:
            return {"available": False}
        if self.discover_until and time.time() > self.discover_until:
            self.stop_scan()
        devices = []
        for path, ifaces in objs.items():
            dev = ifaces.get("org.bluez.Device1")
            if not dev or not path.startswith(apath + "/"):
                continue
            kind = kind_of(dev.get("Icon", ""), int(dev.get("Class", 0)))
            paired = bool(dev.get("Paired"))
            name = dev.get("Name") or ""
            if not paired and (not kind or not name):
                continue                        # only named keyboards, mice and trackpads
            self.names[path] = name or dev.get("Alias", "device")
            devices.append({"address": dev.get("Address", ""), "name": self.names[path],
                            "kind": kind or "device", "paired": paired,
                            "connected": bool(dev.get("Connected")), "rssi": int(dev.get("RSSI", -999))})
        devices.sort(key=lambda d: (not d["connected"], not d["paired"], -d["rssi"], d["name"].lower()))
        return {"available": True, "powered": bool(adapter.get("Powered")),
                "discovering": bool(adapter.get("Discovering")), "devices": devices[:30],
                "pairing": self.pending is not None, "prompt": self.prompt, "result": self.result}

    def power(self, on):
        if self.bus is None:
            return {"ok": False, "error": "Bluetooth isn't available on this computer."}
        if on:
            for soft in glob.glob("/sys/class/rfkill/rfkill*/soft"):
                try:
                    with open(os.path.join(os.path.dirname(soft), "type")) as fh:
                        if fh.read().strip() == "bluetooth":
                            with open(soft, "w") as out:
                                out.write("0")
                except OSError:
                    pass
        try:
            apath, _ = self.adapter()
            if not apath:
                return {"ok": False, "error": "No Bluetooth adapter found."}
            self.set_prop(apath, "org.bluez.Adapter1", "Powered", GLib.Variant("b", bool(on)))
            return {"ok": True}
        except GLib.Error as exc:
            return {"ok": False, "error": self.friendly(exc)}

    def scan(self):
        if self.bus is None:
            return {"ok": False, "error": "Bluetooth isn't available on this computer."}
        try:
            apath, adapter = self.adapter()
            if not apath:
                return {"ok": False, "error": "No Bluetooth adapter found."}
            if not adapter.get("Powered"):
                self.power(True)
            self.ensure_agent()
            try:
                self.call(apath, "org.bluez.Adapter1", "SetDiscoveryFilter",
                          GLib.Variant("(a{sv})", ({"Transport": GLib.Variant("s", "auto")},)))
            except GLib.Error:
                pass
            try:
                self.call(apath, "org.bluez.Adapter1", "StartDiscovery")
            except GLib.Error as exc:
                if "InProgress" not in str(exc):
                    raise
            self.discover_until = time.time() + 30
            return {"ok": True}
        except GLib.Error as exc:
            return {"ok": False, "error": self.friendly(exc)}

    def stop_scan(self):
        self.discover_until = 0
        try:
            apath, adapter = self.adapter()
            if apath and adapter.get("Discovering"):
                self.call(apath, "org.bluez.Adapter1", "StopDiscovery")
        except GLib.Error:
            pass

    def pair(self, address):
        path = self.device_path(address) if self.bus else None
        if not path:
            return {"ok": False, "error": "That device isn't nearby anymore. Search again."}
        if self.pending:
            return {"ok": False, "error": "Already pairing. Finish that one first."}
        try:
            self.ensure_agent()
        except GLib.Error as exc:
            return {"ok": False, "error": self.friendly(exc)}
        self.stop_scan()                        # pairing is more reliable without a search running
        self.pending, self.prompt, self.result = path, None, None
        threading.Thread(target=self._pair, args=(path,), daemon=True).start()
        return {"ok": True}

    def _pair(self, path):
        name = self.names.get(path, "the device")
        try:
            try:
                self.call(path, "org.bluez.Device1", "Pair", timeout=90000)
            except GLib.Error as exc:
                if "AlreadyExists" not in str(exc):
                    raise
            self.set_prop(path, "org.bluez.Device1", "Trusted", GLib.Variant("b", True))   # reconnect by itself
            try:
                self.call(path, "org.bluez.Device1", "Connect", timeout=20000)
            except GLib.Error:
                pass                            # many keyboards connect on their own a moment later
            self.result = {"ok": True, "message": f"Paired with {name}."}
        except GLib.Error as exc:
            self.result = {"ok": False, "message": self.friendly(exc)}
        finally:
            self.pending, self.prompt = None, None

    def device_action(self, address, action):
        path = self.device_path(address) if self.bus else None
        if not path:
            return {"ok": False, "error": "That device isn't nearby anymore."}
        try:
            if action == "connect":
                self.call(path, "org.bluez.Device1", "Connect", timeout=20000)
            elif action == "disconnect":
                self.call(path, "org.bluez.Device1", "Disconnect")
            elif action == "forget":
                adapter_path = path.rsplit("/", 1)[0]
                self.call(adapter_path, "org.bluez.Adapter1", "RemoveDevice", GLib.Variant("(o)", (path,)))
            return {"ok": True}
        except GLib.Error as exc:
            return {"ok": False, "error": self.friendly(exc)}


BT = Bluetooth()


class Handler(BaseHTTPRequestHandler):
    server_version = "carrel"

    def log_message(self, *_args):
        pass

    def send(self, code, body, ctype="application/json"):
        data = body if isinstance(body, bytes) else json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(data)

    def trusted(self, api):
        # Only the panel page itself may call the API: right Host (blocks DNS rebinding)
        # and a custom header (forces a CORS preflight we never answer).
        if self.headers.get("Host") not in ALLOWED_HOSTS:
            return False
        return not api or self.headers.get("X-Writerdeck") == "1"

    def do_GET(self):
        url = urlsplit(self.path)
        if url.path == "/":
            if not self.trusted(api=False):
                return self.send(403, {"error": "forbidden"})
            try:
                with open(HTML_PATH, "rb") as fh:
                    page = fh.read()
            except OSError:
                return self.send(500, {"error": "panel page missing"})
            return self.send(200, page, "text/html; charset=utf-8")
        if url.path in STATIC:
            if not self.trusted(api=False):
                return self.send(403, {"error": "forbidden"})
            name, ctype = STATIC[url.path]
            try:
                with open(os.path.join(LIB_DIR, name), "rb") as fh:
                    data = fh.read()
            except OSError:
                return self.send(404, {"error": "not found"})
            return self.send(200, data, ctype)
        if not self.trusted(api=True):
            return self.send(403, {"error": "forbidden"})
        if url.path == "/api/status":
            return self.send(200, status())
        if url.path == "/api/paper":
            return self.send(200, {"on": paper_on()})
        if url.path == "/api/connectivity":
            args = ["nmcli", "networking", "connectivity"]
            if parse_qs(url.query).get("check") == ["1"]:
                args.append("check")
            _, out, _ = run(args, timeout=20)
            return self.send(200, {"connectivity": out.strip() or "unknown"})
        if url.path == "/api/bt":
            return self.send(200, BT.status())
        if url.path == "/api/networks":
            rescan = parse_qs(url.query).get("rescan") == ["1"]
            return self.send(200, networks(rescan))
        return self.send(404, {"error": "not found"})

    def do_POST(self):
        if not self.trusted(api=True):
            return self.send(403, {"error": "forbidden"})
        try:
            length = max(0, min(int(self.headers.get("Content-Length") or 0), 4096))
            body = json.loads(self.rfile.read(length) or b"{}")
            if not isinstance(body, dict):
                raise ValueError
        except ValueError:
            return self.send(400, {"error": "bad request"})
        path = urlsplit(self.path).path
        ssid = str(body.get("ssid", ""))
        if path == "/api/connect":
            return self.send(200, connect(ssid, str(body.get("password", ""))))
        if path == "/api/forget":
            return self.send(200, forget(ssid))
        if path == "/api/paper":
            return self.send(200, set_paper(bool(body.get("on"))))
        if path == "/api/bt/power":
            return self.send(200, BT.power(bool(body.get("on"))))
        if path == "/api/bt/scan":
            return self.send(200, BT.scan())
        if path == "/api/bt/pair":
            return self.send(200, BT.pair(body.get("address", "")))
        if path in ("/api/bt/connect", "/api/bt/disconnect", "/api/bt/forget"):
            return self.send(200, BT.device_action(body.get("address", ""), path.rsplit("/", 1)[1]))
        if path == "/api/portal":
            return self.send(200, request_portal())
        if path == "/api/poweroff":
            self.send(200, {"ok": True})
            subprocess.Popen(["systemctl", "poweroff"])
            return None
        return self.send(404, {"error": "not found"})


class Server(ThreadingHTTPServer):
    daemon_threads = True

    def handle_error(self, request, client_address):
        # A window closed mid-request is normal; don't fill the log with it.
        import sys
        if isinstance(sys.exc_info()[1], (BrokenPipeError, ConnectionResetError)):
            return
        super().handle_error(request, client_address)


if __name__ == "__main__":
    Server(("127.0.0.1", PORT), Handler).serve_forever()
WD_EOF
  cat > "$LIB_DIR/panel.html" <<'WD_EOF'
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>Carrel</title>
<style>
  :root { color-scheme: light dark; --bg:#f6f4ef; --fg:#1d1c1a; --mut:#6b675f; --line:#dedad1; --acc:#2f5d50; --bad:#a23b2a; }
  @media (prefers-color-scheme: dark) { :root { --bg:#1c1b19; --fg:#ece8df; --mut:#9b968b; --line:#34322e; --acc:#7fb8a4; --bad:#e07a66; } }
  * { box-sizing: border-box; }
  body { margin:0; font:15px/1.4 system-ui, sans-serif; background:var(--bg); color:var(--fg); }
  header { display:flex; justify-content:space-between; align-items:baseline; padding:16px 18px 8px; }
  #clock { font-size:28px; font-weight:600; letter-spacing:-.5px; }
  #bat { color:var(--mut); }
  .right { display:flex; align-items:center; gap:12px; }
  #close { border:0; font-size:16px; padding:2px 8px; color:var(--mut); }
  #close:hover { color:var(--fg); }
  section { padding:6px 18px; }
  .status { padding:10px 12px; border:1px solid var(--line); border-radius:8px; }
  .status b { font-weight:600; }
  .portal { margin-top:8px; }
  h2 { font-size:12px; text-transform:uppercase; letter-spacing:.08em; color:var(--mut); margin:14px 0 6px;
       display:flex; justify-content:space-between; align-items:center; font-weight:600; }
  ul { list-style:none; margin:0; padding:0; border:1px solid var(--line); border-radius:8px; max-height:310px; overflow:auto; }
  li { padding:9px 12px; border-top:1px solid var(--line); }
  li:first-child { border-top:0; }
  .row { display:flex; align-items:center; gap:8px; }
  .name { flex:1; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
  .meta { color:var(--mut); font-size:13px; white-space:nowrap; }
  button { font:inherit; font-size:13px; border:1px solid var(--line); background:transparent; color:var(--fg);
           border-radius:6px; padding:4px 10px; cursor:pointer; }
  button.primary { background:var(--acc); border-color:var(--acc); color:var(--bg); }
  button:disabled { opacity:.5; cursor:default; }
  input { font:inherit; flex:1; min-width:0; padding:5px 8px; border:1px solid var(--line); border-radius:6px; background:transparent; color:var(--fg); }
  .form { margin-top:8px; display:flex; gap:6px; }
  .msg { min-height:22px; color:var(--mut); font-size:13px; padding:6px 18px 0; }
  .err { color:var(--bad); }
  footer { display:flex; justify-content:space-between; align-items:center; padding:8px 18px 16px; color:var(--mut); font-size:13px; }
  html, body { height:100%; }
  body { display:flex; flex-direction:column; }
  main { flex:1; overflow:auto; }
  nav.tabs { display:flex; gap:4px; padding:0 18px; border-bottom:1px solid var(--line); }
  nav.tabs button { border:0; border-bottom:2px solid transparent; border-radius:0; padding:8px 10px; font-size:14px; color:var(--mut); }
  nav.tabs button.on { color:var(--fg); border-bottom-color:var(--acc); }
  .prompt { margin:8px 18px 0; padding:12px; border:2px solid var(--acc); border-radius:8px; text-align:center; }
  .prompt .code { display:block; font-size:30px; font-weight:700; letter-spacing:.12em; margin:6px 0; }
  .note { color:var(--mut); font-size:13px; padding:4px 18px 0; margin:0; }
  table.keys { width:100%; border-collapse:collapse; font-size:14px; }
  table.keys td { padding:5px 0; border-top:1px solid var(--line); vertical-align:top; }
  table.keys td:first-child { white-space:nowrap; padding-right:14px; width:1%; }
  kbd { font:12px/1 system-ui, sans-serif; border:1px solid var(--line); border-bottom-width:2px; border-radius:4px; padding:2px 6px; margin-right:2px; display:inline-block; }
</style>
</head>
<body>
<header><div id="clock">--:--</div><div class="right"><span id="bat"></span><button id="close" title="Close (Esc)" aria-label="Close">✕</button></div></header>
<nav class="tabs">
  <button data-tab="wifi">Wi-Fi</button><button data-tab="bluetooth">Bluetooth</button><button data-tab="shortcuts">Shortcuts</button>
</nav>
<main>
<div id="tab-wifi">
  <section><div class="status" id="status">Checking Wi-Fi…</div></section>
  <section>
    <h2><span>Wi-Fi networks</span><button id="rescan">Rescan</button></h2>
    <ul id="list"><li class="meta">Scanning…</li></ul>
  </section>
</div>
<div id="tab-bluetooth" hidden>
  <section><div class="status" id="btstatus">Checking Bluetooth…</div></section>
  <div class="prompt" id="btprompt" hidden></div>
  <section>
    <h2><span>Keyboards, mice &amp; trackpads</span><button id="btscan">Search</button></h2>
    <ul id="btlist"><li class="meta">Press Search to look for nearby devices.</li></ul>
  </section>
  <p class="note">Put your keyboard or mouse in pairing mode (see its instructions), then press Search.
  Only keyboards, mice and trackpads can connect.</p>
</div>
<div id="tab-shortcuts" hidden>
  <section>
    <h2><span>Carrel</span></h2>
    <table class="keys">
      <tr><td><kbd>⌘</kbd><kbd>⌥</kbd><kbd>W</kbd></td><td>Open or close this panel (Wi-Fi, Bluetooth, shortcuts)</td></tr>
      <tr><td><kbd>⌘</kbd><kbd>⌥</kbd><kbd>E</kbd></td><td>Paper mode on or off</td></tr>
      <tr><td><kbd>Esc</kbd></td><td>Close this panel</td></tr>
      <tr><td><kbd>⌘</kbd><kbd>W</kbd></td><td>Close the document and go back to your Docs home (Docs reopens by itself)</td></tr>
      <tr><td>✕ Close</td><td>In the top bar: closes a pop-up window and leaves Docs alone</td></tr>
      <tr><td>Close the lid</td><td>Sleep. Open it to pick up where you left off</td></tr>
      <tr><td>Hold power</td><td>Shut down (or use Shut down below)</td></tr>
      <tr><td><kbd>F1</kbd> <kbd>F2</kbd></td><td>Screen brightness</td></tr>
      <tr><td><kbd>F5</kbd> <kbd>F6</kbd></td><td>Keyboard light</td></tr>
    </table>
  </section>
  <section>
    <h2><span>Writing in Google Docs</span></h2>
    <table class="keys">
      <tr><td><kbd>⌘</kbd><kbd>B</kbd> <kbd>⌘</kbd><kbd>I</kbd> <kbd>⌘</kbd><kbd>U</kbd></td><td>Bold, italic, underline</td></tr>
      <tr><td><kbd>⌘</kbd><kbd>Z</kbd></td><td>Undo</td></tr>
      <tr><td><kbd>⌘</kbd><kbd>⇧</kbd><kbd>Z</kbd></td><td>Redo</td></tr>
      <tr><td><kbd>⌘</kbd><kbd>C</kbd> <kbd>⌘</kbd><kbd>X</kbd> <kbd>⌘</kbd><kbd>V</kbd></td><td>Copy, cut, paste</td></tr>
      <tr><td><kbd>⌘</kbd><kbd>⇧</kbd><kbd>V</kbd></td><td>Paste without formatting</td></tr>
      <tr><td><kbd>⌘</kbd><kbd>A</kbd></td><td>Select all</td></tr>
      <tr><td><kbd>⌘</kbd><kbd>F</kbd></td><td>Find</td></tr>
      <tr><td><kbd>⌘</kbd><kbd>H</kbd></td><td>Find and replace</td></tr>
      <tr><td><kbd>⌘</kbd><kbd>K</kbd></td><td>Add a link</td></tr>
      <tr><td><kbd>⌘</kbd><kbd>⇧</kbd><kbd>C</kbd></td><td>Word count</td></tr>
      <tr><td><kbd>⌘</kbd><kbd>⌥</kbd><kbd>1</kbd>–<kbd>3</kbd></td><td>Heading 1, 2 or 3</td></tr>
      <tr><td><kbd>⌘</kbd><kbd>⌥</kbd><kbd>0</kbd></td><td>Back to normal text</td></tr>
      <tr><td><kbd>⌘</kbd><kbd>⇧</kbd><kbd>F</kbd></td><td>Hide or show the Docs menus, for a cleaner page</td></tr>
      <tr><td><kbd>⌘</kbd><kbd>/</kbd></td><td>Every Google Docs shortcut</td></tr>
    </table>
  </section>
  <section>
    <h2><span>Moving around</span></h2>
    <table class="keys">
      <tr><td><kbd>⌘</kbd><kbd>←</kbd> <kbd>⌘</kbd><kbd>→</kbd></td><td>Jump one word (on Carrel, ⌘ works like a PC's Ctrl key)</td></tr>
      <tr><td><kbd>fn</kbd><kbd>←</kbd> <kbd>fn</kbd><kbd>→</kbd></td><td>Start or end of the line</td></tr>
      <tr><td><kbd>fn</kbd><kbd>↑</kbd> <kbd>fn</kbd><kbd>↓</kbd></td><td>Page up or down</td></tr>
      <tr><td><kbd>⌘</kbd><kbd>fn</kbd><kbd>←</kbd> <kbd>⌘</kbd><kbd>fn</kbd><kbd>→</kbd></td><td>Top or bottom of the document</td></tr>
      <tr><td><kbd>⇧</kbd> + any of these</td><td>Select while you move</td></tr>
    </table>
  </section>
</div>
</main>
<div class="msg" id="msg"></div>
<footer><span>Esc closes this panel</span><span><button id="paper">Paper mode: off</button> <button id="off">Shut down</button></span></footer>

<script>
const HEADERS = { "X-Writerdeck": "1", "Content-Type": "application/json" };
const $ = (id) => document.getElementById(id);
let busy = false;

async function api(path, body) {
  const res = await fetch(path, { method: body ? "POST" : "GET", headers: HEADERS,
                                  body: body ? JSON.stringify(body) : undefined });
  return res.json();
}
function esc(s) {
  return String(s).replace(/[&<>"']/g, (c) => ({ "&":"&amp;", "<":"&lt;", ">":"&gt;", '"':"&quot;", "'":"&#39;" }[c]));
}
function msg(text, bad) { $("msg").textContent = text || ""; $("msg").className = "msg" + (bad ? " err" : ""); }
function button(label, primary) {
  const b = document.createElement("button");
  b.textContent = label;
  if (primary) b.className = "primary";
  return b;
}
function bars(sig) { return sig >= 67 ? "▂▄▆" : sig >= 34 ? "▂▄" : "▂"; }

function tick() {
  $("clock").textContent = new Date().toLocaleTimeString([], { hour: "numeric", minute: "2-digit" });
}

async function refreshStatus() {
  let s;
  try { s = await api("/api/status"); } catch (e) { return; }
  $("bat").textContent = s.battery == null ? "" : `Battery ${s.battery}%${s.charging ? " · charging" : ""}`;
  let html;
  if (!s.wifi_ok) {
    html = '<b class="err">Wi-Fi hardware not found.</b> Ask your keyholder to run “carrel doctor”.';
  } else if (!s.ssid) {
    html = "<b>Not connected.</b> Pick a network below.";
  } else {
    const label = { full: "Online", portal: "Connected, but this network wants you to log in",
                    limited: "Connected, but no internet yet", none: "Connected, no internet" }[s.connectivity] || "Connected";
    html = `<b>${esc(s.ssid)}</b> · ${label}`;
    if (s.connectivity === "portal") {
      html += '<div class="portal"><button class="primary" id="portal">Open Wi-Fi login page</button></div>';
    }
  }
  $("status").innerHTML = html;
  const p = $("portal");
  if (p) p.onclick = async () => { await api("/api/portal", {}); msg("Opening the login page…"); };
}

function showPasswordForm(li, ssid) {
  if (li.querySelector(".form")) { li.querySelector("input").focus(); return; }
  const form = document.createElement("div");
  form.className = "form";
  const input = document.createElement("input");
  input.type = "password";
  input.placeholder = "Password";
  input.autocomplete = "off";
  const go = button("Connect", true);
  const submit = () => connect(ssid, input.value, li);
  go.onclick = submit;
  input.onkeydown = (e) => { if (e.key === "Enter") submit(); };
  form.append(input, go);
  li.append(form);
  input.focus();
}

async function connect(ssid, password, li) {
  if (busy) return;
  busy = true;
  document.querySelectorAll("button").forEach((b) => (b.disabled = true));
  msg(`Connecting to ${ssid}…`);
  let retry = false;
  try {
    const r = await api("/api/connect", { ssid, password: password || "" });
    if (r.ok) {
      msg(`Connected to ${ssid}.`);
    } else {
      msg(r.error, true);
      retry = !!r.need_password;
    }
  } catch (e) {
    msg("Something went wrong. Try again.", true);
  }
  busy = false;
  document.querySelectorAll("button").forEach((b) => (b.disabled = false));
  await refreshStatus();
  await refreshNetworks(false);
  if (retry) {
    const row = [...document.querySelectorAll("#list li")]
      .find((el) => el.querySelector(".name") && el.querySelector(".name").textContent === ssid);
    if (row) showPasswordForm(row, ssid);
  }
}

async function forget(ssid) {
  const r = await api("/api/forget", { ssid });
  msg(r.ok ? `Forgot ${ssid}.` : r.error, !r.ok);
  await refreshNetworks(false);
}

async function refreshNetworks(rescan) {
  if (busy) return;
  if (rescan) msg("Scanning for networks…");
  let list;
  try { list = await api("/api/networks" + (rescan ? "?rescan=1" : "")); } catch (e) { return; }
  if (rescan) msg("");
  const ul = $("list");
  ul.innerHTML = "";
  if (!list.length) { ul.innerHTML = '<li class="meta">No networks found. Try Rescan.</li>'; return; }
  for (const w of list) {
    const li = document.createElement("li");
    const row = document.createElement("div");
    row.className = "row";
    const tags = [w.in_use ? "connected" : "", w.known && !w.in_use ? "saved" : "", w.secure ? "🔒" : "open"]
      .filter(Boolean).join(" · ");
    row.innerHTML = `<span class="name">${esc(w.ssid)}</span><span class="meta">${bars(w.signal)} ${tags}</span>`;
    if (w.enterprise && !w.known) {
      row.insertAdjacentHTML("beforeend", '<span class="meta">needs keyholder</span>');
    } else if (!w.in_use) {
      const join = button("Join");
      join.onclick = () => (w.secure && !w.known) ? showPasswordForm(li, w.ssid) : connect(w.ssid, "", li);
      row.append(join);
    }
    if (w.known) {
      const f = button("Forget");
      f.onclick = () => forget(w.ssid);
      row.append(f);
    }
    li.append(row);
    ul.append(li);
  }
}

// ---- tabs (the top bar opens the panel on the right one: #wifi, #bluetooth, #shortcuts)
let tab = "wifi";
function showTab(name) {
  if (!["wifi", "bluetooth", "shortcuts"].includes(name)) name = "wifi";
  tab = name;
  for (const t of ["wifi", "bluetooth", "shortcuts"]) $("tab-" + t).hidden = t !== name;
  document.querySelectorAll("nav.tabs button").forEach((b) => b.classList.toggle("on", b.dataset.tab === name));
  msg("");
  if (name === "bluetooth") refreshBT();
}
document.querySelectorAll("nav.tabs button").forEach((b) => (b.onclick = () => showTab(b.dataset.tab)));

// ---- Bluetooth
let lastResult = "";
async function bt(path, body) {
  const r = await api(path, body || {});
  if (r && r.ok === false) msg(r.error, true);
  return r;
}
async function refreshBT() {
  let s;
  try { s = await api("/api/bt"); } catch (e) { return; }
  const st = $("btstatus"), list = $("btlist"), pr = $("btprompt");
  if (!s.available) {
    st.innerHTML = "<b>No Bluetooth on this computer.</b>";
    list.innerHTML = ""; pr.hidden = true; $("btscan").disabled = true;
    return;
  }
  $("btscan").disabled = !!s.pairing;
  st.innerHTML = s.powered
    ? `<b>Bluetooth is on</b>${s.discovering ? " · searching…" : ""} <button id="btpower" style="float:right">Turn off</button>`
    : '<b>Bluetooth is off.</b> <button id="btpower" class="primary" style="float:right">Turn on</button>';
  $("btpower").onclick = async () => { await bt("/api/bt/power", { on: !s.powered }); refreshBT(); };
  if (s.prompt) {
    const code = esc(s.prompt.code.replace(/^(\d{3})(\d{3})$/, "$1 $2"));
    pr.innerHTML = s.prompt.confirm
      ? `Check that <b>${esc(s.prompt.device)}</b> shows<span class="code">${code}</span>`
      : `On <b>${esc(s.prompt.device)}</b>, type<span class="code">${code}</span>then press <b>Enter</b>.`;
    pr.hidden = false;
  } else if (s.pairing) {
    pr.innerHTML = "Pairing… if your keyboard asks for a code, it will show here.";
    pr.hidden = false;
  } else {
    pr.hidden = true;
  }
  if (s.result && JSON.stringify(s.result) !== lastResult) {
    lastResult = JSON.stringify(s.result);
    msg(s.result.message, !s.result.ok);
  }
  if (!s.devices.length) {
    list.innerHTML = `<li class="meta">${s.discovering ? "Looking for keyboards, mice and trackpads…" : "Press Search to look for nearby devices."}</li>`;
    return;
  }
  list.innerHTML = "";
  for (const d of s.devices) {
    const li = document.createElement("li");
    const row = document.createElement("div");
    row.className = "row";
    const state = d.connected ? "connected" : d.paired ? "paired" : "";
    row.innerHTML = `<span class="name">${esc(d.name)}</span><span class="meta">${esc(d.kind)}${state ? " · " + state : ""}</span>`;
    const add = (label, path, primary) => {
      const b = button(label, primary);
      b.disabled = !!s.pairing;
      b.onclick = async () => { b.disabled = true; await bt(path, { address: d.address }); refreshBT(); };
      row.append(b);
    };
    if (!d.paired) add("Pair", "/api/bt/pair", true);
    else if (d.connected) add("Disconnect", "/api/bt/disconnect");
    else add("Connect", "/api/bt/connect");
    if (d.paired) add("Forget", "/api/bt/forget");
    li.append(row);
    list.append(li);
  }
}
$("btscan").onclick = async () => { msg("Searching for 30 seconds…"); await bt("/api/bt/scan"); refreshBT(); };
setInterval(() => { if (tab === "bluetooth") refreshBT(); }, 1500);
window.addEventListener("hashchange", () => showTab(location.hash.slice(1)));
showTab(location.hash.slice(1));

let armed = false;
$("off").onclick = async () => {
  if (!armed) {
    armed = true;
    $("off").textContent = "Click again to shut down";
    setTimeout(() => { armed = false; $("off").textContent = "Shut down"; }, 4000);
    return;
  }
  msg("Shutting down… your doc is already saved in Google Docs.");
  await api("/api/poweroff", {});
};
async function refreshPaper() {
  try { const p = await api("/api/paper"); $("paper").textContent = "Paper mode: " + (p.on ? "on" : "off"); } catch (e) {}
}
$("paper").onclick = async () => {
  const p = await api("/api/paper");
  await api("/api/paper", { on: !p.on });
  refreshPaper();
};
refreshPaper();
$("rescan").onclick = () => refreshNetworks(true);
document.addEventListener("keydown", (e) => { if (e.key === "Escape") window.close(); });
document.getElementById("close").addEventListener("click", () => window.close());

tick();
setInterval(tick, 10000);
refreshStatus();
setInterval(refreshStatus, 5000);
refreshNetworks(false).then(() => refreshNetworks(true));
</script>
</body>
</html>
WD_EOF
  if [[ $MAC_SHORTCUTS == 1 ]]; then
    sed -i 's/Esc closes this panel/Esc or Cmd+Option+W closes this panel/' "$LIB_DIR/panel.html"
  else
    sed -i 's/Esc closes this panel/Esc or Ctrl+Alt+W closes this panel/' "$LIB_DIR/panel.html"
    sed -i 's|<kbd>⌘</kbd>|<kbd>Ctrl</kbd>|g; s|<kbd>⌥</kbd>|<kbd>Alt</kbd>|g; s|⌘ works like a PC.s Ctrl key|Ctrl is Ctrl|' "$LIB_DIR/panel.html"
  fi

  cat > /etc/systemd/system/writerdeck-panel.service <<EOF
[Unit]
Description=Carrel panel (Wi-Fi, battery, shut down) on 127.0.0.1:$PANEL_PORT
After=NetworkManager.service
Wants=NetworkManager.service

[Service]
Environment=WRITERDECK_PANEL_PORT=$PANEL_PORT
ExecStart=/usr/bin/python3 -I $LIB_DIR/panel-server.py
RuntimeDirectory=writerdeck
RuntimeDirectoryMode=0755
StateDirectory=writerdeck
StateDirectoryMode=0755
ProtectHome=yes
PrivateTmp=yes
Restart=always

[Install]
WantedBy=multi-user.target
EOF

  chmod 0755 "$BIN_DIR"/writerdeck-{session,docs,panel,panel-window,paper,watch,portal,status} "$LIB_DIR/panel-server.py"
  chmod 0644 "$CONF_DIR/sway.conf" "$LIB_DIR/panel.html"
  systemctl daemon-reload
}

# =============================================================================
#  lock  (keyholder)
# =============================================================================
cmd_lock() {
  need_root
  [[ -f $CONF_DIR/admin-user ]] || die "Run 'install' first."
  local admin; admin=$(cat "$CONF_DIR/admin-user")
  local writer; writer=$(cat "$CONF_DIR/writer-user")
  [[ -f /etc/grub.d/10_linux ]] || die "Can't find /etc/grub.d/10_linux; is GRUB installed?"

  cat <<EOF

  ==================================================================
   KEYHOLDER ONLY from here. The writer should look away.

   You'll set two passwords (they can be the same if you like):
     1. Boot password: unlocks the maintenance entry at startup.
     2. Login password for '$admin', the admin account.
   Save both in your password manager.
  ==================================================================

EOF
  read -r -p "Keyholder ready? Type YES to continue: " answer
  [[ $answer == YES ]] || die "Stopped. Nothing changed."

  say "1/3  Boot password (GRUB)"
  local pw1 pw2 hash
  while true; do
    read -r -s -p "  New boot password: " pw1; echo
    read -r -s -p "  Again: " pw2; echo
    [[ -n $pw1 && $pw1 == "$pw2" ]] && break
    echo "  Didn't match (or was empty). Try again."
  done
  hash=$(printf '%s\n%s\n' "$pw1" "$pw1" | grub-mkpasswd-pbkdf2 | awk '/grub\.pbkdf2/ {print $NF}')
  unset pw1 pw2
  [[ $hash == grub.pbkdf2.* ]] || die "Couldn't create the boot password hash."
  # Normal boot stays password-free (editing entries still needs the password).
  # Do this first: if it fails, nothing gets locked.
  if ! grep -q -- '--unrestricted' /etc/grub.d/10_linux; then
    sed -i 's/^CLASS="--class gnu-linux --class gnu --class os"$/CLASS="--class gnu-linux --class gnu --class os --unrestricted"/' /etc/grub.d/10_linux
  fi
  grep -q -- '--unrestricted' /etc/grub.d/10_linux || die "Couldn't mark normal boot as password-free. Nothing was locked."
  cat > /etc/grub.d/01_writerdeck_password <<EOF
#!/bin/sh
# Carrel: only the keyholder may edit boot entries or use the maintenance entry.
cat <<'GRUB'
set superusers="keyholder"
password_pbkdf2 keyholder $hash
GRUB
EOF
  chmod 0700 /etc/grub.d/01_writerdeck_password
  update-grub
  chmod 0600 /boot/grub/grub.cfg
  ok "Boot menu locked (normal boot needs no password)"

  say "2/3  '$admin' login password"
  until passwd "$admin"; do echo "  Try again."; done
  ok "Admin password changed"

  say "3/3  Final checks"
  passwd -l root >/dev/null && ok "Direct root login disabled"
  passwd -l "$writer" >/dev/null && ok "'$writer' can't log in with a password (auto-login only)"
  gpasswd -d "$writer" sudo >/dev/null 2>&1 || true
  if id -nG "$writer" | tr ' ' '\n' | grep -qx sudo; then bad "'$writer' is still an admin!"; else ok "'$writer' has no admin rights"; fi
  date -Iseconds > "$CONF_DIR/locked"

  cat <<EOF

  Locked. Last step, keyholder: make sure the Mac's FIRMWARE password is set
  (see the guide). Without it, someone could boot from a USB stick.

  To get back in later: reboot, choose "Carrel maintenance (keyholder only)",
  enter user "keyholder" + the boot password, then log in as '$admin'.

  Reboot now:  sudo reboot

EOF
}

# =============================================================================
#  doctor
# =============================================================================
cmd_doctor() {
  local writer="$WRITER_USER"
  [[ -f $CONF_DIR/writer-user ]] && writer=$(cat "$CONF_DIR/writer-user")
  set +o pipefail
  say "Carrel health check (Carrel $(cat "$CONF_DIR/version" 2>/dev/null || echo "$CARREL_VERSION"))"
  if [[ -n $UPDATE_URL ]]; then ok "Updates: sudo carrel update"; else echo "  Updates: from the USB stick (no update source set)"; fi
  if lsmod | grep -q '^wl '; then ok "Wi-Fi driver (wl) loaded"; else bad "Wi-Fi driver (wl) not loaded. Try: sudo modprobe wl"; fi
  if nmcli -t -f TYPE device 2>/dev/null | grep -qx wifi; then ok "Wi-Fi adapter visible"; else bad "No Wi-Fi adapter visible to NetworkManager"; fi
  if dkms status 2>/dev/null | grep -q "$(uname -r).*installed"; then ok "Driver built for running kernel $(uname -r)"; else bad "Driver not built for kernel $(uname -r)"; fi
  local s
  for s in NetworkManager greetd writerdeck-panel; do
    if systemctl is-enabled --quiet "$s" 2>/dev/null; then ok "$s enabled"; else bad "$s not enabled"; fi
  done
  if dpkg -s network-manager-config-connectivity-debian >/dev/null 2>&1; then ok "Wi-Fi login-page detection on"; else bad "Wi-Fi login-page detection off"; fi
  if grep -q '\[s2idle\]' /sys/power/mem_sleep 2>/dev/null; then ok "Light sleep mode (wakes with a key press)"; else bad "Deep sleep mode in use (lid may not wake it; reboot after install)"; fi
  if [[ -f /etc/NetworkManager/dnsmasq.d/writerdeck-no-pictures.conf ]]; then
    if getent ahostsv4 encrypted-tbn0.gstatic.com 2>/dev/null | grep -q '^0\.0\.0\.0'; then ok "Internet pictures blocked"; else bad "Picture block configured but not active (reboot, or check NetworkManager)"; fi
  fi
  if [[ -f /usr/local/lib/writerdeck/paper.crx ]]; then ok "Paper mode installed (currently $(cat /var/lib/writerdeck/paper-mode 2>/dev/null || echo off))"; else bad "Paper mode not installed"; fi
  if command -v bluetoothctl >/dev/null && timeout 5 bluetoothctl list 2>/dev/null | grep -q Controller; then
    ok "Bluetooth adapter found (pair keyboards from the panel)"
  else
    echo "  Bluetooth: no adapter found (optional; only needed for Bluetooth keyboards)"
  fi
  if grep -qs '^Theme=writerdeck' /etc/plymouth/plymouthd.conf && grep -q splash /proc/cmdline; then ok "Boot screen on"; else bad "Boot screen not active (reboot after install)"; fi
  if command -v gammastep >/dev/null; then ok "Warm-tint tool present"; else bad "Warm-tint tool (gammastep) missing"; fi
  if [[ -f /etc/chromium/policies/managed/writerdeck.json ]]; then ok "Browser allowlist in place"; else bad "Browser allowlist missing"; fi
  if apt-mark showhold | grep -qx linux-image-amd64; then ok "Kernel updates held"; else bad "Kernel updates not held"; fi
  if grep -q password_pbkdf2 /boot/grub/grub.cfg 2>/dev/null; then
    ok "Boot menu password set (locked $(cat "$CONF_DIR/locked" 2>/dev/null || echo '?'))"
    if grep -q -- '--unrestricted' /boot/grub/grub.cfg; then ok "Normal boot needs no password"; else bad "Normal boot asks for a password! Fix: sudo carrel update-kernel"; fi
  else
    bad "Not locked yet (run: sudo carrel lock)"
  fi
  if grep -q writerdeck-session /etc/greetd/config.toml 2>/dev/null; then ok "Kiosk login configured"; else bad "Kiosk login config replaced! Fix: sudo carrel update-kernel"; fi
  if id -nG "$writer" 2>/dev/null | tr ' ' '\n' | grep -qx sudo; then bad "'$writer' is an admin"; else ok "'$writer' has no admin rights"; fi
  echo
  nmcli general status 2>/dev/null || true
}

# Re-applies Carrel's edits if a package update replaced them.
repair_config() {
  local writer; writer=$(cat "$CONF_DIR/writer-user" 2>/dev/null || echo "$WRITER_USER")
  if [[ -f /etc/grub.d/01_writerdeck_password ]] && ! grep -q -- '--unrestricted' /etc/grub.d/10_linux; then
    sed -i 's/^CLASS="--class gnu-linux --class gnu --class os"$/CLASS="--class gnu-linux --class gnu --class os --unrestricted"/' /etc/grub.d/10_linux
    if grep -q -- '--unrestricted' /etc/grub.d/10_linux; then
      update-grub && chmod 0600 /boot/grub/grub.cfg && ok "Re-applied password-free normal boot"
    else
      bad "Couldn't re-apply password-free normal boot; check /etc/grub.d/10_linux"
    fi
  fi
  if ! grep -q writerdeck-session /etc/greetd/config.toml 2>/dev/null; then
    cat > /etc/greetd/config.toml <<EOF
# Managed by writerdeck. Boots straight into the Docs kiosk as '$writer'.
[terminal]
vt = 1

[initial_session]
command = "$BIN_DIR/writerdeck-session"
user = "$writer"

[default_session]
command = "$BIN_DIR/writerdeck-session"
user = "$writer"
EOF
    ok "Re-applied kiosk login config"
  fi
}

# =============================================================================
#  update-kernel  (keyholder, every few months)
# =============================================================================
cmd_update_kernel() {
  need_root
  say "Installing held-back kernel updates"
  export DEBIAN_FRONTEND=noninteractive
  apt-mark unhold "${KERNEL_PKGS[@]}" >/dev/null
  trap 'apt-mark hold "${KERNEL_PKGS[@]}" >/dev/null' EXIT   # re-hold even if apt fails
  apt-get update
  # --force-confold keeps Carrel's edited config files (boot menu, kiosk login).
  apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold full-upgrade
  apt-mark hold "${KERNEL_PKGS[@]}" >/dev/null
  trap - EXIT
  repair_config
  local newest version
  newest=$(ls -1 /boot/vmlinuz-* | sort -V | tail -n 1)
  version=${newest#/boot/vmlinuz-}
  if dkms status -k "$version" 2>/dev/null | grep -q installed; then
    ok "Wi-Fi driver built for $version. Reboot when convenient."
  else
    bad "Wi-Fi driver did NOT build for $version."
    echo "  The previous kernel is still in the boot menu; pick it if Wi-Fi is missing after reboot."
  fi
}

# =============================================================================
#  update / rollback  (keyholder, maintenance mode, Wi-Fi on)
# =============================================================================
UPDATE_FILE=/var/tmp/carrel-update.sh
cmd_update() {
  need_root
  [[ -n $UPDATE_URL ]] || die "This copy has no update source set. Update from the USB stick instead."
  say "Checking for a newer Carrel"
  python3 -I - "$UPDATE_URL" "$UPDATE_FILE" <<'PY' || die "Couldn't download the update. Is Wi-Fi on? (To join a network here: sudo nmtui)"
import shutil, sys, urllib.request
url, out = sys.argv[1], sys.argv[2]
if not url.startswith("https://"):
    sys.exit("The update address must start with https://")
with urllib.request.urlopen(url, timeout=30) as resp, open(out, "wb") as fh:
    shutil.copyfileobj(resp, fh)
PY
  head -n 4 "$UPDATE_FILE" | grep -qE '(carrel|writerdeck)-setup\.sh' && bash -n "$UPDATE_FILE" \
    || die "That download isn't a working Carrel script. Nothing changed."
  local new_ver; new_ver=$(grep -m 1 -E '^(CARREL|WRITERDESK)_VERSION=' "$UPDATE_FILE" | cut -d'"' -f2)
  if cmp -s "$UPDATE_FILE" /usr/local/sbin/carrel; then
    ok "Already up to date (Carrel $CARREL_VERSION)."; return
  fi
  echo "  Installed: $(cat "$CONF_DIR/version" 2>/dev/null || echo "$CARREL_VERSION")    Available: ${new_ver:-unknown}"
  echo "  Fingerprint: $(sha256sum "$UPDATE_FILE" | cut -c1-12)"
  local answer; read -rp "  Install it now? [y/N] " answer
  [[ $answer == [yY]* ]] || { echo "  Nothing changed."; return; }
  install -m 0644 /usr/local/sbin/carrel "$LIB_DIR/previous-setup.sh"   # for rollback
  exec bash "$UPDATE_FILE" install
}
cmd_rollback() {
  need_root
  [[ -f $LIB_DIR/previous-setup.sh ]] || die "There's no earlier version saved yet (one is kept each time you update)."
  local old_ver; old_ver=$(grep -m 1 -E '^(CARREL|WRITERDESK)_VERSION=' "$LIB_DIR/previous-setup.sh" | cut -d'"' -f2)
  local answer; read -rp "  Go back to Carrel ${old_ver:-(earlier version)}? [y/N] " answer
  [[ $answer == [yY]* ]] || { echo "  Nothing changed."; return; }
  cp "$LIB_DIR/previous-setup.sh" "$UPDATE_FILE"
  exec bash "$UPDATE_FILE" install
}

case "${1:-}" in
  install)        cmd_install ;;
  update)         cmd_update ;;
  rollback)       cmd_rollback ;;
  lock)           cmd_lock ;;
  doctor)         cmd_doctor ;;
  update-kernel)  cmd_update_kernel ;;
  *) sed -n '2,23p' "${BASH_SOURCE[0]}"; exit 1 ;;
esac
