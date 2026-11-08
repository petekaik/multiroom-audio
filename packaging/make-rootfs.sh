#!/bin/bash
# Build a Raspberry Pi OS (Raspbian) trixie armhf rootfs on an x86_64 host.
# Must run as root (debootstrap + chroot). The tarball is cached by CI.
#
# usage: sudo packaging/make-rootfs.sh <out.tar.zst>
set -euo pipefail

out=${1:?usage: $0 <out.tar.zst>}
out=$(realpath -m "$out")
here=$(cd "$(dirname "$0")" && pwd)
suite=trixie
mirror=http://raspbian.raspberrypi.com/raspbian

work=$(mktemp -d)
root=$work/rootfs
trap 'rm -rf "$work"' EXIT

export QEMU_CPU=arm1176
export DEBIAN_FRONTEND=noninteractive

echo "== raspbian-archive-keyring"
keyring=
for base in \
  "$mirror/pool/main/r/raspbian-archive-keyring/" \
  "http://archive.raspberrypi.com/debian/pool/main/r/raspbian-archive-keyring/"; do
  # The pool has an autoindex; fall back to the long-standing filename if the
  # listing is unavailable.
  name=$(curl -fsSL "$base" 2>/dev/null |
    grep -oE 'raspbian-archive-keyring_[^"]+_all\.deb' | sort -u | tail -n1 || true)
  [ -n "$name" ] || name=raspbian-archive-keyring_20120528.2_all.deb
  if curl -fsSLo "$work/keyring.deb" "$base$name" 2>/dev/null; then
    dpkg-deb -x "$work/keyring.deb" "$work/keyring"
    keyring=$(find "$work/keyring" -name '*archive-keyring.gpg' -print -quit)
    [ -n "$keyring" ] && break
  fi
done

dbs=(--arch=armhf --foreign --variant=minbase)
if [ -n "$keyring" ]; then
  dbs+=(--keyring="$keyring")
else
  echo "::warning::raspbian-archive-keyring unavailable; building without GPG verification"
  dbs+=(--no-check-gpg)
fi

echo "== debootstrap $suite armhf"
debootstrap "${dbs[@]}" "$suite" "$root" "$mirror"

# qemu-user-static runs the armhf second stage.
install -m 755 /usr/bin/qemu-arm-static "$root/usr/bin/qemu-arm-static"
install -m 644 "$here/build-deps.txt" "$root/tmp/build-deps.txt"
cp /etc/resolv.conf "$root/etc/resolv.conf"
printf '#!/bin/sh\nexit 101\n' > "$root/usr/sbin/policy-rc.d"
chmod 755 "$root/usr/sbin/policy-rc.d"

cat > "$root/etc/apt/sources.list" <<EOF
deb $mirror $suite main contrib non-free rpi
EOF

# apt inside the chroot needs the same key as debootstrap. If the keyring could
# not be fetched, mark the source trusted so the rootfs still builds.
if [ -n "$keyring" ]; then
  install -D -m 644 "$keyring" "$root/etc/apt/trusted.gpg.d/raspbian-archive-keyring.gpg"
else
  sed -i '1s/^deb /deb [trusted=yes] /' "$root/etc/apt/sources.list"
fi

echo "== second stage"
bash "$here/with-chroot.sh" "$root" /debootstrap/debootstrap --second-stage

echo "== build dependencies"
bash "$here/with-chroot.sh" "$root" /bin/bash -c 'apt-get update &&
    apt-get install -y --no-install-recommends $(grep -v "^#" /tmp/build-deps.txt | xargs) &&
    apt-get clean && rm -rf /var/lib/apt/lists/*'

echo "== packing $out"
tar -I zstd --numeric-owner -cf "$out.tmp" -C "$work" rootfs
mv "$out.tmp" "$out"
echo "rootfs: $(du -h "$out" | cut -f1)"
