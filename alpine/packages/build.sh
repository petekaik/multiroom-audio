#!/bin/bash
# Build Alpine armv6/musl copies of nqptp, shairport-sync and librespot and
# export them as a tarball in alpine/out/.
#
# usage: alpine/packages/build.sh
#
# The same file runs inside the Dockerfile (BUILD_IN_CONTAINER=1). Pins and
# configure flags come from packaging/pins.sh; they are not duplicated here.
set -euo pipefail

# ---------------------------------------------------------------- in container
if [ "${BUILD_IN_CONTAINER:-}" = 1 ]; then
  OUT=/out
  STAGE=/stage
  JOBS=${JOBS:-2}   # QEMU armv6: more jobs usually means an OOM kill
  : "${NQPTP_REF:?run build.sh from the host, it passes the pins}"
  : "${SHAIRPORT_REF:?run build.sh from the host, it passes the pins}"
  : "${NQPTP_FLAGS:?run build.sh from the host, it passes the pins}"
  : "${SHAIRPORT_FLAGS:?run build.sh from the host, it passes the pins}"

  apk update
  have() { apk search -x "$1" 2>/dev/null | grep -q "^$1-[0-9]"; }

  # Prefer Alpine's own packages; compile the pinned sources only when one is
  # missing or the packaged shairport-sync was built without AirPlay 2.
  use_pkgs=0
  if have nqptp && have shairport-sync && apk add nqptp shairport-sync; then
    if shairport-sync -V 2>&1 | grep -qi 'airplay[ -]*2'; then
      use_pkgs=1
      echo "using Alpine packages for nqptp and shairport-sync"
    else
      echo "Alpine shairport-sync has no AirPlay 2; compiling pinned sources"
    fi
  else
    echo "Alpine lacks nqptp/shairport-sync; compiling pinned sources"
  fi

  if [ "$use_pkgs" = 0 ]; then
    apk add build-base autoconf automake libtool pkgconf gettext-dev shadow \
      alsa-lib-dev avahi-dev openssl-dev soxr-dev libplist-dev libplist-util libsodium-dev \
      libgcrypt-dev ffmpeg-dev util-linux-dev popt-dev libconfig-dev glib-dev
    rm -rf /src
    mkdir -p /src
    git clone --depth 1 --branch "$NQPTP_REF" \
      https://github.com/mikebrady/nqptp /src/nqptp
    git clone --depth 1 --branch "$SHAIRPORT_REF" \
      https://github.com/mikebrady/shairport-sync /src/shairport-sync
    # Alpine runs OpenRC, not systemd; drop that one pin flag, keep the rest.
    nq_flags=$(printf '%s' "$NQPTP_FLAGS" | sed 's/--with-systemd-startup//g')
    sh_flags=$(printf '%s' "$SHAIRPORT_FLAGS" | sed 's/--with-systemd-startup//g')
    case " $sh_flags " in
      *" --with-airplay-2 "*) ;;
      *) echo "SHAIRPORT_FLAGS lacks --with-airplay-2" >&2; exit 2 ;;
    esac
    # shellcheck disable=SC2086  # configure flags must word-split
    ( cd /src/nqptp &&
      autoreconf -fi && ./configure --prefix=/usr $nq_flags &&
      make -j"$JOBS" && make install )
    # shellcheck disable=SC2086
    ( cd /src/shairport-sync &&
      autoreconf -fi && ./configure --prefix=/usr $sh_flags &&
      make -j"$JOBS" && make install )
  fi

  shairport-sync -V 2>&1 | grep -qi 'airplay[ -]*2' ||
    { echo "shairport-sync is not AirPlay 2" >&2; exit 1; }

  if have librespot && apk add librespot; then
    if [ -n "${LIBRESPOT_VERSION:-}" ]; then
      got=$(librespot --version 2>/dev/null | awk 'NR==1{print $2}')
      [ "$got" = "$LIBRESPOT_VERSION" ] ||
        echo "WARNING: Alpine librespot is $got, pin is $LIBRESPOT_VERSION" >&2
    fi
  else
    echo "WARNING: Alpine has no installable librespot; tarball omits it" >&2
  fi

  # Stage the binaries and every shared object ldd resolves, keeping absolute
  # paths so the tarball unpacks onto an Alpine root.
  copy() {
    [ -e "$1" ] || return 0
    mkdir -p "$STAGE$(dirname "$1")"
    cp -p -L -f "$1" "$STAGE$1"
  }
  rm -rf "$STAGE"
  mkdir -p "$STAGE" "$OUT"
  bins=
  for b in nqptp shairport-sync librespot; do
    p=$(command -v "$b" 2>/dev/null || true)
    [ -n "$p" ] || continue
    bins="$bins $p"
    copy "$p"
    { ldd "$p" 2>/dev/null || true; } | awk '{
      for (i = 1; i <= NF; i++) if ($i ~ /^\//) { print $i; break }
    }' | while read -r lib; do copy "$lib"; done
  done
  [ -n "$bins" ] || { echo "no binaries found" >&2; exit 1; }

  tarball=$OUT/multiroom-audio-alpine-armv6.tar.gz
  dirs=usr
  if [ -d "$STAGE/lib" ]; then dirs="$dirs lib"; fi
  # shellcheck disable=SC2086
  tar -C "$STAGE" -czf "$tarball" $dirs
  listing=$(tar -tzf "$tarball")
  for b in nqptp shairport-sync; do
    if ! printf '%s\n' "$listing" | grep -qE "/$b\$"; then
      echo "tarball lacks $b" >&2
      exit 1
    fi
  done
  echo "exported $tarball"
  exit 0
fi

# ------------------------------------------------------------------ on the host
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
out=$root/alpine/out
pins() { bash "$root/packaging/pins.sh" "$@"; }

nqptp_ref=$(pins nqptp-ref)
shairport_ref=$(pins shairport-ref)
librespot_version=$(pins librespot-version)
nqptp_flags=$(pins configure-flags nqptp)
shairport_flags=$(pins configure-flags shairport-sync)

mkdir -p "$out"
docker buildx build \
  --platform linux/arm/v6 \
  --build-arg "NQPTP_REF=$nqptp_ref" \
  --build-arg "SHAIRPORT_REF=$shairport_ref" \
  --build-arg "LIBRESPOT_VERSION=$librespot_version" \
  --build-arg "NQPTP_FLAGS=$nqptp_flags" \
  --build-arg "SHAIRPORT_FLAGS=$shairport_flags" \
  --output "type=local,dest=$out" \
  "$here"
echo "wrote $out/multiroom-audio-alpine-armv6.tar.gz"
