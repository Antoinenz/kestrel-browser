#!/bin/sh
# Runs the typing check once the Mac has been left alone for 90 seconds, because it needs the keyboard.
cd "$(dirname "$0")"
while :; do
  idle=$(ioreg -c IOHIDSystem | awk '/HIDIdleTime/{print int($NF/1e9); exit}')
  if [ "$idle" -ge 90 ]; then
    caffeinate -u -t 2
    sleep 5
    build/Spike2.app/Contents/MacOS/Spike2 --check-typing 2>/dev/null
    [ $? -eq 3 ] || exit 0
  fi
  sleep 10
done
