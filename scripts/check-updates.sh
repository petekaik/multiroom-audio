#!/bin/bash
# Compare the component refs pinned in scripts/setup.sh with the latest upstream
# GitHub release. Read-only: reports, never clones, builds or installs.
#
# Exit: 0 = all current, 1 = update available, 2 = check failed (network/API/pin missing).
# Env:  SETUP=path (default: ../scripts/setup.sh relative to this script)
#       ENDPOINT_ENV=path (default: ../config/endpoint.env, else the example)
#       GITHUB_TOKEN (optional; unauthenticated is enough for 3 requests/day)
set -euo pipefail

DIR=$(cd "$(dirname "$0")/.." && pwd)
SETUP=${SETUP:-$DIR/scripts/setup.sh}
API=${GITHUB_API:-https://api.github.com}
UA=multiroom-audio-check-updates

case ${1:-} in
  -h | --help) echo "usage: [SETUP=path] [ENDPOINT_ENV=path] [GITHUB_TOKEN] $0"; exit 0 ;;
esac

[ -r "$SETUP" ] || { echo "check-updates: cannot read $SETUP" >&2; exit 2; }

ENDPOINT=${ENDPOINT_ENV:-$DIR/config/endpoint.env}
[ -r "$ENDPOINT" ] || ENDPOINT=$DIR/config/endpoint.env.example

# Value of a KEY=VALUE line, minus any trailing comment/whitespace.
pin() {
  sed -n "s/^$1=//p" "${2:-$SETUP}" | head -n1 |
    sed 's/[[:space:]]*#.*//; s/[[:space:]]*$//'
}

# librespot is pinned by LIBRESPOT_VERSION in the per-device config.
librespot_cur=$(pin LIBRESPOT_VERSION "$ENDPOINT")
[ -n "$librespot_cur" ] ||
  librespot_cur=$(pin LIBRESPOT_VERSION "$DIR/config/endpoint.env.example")

latest_tag() {
  local repo=$1 json args=(
    -fsSL --max-time 20
    -H 'Accept: application/vnd.github+json'
    -H "User-Agent: $UA"
  )
  if [ -n "${GITHUB_TOKEN:-}" ]; then
    args+=(-H "Authorization: Bearer $GITHUB_TOKEN")
  fi
  json=$(curl "${args[@]}" "$API/repos/$repo/releases/latest") || return 1
  printf '%s\n' "$json" |
    sed -n 's/.*"tag_name":[[:space:]]*"\([^"]*\)".*/\1/p' | head -n1
}

# 0 if version $1 is older than $2, 1 otherwise. Dot-separated numeric parts.
behind() {
  awk -v a="$1" -v b="$2" 'BEGIN {
    na = split(a, A, "."); nb = split(b, B, ".")
    for (i = 1; i <= na || i <= nb; i++) {
      if ((A[i]+0) < (B[i]+0)) exit 0
      if ((A[i]+0) > (B[i]+0)) exit 1
    }
    exit 1
  }'
}

failed=0
stale=0

check() {
  local name=$1 repo=$2 cur=$3 latest
  if [ -z "$cur" ]; then
    printf '??    %-15s pin not found in %s\n' "$name" "$SETUP" >&2
    failed=1
    return
  fi
  latest=$(latest_tag "$repo" || true)
  if [ -z "$latest" ]; then
    printf '??    %-15s could not query github.com/%s/releases\n' "$name" "$repo" >&2
    failed=1
    return
  fi
  cur=${cur#v}
  latest=${latest#v}
  if behind "$cur" "$latest"; then
    printf 'STALE %-15s %s -> %s   https://github.com/%s/releases\n' \
      "$name" "$cur" "$latest" "$repo"
    stale=1
  else
    printf 'ok    %-15s %s\n' "$name" "$cur"
  fi
}

check librespot librespot-org/librespot "$librespot_cur"
check nqptp mikebrady/nqptp "$(pin NQPTP_REF)"
check shairport-sync mikebrady/shairport-sync "$(pin SHAIRPORT_REF)"

if [ "$failed" = 1 ]; then exit 2; fi
if [ "$stale" = 1 ]; then exit 1; fi
exit 0
