#!/usr/bin/env python3
"""carrel-startup-disk reads a partition's id from the partition table (a GPT disk image here;
on a Mac, the real disk). The rest of it only runs on a Mac's firmware."""
import os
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
    sys.exit(0 if got == want and good else 1)
