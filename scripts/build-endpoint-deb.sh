#!/bin/bash
# Build the architecture-independent multiroom-endpoint .deb locally.
# Needs only dpkg-deb; no compiler, no rootfs, no qemu.
#
# usage: scripts/build-endpoint-deb.sh <out-dir>
#
# The staging tree uses exactly the install paths scripts/setup.sh and the
# systemd units already use, so the package and the source install cannot drift.
set -euo pipefail

here=$(cd "$(dirname "$0")/.." && pwd)
out=${1:?usage: $0 <out-dir>}
mkdir -p "$out"

ver=$(bash "$here/packaging/pins.sh" deb-version endpoint)
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT

# stage <mode> <source> <absolute install path>
stage_file() {
  mkdir -p "$(dirname "$stage$3")"
  install -m "$1" "$2" "$stage$3"
}

# Helper scripts. The paths are the ones the units and setup.sh already call.
for s in audio-claim ready-chime chime-gate boot-trim.sh zero-tuning.sh net-backend.sh librespot-watchdog shairport-watchdog; do
  stage_file 755 "$here/config/$s" "/usr/local/bin/$s"
done
for s in multiroom-update readonly-root.sh wifi-to-keyfile.sh multiroom-configure; do
  stage_file 755 "$here/scripts/$s" "/usr/local/bin/$s"
done

# Boot chimes.
stage_file 644 "$here/config/ready.wav" /usr/local/share/multiroom/ready.wav
stage_file 644 "$here/config/fail.wav" /usr/local/share/multiroom/fail.wav

# Static units. librespot.service, the update timer, /etc/asound.conf and
# /etc/shairport-sync.conf are per-device templates, rendered by
# multiroom-configure.
for u in ready-chime.service multiroom-update.service multiroom-update-check.service librespot-watchdog.service librespot-watchdog.timer shairport-watchdog.service shairport-watchdog.timer; do
  stage_file 644 "$here/config/$u" "/etc/systemd/system/$u"
done

stage_file 440 "$here/config/multiroom.sudoers" /etc/sudoers.d/multiroom
stage_file 644 "$here/config/multiroom.tmpfiles" /etc/tmpfiles.d/multiroom.conf

# Templates and the public apt key. rsyslog-multiroom.conf is rendered by
# multiroom-configure into /etc/rsyslog.d/ when LOG_HOST is set.
for t in asound.conf librespot.service shairport-sync.conf multiroom-update-check.timer \
  rsyslog-multiroom.conf; do
  stage_file 644 "$here/config/$t" "/usr/share/multiroom/$t"
done
stage_file 644 "$here/config/endpoint.env.example" /usr/share/multiroom/endpoint.env.example
stage_file 644 "$here/config/multiroom-archive.gpg" /usr/share/multiroom/multiroom-archive.gpg

deps='multiroom-librespot, multiroom-shairport-sync, multiroom-nqptp, avahi-daemon, avahi-utils, alsa-utils, sudo, util-linux, curl, rsyslog'
bash "$here/packaging/make-deb.sh" endpoint "$ver" "$stage" "$deps" "$out"
