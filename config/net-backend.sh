#!/bin/bash
# usage: net-backend.sh nm|networkd     (run as root; takes effect at the next boot)
# networkd = systemd-networkd + wpa_supplicant@wlan0: ~20 s faster boot on a Zero W than NetworkManager.
# Safe to re-run. Needs a native NM keyfile for networkd (see scripts/wifi-to-keyfile.sh).
set -euo pipefail
mode=${1:-nm}
KEYFILE=/etc/NetworkManager/system-connections/wifi.nmconnection

to_nm() {
  systemctl disable net-fallback systemd-networkd systemd-networkd-wait-online wpa_supplicant@wlan0 >/dev/null 2>&1 || true
  systemctl enable NetworkManager NetworkManager-wait-online NetworkManager-dispatcher >/dev/null 2>&1 || true
  rm -f /etc/modules-load.d/multiroom-wifi.conf
  [ -L /etc/resolv.conf ] && ln -sf /run/NetworkManager/resolv.conf /etc/resolv.conf
  echo "network backend: NetworkManager"
}

to_networkd() {
  [ -r "$KEYFILE" ] || { echo "net-backend: no native NetworkManager keyfile $KEYFILE; run wifi-to-keyfile.sh first" >&2; exit 1; }
  local ssid psk cc pskv
  ssid=$(sed -n 's/^ssid=//p' "$KEYFILE" | head -1)
  psk=$(sed -n 's/^psk=//p' "$KEYFILE" | head -1)
  [ -n "$ssid" ] && [ -n "$psk" ] || { echo "net-backend: ssid/psk missing in $KEYFILE" >&2; exit 1; }
  case "$ssid$psk" in *\"* | *\\*) echo "net-backend: quote/backslash in ssid/psk unsupported" >&2; exit 1 ;; esac
  cc=$(iw reg get 2>/dev/null | sed -n 's/^country \([A-Z][A-Z]\).*/\1/p' | head -1); cc=${cc:-FI}
  # a 64-hex PSK is the raw key and must not be quoted; a passphrase must be
  if [[ $psk =~ ^[0-9a-fA-F]{64}$ ]]; then pskv=$psk; else pskv="\"$psk\""; fi
  (umask 077; printf 'ctrl_interface=DIR=/run/wpa_supplicant GROUP=netdev\ncountry=%s\nnetwork={\n  ssid="%s"\n  psk=%s\n  key_mgmt=WPA-PSK\n}\n' \
    "$cc" "$ssid" "$pskv" >/etc/wpa_supplicant/wpa_supplicant-wlan0.conf)
  printf '[Match]\nName=wlan0\n\n[Network]\nDHCP=ipv4\nIPv6AcceptRA=no\nLinkLocalAddressing=ipv6\n\n[DHCPv4]\nClientIdentifier=mac\n' >/etc/systemd/network/25-wlan0.network
  # Load the Wi-Fi driver ourselves: left to udev coldplug on a single core it arrives ~15 s late.
  printf 'brcmfmac\n' >/etc/modules-load.d/multiroom-wifi.conf
  install -d /etc/systemd/system/wpa_supplicant@wlan0.service.d
  printf '[Service]\nExecStartPost=/usr/sbin/iw dev wlan0 set power_save off\n' >/etc/systemd/system/wpa_supplicant@wlan0.service.d/powersave.conf
  # Safety net: no default route 2 min after boot -> start NetworkManager again (runtime only).
  printf '#!/bin/sh\nsleep 120\nip route | grep -q "^default" && exit 0\nsystemctl stop wpa_supplicant@wlan0 systemd-networkd 2>/dev/null\nsystemctl start NetworkManager\n' >/usr/local/bin/net-fallback
  chmod 755 /usr/local/bin/net-fallback
  printf '[Unit]\nDescription=Restore NetworkManager if networkd gets no route\nAfter=multi-user.target\n[Service]\nType=simple\nExecStart=/usr/local/bin/net-fallback\n[Install]\nWantedBy=multi-user.target\n' >/etc/systemd/system/net-fallback.service
  if ! dpkg -s systemd-resolved >/dev/null 2>&1; then
    DEBIAN_FRONTEND=noninteractive apt-get install -y systemd-resolved >/dev/null
  fi
  ln -sf /run/systemd/resolve/stub-resolv.conf /etc/resolv.conf
  systemctl disable NetworkManager NetworkManager-wait-online NetworkManager-dispatcher wpa_supplicant.service >/dev/null 2>&1 || true
  systemctl enable systemd-networkd systemd-networkd-wait-online systemd-resolved wpa_supplicant@wlan0 net-fallback >/dev/null 2>&1
  echo "network backend: systemd-networkd (country $cc); effective after reboot"
}

case $mode in
  nm) to_nm ;;
  networkd) to_networkd ;;
  *) echo "usage: $0 nm|networkd" >&2; exit 2 ;;
esac
