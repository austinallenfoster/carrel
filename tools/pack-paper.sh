#!/bin/bash
# Signs the look add-on (assets/paper-ext) into package/usr/lib/carrel/paper.crx and updates
# paper-update.xml to its version. The signing key stays out of this repo: the add-on's
# id (ehcgponipmpiacffpejjhfacobbbnkoi) comes from it, so keep it safe and private.
#   tools/pack-paper.sh /path/to/paper-ext.pem [chrome binary]
set -euo pipefail
cd "$(dirname "$0")/.."
KEY=${1:?usage: tools/pack-paper.sh /path/to/paper-ext.pem [chrome]}
CHROME=${2:-$(command -v chromium || command -v google-chrome)}
PORT=8099   # the panel's port, fixed in the browser policy
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp -r assets/paper-ext "$work/paper-ext"
for f in "$work"/paper-ext/*.js "$work"/paper-ext/*.json; do
  sed -i "s/@@PORT@@/$PORT/g" "$f"
done
# The "key" field is only for loading the source unpacked; the signed file carries the key itself.
python3 -I - "$work/paper-ext/manifest.json" <<'PY'
import json, sys
p = sys.argv[1]; m = json.load(open(p)); m.pop("key", None); json.dump(m, open(p, "w"), indent=2)
PY
"$CHROME" --no-sandbox --headless=new --pack-extension="$work/paper-ext" --pack-extension-key="$KEY" >/dev/null 2>&1
install -m 0644 "$work/paper-ext.crx" package/usr/lib/carrel/paper.crx
version=$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))["version"])' assets/paper-ext/manifest.json)
cat > package/usr/lib/carrel/paper-update.xml <<XML
<?xml version='1.0' encoding='UTF-8'?>
<gupdate xmlns='http://www.google.com/update2/response' protocol='2.0'>
  <app appid='ehcgponipmpiacffpejjhfacobbbnkoi'><updatecheck codebase='http://127.0.0.1:$PORT/paper.crx' version='$version' /></app>
</gupdate>
XML
echo "paper.crx $version signed"
