#!/bin/bash
# Source this: tidies the three R2 secrets and sets R2_ENDPOINT. Each secret may be saved
# bare or as NAME=value, with quotes, spaces or line breaks around it; R2_ACCOUNT_ID may also be
# the whole endpoint address. (Nothing secret is printed.)
#   R2_ACCOUNT_ID          32 characters (Cloudflare → R2 → Account details)
#   R2_ACCESS_KEY_ID       → AWS_ACCESS_KEY_ID      (R2 API token: Access Key ID)
#   R2_SECRET_ACCESS_KEY   → AWS_SECRET_ACCESS_KEY  (R2 API token: Secret Access Key)
r2_tidy() {   # value → value without spaces, quotes or a NAME= in front
  local v
  v=$(printf '%s' "$1" | tr -d "[:space:]\"'")
  [[ $v =~ ^[A-Za-z_][A-Za-z0-9_]*=(.*)$ ]] && { echo "(a NAME= in front of a secret's value was left out)" >&2; v=${BASH_REMATCH[1]}; }
  printf '%s' "$v"
}
_a=$(r2_tidy "${R2_ACCOUNT_ID:-}")
_a=${_a#https://}; _a=${_a#http://}; _a=${_a%%/*}; _a=${_a%%.*}
_a=$(printf '%s' "$_a" | tr 'A-F' 'a-f')
if [[ ! $_a =~ ^[0-9a-f]{32}$ ]]; then
  echo "::error::The R2_ACCOUNT_ID secret isn't an R2 account ID (expected 32 characters, 0-9 and a-f, from Cloudflare → R2 → Account details; it has ${#_a} after tidying)." >&2
  return 1 2>/dev/null || exit 1
fi
export R2_ENDPOINT="https://$_a.r2.cloudflarestorage.com"
AWS_ACCESS_KEY_ID=$(r2_tidy "${AWS_ACCESS_KEY_ID:-}"); AWS_SECRET_ACCESS_KEY=$(r2_tidy "${AWS_SECRET_ACCESS_KEY:-}")
export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY
[[ ${#AWS_ACCESS_KEY_ID} == 32 ]] || echo "::warning::R2_ACCESS_KEY_ID has ${#AWS_ACCESS_KEY_ID} characters; an R2 Access Key ID has 32." >&2
[[ ${#AWS_SECRET_ACCESS_KEY} == 64 ]] || echo "::warning::R2_SECRET_ACCESS_KEY has ${#AWS_SECRET_ACCESS_KEY} characters; an R2 Secret Access Key has 64." >&2
export AWS_DEFAULT_REGION=auto AWS_REQUEST_CHECKSUM_CALCULATION=when_required AWS_RESPONSE_CHECKSUM_VALIDATION=when_required
unset _a
