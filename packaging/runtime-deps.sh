#!/bin/bash
# Print the comma-separated runtime library packages for the given binaries:
# only the libraries each binary links DIRECTLY (ELF NEEDED), mapped to their
# owning package with dpkg -S. Transitive libraries are apt's job; listing them
# (as plain ldd does) turns shairport-sync into a ~100-package dependency.
# Run inside the target rootfs/chroot so dpkg and the libraries are the ARMv6 ones.
#
# usage: packaging/runtime-deps.sh <binary> [binary...]
set -euo pipefail

[ $# -gt 0 ] || { echo "usage: $0 <binary> [binary...]" >&2; exit 2; }

for bin in "$@"; do
  needed=$(readelf -d "$bin" | awk '/\(NEEDED\)/ { gsub(/[][]/, "", $NF); print $NF }')
  ldd "$bin" | awk '/=> \// { print $1, $3 }' | while read -r name path; do
    if printf '%s\n' "$needed" | grep -qx "$name"; then echo "$path"; fi
  done
done | sort -u |
  while read -r lib; do
    # merged-/usr: dpkg only knows the real /usr/lib path, not the /lib symlink
    real=$(readlink -f "$lib")
    { dpkg -S "$real" 2>/dev/null || true; } | sed 's/:.*//' | head -n1
  done |
  sort -u | paste -sd, - | sed 's/,/, /g'
