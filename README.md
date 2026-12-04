# Haint Blue

**A locked-down writerdeck. Your writing apps and nothing else.**

![Haint Blue boot screen](docs/boot-screen.png)

Haint Blue turns an old Intel MacBook (2011–2017) into a laptop that can only open Google Docs, Microsoft Word for the web, and LibreOffice Writer. There's no browser, desktop, messaging or apps, and no way to wander off. If you want it to stay that way even on a bad night, an optional **keyholder** (someone you trust) holds the password, so you can't undo the lock in a weak moment.

It's one setup script that runs on a fresh Debian Linux install. Your online writing stays in Google Docs or OneDrive. Writer's documents ("offline documents") stay on the Mac, and the panel copies them to a USB stick.

## What you get

- **Boots straight into your writing app.** The logo stays on screen until Wi-Fi connects and your app (Google Docs, Word or Writer, whichever you picked the first time Haint Blue started) has drawn its page; then the app and the top bar appear together.
- **Docs, Word and Writer, side by side.** ⌘Tab (or their icons in the top bar) switches between them. Each app keeps its own screen, so switching back finds it exactly as you left it.
- **Writer works with no internet at all.** It's only LibreOffice Writer: no Calc, Impress or the rest of the suite, no macros, no extensions, and no network. It opens and saves Word files (.docx by default), saves itself every 2 minutes, keeps a backup copy of each document, and reopens your last document when it starts. With more than one document open, each gets a tab along the top, with a ✕ to close it (⌘W closes the one in front).
- **Only those.** The browser can open Google Docs, Word for the web, OneDrive and the two sign-in pages, and nothing else. Sheets, Slides, Excel, PowerPoint, Outlook, Teams, Copilot and every other site are blocked.
- **No pictures from the internet:** none in Google Docs, and no image search in Word.
- **Paper look and focus mode:** Docs and Word in grayscale, like e-ink, with Haint Blue wherever the app uses color, on a warm screen; Writer gets plain gray icons and Haint Blue highlights. Focus mode puts the menus and toolbars away: Docs opens in its own minimal editor, Word's ribbon and header are hidden, Writer shows just the page and its menu, and a little ghost at the bottom right (on Docs' and Word's home pages too) brings them back; hover over it for its name (in Writer, View › Toolbars). Both are on from the start; the welcome steps ask about focus mode, and the panel switches between the Paper and Color looks (⌘⌥E too). Your documents keep their own fonts.
- **A small panel** (⌘⌥W, or click the top bar):
  - Wi-Fi, including public Wi-Fi login pages
  - Bluetooth keyboards, mice and trackpads
  - trackpad speed, scroll direction and tap to click
  - which app opens at power-on, and a list of pages the lock refused
  - updates (one click, when you choose), the optional keyholder lock and a health check
  - copying your offline documents (Writer's) to a USB stick
  - time zone
  - a list of shortcuts
  - Restart and Shut down
- **A thin, quiet top bar**: the Haint Blue ghost at the left; at the right, small icons for your apps (the one you're in is bright), Wi-Fi and the battery, and the time. Click an app to switch to it, or the ghost (or anything else) to open the panel, right under what you clicked. A ✕ Close button appears whenever a pop-up opens.
- **Haint Blue from power-on to the page.** After the Mac's own startup screen it's black for a moment while Linux loads, then the Haint Blue screen (the logo and a progress bar) until the app, never Linux's text. Maintenance is in the panel (Keyholder → Open terminal, with the keyholder's password); if Haint Blue itself won't start, the keyholder holds Esc while the Mac starts for the boot menu.
- **Sleeps when you close the lid,** and wakes when you open it.
- **Updates without a USB stick:** an alert when one is out, then one click. Nothing updates by itself.

![The Haint Blue panel](docs/panel.png)

## What it runs on

Haint Blue is for **Intel MacBooks from 2011 to 2017**. They're cheap on the used market, they have great keyboards, and their Wi-Fi works with the driver Haint Blue installs.

| | Models |
|---|---|
| ✅ **Tested** | MacBook Air 11" (Early 2015), MacBook Air 13" (2017) |
| 👍 **Should work** | MacBook Air 11" and 13" (2011–2017); MacBook Pro 13" and 15" without Touch Bar (2012–2015) |
| 🛠️ **Not yet** | MacBook Pro 2016–2017 and the 12" MacBook (2015–2017): different Wi-Fi chip and keyboard, planned |
| ❌ **Won't work** | Intel Macs with the T2 chip (2018–2020) and Apple Silicon Macs (M1 and later) |
| ❓ **PCs** | Other Intel laptops may work but are untested. Proper PC support is planned |

Not sure which you have? On the Mac, open the Apple menu → **About This Mac**. The year is under the model name.

Tried Haint Blue on a model not listed as tested? Please [open an issue](../../issues) and say how it went, good or bad. Reports like that move models up the list.

## Install

**The easy way:** the one-click Mac installer and ready-to-boot USB sticks are at **https://haintblue.app**. The installer erases the Mac and sets everything up by itself, Wi-Fi driver included, with no internet needed after the download.

**Free, do it yourself, on Debian 13:**

You'll need:
- a USB stick, for Debian's installer
- wired internet during setup, such as a USB Ethernet adapter or a phone's USB tethering (the script installs the MacBook's Wi-Fi driver, so Wi-Fi only works after setup)
- optionally, a keyholder

