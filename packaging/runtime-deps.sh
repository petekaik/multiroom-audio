#!/bin/bash
# Print the comma-separated runtime library packages for the given binaries,
# resolved with ldd + dpkg -S. Run inside the target rootfs/chroot so dpkg and
# the libraries are the ARMv6 ones.
#
# usage: packaging/runtime-deps.sh <binary> [binary...]
set -euo pipefail

[ $# -gt 0 ] || { echo "usage: $0 <binary> [binary...]" >&2; exit 2; }

for bin in "$@"; do ldd "$bin"; done |
  awk '/=> \// { print $3 }' | sort -u |
  while read -r lib; do
    # merged-/usr: dpkg only knows the real /usr/lib path, not the /lib symlink
    real=$(readlink -f "$lib")
    { dpkg -S "$real" 2>/dev/null || true; } | sed 's/:.*//' | head -n1
  done |
  sort -u | paste -sd, - | sed 's/,/, /g'
