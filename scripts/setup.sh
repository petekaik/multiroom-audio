#!/bin/bash
# Run ON the Pi (as your login user, with sudo): ./setup.sh [phase]   phase = base | build (default: both)
# base: install scripts, units and templates; build or install librespot.
# build: compile nqptp + shairport-sync from source on the Pi.
# Per-device values come from config/endpoint.env (gitignored), else
# config/endpoint.env.example.
#
# This is the development / no-apt path. A normal device installs the
# multiroom-endpoint package and runs /usr/local/bin/multiroom-configure; the
# rendering and configuration logic is shared, not duplicated here.
#
# Build natively on purpose: Debian armhf != Raspberry Pi OS ARMv6.
set -euo pipefail

DIR=$(cd "$(dirname "$0")/.." && pwd)
SRC=$HOME/src; mkdir -p "$SRC"
phase=${1:-all}

if [ "$(findmnt -n -o FSTYPE /)" = overlay ]; then
  echo "setup: root is read-only (overlay); changes would vanish at reboot. Run scripts/readonly-root.sh off, reboot, retry." >&2
  exit 1
fi

ENV_FILE=$DIR/config/endpoint.env
[ -r "$ENV_FILE" ] || ENV_FILE=$DIR/config/endpoint.env.example
# shellcheck disable=SC1090
. "$ENV_FILE"

LIBRESPOT_VERSION=${LIBRESPOT_VERSION:-0.8.0}
LIBRESPOT_BIN=${LIBRESPOT_BIN:-}

NQPTP_REF=1.2.9
SHAIRPORT_REF=5.8.2   # ponytail: pinned by hand; phase 2 = automated update mechanism

# Rendering, users, DAC volume, boot trimming and unit state live in one place:
# the same multiroom-configure command the multiroom-endpoint package installs.
# MULTIROOM_BASE lets a relative APT_KEYRING resolve from the repo root.
configure() {
  sudo install -m 755 "$DIR/scripts/multiroom-configure" /usr/local/bin/multiroom-configure
  # The example config points APT_KEYRING here; harmless when updates are off.
  sudo install -d /usr/share/multiroom
  sudo install -m 644 "$DIR/config/multiroom-archive.gpg" /usr/share/multiroom/
  sudo env \
    MULTIROOM_ENDPOINT_ENV="$ENV_FILE" \
    MULTIROOM_TEMPLATES="$DIR/config" \
    MULTIROOM_BASE="$DIR" \
    /usr/local/bin/multiroom-configure
}

deps() {
  sudo apt-get update
  sudo apt-get install -y --no-install-recommends build-essential git curl autoconf automake libtool xxd \
    libpopt-dev libconfig-dev libasound2-dev libavahi-client-dev libssl-dev libsoxr-dev \
    libplist-dev libplist-utils libsodium-dev libgcrypt20-dev libavutil-dev libavcodec-dev libavformat-dev \
    uuid-dev systemd-dev libglib2.0-dev libmosquitto-dev libpulse-dev
}

librespot_version() { /usr/local/bin/librespot --version 2>/dev/null | awk 'NR==1{print $2}'; }

build_librespot() {
  local dir=$SRC/librespot-$LIBRESPOT_VERSION
  if ! command -v cargo >/dev/null 2>&1; then
    curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal
  fi
  if [ -f "$HOME/.cargo/env" ]; then
    # shellcheck disable=SC1091
    . "$HOME/.cargo/env"
  fi
  if [ ! -d "$dir/.git" ]; then
    git clone --depth 1 --branch "v$LIBRESPOT_VERSION" \
      https://github.com/librespot-org/librespot "$dir"
  fi
  # ~1 hour on a Zero W. On Raspberry Pi OS trixie swap is managed by rpi-swap;
  # the ~420 MB default was enough here. If the link step is OOM-killed,
  # enlarge the swap file through a drop-in in /etc/rpi/swap.conf.d/.
  ( cd "$dir" && cargo build --release --no-default-features \
      --features 'rustls-tls-webpki-roots alsa-backend with-avahi' )
  sudo install -m 755 "$dir/target/release/librespot" /usr/local/bin/librespot
}

