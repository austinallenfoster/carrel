# shellcheck shell=bash
# Haint Blue writing apps: shared helpers for the shell scripts (sourced, not run).
# Each app is described by /usr/lib/carrel/apps/<name>.conf; the keyholder's APPS setting in
# /etc/carrel/carrel.conf says which ones this Haint Blue has, in switcher order.
CARREL_APPS_DIR=${CARREL_APPS_DIR:-${CARREL_LIB_DIR:-/usr/lib/carrel}/apps}
CARREL_CONF=${CARREL_CONF:-/etc/carrel/carrel.conf}

# The apps this Haint Blue has, one per line (unknown names skipped; Docs if none are left).
carrel_apps() {
  local apps="" name seen=" " out=""
  # shellcheck source=/dev/null
  apps=$( (. "$CARREL_CONF" 2>/dev/null; printf '%s' "${APPS-docs word writer}") )
  for name in $apps; do
    [[ $name =~ ^[a-z][a-z0-9-]*$ && -f $CARREL_APPS_DIR/$name.conf && $seen != *" $name "* ]] || continue
    seen+="$name " out+="$name"$'\n'
  done
  [[ -n $out ]] || out="docs"$'\n'
  printf '%s' "$out"
}

# One setting of one app: carrel_app_get word URL
carrel_app_get() {
  (
    # shellcheck source=/dev/null
    . "$CARREL_APPS_DIR/$1.conf" 2>/dev/null || exit 0
    if [[ $1 == docs && $2 == URL ]]; then
      # shellcheck source=/dev/null
      DOCS_URL=$(. "$CARREL_CONF" 2>/dev/null; printf '%s' "${DOCS_URL:-}")
      # shellcheck disable=SC2034   # read below as ${!2}
      [[ -n $DOCS_URL ]] && URL=$DOCS_URL
    fi
    printf '%s' "${!2:-}"
  )
}

# The window id sway sees for an app's window: Chromium names app windows "chrome-<host>…";
# a local app says its own (WINDOW).
carrel_app_window() {
  local url host window
  window=$(carrel_app_get "$1" WINDOW)
  [[ -n $window ]] && { printf '%s' "$window"; return; }
  url=$(carrel_app_get "$1" URL); host=${url#*://}; host=${host%%/*}
  printf '^chrome-%s' "${host//./\\.}"
}
