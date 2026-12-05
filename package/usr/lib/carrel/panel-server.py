#!/usr/bin/env python3
"""Haint Blue control panel backend.

Serves the small Wi-Fi / Bluetooth / trackpad / apps / battery / power panel on 127.0.0.1 only.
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
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

PORT = int(os.environ.get("CARREL_PANEL_PORT", "8099"))
HTML_PATH = os.environ.get("CARREL_PANEL_HTML", "/usr/lib/carrel/panel.html")
CONF_PATH = os.environ.get("CARREL_CONF", "/etc/carrel/carrel.conf")


def read_conf(path=None):
    """KEY="value" settings from carrel.conf (the keyholder's settings file), or an app file."""
    import shlex
    try:
        with open(path or CONF_PATH) as fh:
            words = shlex.split(fh.read(), comments=True)
    except (OSError, ValueError):
        return {}
    return dict(w.split("=", 1) for w in words if "=" in w)


def panel_page(raw):
    """The panel page, with the shortcut keys shown the way this keyboard works."""
    page = raw.decode("utf-8")
    if read_conf().get("MAC_SHORTCUTS", "1") == "1":
        page = page.replace("Esc closes this panel", "Esc or ⌘⌥W to close")
    else:
        page = page.replace("Esc closes this panel", "Esc or Ctrl+Alt+W to close")
        page = page.replace("<kbd>⌘</kbd><kbd>Tab</kbd>", "<kbd>Alt</kbd><kbd>Tab</kbd>")
        page = page.replace("<kbd>⌘</kbd>", "<kbd>Ctrl</kbd>").replace("<kbd>⌥</kbd>", "<kbd>Alt</kbd>")
        page = page.replace("⌘ works like a PC's Ctrl key", "Ctrl is Ctrl")
    return page.encode("utf-8")
LIB_DIR = os.environ.get("CARREL_LIB_DIR", "/usr/lib/carrel")
# The browser installs the paper-mode add-on from here (named in the browser policy).
STATIC = {"/paper-update.xml": ("paper-update.xml", "text/xml"),
          "/paper.crx": ("paper.crx", "application/x-chrome-extension")}
RUN_DIR = os.environ.get("CARREL_RUN_DIR", "/run/carrel")
PORTAL_FLAG = os.path.join(RUN_DIR, "portal-request")
STATE_DIR = os.environ.get("CARREL_STATE_DIR", "/var/lib/carrel")
PAPER_FILE = os.path.join(STATE_DIR, "paper-mode")   # before 1.12: "on" = the paper look
LOOK_FILE = os.path.join(STATE_DIR, "look")           # paper or color
FOCUS_FILE = os.path.join(STATE_DIR, "focus")         # on: Docs and Word show just the page
LOOKS = ("paper", "color")
ALLOWED_HOSTS = {f"127.0.0.1:{PORT}", f"localhost:{PORT}"}
APPS_DIR = os.environ.get("CARREL_APPS_DIR", os.path.join(LIB_DIR, "apps"))
DEFAULT_APP_FILE = os.path.join(STATE_DIR, "default-app")
BLOCKED_FILE = os.path.join(STATE_DIR, "blocked.json")
BLOCKED_KEEP = 200
blocked_lock = threading.Lock()


# ---- trackpad: settings the writer's screen applies (carrel-touchpad, run by carrel-watch)
TOUCHPAD_FILE = os.path.join(STATE_DIR, "touchpad.json")
TOUCHPAD_CHOICES = {
    "scroll": ("slowest", "slow", "normal", "fast", "fastest"),
    "pointer": ("slow", "normal", "fast"),
}


def on_a_mac():
    try:
        with open("/sys/class/dmi/id/sys_vendor") as fh:
            return "apple" in fh.read().lower()
    except OSError:
        return False


def touchpad_settings():
    # Same defaults as carrel-touchpad: natural scrolling on Macs, traditional on PCs.
    settings = {"scroll": "normal", "natural": on_a_mac(), "tap": True, "pointer": "normal"}
    try:
        with open(TOUCHPAD_FILE) as fh:
            saved = json.load(fh)
    except (OSError, ValueError):
        saved = {}
    if isinstance(saved, dict):
        for key, value in saved.items():
            if key in TOUCHPAD_CHOICES and value in TOUCHPAD_CHOICES[key]:
                settings[key] = value
            elif key in ("natural", "tap") and isinstance(value, bool):
                settings[key] = value
    return settings


# ---- the start and shut-down sounds (carrel-sound plays them unless they're off here)
SOUND_FILE = os.path.join(STATE_DIR, "sound.json")


def sound_settings():
    try:
        with open(SOUND_FILE) as fh:
            saved = json.load(fh)
    except (OSError, ValueError):
        saved = {}
    on = saved.get("sounds", True) if isinstance(saved, dict) else True
    return {"sounds": on is not False}


def set_sound(body):
    settings = sound_settings()
    if isinstance(body.get("sounds"), bool):
        settings["sounds"] = body["sounds"]
    os.makedirs(STATE_DIR, exist_ok=True)
    tmp = SOUND_FILE + ".tmp"
    with open(tmp, "w") as fh:
        json.dump(settings, fh)
    os.chmod(tmp, 0o644)
    os.replace(tmp, SOUND_FILE)
    return {"ok": True, **settings}


def set_touchpad(body):
    settings = touchpad_settings()
    for key, value in body.items():
        if key in TOUCHPAD_CHOICES and value in TOUCHPAD_CHOICES[key]:
            settings[key] = value
        elif key in ("natural", "tap") and isinstance(value, bool):
            settings[key] = value
    os.makedirs(STATE_DIR, exist_ok=True)
    tmp = TOUCHPAD_FILE + ".tmp"
    with open(tmp, "w") as fh:
        json.dump(settings, fh)
    os.chmod(tmp, 0o644)
    os.replace(tmp, TOUCHPAD_FILE)
    return {"ok": True, **settings}


# ---- updates: checked here, installed with one click by whoever is writing --------------
# (The keyholder's lock guards the rules: maintenance mode, what's allowed, removing Haint
# Blue. Updates can't loosen any of that: they only install the published release whose
# fingerprint matches, with the same rules. So they need no password.)
# The check runs `carrel update --check` (same download and checks as the keyholder's
# command). Installing runs `carrel update --yes` as its own system job, so it carries on
# if the panel restarts (the update itself restarts it) and the lid can't put it to sleep.
UPDATE_DIR = os.path.join(STATE_DIR, "update")
UPDATE_LOG = os.path.join(UPDATE_DIR, "log")
UPDATE_RESULT = os.path.join(UPDATE_DIR, "result")
UPDATE_GUARD = os.path.join(UPDATE_DIR, "password-tries.json")
UPDATE_UNIT = "carrel-update"
CARREL = os.environ.get("CARREL_CMD", "/usr/sbin/carrel")
update_lock = threading.Lock()
update_info = {"available": "", "fingerprint": "", "checked": 0, "error": ""}


def installed_version():
    rc, out, _ = run(["dpkg-query", "-W", "-f", "${Version}", "carrel"], timeout=10)
    return out.strip() if rc == 0 else "unknown"


def check_update():
    rc, out, err = run([CARREL, "update", "--check"], timeout=90)
    words = out.split()
    with update_lock:
        update_info["checked"] = int(time.time())
        if rc == 0 and words[:1] == ["newer"] and len(words) >= 3:
            update_info.update(available=words[1], fingerprint=words[2], error="")
        elif rc == 0 and words[:1] == ["current"]:
            update_info.update(available="", fingerprint="", error="")
        else:
            msg = re.sub(r"\x1b\[[0-9;]*m", "", (err or out).strip()).splitlines()
            last = msg[-1] if msg else "Couldn't check for updates."
            update_info["error"] = re.sub(r"^(ERROR:|✗)\s*", "", last.strip())


def update_running():
    rc, out, _ = run(["systemctl", "is-active", UPDATE_UNIT], timeout=10)
    return out.strip() in ("active", "activating")


def update_log_tail(lines=8):
    try:
        with open(UPDATE_LOG, errors="replace") as fh:
            text = fh.read()[-20000:]
    except OSError:
        return []
    text = re.sub(r"\x1b\[[0-9;]*m", "", text).replace("\r", "\n")
    return [l for l in text.splitlines() if l.strip()][-lines:]


def update_status():
    running = update_running()
    result = None
    if not running:
        try:
            with open(UPDATE_RESULT) as fh:
                result = int(fh.read().strip() or 1)
        except (OSError, ValueError):
            result = None
    with update_lock:
        info = dict(update_info)
    return {"installed": installed_version(), "available": info["available"], "fingerprint": info["fingerprint"],
            "checked": info["checked"], "error": info["error"], "running": running, "result": result,
            "log": update_log_tail() if (running or result is not None) else [],
            "wait": password_wait(), "locked": locked()}


def admin_user():
    for path in (os.path.join(STATE_DIR, "admin-user"), "/etc/writerdeck/admin-user"):
        try:
            with open(path) as fh:
                name = fh.read().strip()
            if name:
                return name
        except OSError:
            pass
    return ""


_crypt_lock = threading.Lock()


def password_ok(user, password):
    """True if password is user's login password (checked against /etc/shadow with libcrypt)."""
    import ctypes
    import ctypes.util
    import hmac
    try:
        with open("/etc/shadow") as fh:
            stored = next((l.split(":")[1] for l in fh if l.split(":")[0] == user), "")
    except OSError:
        return False
    if not stored or stored[0] in "!*" or not password:
        return False
    try:
        lib = ctypes.CDLL(ctypes.util.find_library("crypt") or "libcrypt.so.1")
    except OSError:
        return False
    lib.crypt.restype = ctypes.c_char_p
    lib.crypt.argtypes = [ctypes.c_char_p, ctypes.c_char_p]
    with _crypt_lock:
        out = lib.crypt(password.encode(), stored.encode())
    return bool(out) and hmac.compare_digest(out, stored.encode())


def _guard():
    try:
        with open(UPDATE_GUARD) as fh:
            g = json.load(fh)
        return g if isinstance(g, dict) else {}
    except (OSError, ValueError):
        return {}


def password_wait():
    """Seconds until the password may be tried again (after too many wrong ones)."""
    return max(0, int(_guard().get("until", 0) - time.time()))


def _note_try(ok):
    g = {} if ok else _guard()
    if not ok:
        g["fails"] = int(g.get("fails", 0)) + 1
        if g["fails"] % 5 == 0:   # every 5 wrong tries: a wait that doubles, up to a day
            rounds = g["fails"] // 5
            g["until"] = time.time() + min(15 * 60 * 2 ** (rounds - 1), 24 * 3600)
    os.makedirs(UPDATE_DIR, exist_ok=True)
    with open(UPDATE_GUARD, "w") as fh:
        json.dump(g, fh)


def locked():
    return os.path.exists("/etc/grub.d/01_carrel_password") or os.path.exists("/etc/grub.d/01_writerdeck_password")


def install_update(_password=None):
    return start_update()


def start_update():
    if update_running():
        return {"ok": True}
    os.makedirs(UPDATE_DIR, exist_ok=True)
    for f in (UPDATE_LOG, UPDATE_RESULT):
        try:
            os.remove(f)
        except OSError:
            pass
    job = (f"systemd-inhibit --what=sleep:idle:handle-lid-switch --who='Haint Blue' --why='Installing an update' "
           f"{CARREL} update --yes >> {UPDATE_LOG} 2>&1; echo $? > {UPDATE_RESULT}")
    rc, _, err = run(["systemd-run", f"--unit={UPDATE_UNIT}", "--description=Haint Blue update", "--collect",
                      "--quiet", "/bin/sh", "-c", job], timeout=20)
    if rc != 0:
        return {"ok": False, "error": "Couldn't start the update: " + (err.strip() or "unknown error")}
    with update_lock:
        update_info["error"] = ""
    return {"ok": True}


def forget_finished_update():
    """After a restart, a finished update's result is old news."""
    try:
        with open("/proc/uptime") as fh:
            booted = time.time() - float(fh.read().split()[0])
        if os.path.getmtime(UPDATE_RESULT) < booted:
            os.remove(UPDATE_RESULT)
    except (OSError, ValueError):
        pass


# ---- keyholder: lock Haint Blue from the panel, and the health check ---------------------
ANSI = re.compile(r"\x1b\[[0-9;]*m")
lock_lock = threading.Lock()


def keyholder_status():
    try:
        with open(os.path.join(STATE_DIR, "locked")) as fh:
            since = fh.read().strip()
    except OSError:
        since = ""
    return {"locked": locked(), "since": since, "admin": admin_user()}


def lock_carrel(password):
    password = str(password)
    if locked():
        return {"ok": False, "error": "Haint Blue is already locked."}
    if not password:
        return {"ok": False, "error": "Type a password first."}
    if "\n" in password or "\r" in password:
        return {"ok": False, "error": "That password has a line break in it."}
    if not lock_lock.acquire(blocking=False):
        return {"ok": False, "error": "Already locking…"}
    try:
        try:
            p = subprocess.run([CARREL, "lock", "--batch"], input=password + "\n", capture_output=True,
                               text=True, timeout=300)
        except subprocess.TimeoutExpired:
            return {"ok": False, "error": "Locking took too long. Restart and try again."}
        out = ANSI.sub("", p.stdout + p.stderr).strip().splitlines()
        if p.returncode != 0 or not locked():
            return {"ok": False, "error": (out[-1] if out else "Locking failed.").replace("ERROR:", "").strip()}
        return {"ok": True, **keyholder_status()}
    finally:
        lock_lock.release()


def health_check():
    rc, out, err = run([CARREL, "doctor"], timeout=90)
    return {"text": ANSI.sub("", out + err).strip()}


# ---- time zone ------------------------------------------------------------------------
def timezone_status():
    rc, out, _ = run(["timedatectl", "show", "-p", "Timezone", "--value"], timeout=10)
    current = out.strip() if rc == 0 else ""
    rc, out, _ = run(["timedatectl", "list-timezones"], timeout=10)
    zones = out.split() if rc == 0 else []
    return {"timezone": current or "UTC", "zones": zones, "chosen": os.path.exists(os.path.join(STATE_DIR, "timezone-set"))}


def set_timezone(zone):
    zone = str(zone)
    if not re.fullmatch(r"[A-Za-z0-9_+\-]+(/[A-Za-z0-9_+\-]+){0,2}", zone):
        return {"ok": False, "error": "That isn't a time zone."}
    rc, _, err = run(["timedatectl", "set-timezone", zone], timeout=15)
    if rc != 0:
        return {"ok": False, "error": err.strip() or "Couldn't set the time zone."}
    run(["timedatectl", "set-ntp", "true"], timeout=15)   # keep the clock right whenever there's internet
    with open(os.path.join(STATE_DIR, "timezone-set"), "w") as fh:
        fh.write(zone + "\n")
    return {"ok": True, "timezone": zone}


def notices_page():
    """The open-source notices: Haint Blue's, the installed packages, and Broadcom's agreement."""
    import html
    parts = []
    try:
        with open("/usr/share/doc/carrel/LICENSES.txt") as fh:
            parts.append(fh.read())
    except OSError:
        parts.append("Haint Blue's notices file is missing.")
    rc, out, _ = run(["dpkg-query", "-W", "-f", "${Package} ${Version} (source: ${source:Package})\n"], timeout=20)
    if rc == 0:
        parts.append("Installed packages\n==================\n" + out)
    try:
        with open("/usr/share/doc/broadcom-sta-dkms/copyright", errors="replace") as fh:
            parts.append("Broadcom Wi-Fi driver: license agreement\n========================================\n" + fh.read())
    except OSError:
        pass
    body = html.escape("\n\n".join(parts))
    return ("<!doctype html><meta charset=utf-8><title>Open source notices</title>"
            "<style>body{margin:0;font:13px/1.45 system-ui,sans-serif;background:#f6f4ef;color:#1d1c1a}"
            "header{position:sticky;top:0;background:#f6f4ef;padding:12px 18px;border-bottom:1px solid #dedad1}"
            "a{color:#3d7c97}pre{white-space:pre-wrap;padding:6px 18px 18px;font:12px/1.45 ui-monospace,'DejaVu Sans Mono',monospace}</style>"
            "<header><a href='/#shortcuts'>&larr; Back</a> &nbsp; <b>Open source notices</b></header>"
            f"<pre>{body}</pre>"
            "<script>document.addEventListener('keydown',e=>{if(e.key==='Escape')location.href='/#shortcuts'})</script>").encode()


def update_checker():
    forget_finished_update()
    time.sleep(90)            # let Wi-Fi come up first
    while True:
        if not update_running():
            check_update()
        time.sleep(12 * 3600)


# ---- writing apps ---------------------------------------------------------------------
def apps():
    """The writing apps this Haint Blue has (keyholder's APPS setting), in switcher order."""
    out, seen = [], set()
    for name in read_conf().get("APPS", "docs word writer").split():
        path = os.path.join(APPS_DIR, name + ".conf")
        if name in seen or not re.fullmatch(r"[a-z][a-z0-9-]*", name) or not os.path.isfile(path):
            continue
        seen.add(name)
        info = read_conf(path)
        out.append({"id": name, "label": info.get("LABEL", name), "name": info.get("NAME", name),
                    "hint": info.get("HINT", ""), "local": info.get("TYPE") == "local"})
    return out


def default_app():
    try:
        with open(DEFAULT_APP_FILE) as fh:
            name = fh.read().strip()
    except OSError:
        return ""
    return name if any(a["id"] == name for a in apps()) else ""


def apps_status():
    return {"apps": apps(), "default": default_app()}


# ---- Writer's documents: copied to a USB stick --------------------------------------------
# The writer's Writing folder (LibreOffice Writer's documents and their backups) goes onto a
# USB stick, into "Haint Blue Writing/<date and time>", then the stick is unmounted so it can
# be pulled out. Only ever written to: nothing on the stick is opened or run.
USB_MOUNT = "/run/carrel/usb"
USB_FS = {"vfat": "vfat", "exfat": "exfat", "ntfs": "ntfs3", "ext4": "ext4", "ext3": "ext4", "ext2": "ext4"}
USB_LOCK = threading.Lock()
usb_last = {}


def writer_home():
    import pwd
    user = read_conf().get("WRITER_USER", "writer")
    try:
        return pwd.getpwnam(user).pw_dir
    except KeyError:
        return os.path.join("/home", user)


def writing_dir():
    return os.path.join(writer_home(), "Writing")


DOC_TYPES = (".odt", ".docx", ".doc", ".rtf", ".txt", ".fodt", ".md")


def offline_documents(types=DOC_TYPES):
    """Writer's documents on this Mac: in the Writing folder, and anywhere else in the writer's
    home a document was saved (hidden folders, like settings, and Writing/Backups left out).
    (path, path under the home folder) for each."""
    home, found = writer_home(), []
    backups = os.path.join(writing_dir(), "Backups")
    for root, dirs, files in os.walk(home):
        dirs[:] = [d for d in dirs if not d.startswith(".") and os.path.join(root, d) != backups]
        for name in files:
            if name.lower().endswith(types) and not name.startswith((".~lock", "~", ".")):
                path = os.path.join(root, name)
                found.append((path, os.path.relpath(path, home)))
        if len(found) > 5000:
            break
    return found


def writing_count():
    return len(offline_documents())


def usb_stick():
    """The first USB stick's partition (or whole stick) with a file system we can write."""
    rc, out, _ = run(["lsblk", "-J", "-p", "-o", "NAME,TRAN,TYPE,FSTYPE,LABEL,SIZE,MOUNTPOINT,RM"], timeout=10)
    if rc != 0:
        return None
    try:
        devices = json.loads(out).get("blockdevices", [])
    except ValueError:
        return None
    for disk in devices:
        if disk.get("tran") != "usb":
            continue
        for part in (disk.get("children") or []) + [disk]:
            fs = part.get("fstype") or ""
            if fs in USB_FS:
                return {"device": part["name"], "fstype": fs, "label": part.get("label") or "",
                        "size": part.get("size") or disk.get("size") or "", "mountpoint": part.get("mountpoint") or ""}
    return None


def usb_status():
    stick = usb_stick()
    return {"stick": stick and {k: stick[k] for k in ("label", "size")}, "documents": writing_count(),
            "last": usb_last or None}


def usb_copy():
    if not USB_LOCK.acquire(blocking=False):
        return {"ok": False, "error": "Already copying."}
    try:
        return _usb_copy()
    finally:
        USB_LOCK.release()


def _usb_copy():
    import shutil
    # The documents, and the PDFs made from them (File > Export as PDF).
    docs = offline_documents(DOC_TYPES + (".pdf",))
    if not docs:
        return {"ok": False, "error": "There are no offline documents to copy yet."}
    stick = usb_stick()
    if not stick:
        return {"ok": False, "error": "No USB stick found. Plug one in (FAT, exFAT, NTFS or ext4) and try again."}
    mounted_here = False
    where = stick["mountpoint"]
    if not where:
        os.makedirs(USB_MOUNT, exist_ok=True)
        rc, _, err = run(["mount", "-t", USB_FS[stick["fstype"]], "-o", "rw,nosuid,nodev,noexec",
                          stick["device"], USB_MOUNT], timeout=30)
        if rc != 0:
            return {"ok": False, "error": "Couldn't open the USB stick: " + (err.strip() or "mount failed")}
        where, mounted_here = USB_MOUNT, True
    stamp = time.strftime("%Y-%m-%d %H%M")
    dest = os.path.join(where, "Haint Blue Writing", stamp)
    copied, skipped = 0, []
    try:
        for path, rel in docs:
            target = os.path.normpath(os.path.join(dest, rel))
            try:
                os.makedirs(os.path.dirname(target), exist_ok=True)
                shutil.copyfile(path, target)
                copied += 1
            except OSError:
                skipped.append(rel)
        run(["sync"], timeout=120)
    finally:
        if mounted_here:
            rc, _, _ = run(["umount", USB_MOUNT], timeout=60)
            if rc != 0:
                run(["umount", "-l", USB_MOUNT], timeout=30)
    label = stick["label"] or "the USB stick"
    usb_last.clear()
    usb_last.update({"when": time.time(), "copied": copied, "skipped": skipped[:5], "label": label,
                     "folder": "Haint Blue Writing/" + stamp})
    if not copied:
        return {"ok": False, "error": "Nothing could be copied to " + label + "."}
    return {"ok": True, "copied": copied, "skipped": skipped[:5], "label": label, "folder": "Haint Blue Writing/" + stamp}


def set_default_app(name):
    if not any(a["id"] == name for a in apps()):
        return {"ok": False, "error": "That app isn't on this Haint Blue."}
    os.makedirs(STATE_DIR, exist_ok=True)
    with open(DEFAULT_APP_FILE, "w") as fh:
        fh.write(name + "\n")
    os.chmod(DEFAULT_APP_FILE, 0o644)
    return {"ok": True, "default": name}


# ---- blocked-sites log: pages and frames the browser lock refused (reported by the paper-mode
# add-on), so a test session shows exactly which addresses an app still needs.
def read_blocked():
    try:
        with open(BLOCKED_FILE) as fh:
            data = json.load(fh)
        return data if isinstance(data, list) else []
    except (OSError, ValueError):
        return []


def note_blocked(url, frame):
    url = str(url)
    if not re.match(r"https?://", url):
        return {"ok": False}
    url = url.split("#", 1)[0].split("?", 1)[0][:300]   # no query strings: they can hold sign-in codes
    now = int(time.time())
    with blocked_lock:
        entries = [e for e in read_blocked() if isinstance(e, dict)]
        for e in entries:
            if e.get("url") == url:
                e["count"] = int(e.get("count", 1)) + 1
                e["last"] = now
                e["frame"] = e.get("frame") or bool(frame)
                break
        else:
            entries.append({"url": url, "count": 1, "first": now, "last": now, "frame": bool(frame)})
        entries.sort(key=lambda e: e.get("last", 0), reverse=True)
        os.makedirs(STATE_DIR, exist_ok=True)
        tmp = BLOCKED_FILE + ".tmp"
        with open(tmp, "w") as fh:
            json.dump(entries[:BLOCKED_KEEP], fh, indent=1)
        os.chmod(tmp, 0o644)
        os.replace(tmp, BLOCKED_FILE)
    return {"ok": True}


def clear_blocked():
    with blocked_lock:
        try:
            os.remove(BLOCKED_FILE)
        except OSError:
            pass
    return {"ok": True}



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
    # The last scan's list (no new scan: "device wifi" alone scans again when the last scan is
    # over 30 seconds old, which takes seconds and held up the panel's home page).
    _, out, _ = run(["nmcli", "-t", "-f", "ACTIVE,SSID", "device", "wifi", "list", "--rescan", "no"])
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


def _read_state(path, default):
    try:
        with open(path) as fh:
            return fh.read().strip() or default
    except OSError:
        return default


def _write_state(path, value):
    os.makedirs(STATE_DIR, exist_ok=True)
    tmp = path + ".new"
    with open(tmp, "w") as fh:
        fh.write(value + "\n")
    os.chmod(tmp, 0o644)
    os.replace(tmp, path)


def look_status():
    """How Docs and Word look (the browser add-on asks every two seconds): paper (grayscale
    with Haint Blue accents, and a warm screen) or color (as they come); and focus mode (just
    the page, no toolbars). The old "haint" look is paper now."""
    look = _read_state(LOOK_FILE, "paper")
    if look not in LOOKS:
        look = "paper"
    return {"look": look, "focus": _read_state(FOCUS_FILE, "on") == "on", "looks": list(LOOKS)}


def set_look(body):
    if "look" in body:
        if body["look"] == "haint":
            body = dict(body, look="paper")
        if body["look"] not in LOOKS:
            return {"ok": False, "error": "Unknown look."}
        _write_state(LOOK_FILE, body["look"])
        _write_state(PAPER_FILE, "on" if body["look"] == "paper" else "off")
    if "focus" in body:
        _write_state(FOCUS_FILE, "on" if body["focus"] else "off")
    return dict(look_status(), ok=True)


def paper_on():   # the pre-1.12 paper switch, kept for older add-ons and scripts
    return look_status()["look"] == "paper"


def set_paper(on):
    set_look({"look": "paper" if on else "color"})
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
                    page = panel_page(fh.read())
            except OSError:
                return self.send(500, {"error": "panel page missing"})
            return self.send(200, page, "text/html; charset=utf-8")
        if url.path == "/notices":
            if not self.trusted(api=False):
                return self.send(403, {"error": "forbidden"})
            return self.send(200, notices_page(), "text/html; charset=utf-8")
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
        if url.path == "/api/look":
            return self.send(200, look_status())
        if url.path == "/api/connectivity":
            args = ["nmcli", "networking", "connectivity"]
            if parse_qs(url.query).get("check") == ["1"]:
                args.append("check")
            _, out, _ = run(args, timeout=20)
            return self.send(200, {"connectivity": out.strip() or "unknown"})
        if url.path == "/api/bt":
            return self.send(200, BT.status())
        if url.path == "/api/apps":
            return self.send(200, apps_status())
        if url.path == "/api/usb":
            return self.send(200, usb_status())
        if url.path == "/api/touchpad":
            return self.send(200, touchpad_settings())
        if url.path == "/api/sound":
            return self.send(200, sound_settings())
        if url.path == "/api/keyholder":
            return self.send(200, keyholder_status())
        if url.path == "/api/doctor":
            return self.send(200, health_check())
        if url.path == "/api/timezone":
            return self.send(200, timezone_status())
        if url.path == "/api/update":
            if parse_qs(url.query).get("check") == ["1"] and not update_running():
                check_update()
            return self.send(200, update_status())
        if url.path == "/api/blocked":
            return self.send(200, {"blocked": read_blocked()})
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
        if path == "/api/look":
            return self.send(200, set_look(body))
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
        if path == "/api/apps":
            return self.send(200, set_default_app(str(body.get("default", ""))))
        if path == "/api/usb/copy":
            return self.send(200, usb_copy())
        if path == "/api/blocked":
            return self.send(200, note_blocked(body.get("url", ""), body.get("frame")))
        if path == "/api/blocked/clear":
            return self.send(200, clear_blocked())
        if path == "/api/touchpad":
            return self.send(200, set_touchpad(body))
        if path == "/api/sound":
            return self.send(200, set_sound(body))
        if path == "/api/keyholder/lock":
            return self.send(200, lock_carrel(body.get("password", "")))
        if path == "/api/keyholder/terminal":
            return self.send(200, open_maintenance(body.get("password", "")))
        if path == "/api/timezone":
            return self.send(200, set_timezone(body.get("timezone", "")))
        if path == "/api/update/install":
            return self.send(200, install_update(body.get("password", "")))
        if path == "/api/reboot":
            self.send(200, {"ok": True})
            screen_down()
            subprocess.Popen(["systemctl", "reboot"])
            return None
        if path == "/api/poweroff":
            self.send(200, {"ok": True})
            screen_down()
            subprocess.Popen(["systemctl", "poweroff"])
            return None
        return self.send(404, {"error": "not found"})


def writer_session():
    """The writer's session: (uid, runtime dir, Wayland display name), or None."""
    import glob
    import pwd
    try:
        user = pwd.getpwnam(read_conf().get("WRITER_USER", "writer"))
    except KeyError:
        return None
    run = f"/run/user/{user.pw_uid}"
    displays = sorted(os.path.basename(d) for d in glob.glob(f"{run}/wayland-*") if not d.endswith(".lock"))
    return (user.pw_uid, run, displays[0]) if displays else None


def open_maintenance(password):
    """The keyholder's maintenance terminal, from the panel: once their password checks out
    (with the same wait after wrong tries as everywhere), a terminal in the writer's session,
    signed in as the admin (keeper) with full sudo. Closing it ends that session."""
    if not locked():
        return {"ok": False, "error": "Set up a keyholder first (Lock, above): maintenance uses their password."}
    wait = password_wait()
    if wait:
        return {"ok": False, "error": f"Too many wrong passwords. Try again in {max(1, wait // 60)} minute(s)."}
    admin = admin_user() or "keeper"
    ok = password_ok(admin, password)
    _note_try(ok)
    if not ok:
        return {"ok": False, "error": "That's not the keyholder's password."}
    session = writer_session()
    if not session:
        return {"ok": False, "error": "Couldn't find the Haint Blue screen to open the terminal on."}
    _uid, run, display = session
    env = {"PATH": "/usr/sbin:/usr/bin:/sbin:/bin", "XDG_RUNTIME_DIR": run, "WAYLAND_DISPLAY": display,
           "HOME": "/root", "LANG": os.environ.get("LANG", "C.UTF-8")}
    try:
        # A service of its own, started by systemd: not the panel's process, so an update (which
        # restarts the panel) leaves the terminal open; and not in the panel's sandbox (its own
        # /tmp and /var/tmp, deleted when it restarts, and /home read-only), so the system's
        # tools work there. (1.45 to 1.50 ran it in a scope, in the panel's sandbox: an update
        # restarted the panel, and update-initramfs then had no /var/tmp.)
        setenv = [f"--setenv={k}={v}" for k, v in env.items()]
        subprocess.Popen(["systemd-run", "--quiet", "--collect", "--service-type=exec",
                          f"--unit=carrel-maintenance-{int(time.time() * 1000)}",
                          "--description=Haint Blue maintenance terminal", *setenv,
                          "foot", "--app-id=io.carrel.maintenance", "--title=Haint Blue maintenance",
                          "-o", "colors.background=1f1e1b", "-o", "colors.foreground=ece8df",
                          "-o", "main.pad=14x12", "--", "runuser", "-l", admin],
                         env=env, start_new_session=True, stdin=subprocess.DEVNULL,
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except OSError as e:
        return {"ok": False, "error": f"Couldn't open the terminal ({e.strerror})."}
    print(f"carrel-panel: maintenance terminal opened for {admin}", file=sys.stderr, flush=True)
    return {"ok": True}


def screen_down():
    """Before shutting down or restarting: the Haint Blue logo back over the screen, in the
    same frame as the warm tint leaves (carrel-paper down, in the writer's session), so the
    screen goes down on the page it came up on, untinted, like the shutdown screen after it.
    Then the shut-down sound, waited for (about two seconds; nothing while the sound or the
    sounds are off): the session it plays in ends as the Mac shuts down."""
    import pwd
    try:
        user = pwd.getpwnam(read_conf().get("WRITER_USER", "writer"))
        run = f"/run/user/{user.pw_uid}"
        socks = sorted(glob.glob(f"{run}/sway-ipc.{user.pw_uid}.*.sock"), key=os.path.getmtime)
        if not socks:
            return
        subprocess.run(["runuser", "-u", user.pw_name, "--", "env", f"XDG_RUNTIME_DIR={run}",
                        f"SWAYSOCK={socks[-1]}", "/usr/lib/carrel/bin/carrel-paper", "down"],
                       timeout=5, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except Exception:
        pass
    try:
        subprocess.run(["runuser", "-u", user.pw_name, "--", "env", f"XDG_RUNTIME_DIR={run}",
                        "/usr/lib/carrel/bin/carrel-sound", "play", "shutdown"],
                       timeout=6, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except Exception:
        pass


class Server(ThreadingHTTPServer):
    daemon_threads = True

    def handle_error(self, request, client_address):
        # A window closed mid-request is normal; don't fill the log with it.
        import sys
        if isinstance(sys.exc_info()[1], (BrokenPipeError, ConnectionResetError)):
            return
        super().handle_error(request, client_address)


if __name__ == "__main__":
    threading.Thread(target=update_checker, daemon=True).start()
    Server(("127.0.0.1", PORT), Handler).serve_forever()
