#!/bin/sh
# Trim boot time on a headless Pi Zero (single core: every unit that runs at boot delays the chime).
# Idempotent. Run as root, AFTER first-boot provisioning is done (cloud-init is only needed once).
set -e
# cloud-init: 4 units, ~45 s of CPU on a Zero. Only applies Pi Imager first-boot settings.
mkdir -p /etc/cloud && touch /etc/cloud/cloud-init.disabled
# Not useful on a headless Zero (no EEPROM, no keyboard/console, no disks to auto-mount).
for u in keyboard-setup console-setup rpi-eeprom-update udisks2 e2scrub_reap; do
  systemctl disable "$u.service" 2>/dev/null || true
done
systemctl disable man-db.timer e2scrub_all.timer 2>/dev/null || true
# NetworkManager's netplan generator runs several times per boot and slows down when this file is world-readable.
# Keep WiFi profiles in netplan (Pi Imager default): do NOT mask the netplan generator.
chmod 600 /usr/lib/netplan/*.yaml 2>/dev/null || true
