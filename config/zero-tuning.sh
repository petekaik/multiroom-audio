#!/bin/sh
# Free CPU on the Zero and stop WiFi power-save stutter. Idempotent.
# multiroom-configure applies the DAC volume (amixer + alsactl store) itself.
# The WiFi setting is read when NetworkManager starts, i.e. at the next boot:
# restarting it from a package postinst would drop the SSH session running apt.
set -e
systemctl disable --now bluetooth ModemManager 2>/dev/null || true
systemctl --global mask pulseaudio.socket pulseaudio.service 2>/dev/null || true
printf '[connection]\nwifi.powersave = 2\n' > /etc/NetworkManager/conf.d/wifi-powersave-off.conf
