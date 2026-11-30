#!/bin/bash
# Installs packages on the CI runner, retrying when Ubuntu's mirrors hiccup.
set -u
for attempt in 1 2 3 4; do
  if sudo apt-get update -qq -o Acquire::Retries=3 \
     && sudo apt-get install -y -qq -o Acquire::Retries=3 "$@" >/dev/null; then
    exit 0
  fi
  echo "apt attempt $attempt failed; retrying in 20 seconds" >&2
  sleep 20
done
exit 1
