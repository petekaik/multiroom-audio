#!/bin/bash
# Diagnose which linked input makes readelf report a non-ARMv6 Tag_CPU_arch.
# The ELF attribute is the maximum over every linked object, so a single v7
# input is enough. Extracts every Rust rlib input plus the toolchain's startup
# files and libgcc.a, and names the objects whose Tag_CPU_arch is not
# v6/v6K/v6KZ. Run after the ARMv6 check has failed; never fails the build.
#
# usage: packaging/diagnose-arch.sh <binary> <target-release-dir> \
#            <rust-std-lib-dir> [rootfs]
set -uo pipefail

usage="usage: $0 <binary> <target-release-dir> <rust-std-lib-dir> [rootfs]"
bin=${1:?$usage}
target=${2:?$usage}
stddir=${3:-}
rootfs=${4:-}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

arch() { readelf -A "$1" 2>/dev/null | sed -n 's/^ *Tag_CPU_arch: *//p' | head -n1; }
v6() { case $1 in v6 | v6K | v6KZ) return 0 ;; *) return 1 ;; esac; }

bad=0
count=0
report() { # <label> <object>
  local a
  a=$(arch "$2")
  [ -n "$a" ] || return 0
  v6 "$a" && return 0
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
    report "${rlib#"$target"/}: $(basename "$o")" "$o"
  done
done < <(find "${rlibdirs[@]}" -maxdepth 1 -name '*.rlib' 2>/dev/null | sort)

if [ "$bad" = 0 ]; then
  echo "none: every extracted object is v6/v6K/v6KZ"
else
  echo "($count offending objects; first 40 shown)"
fi

echo
echo "== toolchain startup files and libgcc.a"
if [ -z "$rootfs" ]; then
  echo "no rootfs given; skipped"
  exit 0
fi
here=$(cd "$(dirname "$0")" && pwd)
paths=$(sudo bash "$here/with-chroot.sh" "$rootfs" /bin/bash -c \
  'for f in crt1.o crti.o crtn.o crtbeginS.o crtendS.o libgcc.a; do
     printf "%s=%s\n" "$f" "$(gcc -print-file-name="$f")"
   done' 2>/dev/null) || paths=
if [ -z "$paths" ]; then
  echo "could not query gcc inside $rootfs (are the mounts available?)" >&2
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
      ;;
  esac
done <<< "$paths"

echo
if [ "$bad" = 0 ]; then
  echo "diagnose-arch: no non-ARMv6 object found in the scanned inputs"
else
  echo "diagnose-arch: $count non-ARMv6 object(s) found; see the list above"
fi
