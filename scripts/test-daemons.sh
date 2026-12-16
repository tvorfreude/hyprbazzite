#!/usr/bin/env bash
# Regression tests for hyprbazzite-ctl's long-running pieces.
#
# They run against a fake Hyprland event socket with stub commands that FAIL,
# and check that the daemon keeps handling later events instead of dying
# (hyprbazzite-ctl runs under `set -e`; a daemon that dies silently leaves e.g.
# monitor hotplugs unhandled, with all workspaces piled onto one monitor).
#
# Usage: scripts/test-daemons.sh [path/to/hyprbazzite-ctl]
# Needs: bash, socat, jq, coreutils (timeout).
set -uo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
CTL_SRC=${1:-$REPO/system_files/usr/libexec/hyprbazzite-ctl}
T=$(mktemp -d /tmp/hbz-test.XXXXXX)
trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$T"' EXIT

fails=0
ok()   { echo "ok   - $1"; }
fail() { echo "FAIL - $1"; fails=$((fails + 1)); }

# The script sources its library from the installed /usr/lib path.
sed "s|/usr/lib/hyprbazzite|$REPO/system_files/usr/lib/hyprbazzite|g" "$CTL_SRC" > "$T/ctl"

mkdir -p "$T/bin" "$T/run/hypr/fake"
# Stubs that always fail (and log), like swaync/hyprctl mid-restart.
for c in swaync-client hyprctl; do
    printf '#!/bin/sh\necho "%s $*" >> "%s/calls.log"\nexit 1\n' "$c" "$T" > "$T/bin/$c"
done
chmod +x "$T"/bin/*
export HYPRLAND_INSTANCE_SIGNATURE=fake

# serve <event>...: fake Hyprland socket2 that sends each event, then idles.
serve() {
    local script="$T/serve.sh" ev
    { echo '#!/bin/sh'; echo 'sleep 0.5'
      for ev in "$@"; do echo "echo '$ev'; sleep 0.5"; done
      echo 'sleep 4'; } > "$script"
    chmod +x "$script"
    socat "UNIX-LISTEN:$T/run/hypr/fake/.socket2.sock,fork" "EXEC:$script" 2>/dev/null &
    SERVER=$!
    sleep 0.3
}
stop_serve() { kill "$SERVER" 2>/dev/null; wait "$SERVER" 2>/dev/null; rm -f "$T/run/hypr/fake/.socket2.sock"; }
run_ctl() { # run_ctl <seconds> <args...>
    local secs=$1; shift
    env -i HOME="$HOME" PATH="$T/bin:/usr/bin:/bin" XDG_RUNTIME_DIR="$T/run" \
        HYPRLAND_INSTANCE_SIGNATURE=fake timeout "$secs" bash "$T/ctl" "$@" 2>/dev/null
}

# 1. automation dnd must outlive failing swaync-client calls and still react
#    to the monitor event that follows (hyprctl is how the reflow shows up).
: > "$T/calls.log"
serve 'fullscreen>>1' 'fullscreen>>0' 'monitoradded>>HDMI-A-1'
run_ctl 6 automation dnd; rc=$?
stop_serve
[[ $rc -eq 124 ]] && ok "automation dnd survives failing handlers" \
                  || fail "automation dnd exited early (rc=$rc)"
grep -q '^hyprctl' "$T/calls.log" && ok "automation dnd reflows on monitoradded" \
                                  || fail "automation dnd ignored monitoradded after a failed handler"

# 2. waybar app-name must keep emitting when hyprctl fails.
: > "$T/calls.log"
serve 'activewindow>>kitty,term' 'activewindow>>kitty,term'
lines=$(run_ctl 5 waybar app-name | grep -c '^{')
stop_serve
[[ $lines -ge 2 ]] && ok "waybar app-name keeps emitting when hyprctl fails ($lines updates)" \
                   || fail "waybar app-name stopped after a hyprctl failure ($lines updates)"

echo
(( fails == 0 )) && echo "All daemon tests passed." || echo "$fails daemon test(s) FAILED."
exit $(( fails > 0 ))
