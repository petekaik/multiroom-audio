#!/bin/bash
# Render alpine/overlay into the diskless-Alpine apkovl for one endpoint.
#
#   cp alpine/endpoint.env.example alpine/endpoint.env   # then edit it
#   alpine/render-overlay.sh [out.tar.gz]
#
# The per-device values are baked in at render time (Alpine diskless has no
# on-device configure step), so the tarball contains the Wi-Fi PSK. It is
# gitignored: do not commit or share it.
set -euo pipefail

DIR=$(cd "$(dirname "$0")" && pwd)
OVERLAY=$DIR/overlay
ENV_FILE=${ENDPOINT_ENV:-$DIR/endpoint.env}
OUT=${1:-$DIR/multiroom.apkovl.tar.gz}

die() { echo "render-overlay: $*" >&2; exit 1; }

[ -r "$ENV_FILE" ] ||
    die "no $ENV_FILE; copy endpoint.env.example and edit it"
# shellcheck disable=SC1090
. "$ENV_FILE"

DEVICE_NAME=${DEVICE_NAME:-}
DAC_CARD=${DAC_CARD:-Device}
SPOTIFY_BITRATE=${SPOTIFY_BITRATE:-160}
WIFI_SSID=${WIFI_SSID:-}
WIFI_PSK=${WIFI_PSK:-}
SSH_AUTHORIZED_KEY=${SSH_AUTHORIZED_KEY:-}

[ -n "$WIFI_SSID" ] || die "WIFI_SSID is empty in $ENV_FILE"
[ -n "$WIFI_PSK" ] || die "WIFI_PSK is empty in $ENV_FILE"
case $SPOTIFY_BITRATE in
    96 | 160 | 320) ;;
    *) die "SPOTIFY_BITRATE must be 96, 160 or 320" ;;
esac
for v in DEVICE_NAME DAC_CARD WIFI_SSID WIFI_PSK SSH_AUTHORIZED_KEY; do
    case ${!v} in
        *$'\n'*) die "$v must be a single line" ;;
    esac
done
for v in DEVICE_NAME DAC_CARD WIFI_SSID WIFI_PSK; do
    case ${!v} in
        *'"'*) die "$v must not contain double quotes" ;;
    esac
done
[ -n "$SSH_AUTHORIZED_KEY" ] ||
    echo "render-overlay: warning: SSH_AUTHORIZED_KEY is empty; no SSH login" >&2

# Safe in a sed replacement and inside the double-quoted wpa_supplicant values.
esc() { printf '%s' "$1" | sed 's/[\\&|]/\\&/g'; }

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
cp -a "$OVERLAY/." "$stage/"

# Runlevel membership. The package-provided init scripts (dbus, avahi-daemon,
# chronyd, sshd, wpa_supplicant, dhcpcd) come from the base image; the rest are
# in this overlay.
mkdir -p "$stage/etc/runlevels/boot" "$stage/etc/runlevels/default"
ln -sf ../../init.d/multiroom-prepare "$stage/etc/runlevels/boot/multiroom-prepare"
for s in dbus avahi-daemon chronyd sshd wpa_supplicant dhcpcd \
    nqptp shairport-sync librespot ready-chime; do
    ln -sf "../../init.d/$s" "$stage/etc/runlevels/default/$s"
done

render() {
    local f=$1
    sed -e "s|@DEVICE_NAME@|$(esc "$DEVICE_NAME")|g" \
        -e "s|@DAC_CARD@|$(esc "$DAC_CARD")|g" \
        -e "s|@SPOTIFY_BITRATE@|$(esc "$SPOTIFY_BITRATE")|g" \
        -e "s|@WIFI_SSID@|$(esc "$WIFI_SSID")|g" \
        -e "s|@WIFI_PSK@|$(esc "$WIFI_PSK")|g" \
        -e "s|@SSH_AUTHORIZED_KEY@|$(esc "$SSH_AUTHORIZED_KEY")|g" \
        "$f" >"$f.tmp"
    mv "$f.tmp" "$f"
}
# Snapshot the list first: rendering creates temporary files that find must
# not pick up halfway through the walk.
list=$(mktemp)
find "$stage" -type f -print0 >"$list"
while IFS= read -r -d '' f; do
    render "$f"
done <"$list"
rm -f "$list"

# An empty DEVICE_NAME means "use the hostname": shairport-sync's default when
# the name setting is absent.
if [ -z "$DEVICE_NAME" ]; then
    sed -i.bak '/^[[:space:]]*name = "";$/d' "$stage/etc/shairport-sync.conf"
    rm -f "$stage/etc/shairport-sync.conf.bak"
fi

left=$(find "$stage" -type f -exec grep -l -E '@[A-Z_]+@' {} + || true)
[ -z "$left" ] || die "unreplaced placeholders in:
$left"

# The chime WAVs are shared with the systemd build; copy them rather than
# keeping duplicate binaries in the overlay.
mkdir -p "$stage/usr/local/share/multiroom"
install -m 644 "$DIR/../config/ready.wav" "$stage/usr/local/share/multiroom/ready.wav"
install -m 644 "$DIR/../config/fail.wav" "$stage/usr/local/share/multiroom/fail.wav"

chmod 755 "$stage"/etc/init.d/* "$stage"/usr/local/bin/* \
    "$stage"/usr/local/libexec/multiroom/*
chmod 700 "$stage/root/.ssh"
chmod 600 "$stage/root/.ssh/authorized_keys" \
    "$stage/etc/wpa_supplicant/wpa_supplicant.conf"
chmod 440 "$stage/etc/sudoers.d/multiroom"

# The apkovl is extracted as root; make the entries root-owned even though the
# render usually runs as a normal user. Each tar spells the flags differently.
if [ "$(id -u)" -eq 0 ]; then
    chown -R 0:0 "$stage"
    tar -czf "$OUT" -C "$stage" etc root usr
elif tar --version 2>/dev/null | grep -q 'GNU tar'; then
    tar -czf "$OUT" --owner=0 --group=0 -C "$stage" etc root usr
elif tar --version 2>/dev/null | grep -qiE 'bsdtar|libarchive'; then
    tar -czf "$OUT" --uid 0 --gid 0 -C "$stage" etc root usr
else
    die "run as root, or use GNU tar/bsdtar, so the apkovl is root-owned"
fi

echo "render-overlay: wrote $OUT ($(du -h "$OUT" | cut -f1))"
