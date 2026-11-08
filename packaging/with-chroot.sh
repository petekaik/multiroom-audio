#!/bin/bash
# Run a command inside the Raspbian rootfs with QEMU user emulation pinned to
# ARMv6, so any non-ARMv6 instruction faults. Mounts /proc, /sys and /dev and
# unmounts them afterwards. Must run as root.
#
# usage: packaging/with-chroot.sh <rootfs> <command> [args...]
set -euo pipefail

rootfs=${1:?usage: $0 <rootfs> <command> [args...]}
shift
rootfs=$(cd "$rootfs" && pwd)

mounted=()
mount_one() {
  local target=$1
  shift
  mountpoint -q "$target" && return 0
  mount "$@"
  mounted+=("$target")
}
cleanup() {
  local i
  for ((i = ${#mounted[@]} - 1; i >= 0; i--)); do
    umount "${mounted[i]}" || true
  done
}
trap cleanup EXIT

mount_one "$rootfs/proc" -t proc proc "$rootfs/proc"
mount_one "$rootfs/sys" -t sysfs sysfs "$rootfs/sys"
mount_one "$rootfs/dev" --bind /dev "$rootfs/dev"
if [ -d "$rootfs/dev/pts" ]; then
  mount_one "$rootfs/dev/pts" --bind /dev/pts "$rootfs/dev/pts"
fi

export QEMU_CPU=arm1176
export HOME=/root
chroot "$rootfs" "$@"
