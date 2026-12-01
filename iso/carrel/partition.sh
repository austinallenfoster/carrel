#!/bin/sh
# Haint Blue installer: decides which disk gets erased, just before partitioning.
#   carrel/mode=usb  (USB stick)   the Mac's internal disk, whole. Never the stick itself, nor
#                                  anything plugged in by USB. More than one candidate: ask.
#   carrel/mode=app  (Mac app)     the disk holding the installer's own partition (CARRELINST):
#                                  everything on it is removed except that partition, and Haint Blue
#                                  goes in the freed space. Haint Blue deletes CARRELINST on first start.
. /usr/share/debconf/confmodule
. /cdrom/carrel/ui/ui.sh
log() { logger -t carrel "$*"; echo "carrel: $*" > /dev/ttyS0 2>/dev/null || true; }
db_settitle carrel/title

mode=usb
grep -q 'carrel/mode=app' /proc/cmdline && mode=app

dev_at() { awk -v m="$1" '$2 == m { print $1; exit }' /proc/mounts; }
disk_of() {   # /dev/sdb1 -> sdb, /dev/sdb -> sdb, /dev/nvme0n1p2 -> nvme0n1
  n=${1#/dev/}
  [ -n "$n" ] && [ -e "/sys/class/block/$n" ] || return 0
  if [ -e "/sys/class/block/$n/partition" ]; then
    basename "$(dirname "$(readlink -f "/sys/class/block/$n")")"
  else
    echo "$n"
  fi
}
cdrom_disk=$(disk_of "$(dev_at /cdrom)")
hd_part=$(dev_at /hd-media)
hd_disk=$(disk_of "$hd_part")
log "mode=$mode cdrom=$(dev_at /cdrom) ($cdrom_disk) hd-media=$hd_part ($hd_disk)"
log "mounts: $(awk '{print $1" "$2}' /proc/mounts | tr '\n' ';')"

stop() {   # template
  ui_off "stopping: $1"
  db_input critical "$1" || true
  db_go || true
  reboot
  sleep 600
}

if [ "$mode" = app ]; then
  [ -n "$hd_disk" ] || { log "app mode but no /hd-media"; stop carrel/no-disk; }
  keep=${hd_part#/dev/}
  # The parted tool (carried on the image) removes macOS's partitions; partman then fills the gap.
  for u in /cdrom/carrel/udeb/*.udeb; do
    udpkg --unpack "$u" >/dev/null 2>&1 || log "couldn't unpack $u"
  done
  command -v parted >/dev/null 2>&1 || { log "no parted"; stop carrel/app-mode-problem; }
  log "before: $(parted -s -m "/dev/$hd_disk" unit MiB print 2>&1 | tr '\n' ';')"
  for p in /sys/block/"$hd_disk"/"$hd_disk"*; do
    [ -e "$p/partition" ] || continue
    name=$(basename "$p")
    [ "$name" = "$keep" ] && continue
    num=$(cat "$p/partition")
    log "removing /dev/$name (partition $num)"
    out=$(parted -s "/dev/$hd_disk" rm "$num" 2>&1) || log "parted rm $num: $out"
  done
  left=$(parted -s -m "/dev/$hd_disk" print 2>/dev/null | grep -c '^[0-9]*:')
  log "after: $(parted -s -m "/dev/$hd_disk" unit MiB print 2>&1 | tr '\n' ';')"
  # Exactly one partition left (the installer's own), or stop: never fall back to wiping the
  # whole drive, which would take the installer with it.
  [ "$left" = 1 ] || { log "$left partitions left, expected 1"; stop carrel/app-mode-problem; }
  # "Use the largest free space" (the gap macOS left). A preseeded method would make the
  # partitioner pick a whole disk instead, so it's cleared here; the recipe stays the same.
  db_set partman-auto/method ""
  db_set partman-auto/init_automatically_partition biggest_free
  db_fset partman-auto/init_automatically_partition seen true
  exit 0
fi

# USB mode: the internal disks.
choices="" choices_c="" count=0 only=""
for d in $(list-devices disk); do
  n=${d#/dev/}
  [ "$n" = "$cdrom_disk" ] && continue
  [ "$(cat "/sys/block/$n/removable" 2>/dev/null)" = 1 ] && continue
  readlink -f "/sys/block/$n" | grep -q /usb && continue
  case $n in loop*|ram*|sr*|fd*|zram*) continue ;; esac
  size_gb=$(( $(cat "/sys/block/$n/size") / 2097152 ))
  model=$(cat "/sys/block/$n/device/model" 2>/dev/null | sed 's/ *$//')
  log "candidate $d: ${size_gb} GB ${model}"
  count=$((count + 1)) only=$d
  choices_c="${choices_c:+$choices_c, }$d"
  choices="${choices:+$choices, }${model:-Drive} ($size_gb GB\, $d)"
done
if [ "$count" = 0 ]; then
  log "no internal disk found"
  stop carrel/no-disk
elif [ "$count" = 1 ]; then
  disk=$only
else
  db_subst carrel/pick-disk CHOICES_C "$choices_c"
  db_subst carrel/pick-disk CHOICES "$choices"
  ui_off "asking which disk"
  db_input critical carrel/pick-disk || true
  db_go || true
  db_get carrel/pick-disk
  disk=$RET
  ui_start && { ui_status s:erase; ui_watch; }
fi
log "installing on $disk (of $count candidates)"
db_set partman-auto/disk "$disk"
db_fset partman-auto/disk seen true
