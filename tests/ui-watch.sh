#!/bin/bash
# The install screen's progress watcher (iso/carrel-ui/watch.sh), replayed against a real
# install's logs (tests/fixtures/installer-syslog.txt, carrel-install.log): the steps come
# in order, the bar only moves forward and ends at 100. No Plymouth: a stand-in records
# what the screen was told.
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d); trap 'kill $(jobs -p) 2>/dev/null || true; rm -rf "$T"' EXIT
mkdir -p "$T/ui/bin" "$T/target"
cat > "$T/ui/bin/plymouth" <<'X'
#!/bin/sh
[ "$1" = update ] && echo "${2#--status=}" >> "$UI/told"
exit 0
X
chmod +x "$T/ui/bin/plymouth"; : > "$T/ui/on"
export UI=$T/ui UI_SRC=$PWD/iso/carrel-ui UI_SYSLOG=$T/syslog UI_ILOG=$T/install.log UI_TICK=0.05
: > "$T/syslog"
sh iso/carrel-ui/watch.sh &
w=$!
# Feed the logs in, a few lines at a time; Carrel's own log starts with its install step.
started=0
while IFS= read -r line; do
  printf '%s\n' "$line" >> "$T/syslog"
  if [[ $started = 0 && $line == *"carrel: installing Carrel into the new system"* ]]; then
    started=1
    while IFS= read -r l2; do
      printf "%s\n" "$l2" >> "$T/install.log"
      [[ $l2 == "Setting up broadcom-sta-dkms"* ]] && sleep 1   # the driver build takes minutes
      ((RANDOM % 40)) || sleep 0.05
    done < tests/fixtures/carrel-install.log
  fi
  ((RANDOM % 25)) || sleep 0.05
done < tests/fixtures/installer-syslog.txt
for _ in $(seq 100); do kill -0 $w 2>/dev/null || break; sleep 0.1; done
kill -0 $w 2>/dev/null && { echo "FAIL: watcher still running after the install ended"; exit 1; }
steps=$(grep '^s:' "$UI/told" | uniq | cut -c3- | paste -sd' ')
echo "steps: $steps"
[[ $steps == "start erase system boot apps"*"wifi"*"finish done" ]] || { echo "FAIL: steps out of order"; exit 1; }
prev=0; while read -r p; do p=${p#p:}; (( p >= prev )) || { echo "FAIL: bar went back ($prev -> $p)"; exit 1; }; prev=$p; done < <(grep '^p:' "$UI/told")
[[ $prev == 100 ]] || { echo "FAIL: bar ended at $prev"; exit 1; }
echo "progress: $(grep '^p:' "$UI/told" | uniq | cut -c3- | paste -sd' ' | cut -c1-200)"
echo "PASS"
