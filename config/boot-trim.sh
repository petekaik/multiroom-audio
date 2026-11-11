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

# Headless endpoint: no desktop. A Pi OS "with desktop" image boots to graphical.target and starts lightdm,
# accounts-daemon, plymouth and the GPU self-tests, ~20 s of CPU on a Zero. Harmless no-ops on a Lite image.
systemctl set-default multi-user.target 2>/dev/null || true
for u in lightdm accounts-daemon plymouth-start plymouth-quit plymouth-quit-wait glamor-test rp1-test; do
  systemctl disable "$u.service" 2>/dev/null || true
done
# multiroom-update owns apt (daily check, maintenance boot). The stock apt timers only compete for the single
# core at boot and cannot write to the read-only root anyway.
systemctl disable apt-daily.timer apt-daily-upgrade.timer 2>/dev/null || true

# Headless: drop the desktop GPU stack and unused on-board audio from the firmware config (-174 MB RAM on a
# Zero W with a desktop image, no measurable boot-time change). /boot/firmware stays writable with the overlay
# root, and the originals are kept as *.orig. Takes effect at the next reboot.
for d in /boot/firmware /boot; do
  [ -f "$d/config.txt" ] || continue
  cp -n "$d/config.txt" "$d/config.txt.orig"
  sed -i -e 's/^dtparam=audio=on/dtparam=audio=off/' \
         -e 's/^camera_auto_detect=1/camera_auto_detect=0/' \
         -e 's/^display_auto_detect=1/display_auto_detect=0/' \
         -e 's/^dtoverlay=vc4-kms-v3d/#dtoverlay=vc4-kms-v3d/' \
         -e '/^max_framebuffers=/d' -e '/^disable_fw_kms_setup=/d' "$d/config.txt"
  sed -i 's/ quiet splash plymouth.ignore-serial-consoles//' "$d/cmdline.txt" 2>/dev/null || true
  break
done
