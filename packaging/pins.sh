#!/bin/bash
# Read the pins and configure flags used by the on-device build.
# Single source of truth: scripts/setup.sh build() and config/endpoint.env
# (falling back to config/endpoint.env.example). CI and
# scripts/package-binaries.sh call this; no version is hard-coded here.
#
# usage: packaging/pins.sh nqptp-ref|shairport-ref|librespot-version|endpoint-version|librespot-features
#        packaging/pins.sh deb-version nqptp|shairport-sync|librespot|endpoint
#        packaging/pins.sh configure-flags nqptp|shairport-sync
#
# deb-version appends the CI run number, so apt always sees a higher version:
# <upstream>-<GITHUB_RUN_NUMBER>. Outside CI it prints <upstream>-0local.
set -euo pipefail

DIR=$(cd "$(dirname "$0")/.." && pwd)
SETUP=$DIR/scripts/setup.sh
ENDPOINT=${ENDPOINT_ENV:-$DIR/config/endpoint.env}
[ -r "$ENDPOINT" ] || ENDPOINT=$DIR/config/endpoint.env.example

pin() {
  sed -n "s/^$1=//p" "${2:-$SETUP}" | head -n1 |
    sed 's/[[:space:]]*#.*//; s/[[:space:]]*$//'
}

# Print the flags of the `./configure` invocation for project $1 in
# scripts/setup.sh build(). Continuation lines (trailing backslash) are joined
# first, then everything between "./configure " and the next "&&" is printed.
configure_flags() {
  awk -v proj="$1" '
    {
      while ($0 ~ /\\[[:space:]]*$/ && (getline nxt) > 0) {
        sub(/\\[[:space:]]*$/, "", $0)
        $0 = $0 " " nxt
      }
    }
    $0 ~ proj && /\.\/configure[[:space:]]/ {
      s = $0
      sub(/.*\.\/configure[[:space:]]+/, "", s)
      sub(/[[:space:]]*&&.*$/, "", s)
      print s
      exit
    }
  ' "$SETUP"
}

value() {
  local v=$1 what=$2
  if [ -z "$v" ]; then
    echo "pins: $what not found (looked in scripts/setup.sh and config/endpoint.env*)" >&2
    exit 1
  fi
  printf '%s\n' "$v"
}

case ${1:-} in
  nqptp-ref) value "$(pin NQPTP_REF)" NQPTP_REF ;;
  shairport-ref) value "$(pin SHAIRPORT_REF)" SHAIRPORT_REF ;;
  librespot-version)
    v=$(pin LIBRESPOT_VERSION "$ENDPOINT")
    [ -n "$v" ] || v=$(pin LIBRESPOT_VERSION "$DIR/config/endpoint.env.example")
    value "$v" LIBRESPOT_VERSION
    ;;
  endpoint-version)
    v=$(sed -n '1s/[[:space:]]*$//p' "$DIR/VERSION")
    value "$v" VERSION
    ;;
  deb-version)
    case ${2:-} in
      nqptp) v=$(pin NQPTP_REF) ;;
      shairport-sync) v=$(pin SHAIRPORT_REF) ;;
      librespot)
        v=$(pin LIBRESPOT_VERSION "$ENDPOINT")
        [ -n "$v" ] || v=$(pin LIBRESPOT_VERSION "$DIR/config/endpoint.env.example")
        ;;
      endpoint) v=$(sed -n '1s/[[:space:]]*$//p' "$DIR/VERSION") ;;
      *) echo "usage: $0 deb-version nqptp|shairport-sync|librespot|endpoint" >&2; exit 2 ;;
    esac
    v=$(value "$v" "upstream version for $2")
    printf '%s-%s\n' "${v#v}" "${GITHUB_RUN_NUMBER:-0local}"
    ;;
  configure-flags)
    case ${2:-} in
      nqptp | shairport-sync) value "$(configure_flags "$2")" "configure flags for $2" ;;
      *) echo "usage: $0 configure-flags nqptp|shairport-sync" >&2; exit 2 ;;
    esac
    ;;
  # The one feature list for the shipped binary: build-debs.yml builds with it
  # and packaging/librespot-deps.sh audits the same graph.
  librespot-features)
    printf '%s\n' 'rustls-tls-webpki-roots alsa-backend with-avahi'
    ;;
  *)
    echo "usage: $0 nqptp-ref|shairport-ref|librespot-version|endpoint-version|librespot-features|deb-version <pkg>|configure-flags <project>" >&2
    exit 2
    ;;
esac
