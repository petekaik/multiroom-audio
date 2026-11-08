#!/bin/bash
# Local checks for the multiroom-endpoint package.
#
# On Linux (dpkg-deb present) it builds the deb, extracts it and checks the
# expected files and modes. Everywhere it also runs multiroom-configure against
# a throw-away root, so the render logic is covered on macOS too.
set -euo pipefail

DIR=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

fail() {
  echo "test-endpoint-package: $*" >&2
  exit 1
}

expect_file() { # <root> <mode> <path>
  local root=$1 mode=$2 path=$3 got
  [ -f "$root$path" ] || fail "missing $path"
  got=$(stat -c '%a' "$root$path" 2>/dev/null || stat -f '%Lp' "$root$path")
  [ "$got" = "$mode" ] || fail "$path has mode $got, want $mode"
}

if command -v dpkg-deb >/dev/null 2>&1; then
  out=$tmp/out
  mkdir -p "$out"
  bash "$DIR/scripts/build-endpoint-deb.sh" "$out"

  deb=$(ls "$out"/multiroom-endpoint_*_all.deb)
  [ -n "$deb" ] || fail "no multiroom-endpoint_*_all.deb built"

  ctrl=$tmp/control
  dpkg-deb -e "$deb" "$ctrl"
  for hook in postinst prerm postrm; do
    [ -f "$ctrl/$hook" ] || fail "missing maintainer script $hook"
    bash -n "$ctrl/$hook" || fail "$hook does not parse"
  done
  [ "$(cat "$ctrl/conffiles")" = /etc/sudoers.d/multiroom ] ||
    fail "conffiles must contain only /etc/sudoers.d/multiroom"

  root=$tmp/pkg
  mkdir -p "$root"
  dpkg-deb -x "$deb" "$root"

  for s in audio-claim ready-chime chime-gate multiroom-update readonly-root.sh \
    boot-trim.sh zero-tuning.sh wifi-to-keyfile.sh multiroom-configure; do
    expect_file "$root" 755 "/usr/local/bin/$s"
  done
  for w in ready.wav fail.wav; do
    expect_file "$root" 644 "/usr/local/share/multiroom/$w"
  done
  for u in ready-chime.service multiroom-update.service multiroom-update-check.service; do
    expect_file "$root" 644 "/etc/systemd/system/$u"
  done
  expect_file "$root" 440 /etc/sudoers.d/multiroom
  expect_file "$root" 644 /etc/tmpfiles.d/multiroom.conf
  for t in asound.conf librespot.service shairport-sync.conf \
    multiroom-update-check.timer endpoint.env.example multiroom-archive.gpg; do
    expect_file "$root" 644 "/usr/share/multiroom/$t"
  done
else
  echo "test-endpoint-package: dpkg-deb not found; skipping package layout checks" >&2
fi

# Render test: no root, no systemd, no amixer.
root=$tmp/render
mkdir -p "$root/etc/multiroom"
printf 'DAC_CARD=TestDAC\nDAC_MIXER=Speaker\nDAC_VOLUME=70\nUPDATE_CHANNEL=off\n' \
  >"$root/etc/multiroom/endpoint.env"

DEVICE_NAME='Test Room' \
  MULTIROOM_ROOT="$root" \
  MULTIROOM_ENDPOINT_ENV="$root/etc/multiroom/endpoint.env" \
  MULTIROOM_TEMPLATES="$DIR/config" \
  bash "$DIR/scripts/multiroom-configure"

grep -q 'name = "Test Room"' "$root/etc/shairport-sync.conf" ||
  fail "shairport-sync.conf lacks the device name"
grep -q -- '--name "Test Room"' "$root/etc/systemd/system/librespot.service" ||
  fail "librespot.service lacks the device name"
grep -q 'card TestDAC' "$root/etc/asound.conf" ||
  fail "asound.conf lacks the DAC card"
grep -qx 'UPDATE_CHANNEL=off' "$root/etc/multiroom/update.env" ||
  fail "update.env was not rendered"
[ ! -e "$root/etc/apt/sources.list.d/multiroom.sources" ] ||
  fail "apt source written although UPDATE_CHANNEL=off"

echo "test-endpoint-package: OK"
