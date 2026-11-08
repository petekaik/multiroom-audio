#!/bin/bash
# Build one .deb from a DESTDIR-style staging tree. Used by CI and by
# scripts/package-binaries.sh, so both produce the same package layout.
#
# usage: packaging/make-deb.sh <nqptp|shairport-sync|librespot> <version> \
#          <staging-dir> <depends> <out-dir>
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
pkg=${1:?usage: $0 <nqptp|shairport-sync|librespot> <version> <staging> <depends> <out-dir>}
ver=${2:?}
stage=${3:?}
depends=${4:-}
out=${5:?}

case $pkg in
  nqptp | shairport-sync | librespot) ;;
  *) echo "make-deb: unknown package '$pkg'" >&2; exit 2 ;;
esac
ver=${ver#v}
[ -n "$ver" ] || { echo "make-deb: empty version" >&2; exit 2; }
[ -d "$stage" ] || { echo "make-deb: no staging dir $stage" >&2; exit 2; }
[ -n "$depends" ] || depends=libc6

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/pkg/DEBIAN" "$out"
cp -a "$stage/." "$work/pkg/"

sed -e "s|@VERSION@|$ver|g" -e "s|@DEPENDS@|$depends|g" \
  "$here/control/$pkg.in" > "$work/pkg/DEBIAN/control"

if [ -f "$here/postinst/$pkg" ]; then
  install -m 755 "$here/postinst/$pkg" "$work/pkg/DEBIAN/postinst"
fi

# The live config is per device and written by setup.sh; ship only the sample.
rm -f "$work/pkg/etc/shairport-sync.conf"

# Any /etc file installed by the upstream build is a conffile, so an upgrade
# does not silently replace it.
if [ -d "$work/pkg/etc" ]; then
  (cd "$work/pkg" && find etc -type f | sed 's|^|/|') > "$work/pkg/DEBIAN/conffiles"
fi

dpkg-deb --build --root-owner-group "$work/pkg" \
  "$out/multiroom-${pkg}_${ver}_armhf.deb"
