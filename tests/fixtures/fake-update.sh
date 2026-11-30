#!/usr/bin/env bash
# carrel-setup.sh stand-in for the VM test of the panel's Updates tab: looks like a newer
# Carrel to `carrel update`, and "installs" by printing steps. Changes nothing.
# shellcheck disable=SC2034
CARREL_VERSION="9.9"   # read by `carrel update`
case "${1:-}" in
  install)
    echo "==> 1/4  Fake update for the Carrel VM test"
    sleep 3
    echo "==> 4/4  Finishing"
    echo "Done."
    ;;
  *) echo "usage: fake-update.sh install" ;;
esac
