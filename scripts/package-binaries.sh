#!/bin/bash
# Run ON a provisioned Pi. Wrap the already-installed binaries, systemd units
# and config files into the same three .debs CI produces, so the on-device
# baseline can be compared with a CI build.
#
# usage: scripts/package-binaries.sh <dest-dir>
#
# The baseline reflects this device: rendered units (with DEVICE_NAME) and
# /etc/shairport-sync.conf are included, which the CI debs deliberately do not
# ship. See docs/ci.md.
set -euo pipefail

case ${1:-} in
  -h | --help) echo "usage: $0 <dest-dir>"; exit 0 ;;
esac
dest=${1:?usage: $0 <dest-dir>}
here=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$dest"

bins=(librespot shairport-sync nqptp)
for bin in "${bins[@]}"; do
  [ -x "/usr/local/bin/$bin" ] ||
    { echo "package-binaries: /usr/local/bin/$bin missing; run setup.sh build first" >&2; exit 1; }
done

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT

pin() { bash "$here/packaging/pins.sh" "$1"; }

# Prefer the version actually installed on this device.
librespot_ver=$(/usr/local/bin/librespot --version 2>/dev/null | awk 'NR==1{print $2}')
[ -n "$librespot_ver" ] || librespot_ver=$(pin librespot-version)

shairport_ver=$(/usr/local/bin/shairport-sync -V 2>&1 |
  grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n1 || true)
[ -n "$shairport_ver" ] || shairport_ver=$(pin shairport-ref)

nqptp_ver=$(timeout 5 /usr/local/bin/nqptp --version 2>/dev/null | awk 'NR==1{print $NF}') || true
case $nqptp_ver in
  [0-9]*) ;;
  *) nqptp_ver=$(pin nqptp-ref) ;;
esac

# Versioned binaries, plus the unit installed by `make install` (or the
# rendered one under /etc/systemd/system). Copy units to the same path.
stage_bin() {
  local pkg=$1
  install -Dm755 "/usr/local/bin/$pkg" "$stage/$pkg/usr/local/bin/$pkg"
  local u rel
  for rel in "/lib/systemd/system/$pkg.service" \
    "/usr/lib/systemd/system/$pkg.service" \
    "/etc/systemd/system/$pkg.service"; do
    if [ -f "$rel" ]; then
      u=$stage/$pkg$rel
      install -Dm644 "$rel" "$u"
      break
    fi
  done
}

stage_bin librespot
stage_bin shairport-sync
stage_bin nqptp

# Per-device rendered config, baseline only.
if [ -f /etc/shairport-sync.conf ]; then
  install -Dm644 /etc/shairport-sync.conf \
    "$stage/shairport-sync/etc/shairport-sync.conf"
fi

for pkg in librespot shairport-sync nqptp; do
  case $pkg in
    librespot) ver=$librespot_ver ;;
    shairport-sync) ver=$shairport_ver ;;
    nqptp) ver=$nqptp_ver ;;
  esac
  # Local baseline debs are never published by CI, so they get a suffix that
  # sorts below every CI version (apt wants <upstream>-<run number>).
  ver="${ver#v}-0local"
  deps=$(bash "$here/packaging/runtime-deps.sh" "/usr/local/bin/$pkg")
  echo "packaging multiroom-$pkg $ver"
  bash "$here/packaging/make-deb.sh" "$pkg" "$ver" "$stage/$pkg" "$deps" "$dest"
done

echo "debs in $dest:"
ls -l "$dest"/*.deb
