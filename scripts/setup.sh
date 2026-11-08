#!/bin/bash
# Run ON the Pi (as your login user, with sudo): ./setup.sh [phase]   phase = base | build (default: both)
# base: install config/units, build or install librespot.
# build: compile nqptp + shairport-sync from source on the Pi.
# Per-device values come from config/endpoint.env (gitignored), else
# config/endpoint.env.example.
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

DEVICE_NAME=${DEVICE_NAME:-$(hostname)}
DAC_CARD=${DAC_CARD:-Device}
DAC_MIXER=${DAC_MIXER:-Speaker}
DAC_VOLUME=${DAC_VOLUME:-70}
SPOTIFY_BITRATE=${SPOTIFY_BITRATE:-160}
LIBRESPOT_VERSION=${LIBRESPOT_VERSION:-0.8.0}
LIBRESPOT_BIN=${LIBRESPOT_BIN:-}
UPDATE_CHANNEL=${UPDATE_CHANNEL:-off}
UPDATE_WINDOW_HOUR=${UPDATE_WINDOW_HOUR:-3}
AUTO_OS_UPDATES=${AUTO_OS_UPDATES:-yes}
APT_REPO_URL=${APT_REPO_URL:-https://gitpages.morgeweb.com/multiroom-audio-apt}
APT_KEYRING=${APT_KEYRING:-config/multiroom-archive.gpg}

NQPTP_REF=1.2.9
SHAIRPORT_REF=5.6.2   # ponytail: pinned by hand; phase 2 = automated update mechanism

case $DEVICE_NAME in
  *'"'*) echo "setup: DEVICE_NAME must not contain double quotes" >&2; exit 1 ;;
esac
case $UPDATE_CHANNEL in
  off | stable | canary) ;;
  *) echo "setup: UPDATE_CHANNEL must be off, stable or canary" >&2; exit 1 ;;
esac
case $AUTO_OS_UPDATES in
  yes | no) ;;
  *) echo "setup: AUTO_OS_UPDATES must be yes or no" >&2; exit 1 ;;
esac
case $UPDATE_WINDOW_HOUR in
  '' | *[!0-9]*) echo "setup: UPDATE_WINDOW_HOUR must be an hour 0-23" >&2; exit 1 ;;
esac
[ "$UPDATE_WINDOW_HOUR" -le 23 ] || { echo "setup: UPDATE_WINDOW_HOUR must be 0-23" >&2; exit 1; }

# Render the templates with sed (no templating dependency). Escape the sed
# replacement metacharacters so values like "Kitchen & Hall" survive.
esc() { printf '%s' "$1" | sed 's/[\\&|]/\\&/g'; }
REND=$(mktemp -d); trap 'rm -rf "$REND"' EXIT
render() {
  sed -e "s|@DEVICE_NAME@|$(esc "$DEVICE_NAME")|g" \
      -e "s|@DAC_CARD@|$(esc "$DAC_CARD")|g" \
      -e "s|@DAC_MIXER@|$(esc "$DAC_MIXER")|g" \
      -e "s|@DAC_VOLUME@|$(esc "$DAC_VOLUME")|g" \
      -e "s|@SPOTIFY_BITRATE@|$(esc "$SPOTIFY_BITRATE")|g" \
      -e "s|@UPDATE_WINDOW_HOUR@|$(esc "$UPDATE_WINDOW_HOUR")|g" "$1" > "$2"
}
render "$DIR/config/asound.conf" "$REND/asound.conf"
render "$DIR/config/zero-tuning.sh" "$REND/zero-tuning.sh"
render "$DIR/config/librespot.service" "$REND/librespot.service"
render "$DIR/config/shairport-sync.conf" "$REND/shairport-sync.conf"
render "$DIR/config/multiroom-update-check.timer" "$REND/multiroom-update-check.timer"

deps() {
  sudo apt-get update
  sudo apt-get install -y --no-install-recommends build-essential git curl autoconf automake libtool xxd \
    libpopt-dev libconfig-dev libasound2-dev libavahi-client-dev libssl-dev libsoxr-dev \
    libplist-dev libplist-utils libsodium-dev libgcrypt20-dev libavutil-dev libavcodec-dev libavformat-dev \
    uuid-dev systemd-dev libglib2.0-dev libmosquitto-dev libpulse-dev
}

