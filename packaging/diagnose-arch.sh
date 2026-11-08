#!/bin/bash
# Inspect which linked input makes readelf report a non-ARMv6 Tag_CPU_arch.
# The ELF attribute is the maximum over every linked object, so a single v7
# input is enough. Extracts every Rust rlib input plus the toolchain's startup
# files and libgcc.a and names the objects whose Tag_CPU_arch is not
# v6/v6K/v6KZ.
#
# Modes:
#   (default)      Diagnose only: print the list, always exit 0.
#   --allow-ring   Policy check: exit 0 iff every non-ARMv6 input is a ring C
#                  assembly object named (armv4|armv7)-*linux32.o inside a
#                  libring-*.rlib. ring picks NEON paths from the CPU
#                  capabilities at run time and falls back on ARMv6, so those
#                  objects do not make the binary unsafe on a Pi Zero W. Any
#                  other non-v6 input (crt*.o, libgcc.a, another rlib member,
#                  std) fails with the object list. The librespot CI job uses
#                  this mode; it requires the rootfs argument.
#
# usage: packaging/diagnose-arch.sh [--allow-ring] <binary> \
#            <target-release-dir> <rust-std-lib-dir> [rootfs]
set -uo pipefail

allow_ring=0
case ${1:-} in
  --allow-ring) allow_ring=1; shift ;;
esac

usage="usage: $0 [--allow-ring] <binary> <target-release-dir> <rust-std-lib-dir> [rootfs]"
bin=${1:?$usage}
target=${2:?$usage}
stddir=${3:-}
rootfs=${4:-}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

arch() { readelf -A "$1" 2>/dev/null | sed -n 's/^ *Tag_CPU_arch: *//p' | head -n1; }
v6() { case $1 in v6 | v6K | v6KZ) return 0 ;; *) return 1 ;; esac; }

# ring's per-algorithm C asm, selected at run time from the CPU capabilities.
# Unanchored: the names carry an algorithm prefix, e.g. bsaes-armv7-linux32.o.
ring_asm() { # <rlib> <object>
  local r o
  r=$(basename "$1" 2>/dev/null) || return 1
  o=$(basename "$2")
  [[ $r == libring-*.rlib && $o =~ (armv4|armv7)-.*linux32\.o$ ]]
}

bad=0
allowed=0
count=0

report() { # <label> <object> [rlib]
  local a
  a=$(arch "$2")
  [ -n "$a" ] || return 0
  v6 "$a" && return 0
  if [ "$allow_ring" = 1 ] && [ -n "${3:-}" ] && ring_asm "$3" "$2"; then
    allowed=$((allowed + 1))
    echo "accepted (ring runtime dispatch): $1"
    return 0
  fi
  if [ "$count" -lt 40 ]; then
    printf '%s: Tag_CPU_arch: %s\n' "$1" "$a"
  fi
  count=$((count + 1))
  bad=1
}

echo "== final binary"
file "$bin" 2>/dev/null || echo "missing: $bin"
readelf -A "$bin" 2>/dev/null || true

echo
echo "== rlib members that are not ARMv6"
echo "   target deps: $target/deps"
echo "   std:         ${stddir:-not found}"
i=0
rlibdirs=("$target/deps")
[ -z "$stddir" ] || rlibdirs+=("$stddir")
while IFS= read -r rlib; do
  i=$((i + 1))
  d=$work/rlib$i
  mkdir -p "$d"
  if ! (cd "$d" && ar x "$rlib" 2>/dev/null); then
    echo "warning: cannot extract $rlib" >&2
    continue
  fi
  for o in "$d"/*.o; do
    [ -f "$o" ] || continue
    report "${rlib#"$target"/}: $(basename "$o")" "$o" "$rlib"
  done
done < <(find "${rlibdirs[@]}" -maxdepth 1 -name '*.rlib' 2>/dev/null | sort)

if [ "$bad" = 0 ]; then
  echo "none: every extracted object is v6/v6K/v6KZ or accepted ring asm"
else
  echo "($count offending objects; first 40 shown)"
fi

echo
echo "== toolchain startup files and libgcc.a"
if [ -z "$rootfs" ]; then
  echo "no rootfs given; skipped"
  if [ "$allow_ring" = 1 ]; then
    echo "diagnose-arch: cannot verify toolchain inputs without a rootfs" >&2
    exit 1
  fi
  exit 0
fi
here=$(cd "$(dirname "$0")" && pwd)
paths=$(sudo bash "$here/with-chroot.sh" "$rootfs" /bin/bash -c \
  'for f in crt1.o crti.o crtn.o crtbeginS.o crtendS.o libgcc.a; do
     printf "%s=%s\n" "$f" "$(gcc -print-file-name="$f")"
   done' 2>/dev/null) || paths=
if [ -z "$paths" ]; then
  echo "could not query gcc inside $rootfs (are the mounts available?)" >&2
  [ "$allow_ring" = 1 ] && exit 1
  exit 0
fi
while IFS='=' read -r name path; do
  [ -n "$name" ] || continue
  case $path in
    /*) ;;
    *) echo "$name: not found inside the chroot"; continue ;;
  esac
  f=$rootfs$path
  [ -e "$f" ] || { echo "$name: $path (not readable at $f)"; continue; }
  case $name in
    *.a)
      d=$work/ar-$name
      mkdir -p "$d"
      if ! (cd "$d" && ar x "$f" 2>/dev/null); then
        echo "$name: cannot extract $f" >&2
        continue
      fi
      for o in "$d"/*.o; do
        [ -f "$o" ] || continue
        report "$name: $(basename "$o")" "$o"
      done
      ;;
    *)
      a=$(arch "$f")
      printf '%s (%s): Tag_CPU_arch: %s\n' "$name" "$path" "${a:-none}"
      [ -n "$a" ] || continue
      if ! v6 "$a"; then
        count=$((count + 1))
        bad=1
      fi
      ;;
  esac
done <<< "$paths"

echo
if [ "$bad" = 0 ]; then
  echo "diagnose-arch: no non-ARMv6 object outside accepted ring asm"
  if [ "$allow_ring" = 1 ]; then
    [ "$allowed" = 0 ] || echo "diagnose-arch: $allowed ring asm object(s) accepted"
    echo "accepted: only ring runtime-dispatched asm is ARMv7"
    exit 0
  fi
else
  echo "diagnose-arch: $count non-ARMv6 object(s) found; see the list above"
  if [ "$allow_ring" = 1 ]; then
    echo "diagnose-arch: the Pi Zero W (ARM1176) would SIGILL on this binary; only ring (armv4|armv7)-*linux32.o in libring-*.rlib may be non-v6" >&2
    exit 1
  fi
fi