1. Install Debian 13 ("trixie") from the netinst image, with an admin user (for example `keeper`) and no desktop.
2. Log in as that admin user and run:

   ```
   sudo apt install -y curl
   curl -fLO https://raw.githubusercontent.com/austinallenfoster/haint-blue/main/carrel-setup.sh
   sha256sum carrel-setup.sh
   sudo bash carrel-setup.sh install
   ```

   Check that the fingerprint matches the one posted for the current version.
3. Reboot, follow the first-start steps (Wi-Fi, your time zone, and which app to open), then, if you like, lock it with your keyholder: open the panel (⌘⌥W) → **Keyholder** → they choose a password and press **Lock Haint Blue**. The tab then shows how they set the Mac's firmware password. (Or `sudo carrel lock` in Haint Blue maintenance.)

## Updates

Every Haint Blue gets its updates from this repository's releases, however it was installed. When a new Haint Blue is out, the top bar says **Update available** and the panel shows it at the top. Press **Update now**: no password, even with a keyholder lock on (the lock guards what Haint Blue allows, and an update can't change that). It takes 5 to 20 minutes, and you can keep writing meanwhile. Then restart. Nothing updates by itself.

The keyholder can also do it from **Haint Blue maintenance** in the boot menu with `sudo carrel update`. Either way it shows the version and the fingerprint, and keeps any lock in place. `sudo carrel rollback` goes back to the previous version.

The other keyholder commands are:
- `sudo carrel doctor`: a health check
- `sudo carrel update-kernel`: installs held-back kernel updates
- `sudo carrel apply`: re-applies the settings after the keyholder edits `/etc/carrel/carrel.conf` (which apps, extra allowed sites, picture blocking, Mac or PC keyboard, the starting look and focus mode)
- `sudo carrel blocked`: pages the lock refused lately, to fine-tune what an app may open
- `sudo carrel boot-report`: how the last normal start went, on one screen, to photograph (run it from maintenance right after a normal start)

Only want some of the apps? The keyholder sets, for example, `APPS="docs writer"` in `/etc/carrel/carrel.conf` and runs `sudo carrel apply`. The others disappear from the switcher.

## How it's built

Haint Blue is a Debian package (`carrel_<version>_all.deb`) plus a small setup script that installs it:

