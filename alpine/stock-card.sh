#!/bin/bash
# Build a stock-Alpine (no multiroom) SD card tree to time its boot on a Pi Zero W.
# usage: stock-card.sh   (needs alpine/out/stock/wifi.env with WIFI_SSID= and WIFI_PSK=, gitignored)
# Then format an SD card FAT32 and copy the CONTENTS of alpine/out/stock/sd/ onto it.
set -euo pipefail
cd "$(dirname "$0")"
S=out/stock
[ -f "$S/wifi.env" ] || { echo "create $S/wifi.env with WIFI_SSID=... and WIFI_PSK=..." >&2; exit 1; }
# shellcheck disable=SC1091
. "$S/wifi.env"
case "$WIFI_SSID$WIFI_PSK" in *\"*|*\\*) echo "no quotes/backslashes in SSID/PSK" >&2; exit 1;; esac
[ -n "${WIFI_COUNTRY:-}" ] || WIFI_COUNTRY=FI
KEY=${SSH_PUBKEY:-$HOME/.ssh/id_ed25519.pub}

rm -rf "$S/sd" "$S/ovl"; cp -R "$S/card" "$S/sd"; O=$S/ovl
mkdir -p "$O"/etc/{apk,network,wpa_supplicant,runlevels/{sysinit,boot,default,shutdown}} "$O/root/.ssh"
echo alpinetest >"$O/etc/hostname"
printf 'auto lo\niface lo inet loopback\n\nauto wlan0\niface wlan0 inet dhcp\n' >"$O/etc/network/interfaces"
printf 'alpine-base openssh wpa_supplicant dhcpcd chrony\n' >"$O/etc/apk/world"
umask 077
printf 'country=%s\nctrl_interface=/var/run/wpa_supplicant\nnetwork={\n  ssid="%s"\n  psk="%s"\n}\n' \
  "$WIFI_COUNTRY" "$WIFI_SSID" "$WIFI_PSK" >"$O/etc/wpa_supplicant/wpa_supplicant.conf"
cp "$KEY" "$O/root/.ssh/authorized_keys"; chmod 700 "$O/root/.ssh"
# dhcpcd drives wlan0 directly (no ifupdown): wpa_supplicant + dhcpcd, no 'networking' service.
mkdir -p "$O/etc/conf.d"
printf 'wpa_supplicant_args="-i wlan0 -D nl80211"\n' >"$O/etc/conf.d/wpa_supplicant"
ln_() { ln -sf "/etc/init.d/$2" "$O/etc/runlevels/$1/$2"; }
# Empty marker: the initramfs then adds the stock sysinit/boot/shutdown services itself
# (incl. modloop, without which no kernel module - brcmfmac Wi-Fi - ever loads).
touch "$O/etc/.default_boot_services"
printf "brcmfmac\n" >"$O/etc/modules"
for s in wpa_supplicant dhcpcd sshd chronyd; do ln_ default $s; done
tar --uid 0 --gid 0 --numeric-owner -C "$O" -czf "$S/sd/alpinetest.apkovl.tar.gz" .
printf 'dtparam=audio=off\ndisable_splash=1\nboot_delay=0\ngpu_mem=16\n' >"$S/sd/usercfg.txt"
echo "ready: copy contents of $S/sd/ onto a FAT32 SD card"
