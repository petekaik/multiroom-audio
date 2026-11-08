#!/bin/bash
# Build nqptp and shairport-sync from source INSIDE the Raspbian trixie armhf
# chroot (as root, under QEMU_CPU=arm1176), package them as .deb files and
# smoke-test the result.
#
# Pins and configure flags are read from scripts/setup.sh build(); they are not
# duplicated here. Configure flags are exactly the ones used on the device.
#
# usage: packaging/build-audio.sh <out-dir> [ci-run-number]
#
# The run number becomes the Debian revision (<upstream>-<run>). It is passed
# explicitly because sudo/chroot does not reliably preserve the environment;
# omitting it (local build) gives <upstream>-0local.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
out=${1:?usage: $0 <out-dir> [ci-run-number]}
if [ -n "${2:-}" ]; then export GITHUB_RUN_NUMBER=$2; fi
work=/build/work
rm -rf "$work"
mkdir -p "$work" "$out"

pins() { bash "$root/packaging/pins.sh" "$@"; }
nqptp_ref=$(pins nqptp-ref)
shairport_ref=$(pins shairport-ref)
nqptp_ver=$(pins deb-version nqptp)
shairport_ver=$(pins deb-version shairport-sync)
nqptp_flags=$(pins configure-flags nqptp)
shairport_flags=$(pins configure-flags shairport-sync)

echo "nqptp $nqptp_ref ($nqptp_ver): ./configure $nqptp_flags"
echo "shairport-sync $shairport_ref ($shairport_ver): ./configure $shairport_flags"

clone() {
  local name=$1 ref=$2
  echo "== clone $name $ref"
  git clone --depth 1 --branch "$ref" "https://github.com/mikebrady/$name" "$work/$name"
}

# shellcheck disable=SC2086  # configure flags must word-split
build() {
  local name=$1 ref=$2 flags=$3
  local src=$work/$name stage=$work/stage/$name
  clone "$name" "$ref"
  mkdir -p "$stage"
  (
    cd "$src"
    autoreconf -fi
    ./configure $flags
    make -j"$(nproc)"
    make install DESTDIR="$stage"
  )
}

build nqptp "$nqptp_ref" "$nqptp_flags"
build shairport-sync "$shairport_ref" "$shairport_flags"

# Runtime library packages, resolved against the rootfs's dpkg database.
stage=$work/stage
deps_nqptp=$(bash "$root/packaging/runtime-deps.sh" "$stage/nqptp/usr/local/bin/nqptp")
deps_shairport=$(bash "$root/packaging/runtime-deps.sh" \
  "$stage/shairport-sync/usr/local/bin/shairport-sync")
echo "== deps nqptp: $deps_nqptp"
echo "== deps shairport-sync: $deps_shairport"

bash "$root/packaging/make-deb.sh" nqptp "$nqptp_ver" \
  "$stage/nqptp" "$deps_nqptp" "$out"
bash "$root/packaging/make-deb.sh" shairport-sync "$shairport_ver" \
  "$stage/shairport-sync" "$deps_shairport" "$out"

echo "== smoke test"
dpkg -i "$out"/multiroom-nqptp_*.deb "$out"/multiroom-shairport-sync_*.deb

shairport_version=$(shairport-sync -V 2>&1)
echo "shairport-sync -V: $shairport_version"
printf '%s\n' "$shairport_version" | grep -q 'AirPlay2' ||
  { echo "smoke: shairport-sync is not AirPlay 2" >&2; exit 1; }

if timeout 5 nqptp --version >/tmp/nqptp-version 2>&1; then
  cat /tmp/nqptp-version
else
  echo "smoke: nqptp --version not available, skipped"
fi

for bin in shairport-sync nqptp; do
  readelf -A "/usr/local/bin/$bin" | grep -q 'Tag_CPU_arch: v6' ||
    { echo "smoke: $bin is not ARMv6" >&2; exit 1; }
done
for unit in nqptp shairport-sync; do
  find /etc/systemd/system /lib/systemd/system /usr/lib/systemd/system \
    /usr/local/lib/systemd/system -name "$unit.service" -print -quit |
    grep -q . || { echo "smoke: no systemd unit for $unit" >&2; exit 1; }
done

echo "smoke: OK"