- `package/` holds every file Haint Blue puts on the machine, laid out where it goes. That includes the screen setup (sway), the panel, the browser lock, the boot screen and the keyholder's `carrel` command.
- `package/usr/lib/carrel/apps/` describes each writing app: its start page, the sites it may open, and its picture servers.
- `tools/build-deb.sh` builds the package.
- `tests/static.sh` checks the scripts, the screen config (with sway's own checker), the service files and the settings writer.
- `tests/vm-test.sh` boots real Debian 13 virtual machines, installs Haint Blue, reboots, and checks the machine comes up as Haint Blue. It runs both a fresh install and an update from the older script version.
- `tests/iso-test.sh` installs from the installer image the way a Mac does (UEFI), and films a normal start at about 30 frames a second (`tests/boot-film.py`): every frame from the boot menu's picture to the app must be the logo screen.
- Haint Blue runs its own build of Debian's sway with one patch (`tools/sway/startup-background.patch`, built by `tools/build-sway.sh`): sway shows the boot screen's picture from its very first frame instead of black, so the screen doesn't change as it takes over, and keeps it over everything while the writing app opens and draws beneath it (`swaymsg startup_cover off` lifts it; it lifts by itself after 90 seconds). It also runs its own build of sway's graphics library, wlroots, with one change (`tools/wlroots/keep-max-bpc.py`, built by `tools/build-wlroots.sh`): taking the screen over, it leaves the connector's "max bpc" as it is when it's already high enough, instead of lowering it, which made the kernel switch a laptop's panel off and on for about a second.
- `tools/build-iso.sh` builds the installer image (the official Debian 13 netinst image plus every package Haint Blue needs, for installing with no internet), `tools/build-macapp.sh` the Mac app, and `tools/build-sources.sh` the complete source code of everything on the image.
- GitHub Actions runs all of this on every change. Versions that pass are published as releases with the package and `carrel-setup.sh` (which installs it), and the complete source code of that version's installer image is attached to the same release. Work in progress on a `test/...` branch is published as a pre-release, for trying on a real Mac. The one-click installer files go to the download service behind haintblue.app.

What can't be tested in a virtual machine (the MacBook Wi-Fi driver, lid sleep, Bluetooth hardware) is tested on real MacBooks before a release.

## Roadmap

Haint Blue is built around one idea: **your writing apps, locked down.** Today those are Google Docs, Word for the web and LibreOffice Writer. Next:

- **Sync for Writer:** your Writing folder copied to your own cloud storage whenever Wi-Fi is on.
- **Which apps a Haint Blue has stays a keyholder decision.** Each app is another way out, so adding or removing one takes the keyholder.

- **More laptops:** 2016–2017 MacBooks, then PCs. Haint Blue will detect the hardware and set itself up to match.

Have a request? Open an issue.

## Your Mac, your keys

Haint Blue never keeps a way in for anyone else. Whoever owns the Mac can always get full control of it:

- **Not locked:** be your own keyholder: open the panel → **Keyholder** and set a password yourself. That's the admin password, and it opens the panel's maintenance terminal (Keyholder → Open terminal) and **Haint Blue maintenance** in the boot menu (hold Esc at startup), signed in as `keeper`, with full `sudo` rights.
- **Locked:** the keyholder you chose has that password. Haint Blue doesn't set the Mac's firmware password; if one is set, the keyholder set it in macOS Recovery and can remove it there.
- **Without the passwords:** hold Option at startup and start from a USB stick (unless a firmware password is set) to reinstall Debian, Haint Blue, or any changed version of them.

Macs sold with Haint Blue already on them come unlocked and with no firmware password, or, if the buyer asks for them locked, with both passwords handed over.

## Good to know

- **Setup erases the Mac.** Debian replaces macOS.
- **Keyholder passwords really lock you out.** If the keyholder forgets the Mac's firmware password, only Apple can remove it. Write the passwords down somewhere safe.
- **Sign in with a password.** Passkey sign-in through your phone may not work, for Google or Microsoft.
- **Word for the web works with a free Microsoft account.** Work and school accounts work too, if the organization allows web sign-in.
- **Docs Offline is installed,** so you can keep writing without Wi-Fi.
- **No support is promised.** This is a personal project, shared as-is.

## License

Haint Blue's own code is MIT: see [LICENSE](LICENSE). It runs on Debian's free software, each part under its own license, and MacBook Wi-Fi uses Broadcom's driver under Broadcom's license (installed only on Macs with a Broadcom Wi-Fi chip). [LICENSES.txt](package/usr/share/doc/carrel/LICENSES.txt) lists them, and says where to get the source code of every part.
