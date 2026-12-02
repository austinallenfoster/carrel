#!/bin/bash
# Prints the R2 endpoint (https://<account id>.r2.cloudflarestorage.com) from R2_ACCOUNT_ID,
# which may be the bare account ID (32 hex characters, Cloudflare dashboard → R2 → Account
# details) or that whole endpoint address, with or without stray spaces or line breaks.
set -euo pipefail
a=$(printf '%s' "${R2_ACCOUNT_ID:-}" | tr -d '[:space:]')
a=${a#https://}; a=${a#http://}; a=${a%%/*}; a=${a%%.*}
a=$(printf '%s' "$a" | tr 'A-F' 'a-f')
if [[ ! $a =~ ^[0-9a-f]{32}$ ]]; then
  echo "::error::The R2_ACCOUNT_ID secret isn't an R2 account ID (expected 32 letters and digits, 0-9 and a-f, from Cloudflare → R2 → Account details; it has ${#a} characters after cleanup)." >&2
  exit 1
fi
echo "https://$a.r2.cloudflarestorage.com"
