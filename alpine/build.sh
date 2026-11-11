#!/bin/sh
# Build a RAM-booted Alpine armhf SD image for the multiroom endpoint.
#
# Diskless Alpine: the card holds one FAT32 partition with the firmware, kernel,
# initramfs, modloop and the persistent apkovl. The initramfs runs from RAM and
# the card is not written at runtime, so "rollback" is swapping the card back.
#
# No loop mounts and no root: the FAT image is assembled with dosfstools and
# mtools inside a container, so this behaves the same on macOS and Linux.
#
# Inputs (built by the endpoint packaging step):
#   alpine/out/multiroom.apkovl.tar.gz    persistent /etc overlay
#   alpine/out/multiroom-packages.tar.gz  APKs + first-boot install script
# Output:
#   alpine/out/alpine-multiroom.img.xz
set -eu

DIR=$(cd "$(dirname "$0")" && pwd)
OUT=$DIR/out
BUILD=$DIR/build
CACHE=$BUILD/cache

# Pinned upstream. Bump the version and its checksum together. The published
# checksum is next to the tarball:
#   https://dl-cdn.alpinelinux.org/alpine/v3.22/releases/armhf/<tarball>.sha256
ALPINE_VERSION=${ALPINE_VERSION:-3.22.1}
ALPINE_FLAVOUR=${ALPINE_FLAVOUR:-armhf}
ALPINE_TGZ=alpine-rpi-$ALPINE_VERSION-$ALPINE_FLAVOUR.tar.gz
ALPINE_URL=${ALPINE_URL:-https://dl-cdn.alpinelinux.org/alpine/v${ALPINE_VERSION%.*}/releases/$ALPINE_FLAVOUR/$ALPINE_TGZ}
# TODO: fill in the published checksum before the first real release. While it
# is the placeholder the build stops after downloading and prints the hash.
ALPINE_SHA256=${ALPINE_SHA256:-0000000000000000000000000000000000000000000000000000000000000000}

# 256 MiB fits firmware + kernel + initramfs + modloop with room to spare.
PART_MB=${PART_MB:-256}
DOCKER_IMAGE=${DOCKER_IMAGE:-alpine:3.22}

APKOVL=multiroom.apkovl.tar.gz
PACKAGES_TGZ=${PACKAGES_TGZ:-$OUT/multiroom-packages.tar.gz}
IMAGE=$OUT/alpine-multiroom.img.xz

die() { echo "build: $*" >&2; exit 1; }

command -v docker >/dev/null 2>&1 || die "docker is required (no loop mounts)"
command -v curl >/dev/null 2>&1 || die "curl is required"

sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | cut -d' ' -f1
  else
    shasum -a 256 "$1" | cut -d' ' -f1
  fi
}

mkdir -p "$OUT" "$CACHE"
[ -f "$OUT/$APKOVL" ] || die "missing $OUT/$APKOVL (build the endpoint apkovl first)"
[ -f "$PACKAGES_TGZ" ] || die "missing $PACKAGES_TGZ"
# The container only sees out/; accept the packages tarball from elsewhere.
PACKAGES=$(basename "$PACKAGES_TGZ")
if [ "$PACKAGES_TGZ" != "$OUT/$PACKAGES" ]; then
  cp "$PACKAGES_TGZ" "$OUT/$PACKAGES"
fi

if [ ! -f "$CACHE/$ALPINE_TGZ" ]; then
  echo "==> downloading $ALPINE_TGZ"
  curl -fL --retry 3 --connect-timeout 20 \
    -o "$CACHE/$ALPINE_TGZ.part" "$ALPINE_URL"
  mv "$CACHE/$ALPINE_TGZ.part" "$CACHE/$ALPINE_TGZ"
fi

got=$(sha256 "$CACHE/$ALPINE_TGZ")
if [ "$got" != "$ALPINE_SHA256" ]; then
  die "sha256 mismatch for $ALPINE_TGZ
  got:  $got
  want: $ALPINE_SHA256
Fill in ALPINE_SHA256 at the top of this script, or pass it in the environment:
  curl -fsSL $ALPINE_URL.sha256"
fi

echo "==> assembling the image (container: $DOCKER_IMAGE)"
docker run --rm -i \
  -e TGZ="$ALPINE_TGZ" \
  -e PART_MB="$PART_MB" \
  -e APKOVL="$APKOVL" \
  -e PACKAGES="$PACKAGES" \
  -v "$CACHE:/cache:ro" \
  -v "$OUT:/out" \
  "$DOCKER_IMAGE" sh -s <<'CONTAINER'
set -eu
apk add --no-cache mtools dosfstools util-linux xz >/dev/null

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

echo "==> unpacking $TGZ"
mkdir "$work/unpack"
tar -xzf "/cache/$TGZ" -C "$work/unpack"
# The tarball puts the boot files at its root or under boot/.
boot=$(dirname "$(find "$work/unpack" -maxdepth 2 -name cmdline.txt | head -n1)")
[ -n "$boot" ] && [ -f "$boot/cmdline.txt" ] ||
  { echo "no cmdline.txt in $TGZ" >&2; exit 1; }
cp -a "$boot" "$work/boot"

echo "==> headless config"
# Append: the tarball's config.txt also carries the kernel and initramfs lines.
cat >> "$work/boot/config.txt" <<'EOF'

# multiroom endpoint: headless; on-board audio and Bluetooth stay off.
dtparam=audio=off
dtoverlay=disable-bt
disable_splash=1
hdmi_ignore_hotplug=1
gpu_mem=16
EOF
# cmdline.txt must stay one line; add the overlay that lives on this card.
printf '%s apkovl=%s\n' "$(tr -d '\n' < "$work/boot/cmdline.txt")" "$APKOVL" \
  > "$work/boot/cmdline.txt.new"
mv "$work/boot/cmdline.txt.new" "$work/boot/cmdline.txt"

cp "/out/$APKOVL" "/out/$PACKAGES" "$work/boot/"

echo "==> building a $PART_MB MiB FAT32 partition"
part=$work/part.img
dd if=/dev/zero of="$part" bs=1M count="$PART_MB" status=none
mkfs.vfat -F 32 -n BOOT "$part" >/dev/null
mcopy -i "$part" -s -p -m "$work/boot"/* ::/

for f in config.txt cmdline.txt "$APKOVL" "$PACKAGES"; do
  mdir -b -i "$part" "::/$f" >/dev/null 2>&1 ||
    { echo "missing $f in the FAT image" >&2; exit 1; }
done

echo "==> writing the MBR image"
img=/out/alpine-multiroom.img
rm -f "$img" "$img.xz"
truncate -s "$((PART_MB + 1))M" "$img"
# Partition starts at 1 MiB (sector 2048); type c = FAT32 LBA.
printf 'label: dos\nstart=2048, size=%s, type=c, bootable\n' \
  "$((PART_MB * 2048))" | sfdisk -q "$img"
dd if="$part" of="$img" bs=1M seek=1 conv=notrunc status=none

echo "==> compressing"
xz -6 -T0 "$img"
CONTAINER

[ -f "$IMAGE" ] || die "container did not produce $IMAGE"
echo "==> $IMAGE"
