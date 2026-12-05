#!/usr/bin/env python3
"""carrel-startup-disk reads a partition's id from the partition table (a GPT disk image here;
on a Mac, the real disk). The rest of it only runs on a Mac's firmware."""
import os
import struct
import subprocess
import sys
import tempfile

SRC = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "package/usr/lib/carrel/bin/carrel-startup-disk")
m = {"__name__": "carrel_startup_disk"}
exec(compile(open(SRC).read(), SRC, "exec"), m)
with tempfile.TemporaryDirectory() as d:
    img = os.path.join(d, "disk.img")
    with open(img, "wb") as f:
        f.truncate(64 * 1024 * 1024)
    want = "44dc23ff-8002-4a74-9067-76a224c72643"
    subprocess.run(["sfdisk", "-q", img], input=f"label: gpt\nsize=20M, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, uuid={want}\n,\n",
                   text=True, check=True)
    got = m["part_guid"](img, 1)
    print(("ok    " if got == want else "FAIL  ") + f"partition id from the table: {got}")
    # The device path it builds: the partition, then \\EFI\\BOOT\\BOOTX64.EFI, then the end.
    import uuid
    path = m["device_path"](1, 2048, 40960, uuid.UUID(want))
    good = path.endswith(b"\x7f\xff\x04\x00") and len(path) == 42 + 4 + len("\\EFI\\BOOT\\BOOTX64.EFI\0".encode("utf-16-le")) + 4
    print(("ok    " if good else "FAIL  ") + f"device path ({len(path)} bytes)")
    # The full path from the firmware's own record of this start (BootCurrent's load option):
    # the nodes before the partition's are kept, and put before it.
    g = uuid.UUID(want)
    pciroot = bytes([2, 1, 12, 0]) + bytes.fromhex("d041030a") + b"\0\0\0\0"
    pci = bytes([1, 1, 6, 0, 0, 0x1c])
    sata = bytes([3, 18, 10, 0]) + struct.pack("<HHH", 0, 0xFFFF, 0)
    fw_path = pciroot + pci + sata + m["device_path"](1, 2048, 40960, g)
    desc = "Mac OS X\0".encode("utf-16-le")
    option = struct.pack("<IH", 1, len(fw_path)) + desc + fw_path
    fake = {"BootCurrent": struct.pack("<H", 0x80), "Boot0080": option}
    real_read_global = m["read_global"]
    m["read_global"] = lambda name: fake.get(name)
    prefix = m["firmware_prefix"](g)
    full_ok = prefix == pciroot + pci + sata
    print(("ok    " if full_ok else "FAIL  ") + "the way to the disk, from the firmware's own path")
    other = m["firmware_prefix"](uuid.uuid4())
    print(("ok    " if other is None else "FAIL  ") + "a start from another partition gives no path")
    fake.pop("BootCurrent")
    none_ok = m["firmware_prefix"](g) is None
    print(("ok    " if none_ok else "FAIL  ") + "no BootCurrent: the short form")
    # The full path worked out from where Linux finds the disk, for when the firmware gives none
    # (a 2015 11" Air): it must be byte for byte what a 2017 13" Air's firmware wrote itself for
    # the same place (its efi-boot-device-data, read on that Mac), and nothing for a disk
    # Linux finds some other way.
    sysfs = os.path.join(d, "sys")
    dev_dir = os.path.join(sysfs, "devices/pci0000:00/0000:00:1c.5/0000:04:00.0/ata1/host0/target0:0:0/0:0:0:0/block/sda")
    os.makedirs(dev_dir)
    os.makedirs(os.path.join(sysfs, "block"))
    os.symlink(dev_dir, os.path.join(sysfs, "block/sda"))
    os.makedirs(os.path.join(sysfs, "class/ata_port/ata1"))
    open(os.path.join(sysfs, "class/ata_port/ata1/port_no"), "w").write("1\n")
    nvme_dir = os.path.join(sysfs, "devices/pci0000:00/0000:00:1d.0/0000:02:00.0/nvme/nvme0/nvme0n1")
    os.makedirs(nvme_dir)
    os.symlink(nvme_dir, os.path.join(sysfs, "block/nvme0n1"))
    m["SYSFS"] = sysfs
    mac2017 = bytes.fromhex("02010c00d041030a00000000" "010106 00051c".replace(" ", "") + "010106000000" + "03120a00000000000000")
    built = m["linux_prefix"]("sda")
    linux_ok = built == mac2017 and m["linux_prefix"]("nvme0n1") is None and m["linux_prefix"]("sdz") is None
    print(("ok    " if linux_ok else "FAIL  ") + f"the full path from where Linux finds the disk, as a 2017 Air's firmware writes it ({built.hex() if built else None})")
    # Clearing what macOS and OpenCore left: Apple's go (but the kept ones), OpenCore's all go,
    # the leftovers under other ids go, start entries other than the firmware's own go (and
    # BootOrder lists only what's left); the chime is muted. Others' stay.
    vars_dir = os.path.join(d, "efivars")
    os.makedirs(vars_dir)
    apple, glob_, oc = m["APPLE"], m["GLOBAL"], m["OPENCORE"]
    vendor = "4d1ede05-38c7-4a6a-9cc6-4bcca8b38c14"
    shim = "605dab50-e046-4300-abb6-3dd810dd8b23"
    def put(name, guid, value=b"x"):
        open(os.path.join(vars_dir, f"{name}-{guid}"), "wb").write(b"\x07\0\0\0" + value)
    for n in ["boot-args", "efi-apple-recovery", "prev-lang:kbd", "csr-active-config", "SystemAudioVolume",
              "efi-boot-device", "efi-boot-device-data", "backlight-level", "fmm-computer-name"]:
        put(n, apple)
    for n in ["OCBt0000", "OCBtOrder", "OCLP-Settings", "revpatch"]:
        put(n, oc)
    for n in ["AAPL,PathProperties0000", "UnlockIDCopy", "current-network", "FirmwareFeatures", "MLB"]:
        put(n, vendor)
    put("MokListRT", shim)
    stray = "a5ce328c-0000-4000-8000-000000000000"     # start entries under another id (OpenCore's, on an 11" Air)
    put("Boot0080", stray); put("BootOrder", stray)
    for e in ["0000", "0001", "0080", "0081", "FFFF"]:
        put("Boot" + e, glob_)
    put("BootOrder", glob_, struct.pack("<5H", 0x0001, 0x0000, 0x0080, 0x0081, 0xFFFF))
    put("BootCurrent", glob_, struct.pack("<H", 0x0080))
    m["VARS"], m["CLEARED"] = vars_dir, os.path.join(d, "cleared")
    m["read_global"] = real_read_global
    m["subprocess"].run = lambda *a, **k: None          # no chattr here
    m["clear_macos"](False)
    left = sorted(f[:-37] for f in os.listdir(vars_dir))
    want_left = sorted(["efi-boot-device", "efi-boot-device-data", "backlight-level", "fmm-computer-name",
                        "SystemAudioVolume", "FirmwareFeatures", "MLB", "MokListRT",
                        "Boot0080", "BootFFFF", "BootOrder", "BootCurrent"])
    order = open(os.path.join(vars_dir, f"BootOrder-{glob_}"), "rb").read()[4:]
    chime = open(os.path.join(vars_dir, f"SystemAudioVolume-{apple}"), "rb").read()[4:]
    clear_ok = (left == want_left and os.path.exists(m["CLEARED"])
                and struct.unpack("<2H", order) == (0x0080, 0xFFFF) and chime == b"\x80")
    print(("ok    " if clear_ok else "FAIL  ") + f"clearing what macOS and OpenCore left leaves {left}, "
          f"BootOrder {[hex(x) for x in struct.unpack('<%dH' % (len(order) // 2), order)]}, chime {chime.hex()}")
    # After an NVRAM reset the chime's mute is gone: muted again at the next start, and left
    # alone (not written) when it's already muted.
    os.remove(os.path.join(vars_dir, f"SystemAudioVolume-{apple}"))
    m["keep_chime_muted"](False)
    rechimed = open(os.path.join(vars_dir, f"SystemAudioVolume-{apple}"), "rb").read()[4:] == b"\x80"
    put("SystemAudioVolume", apple, b"\x30")
    m["keep_chime_muted"](False)
    loud = open(os.path.join(vars_dir, f"SystemAudioVolume-{apple}"), "rb").read()[4:] == b"\xb0"
    writes = []
    real_write = m["write_var"]; m["write_var"] = lambda n, v: writes.append(n)
    m["keep_chime_muted"](False)
    m["write_var"] = real_write
    chime_ok = rechimed and loud and not writes
    print(("ok    " if chime_ok else "FAIL  ") + "the startup chime muted again after an NVRAM reset (and not rewritten when muted)")
    sys.exit(0 if chime_ok and got == want and good and full_ok and other is None and none_ok and clear_ok and linux_ok else 1)
