# Carrel

**A locked-down writerdeck. One writing app and nothing else.**

![Carrel boot screen](docs/boot-screen.png)

Carrel turns an old Intel MacBook (2011–2017) into a laptop that can only open Google Docs. There's no browser, desktop, messaging or apps, and no way to wander off. Someone you trust, your **keyholder**, holds the passwords, so you can't undo the lock in a weak moment.

It's one setup script that runs on a fresh Debian Linux install. Your writing stays in Google Docs, so there's nothing to copy off the machine.

## What you get

- **Boots straight into Google Docs.** It keeps the logo up until Wi-Fi connects, then opens your Docs home.
- **Only Docs.** The browser can open Google Docs and Google sign-in, and nothing else. Sheets, Slides and every other site are blocked.
- **No pictures from the internet,** inside Docs or anywhere else.
- **Paper mode:** a warm tint plus grayscale Docs for an E Ink feel. It's on by default; toggle it with ⌘⌥E.
- **A small panel** (⌘⌥W, or click the top bar):
  - Wi-Fi, including public Wi-Fi login pages
  - Bluetooth keyboards, mice and trackpads
  - a list of shortcuts
  - Shut down
- **A thin top bar** with the clock, battery, Wi-Fi and Bluetooth. Click any of them to open the panel. A ✕ Close button appears whenever a pop-up opens.
- **Sleeps when you close the lid,** and wakes when you open it.
- **Updates without a USB stick:** your keyholder runs one command.

![The Carrel panel](docs/panel.png)

## What it runs on

Carrel is for **Intel MacBooks from 2011 to 2017**. They're cheap on the used market, they have great keyboards, and their Wi-Fi works with the driver Carrel installs.

| | Models |
|---|---|
| ✅ **Tested** | MacBook Air 11" (Early 2015), MacBook Air 13" (2017) |
| 👍 **Should work** | MacBook Air 11" and 13" (2011–2017); MacBook Pro 13" and 15" without Touch Bar (2012–2015) |
| 🛠️ **Not yet** | MacBook Pro 2016–2017 and the 12" MacBook (2015–2017): different Wi-Fi chip and keyboard, planned |
| ❌ **Won't work** | Intel Macs with the T2 chip (2018–2020) and Apple Silicon Macs (M1 and later) |
| ❓ **PCs** | Other Intel laptops may work but are untested. Proper PC support is planned |

Not sure which you have? On the Mac, open the Apple menu → **About This Mac**. The year is under the model name.

Tried Carrel on a model not listed as tested? Please [open an issue](../../issues) and say how it went, good or bad. Reports like that move models up the list.

You'll need:
- a USB stick
- wired internet during setup, such as a USB Ethernet adapter or a phone's USB tethering (the script installs the MacBook's Wi-Fi driver, so Wi-Fi only works after setup)
- a keyholder

## Install

1. **Install Debian 13 ("trixie")** from the netinst image.
   - Make an admin user (for example `keeper`).
   - At software selection, uncheck every desktop and "standard system utilities".
2. **Log in as that admin user** and run:

   ```
   sudo apt install -y curl
   curl -fLO https://raw.githubusercontent.com/austinallenfoster/carrel/main/carrel-setup.sh
   sha256sum carrel-setup.sh
   sudo bash carrel-setup.sh install
   ```

   Check that the fingerprint from `sha256sum` matches the one posted for the current version.
3. **Reboot,** sign in to Google Docs, and join your Wi-Fi from the panel (⌘⌥W). Unplug the Ethernet and make sure everything still works.
4. **With your keyholder:**
   - Reboot and choose **Carrel maintenance** in the boot menu.
   - Log in as the admin user and run `sudo carrel lock`.
   - Your keyholder sets the boot password and the admin password.
   - Then they set the Mac's firmware password in Recovery (hold ⌘⌥R at startup).

## Updates

Your keyholder:
1. Boots **Carrel maintenance**.
2. Logs in and runs `sudo carrel update`.

It shows the installed and new versions and the fingerprint, asks before installing, and keeps the lock in place. `sudo carrel rollback` goes back to the previous version.

The other keyholder commands are:
- `sudo carrel doctor`: a health check
- `sudo carrel update-kernel`: installs held-back kernel updates
- `sudo carrel apply`: re-applies the settings after the keyholder edits `/etc/carrel/carrel.conf` (allowed sites, picture blocking, Mac or PC keyboard, paper mode at startup)

## How it's built

Carrel is a Debian package (`carrel_<version>_all.deb`) plus a small setup script that installs it:

- `package/` holds every file Carrel puts on the machine, laid out where it goes. That includes the screen setup (sway), the panel, the browser lock, the boot screen and the keyholder's `carrel` command.
- `tools/build-deb.sh` builds the package.
- `tests/static.sh` checks the scripts, the screen config (with sway's own checker), the service files and the settings writer.
- `tests/vm-test.sh` boots real Debian 13 virtual machines, installs Carrel, reboots, and checks the machine comes up as Carrel. It runs both a fresh install and an update from the older script version, and films startup.
- GitHub Actions runs all of this on every change. Tagged versions are published as releases, and `carrel-setup.sh` installs the release package.

What can't be tested in a virtual machine (the MacBook Wi-Fi driver, lid sleep, Bluetooth hardware) is tested on real MacBooks before a release.

## Roadmap

Carrel is built around one idea: **one writing app, locked down.** Today that app is Google Docs. Next:

- **Word for the web.** For people who write in Microsoft Word, it's free with a Microsoft account. You'll choose Docs or Word the first time Carrel starts.
- **Offline writing with LibreOffice.** It opens and saves Word files, and works with no internet at all. Your files sync to your own cloud storage whenever Wi-Fi is on.
- **Switching apps stays a keyholder decision.** Each extra app is another way out, so changing it takes the keyholder.

- **More laptops:** 2016–2017 MacBooks, then PCs. Carrel will detect the hardware and set itself up to match.

Have a request? Open an issue.

## Good to know

- **Setup erases the Mac.** Debian replaces macOS.
- **Keyholder passwords really lock you out.** If the keyholder forgets the Mac's firmware password, only Apple can remove it. Write the passwords down somewhere safe.
- **Sign in to Google with a password.** Passkey sign-in through your phone may not work.
- **Docs Offline is installed,** so you can keep writing without Wi-Fi.
- **No support is promised.** This is a personal project, shared as-is.

## License

MIT. See [LICENSE](LICENSE).
