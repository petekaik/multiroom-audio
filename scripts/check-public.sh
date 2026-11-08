#!/bin/bash
# Fail if a tracked file contains private network details or credentials.
# Run from anywhere in the repo. config/endpoint.env is untracked by design.
set -euo pipefail
cd "$(dirname "$0")/.."

# This script necessarily contains the patterns it looks for; skip it.
EXCLUDE=':!scripts/check-public.sh'
fail=0

scan() {
  local what=$1 pat=$2 allow=${3:-} hits
  hits=$(git grep -nIiE -e "$pat" -- . "$EXCLUDE" || true)
  if [ -n "$allow" ] && [ -n "$hits" ]; then
    # Allow-list placeholder-only hits, e.g. <hostname>.local in the docs, or
    # the GitHub Actions token expression used by CI.
    hits=$(printf '%s\n' "$hits" | grep -vE -- "$allow" || true)
  fi
  if [ -n "$hits" ]; then
    printf 'check-public: %s\n%s\n\n' "$what" "$hits"
    fail=1
  fi
}

scan 'private IPv4 address' \
  '(^|[^0-9.])(10\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}|192\.168\.[0-9]{1,3}\.[0-9]{1,3}|172\.(1[6-9]|2[0-9]|3[01])\.[0-9]{1,3}\.[0-9]{1,3})([^0-9.]|$)'
# Assignment forms only: documentation may name the field ("WiFi SSID/password").
# [^A-Za-z0-9] lets WIFI_SSID, WPA_PSK and WIFI_PASSWORD match.
scan 'WiFi network name'   '(^|[^A-Za-z0-9])ssid[[:space:]]*[=:]'
scan 'WiFi password'       '(^|[^A-Za-z0-9])wifi[ _-]?passw(or)?d[[:space:]]*[=:]'
scan 'WiFi PSK'            '(^|[^A-Za-z0-9])psk[[:space:]]*[=:]'
scan 'wpa_passphrase'      'wpa_passphrase'
scan 'password assignment' '(^|[^A-Za-z0-9])passw(or)?d[[:space:]]*[=:]'
scan 'credential assignment' '(api[_-]?key|secret)[[:space:]]*[=:]'
scan 'credential assignment' '(^|[^A-Za-z0-9])token[[:space:]]*[=:]' 'GITHUB_TOKEN:-|github\.token'
scan 'AWS access key'      'AKIA[0-9A-Z]{16}'
scan 'private key header'  'BEGIN [A-Z ]*PRIVATE KEY'
scan 'provider token'      '(ghp|gho|ghs|ghu|github_pat|xox[baprs])_[A-Za-z0-9_-]{16,}'
scan 'API key'             '(^|[^A-Za-z0-9])sk-[A-Za-z0-9_-]{20,}'
scan 'local hostname' \
  '(^|[^A-Za-z0-9._-])([A-Za-z0-9][A-Za-z0-9-]*\.local)([^A-Za-z0-9._-]|$)' \
  '<hostname>.local'

if [ "$fail" != 0 ]; then
  echo 'check-public: FAIL' >&2
  exit 1
fi
echo 'check-public: OK'
