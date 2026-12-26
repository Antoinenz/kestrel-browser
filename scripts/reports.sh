#!/bin/sh
# Gets the reports about problems that have come since the last time, and opens them into a folder with one folder each.
#   HOST=root@server KEY=file-with-the-private-key ./scripts/reports.sh [folder]
set -eu
cd "$(dirname "$0")/.."
: "${HOST:?where the sync server runs, as root}" "${KEY:?the file with the private key}"
folder=${1:-"$HOME/Reports"}
mkdir -p "$folder"
last=$(ls "$folder" | sed -n 's/^0*\([0-9][0-9]*\) .*/\1/p' | sort -n | tail -1)
ssh "$HOST" "set -a; . /etc/browser-sync.env; SYNC_DB=/var/lib/browser-sync/sync.db
  runuser -u browser-sync -- sync-server feedback export ${last:-0}" |
  FEEDBACK_KEY=$(cat "$KEY") cargo run --quiet -p sync-server -- feedback open "$folder"
