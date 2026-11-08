#!/bin/bash
# Provision a Raspberry Pi from a workstation: copy this repo over SSH and run
# setup.sh there. Run from anywhere; the repo is resolved from this script.
#
# usage: scripts/provision.sh <ssh-host> [phase]
#   phase = base | build | all (default: all, i.e. setup.sh with no argument)
#
# The repo lands in ~/multiroom-audio on the target. config/endpoint.env is
# copied when present locally, so edit it per device before provisioning.
set -euo pipefail

host=${1:?usage: $0 <ssh-host> [phase]}
phase=${2:-all}
case $phase in base | build | all) ;; *) echo "usage: $0 <ssh-host> [base|build|all]" >&2; exit 2 ;; esac
here=$(cd "$(dirname "$0")/.." && pwd)

if [ "$(ssh "$host" 'findmnt -n -o FSTYPE /')" = overlay ]; then
  echo "provision: $host has a read-only root (overlay). Run scripts/readonly-root.sh off there, reboot, retry." >&2
  exit 1
fi
rsync -a --exclude .git "$here/" "$host:multiroom-audio/"
ssh -t "$host" "cd multiroom-audio && ./scripts/setup.sh $phase"
