#!/usr/bin/env python3
"""carrel-curtain (the backlight off while i915 takes the screen over) against pretend graphics
registers: a plain file as BAR 0, under a pretend /sys, /proc and /run. Which register it uses
(PCH or CPU mode, as i915 decides), that it only touches the duty cycle, what it leaves alone
(no splash, not Intel, a gmux, inverted polarity), the note for carrel-backlight, --blink."""
import os
import struct
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, "..", "tools/curtain/carrel-curtain.c")
CPU_CTL2, CPU_CTL, PCH_CTL1, PCH_CTL2 = 0x48250, 0x48254, 0xC8250, 0xC8254
fails = 0


def check(ok, what):
    global fails
    print(("ok    " if ok else "FAIL  ") + what)
    fails += 0 if ok else 1


with tempfile.TemporaryDirectory() as tmp:
    exe = os.path.join(tmp, "carrel-curtain")
    subprocess.run(["gcc", "-O2", "-Wall", "-Wextra", "-Werror", "-o", exe, SRC], check=True)

    def machine(regs, cmdline="BOOT_IMAGE=/vmlinuz ro quiet splash", vendor="0x8086", gmux=False):
        root = tempfile.mkdtemp(dir=tmp)
        dev = os.path.join(root, "sys/bus/pci/devices/0000:00:02.0")
        os.makedirs(dev)
        open(os.path.join(dev, "vendor"), "w").write(vendor + "\n")
        bar = bytearray(0x200000)
        for off, val in regs.items():
            struct.pack_into("<I", bar, off, val)
        open(os.path.join(dev, "resource0"), "wb").write(bar)
        os.makedirs(os.path.join(root, "proc"))
        open(os.path.join(root, "proc/cmdline"), "w").write(cmdline + "\n")
        os.makedirs(os.path.join(root, "run"))
        os.makedirs(os.path.join(root, "dev"))
        open(os.path.join(root, "dev/kmsg"), "w").close()
        if gmux:
            os.makedirs(os.path.join(root, "sys/bus/acpi/devices/APP000B:00"))
        return root

    def run(root, *args):
        p = subprocess.run([exe, *args], env=dict(os.environ, CARREL_CURTAIN_ROOT=root),
                           capture_output=True, text=True, timeout=20)
        return p.returncode, p.stdout + p.stderr

    def reg(root, off):
        data = open(os.path.join(root, "sys/bus/pci/devices/0000:00:02.0/resource0"), "rb").read()
        return struct.unpack_from("<I", data, off)[0]

    def note(root):
        try:
            return open(os.path.join(root, "run/carrel-curtain")).read()
        except OSError:
            return ""

    def kmsg(root):
        return open(os.path.join(root, "dev/kmsg")).read()

    # A Broadwell Air as the firmware leaves it: the PCH's PWM, overriding the CPU's.
    pch = {CPU_CTL2: 0x80000000, CPU_CTL: 0x00000123, PCH_CTL1: 0xC0000000, PCH_CTL2: 0x0AD9_0812}
    m = machine(pch)
    rc, out = run(m)
    check(rc == 0 and reg(m, PCH_CTL2) == 0x0AD9_0000, f"PCH mode: the duty in BLC_PWM_PCH_CTL2 to 0, its period kept ({reg(m, PCH_CTL2):08x})")
    check(reg(m, CPU_CTL) == 0x123 and reg(m, PCH_CTL1) == 0xC0000000 and reg(m, CPU_CTL2) == 0x80000000, "nothing else written")
    check(note(m) == "mode=pch\nduty=2066\nmax=2777\n", f"the firmware's brightness noted for carrel-backlight ({note(m)!r})")
    check("backlight off for the takeover: PCH, duty 2066 -> 0" in kmsg(m), "one line in the kernel's log")

    # Left in CPU mode by the firmware (and Sandy/Ivy Bridge): the CPU's register, as i915 reads it.
    cpu = {CPU_CTL2: 0x80000000, CPU_CTL: 0x0000_0400, PCH_CTL1: 0x80000000, PCH_CTL2: 0x0AD9_0000}
    m = machine(cpu)
    run(m)
    check(reg(m, CPU_CTL) == 0 and reg(m, PCH_CTL2) == 0x0AD9_0000, "CPU mode: the duty in BLC_PWM_CPU_CTL to 0, the PCH's untouched")
    check("mode=cpu\nduty=1024" in note(m), "CPU mode noted")

    # The CPU's PWM on but the PCH's off: i915 reads the PCH's register, so that's the one.
    m = machine({**cpu, PCH_CTL1: 0x00000000, PCH_CTL2: 0x0AD9_0500})
    run(m)
    check(reg(m, PCH_CTL2) == 0x0AD9_0000 and reg(m, CPU_CTL) == 0x400, "the PCH's PWM off: PCH mode, as i915 decides")

    # Left alone.
    for label, kw, regs in (("a maintenance start (no splash)", {"cmdline": "BOOT_IMAGE=/vmlinuz ro single"}, pch),
                            ("not Intel graphics (QEMU's)", {"vendor": "0x1af4"}, pch),
                            ("a Mac with two graphics chips (gmux)", {"gmux": True}, pch),
                            ("inverted polarity", {}, {**pch, PCH_CTL1: 0xE0000000}),
                            ("the backlight already off", {}, {**pch, PCH_CTL2: 0x0AD9_0000}),
                            ("a duty past the period", {}, {**pch, PCH_CTL2: 0x0100_0812})):
        m = machine(regs, **kw)
        before = open(os.path.join(m, "sys/bus/pci/devices/0000:00:02.0/resource0"), "rb").read()
        rc, out = run(m)
        after = open(os.path.join(m, "sys/bus/pci/devices/0000:00:02.0/resource0"), "rb").read()
        check(rc == 0 and before == after and note(m) == "" and kmsg(m), f"left alone: {label} ({out.strip()})")

    # --show reads only; --blink puts it back.
    m = machine(pch, cmdline="ro")
    rc, out = run(m, "--show")
    check(rc == 0 and "PCH mode, duty 2066 of 2777" in out and reg(m, PCH_CTL2) == 0x0AD9_0812, "--show: the registers, nothing written")
    rc, out = run(m, "--blink", "1")
    check(rc == 0 and "off for 1 seconds" in out and reg(m, PCH_CTL2) == 0x0AD9_0812 and note(m) == "", "--blink: off, then back as it was")

    # The safety net: back to the firmware's brightness only while still dark, only after a curtain.
    m = machine(pch)
    run(m)
    run(m, "--restore")
    check(reg(m, PCH_CTL2) == 0x0AD9_0812 and "still dark" in kmsg(m), "--restore: still dark, so back to the firmware's brightness")
    struct_bar = os.path.join(m, "sys/bus/pci/devices/0000:00:02.0/resource0")
    data = bytearray(open(struct_bar, "rb").read()); struct.pack_into("<I", data, PCH_CTL2, 0x0AD9_0600)
    open(struct_bar, "wb").write(data)
    run(m, "--restore")
    check(reg(m, PCH_CTL2) == 0x0AD9_0600, "--restore: lit (Linux faded it in), left as it is")
    m = machine({**pch, PCH_CTL2: 0x0AD9_0000})
    run(m, "--restore")
    check(reg(m, PCH_CTL2) == 0x0AD9_0000, "--restore: no curtain this start, nothing")

    # The startup image's hook: copies the program in, and ends well with no label plugin to
    # remove (a failed hook stops the whole image being built, and a kernel update with it).
    hook = os.path.join(HERE, "..", "package/usr/share/initramfs-tools/hooks/carrel-graphics")
    fake = os.path.join(tmp, "hook-functions")
    open(fake, "w").write('manual_add_modules() { :; }\n'
                          'copy_exec() { mkdir -p "$DESTDIR$(dirname "$1")"; cp "$CURTAIN" "$DESTDIR$1"; }\n')
    body = open(hook).read().replace("/usr/share/initramfs-tools/hook-functions", fake)
    body = body.replace("[ -x /usr/lib/carrel/bin/carrel-curtain ]", '[ -x "$CURTAIN" ]')
    open(os.path.join(tmp, "hook"), "w").write(body)
    dest = os.path.join(tmp, "dest")
    os.makedirs(dest)
    p = subprocess.run(["sh", os.path.join(tmp, "hook")], env=dict(os.environ, DESTDIR=dest, CURTAIN=exe),
                       capture_output=True, text=True)
    copied = os.access(os.path.join(dest, "usr/lib/carrel/bin/carrel-curtain"), os.X_OK)
    check(p.returncode == 0 and copied, f"the startup image's hook: the program at its own path, and a good ending (exit {p.returncode})")

sys.exit(1 if fails else 0)
