# Installer image manifests
What each published Haint Blue installer image (carrel-os-<version>.iso) contained:
every package list on it (lists/), its notices and Debian installer version (image/),
its SHA-256 (image.sha256), and the release's files and download counts (assets.txt).
With these, tools/build-sources.sh can put together the image's complete source code
again (from deb.debian.org and snapshot.debian.org) for anyone who asks, as the GPL
requires for three years after a copy was handed out.
