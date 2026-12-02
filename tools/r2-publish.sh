#!/bin/bash
# Puts a build's one-click installer files in Haint Blue's private R2 bucket (CI's release job):
#
#   releases/v<v>/Install-Haint-Blue-<v>.dmg
#   releases/v<v>/carrel-os-<v>.iso
#   releases/v<v>/carrel-mac-payload-<v>.tar.gz    (macapp.yml rebuilds the app from it)
#   releases/v<v>/SHA256SUMS                        all of the above, plus the package and setup script
#   latest/Install-Haint-Blue.dmg, latest/carrel-os.iso    final releases only, never test builds
#
#   tools/r2-publish.sh <version> <final: 1 or 0> <folder with the files>
#
# Needs R2_ACCOUNT_ID, AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY (an R2 token with Object Read
# & Write; GitHub secrets R2_ACCOUNT_ID, R2_ACCESS_KEY_ID, R2_SECRET_ACCESS_KEY), and the AWS
# command line tool. Without them it warns and uploads nothing. Says uploaded=yes|no in
# $GITHUB_OUTPUT.
set -euo pipefail
V=${1:?version}; FINAL=${2:?final}; DIR=${3:?folder}
BUCKET=${R2_BUCKET:-haintblue-downloads}
out() { [[ -n ${GITHUB_OUTPUT:-} ]] && echo "uploaded=$1" >> "$GITHUB_OUTPUT"; return 0; }

if [[ -z ${R2_ACCOUNT_ID:-} || -z ${AWS_ACCESS_KEY_ID:-} || -z ${AWS_SECRET_ACCESS_KEY:-} ]]; then
  echo "::warning::R2 isn't set up (secrets R2_ACCOUNT_ID, R2_ACCESS_KEY_ID, R2_SECRET_ACCESS_KEY): the installer files of $V were NOT stored anywhere but this run's artifacts (kept 1 day)."
  out no; exit 0
fi
export AWS_DEFAULT_REGION=auto
# R2 doesn't take every checksum header newer AWS tools send by default.
export AWS_REQUEST_CHECKSUM_CALCULATION=when_required AWS_RESPONSE_CHECKSUM_VALIDATION=when_required
EP=(--endpoint-url "https://${R2_ACCOUNT_ID}.r2.cloudflarestorage.com")

files=("Install-Haint-Blue-$V.dmg" "carrel-os-$V.iso" "carrel-mac-payload-$V.tar.gz")
for f in "${files[@]}"; do [[ -f $DIR/$f ]] || { echo "missing $DIR/$f" >&2; exit 1; }; done
[[ -f $DIR/carrel-setup.sh ]] || cp carrel-setup.sh "$DIR/"
( cd "$DIR" && sha256sum "${files[@]}" "carrel_${V}_all.deb" carrel-setup.sh ) > "$DIR/SHA256SUMS-installers"
cat "$DIR/SHA256SUMS-installers"

put() {   # file key
  aws s3 cp "$1" "s3://$BUCKET/$2" "${EP[@]}" --no-progress --only-show-errors
  local want got
  want=$(stat -c %s "$1" 2>/dev/null || stat -f %z "$1")
  got=$(aws s3api head-object --bucket "$BUCKET" --key "$2" "${EP[@]}" --query ContentLength --output text)
  [[ $got == "$want" ]] || { echo "R2 has $got bytes of $2, expected $want" >&2; exit 1; }
  echo "R2: $2 ($got bytes)"
}
for f in "${files[@]}"; do put "$DIR/$f" "releases/v$V/$f"; done
put "$DIR/SHA256SUMS-installers" "releases/v$V/SHA256SUMS"
if [[ $FINAL == 1 ]]; then
  put "$DIR/Install-Haint-Blue-$V.dmg" "latest/Install-Haint-Blue.dmg"
  put "$DIR/carrel-os-$V.iso" "latest/carrel-os.iso"
fi
out yes
