#!/bin/sh
# Free CPU on the Zero and stop WiFi power-save stutter.
set -e
systemctl disable --now bluetooth ModemManager 2>/dev/null || true
systemctl --global mask pulseaudio.socket pulseaudio.service 2>/dev/null || true
printf '[connection]\nwifi.powersave = 2\n' > /etc/NetworkManager/conf.d/wifi-powersave-off.conf
# USB DAC hardware volume; persisted with alsactl store.
amixer -c @DAC_CARD@ sset @DAC_MIXER@ @DAC_VOLUME@% >/dev/null && alsactl store
