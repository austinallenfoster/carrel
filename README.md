# Installer image manifests
What each published Haint Blue installer image (carrel-os-<version>.iso) contained:
every package list on it (lists/), its notices and Debian installer version (image/),
its SHA-256 (image.sha256), and the release's files and download counts (assets.txt).
With these, tools/build-sources.sh can put together the image's complete source code
again (from deb.debian.org and snapshot.debian.org) for anyone who asks, as the GPL
requires for three years after a copy was handed out.

## The Mac app's boot files, up to 1.24

The Mac apps and payloads of 1.7 to 1.24 (carrel-mac-payload-<v>.tar.gz, inside
Install-Haint-Blue-<v>.dmg / Install-Carrel-<v>.dmg) contained a GRUB boot loader
(EFI/BOOT/BOOTX64.EFI, made with grub-mkstandalone) and the GRUB font (unicode.pf2) taken from
the build machine: GitHub's Ubuntu 24.04 runners, so Ubuntu's grub2 2.12 package of that day,
not Debian's. Its source code is Ubuntu's grub2 source package, every version of which Launchpad
keeps: https://launchpad.net/ubuntu/+source/grub2 (noble and noble-updates). From 1.25 these
files are built from Debian's own grub2, at the image's Debian version, and covered by the
image's source bundle. The kernel and installer in the payloads (install/vmlinuz,
install/initrd.gz) are Debian's hd-media installer, listed under
lists/dists/trixie/main/debian-installer.
