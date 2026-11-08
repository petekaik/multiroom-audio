#!/bin/sh
# Run ON the Pi as root: readonly-root.sh on|off|status
# Read-only root via Raspberry Pi OS overlay (overlayroot, tmpfs upper layer): safe against hard power cuts.
# Everything written after boot (logs, caches, apt, librespot credentials cache) lives in RAM and is
# dropped at reboot. /boot/firmware stays writable so this switch keeps working.
# To update or re-provision: `off`, reboot, do the work, `on`, reboot.
set -eu
case "${1:-status}" in
  on)  raspi-config nonint enable_overlayfs; echo "enabled. Reboot to apply: sudo reboot" ;;
  off) raspi-config nonint disable_overlayfs; echo "disabled. Reboot to apply: sudo reboot" ;;
  status)
    echo "root fs type now: $(findmnt -n -o FSTYPE /)  (overlay = read-only root active)"
    echo "configured: $([ "$(raspi-config nonint get_overlay_conf)" = 0 ] && echo on || echo off)" ;;
  *) echo "usage: $0 on|off|status" >&2; exit 2 ;;
esac
