#!/bin/sh
# Builds the sync server on a Linux machine and puts it on the one that runs it. The first time it also makes the user,
# the settings with a new secret, and the service.
#   BUILDER=build-machine HOST=root@server ./push.sh
set -eu
root=$(cd "$(dirname "$0")/../../.." && pwd)
: "${BUILDER:?the machine to build on}" "${HOST:?where it runs, as root}"
at=/tmp/browser-sync-build-$$
out=$(mktemp -d)
trap 'ssh "$BUILDER" "rm -rf $at" || true; rm -rf "$out"' EXIT

ssh "$BUILDER" "mkdir -p $at"
rsync -a --exclude target --exclude apps --exclude .git "$root/Cargo.toml" "$root/Cargo.lock" "$root/crates" "$BUILDER:$at/"
ssh "$BUILDER" "cd $at && PATH=\$HOME/.cargo/bin:\$PATH nice cargo build --quiet --release --locked -p sync-server"
scp -q "$BUILDER:$at/target/release/sync-server" "$out/"

scp -q "$out/sync-server" "$HOST:/usr/local/bin/sync-server.new"
scp -q "$root/crates/sync-server/deploy/browser-sync.service" "$HOST:/etc/systemd/system/"
ssh "$HOST" "set -e
  mv /usr/local/bin/sync-server.new /usr/local/bin/sync-server
  id browser-sync >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin browser-sync
  if [ ! -e /etc/browser-sync.env ]; then
    umask 077
    { echo \"SYNC_SECRET=\$(sync-server secret)\"; echo SYNC_LISTEN=0.0.0.0:43129; echo SYNC_ADDRESS_HEADER=cf-connecting-ip; echo SYNC_SIGNUP=closed; } > /etc/browser-sync.env
  fi
  systemctl daemon-reload
  systemctl enable --quiet browser-sync
  systemctl restart browser-sync
  sleep 1
  systemctl is-active browser-sync
  curl -fsS http://127.0.0.1:43129/health; echo"