base() {
  # Static helpers. Paths match scripts/build-endpoint-deb.sh exactly.
  sudo install -m 755 "$DIR/config/audio-claim" /usr/local/bin/audio-claim
  sudo install -m 755 "$DIR/config/ready-chime" /usr/local/bin/ready-chime
  sudo install -m 755 "$DIR/config/chime-gate" /usr/local/bin/chime-gate
  sudo install -m 755 "$DIR/config/boot-trim.sh" /usr/local/bin/boot-trim.sh
  sudo install -m 755 "$DIR/config/zero-tuning.sh" /usr/local/bin/zero-tuning.sh
  sudo install -m 755 "$DIR/scripts/readonly-root.sh" /usr/local/bin/readonly-root.sh
  sudo install -m 755 "$DIR/scripts/multiroom-update" /usr/local/bin/multiroom-update
  sudo install -m 755 "$DIR/scripts/wifi-to-keyfile.sh" /usr/local/bin/wifi-to-keyfile.sh

  # The endpoint package depends on rsyslog; a source install installs it too,
  # so multiroom-configure can forward the journal (LOG_HOST).
  if [ ! -x /usr/sbin/rsyslogd ]; then
    sudo apt-get update
    sudo apt-get install -y --no-install-recommends rsyslog
  fi

  sudo install -m 440 "$DIR/config/multiroom.sudoers" /etc/sudoers.d/multiroom
  sudo visudo -cf /etc/sudoers.d/multiroom
  sudo install -m 644 "$DIR/config/multiroom.tmpfiles" /etc/tmpfiles.d/multiroom.conf

  # Static units. librespot.service, the update timer and the /etc templates are
  # per-device and rendered by multiroom-configure.
  sudo install -m 644 "$DIR/config/ready-chime.service" /etc/systemd/system/ready-chime.service
  sudo install -m 644 "$DIR/config/multiroom-update.service" /etc/systemd/system/multiroom-update.service
  sudo install -m 644 "$DIR/config/multiroom-update-check.service" /etc/systemd/system/multiroom-update-check.service

  sudo install -d /usr/local/share/multiroom
  sudo install -m 644 "$DIR"/config/ready.wav "$DIR"/config/fail.wav /usr/local/share/multiroom/

  # The installed copies let `sudo multiroom-configure` run without the repo,
  # exactly like the package.
  sudo install -d /usr/share/multiroom
  sudo install -m 644 "$DIR"/config/asound.conf "$DIR"/config/librespot.service \
    "$DIR"/config/shairport-sync.conf "$DIR"/config/multiroom-update-check.timer \
    "$DIR"/config/rsyslog-multiroom.conf "$DIR"/config/endpoint.env.example \
    /usr/share/multiroom/
  sudo install -m 644 "$DIR/config/multiroom-archive.gpg" /usr/share/multiroom/

  if [ -n "$LIBRESPOT_BIN" ]; then
    sudo install -m 755 "$LIBRESPOT_BIN" /usr/local/bin/librespot
  elif [ "$(librespot_version)" = "$LIBRESPOT_VERSION" ]; then
    echo "librespot $LIBRESPOT_VERSION already installed"
  else
    deps
    build_librespot
  fi

  configure
}

build() {
  deps
  clone() { [ -d "$SRC/$1" ] || git clone https://github.com/mikebrady/"$1" "$SRC/$1"; git -C "$SRC/$1" fetch -q --tags; git -C "$SRC/$1" checkout -q "$2"; }
  clone nqptp "$NQPTP_REF"
  (cd "$SRC/nqptp" && autoreconf -fi && ./configure --with-systemd-startup && make && sudo make install)
  sudo systemctl enable --now nqptp
  clone shairport-sync "$SHAIRPORT_REF"
  (cd "$SRC/shairport-sync" && autoreconf -fi && ./configure --sysconfdir=/etc --with-alsa --with-avahi \
     --with-ssl=openssl --with-soxr --with-airplay-2 --with-systemd-startup && make && sudo make install)
  # Also renders /etc/shairport-sync.conf and enables shairport-sync.
  configure
  shairport-sync -V
}

case $phase in base) base;; build) build;; *) base; build;; esac
