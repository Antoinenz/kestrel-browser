#!/bin/sh
# Runs the typing check once the Mac has been left alone for 90 seconds, because it needs the keyboard.
# At most three tries, ten minutes apart, so a window does not keep appearing.
cd "$(dirname "$0")"
out=$(mktemp)
tries=0
while [ $tries -lt 3 ]; do
  idle=$(ioreg -c IOHIDSystem | awk '/HIDIdleTime/{print int($NF/1e9); exit}')
  if [ "$idle" -ge 90 ] && ! ioreg -n Root -d1 | grep -q '"CGSSessionScreenIsLocked"=Yes'; then
    tries=$((tries + 1))
    : > "$out"
    # Opened through the system, or macOS does not let it come to the front.
    caffeinate -d open -W -n --stdout "$out" build/Spike2.app --args --check-typing
    cat "$out"
    grep -q '^stopped' "$out" || exit 0
    sleep 600
  fi
  sleep 10
done
