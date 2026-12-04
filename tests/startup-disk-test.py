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
    m["read_global"] = lambda name: fake.get(name)
    prefix = m["firmware_prefix"](g)
    full_ok = prefix == pciroot + pci + sata
    print(("ok    " if full_ok else "FAIL  ") + "the way to the disk, from the firmware's own path")
    other = m["firmware_prefix"](uuid.uuid4())
    print(("ok    " if other is None else "FAIL  ") + "a start from another partition gives no path")
    fake.pop("BootCurrent")
    none_ok = m["firmware_prefix"](g) is None
    print(("ok    " if none_ok else "FAIL  ") + "no BootCurrent: the short form")
    # Clearing macOS's firmware entries: Apple's go, except those kept; others' stay.
    vars_dir = os.path.join(d, "efivars")
    os.makedirs(vars_dir)
    apple, glob_ = m["APPLE"], m["GLOBAL"]
    for n in ["boot-args", "SystemAudioVolume", "efi-apple-recovery", "prev-lang:kbd", "csr-active-config",
              "efi-boot-device", "efi-boot-device-data", "backlight-level", "fmm-computer-name"]:
        open(os.path.join(vars_dir, f"{n}-{apple}"), "wb").write(b"\x07\0\0\0x")
    open(os.path.join(vars_dir, f"BootOrder-{glob_}"), "wb").write(b"\x07\0\0\0x")
    m["VARS"], m["CLEARED"] = vars_dir, os.path.join(d, "cleared")
    m["clear_macos"](False)
    left = sorted(f.rsplit("-", 5)[0] for f in os.listdir(vars_dir))
    want_left = sorted(["efi-boot-device", "efi-boot-device-data", "backlight-level", "fmm-computer-name", "BootOrder"])
    clear_ok = left == want_left and os.path.exists(m["CLEARED"])
    print(("ok    " if clear_ok else "FAIL  ") + f"clearing macOS's firmware entries leaves {left}")
    sys.exit(0 if got == want and good and full_ok and other is None and none_ok and clear_ok else 1)
