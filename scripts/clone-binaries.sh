#!/bin/bash
# Copy the binaries built on one Pi to another identical Pi (same Raspberry Pi
# OS version and architecture), then configure the target with setup.sh base.
# The target needs no compiler and does not build librespot.
#
# usage: scripts/clone-binaries.sh <src-host> <dst-host>
#
# The source must run the same LIBRESPOT_VERSION as the target's
# config/endpoint.env; otherwise setup.sh base rebuilds librespot on the target.
set -euo pipefail

src=${1:?usage: $0 <src-host> <dst-host>}
dst=${2:?usage: $0 <src-host> <dst-host>}
here=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT

for f in librespot shairport-sync nqptp; do
  rsync -a --rsync-path='sudo rsync' "$src:/usr/local/bin/$f" "$tmp/"
done
# make install on the source also installs the units; copy them when present.
for u in nqptp.service shairport-sync.service; do
  rsync -a --rsync-path='sudo rsync' "$src:/etc/systemd/system/$u" "$tmp/" || true
done

rsync -a "$tmp/" "$dst:/tmp/multiroom-binaries/"
ssh -t "$dst" '
  set -e
  sudo install -m 755 /tmp/multiroom-binaries/librespot \
    /tmp/multiroom-binaries/shairport-sync /tmp/multiroom-binaries/nqptp /usr/local/bin/
  for u in /tmp/multiroom-binaries/*.service; do
    if [ -e "$u" ]; then sudo install -m 644 "$u" /etc/systemd/system/; fi
  done
  sudo systemctl daemon-reload
  rm -rf /tmp/multiroom-binaries
'

"$here/scripts/provision.sh" "$dst" base
