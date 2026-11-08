#!/bin/bash
# Offline check for scripts/bump-pins.sh: curl file:// fixtures, no network.
set -euo pipefail

DIR=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

fail() { echo "test-bump-pins: $*" >&2; exit 1; }

fixture_latest() { # repo tag
  local repo=$1 tag=$2
  mkdir -p "$tmp/api/repos/$repo/releases"
  printf '{"tag_name":"%s"}\n' "$tag" > "$tmp/api/repos/$repo/releases/latest"
}

# A file named `releases` makes /releases/latest fail, so bump-pins falls back
# to scanning the release list.
fixture_list() { # repo tag...
  local repo=$1
  shift
  mkdir -p "$tmp/api/repos/$repo"
  {
    for tag in "$@"; do
      printf '{"tag_name":"%s"},\n' "$tag"
    done
  } > "$tmp/api/repos/$repo/releases"
}

reset_pins() {
  cat > "$tmp/setup.sh" <<'EOF'
NQPTP_REF=1.2.8
SHAIRPORT_REF=5.6.1   # keep this comment
EOF
  cat > "$tmp/endpoint.env.example" <<'EOF'
LIBRESPOT_VERSION=0.8.0
EOF
}

run() {
  set +e
  out=$(SETUP="$tmp/setup.sh" ENDPOINT_EXAMPLE="$tmp/endpoint.env.example" \
    GITHUB_API="file://$tmp/api" bash "$DIR/scripts/bump-pins.sh" "$@" 2>&1)
  code=$?
  set -e
}

# librespot: plain latest. nqptp: latest is a prerelease, so the list is used.
# shairport-sync: 5.6.1 -> 5.6.10 exercises `sort -V`.
fixture_latest librespot-org/librespot v0.9.0
fixture_list mikebrady/nqptp v1.3.0-rc1 v1.2.9 v1.2.8
fixture_latest mikebrady/shairport-sync v5.6.10

reset_pins
run
[ "$code" = 10 ] || fail "expected exit 10, got $code: $out"
expected='librespot 0.8.0 -> 0.9.0
nqptp 1.2.8 -> 1.2.9
shairport-sync 5.6.1 -> 5.6.10'
[ "$out" = "$expected" ] || fail "unexpected output:
$out"
grep -qx 'LIBRESPOT_VERSION=0.9.0' "$tmp/endpoint.env.example" || fail "librespot pin not written"
grep -qx 'NQPTP_REF=1.2.9' "$tmp/setup.sh" || fail "nqptp pin not written"
grep -qx 'SHAIRPORT_REF=5.6.10   # keep this comment' "$tmp/setup.sh" ||
  fail "shairport pin/comment not preserved"

# A second run is a no-op.
run
[ "$code" = 0 ] || fail "expected exit 0 on the second run, got $code: $out"
[ -z "$out" ] || fail "second run should print nothing: $out"

# --dry-run reports but does not write.
reset_pins
run --dry-run
[ "$code" = 10 ] || fail "dry-run: expected exit 10, got $code"
grep -qx 'LIBRESPOT_VERSION=0.8.0' "$tmp/endpoint.env.example" ||
  fail "dry-run modified the file"

# API failure is exit 2.
run_with_bad_api() {
  set +e
  out=$(SETUP="$tmp/setup.sh" ENDPOINT_EXAMPLE="$tmp/endpoint.env.example" \
    GITHUB_API="file://$tmp/does-not-exist" bash "$DIR/scripts/bump-pins.sh" 2>&1)
  code=$?
  set -e
}
run_with_bad_api
[ "$code" = 2 ] || fail "API failure: expected exit 2, got $code: $out"

echo "test-bump-pins: OK"
