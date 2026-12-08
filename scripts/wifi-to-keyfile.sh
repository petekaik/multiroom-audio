#!/bin/sh
# Run ON the Pi as root. Moves the Imager/netplan WiFi profile to a native NetworkManager keyfile
# (saves ~25 s of boot: netplan generate no longer runs for it). The password is never printed.
# Tested on Raspberry Pi OS trixie, Pi Zero W. Keep an SD-card reader handy the first time.
# Reversible: the netplan file is moved to /root/netplan-backup, move it back to /etc/netplan to undo.
set -eu
src=$(find /run/NetworkManager/system-connections -maxdepth 1 \
  -name 'netplan-wlan0-*.nmconnection' 2>/dev/null | head -1)
[ -n "$src" ] || { echo "no netplan WiFi profile found (already converted?)"; exit 0; }
dst=/etc/NetworkManager/system-connections/wifi.nmconnection
sed -e 's/^id=.*/id=wifi/' -e "s/^uuid=.*/uuid=$(cat /proc/sys/kernel/random/uuid)/" "$src" > "$dst"
sed -i '/^\[connection\]/a autoconnect-priority=10' "$dst"
chmod 600 "$dst"; chown root:root "$dst"
nmcli connection reload
echo "Native profile installed. Reboot and confirm: nmcli -t -f NAME,DEVICE connection show --active  (expect wifi:wlan0)"
echo "Then run again with: $0 --finish   to move the netplan file aside."
if [ "${1:-}" = "--finish" ]; then
  mkdir -p /root/netplan-backup && chmod 700 /root/netplan-backup
  mv /etc/netplan/90-NM-*.yaml /root/netplan-backup/ && nmcli connection reload
fi