# Configure and start the AirPlay side if its binaries are installed.
setup_airplay() {
  if [ -x /usr/local/bin/nqptp ]; then sudo systemctl enable --now nqptp; fi
  [ -x /usr/local/bin/shairport-sync ] || return 0
  sudo install -m 644 "$REND/shairport-sync.conf" /etc/shairport-sync.conf
  sudo systemctl enable --now shairport-sync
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

# Device-side update agent: only when a channel and a repository are configured.
setup_updates() {
  local keyring tmp
  if [ "$UPDATE_CHANNEL" = off ]; then
    echo "updates: UPDATE_CHANNEL=off; disabling the update timer and apt source"
    sudo systemctl disable --now multiroom-update-check.timer 2>/dev/null || true
    sudo systemctl disable multiroom-update.service 2>/dev/null || true
    sudo rm -f /etc/apt/sources.list.d/multiroom.sources
    return 0
  fi
  if [ -z "$APT_REPO_URL" ]; then
    echo "updates: APT_REPO_URL is empty; leaving the update agent uninstalled" >&2
    return 0
  fi

  case $APT_KEYRING in
    /*) keyring=$APT_KEYRING ;;
    *) keyring=$DIR/$APT_KEYRING ;;
  esac
  if [ ! -f "$keyring" ]; then
    echo "updates: keyring not found: $keyring" >&2
    return 1
  fi

  sudo install -m 755 "$DIR/scripts/multiroom-update" /usr/local/bin/multiroom-update
  sudo install -m 755 "$DIR/scripts/readonly-root.sh" /usr/local/bin/readonly-root.sh
  sudo install -m 644 "$DIR/config/multiroom-update.service" /etc/systemd/system/multiroom-update.service
  sudo install -m 644 "$DIR/config/multiroom-update-check.service" /etc/systemd/system/multiroom-update-check.service
  sudo install -m 644 "$REND/multiroom-update-check.timer" /etc/systemd/system/multiroom-update-check.timer

  # Runtime config for /usr/local/bin/multiroom-update (the repo is not needed
  # after provisioning).
  sudo install -d -m 755 /etc/multiroom
  tmp=$(mktemp)
  {
    printf 'UPDATE_CHANNEL=%q\n' "$UPDATE_CHANNEL"
    printf 'UPDATE_WINDOW_HOUR=%q\n' "$UPDATE_WINDOW_HOUR"
    printf 'AUTO_OS_UPDATES=%q\n' "$AUTO_OS_UPDATES"
    printf 'APT_REPO_URL=%q\n' "$APT_REPO_URL"
    printf 'APT_KEYRING=%q\n' "$keyring"
  } >"$tmp"
  sudo install -m 644 "$tmp" /etc/multiroom/update.env
  rm -f "$tmp"

  sudo install -m 644 "$keyring" /usr/share/keyrings/multiroom-archive.gpg
  printf 'Types: deb\nURIs: %s\nSuites: %s\nComponents: main\nSigned-By: /usr/share/keyrings/multiroom-archive.gpg\n' \
    "$APT_REPO_URL" "$UPDATE_CHANNEL" |
    sudo tee /etc/apt/sources.list.d/multiroom.sources >/dev/null

  sudo systemctl daemon-reload
  sudo systemctl enable multiroom-update.service
  sudo systemctl enable --now multiroom-update-check.timer
  echo "updates: channel $UPDATE_CHANNEL, daily check at ${UPDATE_WINDOW_HOUR}:00 (+0-30 min)"
}

base() {
  sudo install -m 644 "$REND/asound.conf" /etc/asound.conf
  sudo sh "$REND/zero-tuning.sh"
  sudo systemctl restart NetworkManager || true
  sudo install -m 755 "$DIR/config/audio-claim" /usr/local/bin/audio-claim
  sudo install -m 440 "$DIR/config/multiroom.sudoers" /etc/sudoers.d/multiroom && sudo visudo -cf /etc/sudoers.d/multiroom
  sudo install -m 644 "$DIR/config/multiroom.tmpfiles" /etc/tmpfiles.d/multiroom.conf && sudo systemd-tmpfiles --create
  id librespot >/dev/null 2>&1 || sudo useradd -r -s /usr/sbin/nologin -G audio librespot
  sudo install -d -o librespot -g audio /var/cache/librespot

  if [ -n "$LIBRESPOT_BIN" ]; then
    sudo install -m 755 "$LIBRESPOT_BIN" /usr/local/bin/librespot
  elif [ "$(librespot_version)" = "$LIBRESPOT_VERSION" ]; then
    echo "librespot $LIBRESPOT_VERSION already installed"
  else
    deps
    build_librespot
  fi

  sudo install -m 644 "$REND/librespot.service" /etc/systemd/system/librespot.service
  sudo install -d /usr/local/share/multiroom && sudo install -m 644 "$DIR"/config/ready.wav "$DIR"/config/fail.wav /usr/local/share/multiroom/
  sudo install -m 755 "$DIR/config/ready-chime" /usr/local/bin/ready-chime
  sudo install -m 755 "$DIR/config/chime-gate" /usr/local/bin/chime-gate
  sudo install -m 644 "$DIR/config/ready-chime.service" /etc/systemd/system/ready-chime.service
  sudo systemctl daemon-reload
  setup_airplay
  sudo systemctl enable ready-chime librespot && sudo systemctl restart librespot
  setup_updates
  # Boot trimming (disables cloud-init etc.); set BOOT_TRIM=no in endpoint.env to skip.
  if [ "${BOOT_TRIM:-yes}" = yes ]; then sudo sh "$DIR/config/boot-trim.sh"; fi
}

build() {
  deps
  clone() { [ -d "$SRC/$1" ] || git clone https://github.com/mikebrady/$1 "$SRC/$1"; git -C "$SRC/$1" fetch -q --tags; git -C "$SRC/$1" checkout -q "$2"; }
  clone nqptp "$NQPTP_REF"
  (cd "$SRC/nqptp" && autoreconf -fi && ./configure --with-systemd-startup && make && sudo make install)
  sudo systemctl enable --now nqptp
  clone shairport-sync "$SHAIRPORT_REF"
  (cd "$SRC/shairport-sync" && autoreconf -fi && ./configure --sysconfdir=/etc --with-alsa --with-avahi \
     --with-ssl=openssl --with-soxr --with-airplay-2 --with-systemd-startup && make && sudo make install)
  setup_airplay
  shairport-sync -V
}

case $phase in base) base;; build) build;; *) base; build;; esac
