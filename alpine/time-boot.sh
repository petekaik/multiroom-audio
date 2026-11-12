#!/bin/bash
# Automatic boot timing: no need to sync with power-on. Watches the LAN for a Raspberry Pi
# (OUI) that was not there before, ssh's in as soon as it answers, and reports the Pi's own
# /proc/uptime at that moment (= seconds since kernel start; firmware adds ~4-6 s).
# usage: time-boot.sh [user]   (default user root; use pi for Raspberry Pi OS)
U=${1:-root}; MAXW=${MAXW:-420}
IF=$(route -n get default | awk '/interface:/{print $2}'); IP=$(ipconfig getifaddr "$IF"); NET=${IP%.*}
SSH="ssh -o BatchMode=yes -o ConnectTimeout=2 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR"
oui='^(b8:27:eb|dc:a6:32|e4:5f:01|d8:3a:dd|2c:cf:67|28:cd:c1)'
sweep() { seq 1 254 | xargs -P 120 -I{} ping -c1 -t1 "$NET.{}" >/dev/null 2>&1; }
pis() { arp -an | awk '!/incomplete/{gsub(/[()]/,"",$2); n=split($4,m,":"); for(i=1;i<=n;i++) if(length(m[i])==1) m[i]="0" m[i]; printf "%s %s:%s:%s:%s:%s:%s\n",$2,m[1],m[2],m[3],m[4],m[5],m[6]}' | grep -iE " (b8:27:eb|dc:a6:32|e4:5f:01|d8:3a:dd|2c:cf:67|28:cd:c1)"; }
sweep; BASE=$(pis | awk '{print $1}' | sort); echo "baseline Pis on LAN: ${BASE:-none}"
echo "watching $NET.0/24 for up to ${MAXW}s - power the Pi on now"
T0=$(date +%s)
while [ $(( $(date +%s) - T0 )) -lt "$MAXW" ]; do
  sweep
  for ip in $(pis | awk '{print $1}' | sort | comm -13 <(echo "$BASE") -); do
    echo "$(( $(date +%s) - T0 ))s: new Pi at $ip (first seen on LAN)"
    if out=$($SSH "$U@$ip" 'cat /proc/uptime; free -m | sed -n 2p; hostname; uname -r' 2>&1); then
      echo "$(( $(date +%s) - T0 ))s since watch start: ssh OK"; echo "$out"
      $SSH "$U@$ip" 'dmesg 2>/dev/null | grep -iE "brcmfmac|wlan0|link becomes ready" | head -6; rc-status -a 2>/dev/null | head -20; systemd-analyze 2>/dev/null | head -1'
      exit 0
    fi
  done
  sleep 1
done
echo "timed out; Pis seen: $(pis)"; exit 1
