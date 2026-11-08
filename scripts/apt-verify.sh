#!/bin/bash
# Verify a published apt suite over https.
#
# usage: scripts/apt-verify.sh <base-url> <suite>
#
# Downloads InRelease, verifies its signature with gpgv against
# config/multiroom-archive.gpg, verifies Packages.gz against the SHA256 in
# InRelease, then HEADs every Filename and checks its SHA256. Any failure exits
# nonzero. Needs curl, gpgv, gzip and sha256sum (Linux) or shasum (macOS).
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=apt-lib.sh
. "$here/apt-lib.sh"

base=${1:-$APT_BASE_URL}
suite=${2:?usage: $0 [base-url] <suite>}
apt_check_suite "$suite"
base=${base%/}
key=${APT_PUBLIC_KEY:-$here/../config/multiroom-archive.gpg}
[ -f "$key" ] || apt_die "public key not found: $key"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

fetch() { curl -fsSL --retry 3 --retry-delay 5 -o "$2" "$base/$1"; }
sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum | awk '{ print $1 }'
  else
    shasum -a 256 | awk '{ print $1 }'
  fi
}

apt_say "verify $base suite $suite"
fetch "dists/$suite/InRelease" "$tmp/InRelease" || apt_die "cannot download InRelease"
if ! gpgv --keyring "$key" "$tmp/InRelease" 2>&1 |
  sed 's/^/gpgv: /' >&2; then
  apt_die "InRelease signature is not valid"
fi

# Use the clearsigned body, so the hashes below come from the signed text.
awk '
  /^-----BEGIN PGP SIGNED MESSAGE-----$/ { inmsg = 1; next }
  inmsg && !body && /^Hash:/ { next }
  inmsg && !body && /^$/ { body = 1; next }
  /^-----BEGIN PGP SIGNATURE-----$/ { exit }
  inmsg && body { print }
' "$tmp/InRelease" >"$tmp/Release"

# Verify every Packages.gz the signed Release lists. binary-armhf is required;
# binary-all is checked when present (older suites predate arch:all debs).
: >"$tmp/files"
for arch in "$APT_ARCH" "$APT_ALL_ARCH"; do
  rel="main/binary-$arch/Packages.gz"
  want=$(awk -v rel="$rel" '
    /^SHA256:/ { section = 1; next }
    section && /^[^ ]/ { exit }
    section && $3 == rel { print $1; exit }
  ' "$tmp/Release")
  if [ -z "$want" ]; then
    if [ "$arch" = "$APT_ARCH" ]; then
      apt_die "InRelease does not list $rel"
    fi
    apt_say "skip: InRelease does not list $rel"
    continue
  fi

  fetch "dists/$suite/$rel" "$tmp/Packages-$arch.gz" ||
    apt_die "cannot download $rel"
  got=$(sha256_of <"$tmp/Packages-$arch.gz")
  [ "$got" = "$want" ] || apt_die "SHA256 mismatch for $rel"
  gzip -dc "$tmp/Packages-$arch.gz" >"$tmp/Packages-$arch"

  # One "filename sha256" line per package stanza.
  awk -v RS='' '
    {
      n = split($0, line, "\n")
      f = ""; s = ""
      for (i = 1; i <= n; i++) {
        if (line[i] ~ /^Filename: /) f = substr(line[i], 11)
        if (line[i] ~ /^SHA256: /) s = substr(line[i], 9)
      }
      if (f != "") print f, s
    }
  ' "$tmp/Packages-$arch" >>"$tmp/files"
done
[ -s "$tmp/files" ] || apt_die "Packages lists no files"

while read -r rel sha; do
  [ -n "$rel" ] || continue
  curl -fsSIL --retry 3 --retry-delay 5 "$base/$rel" >/dev/null ||
    apt_die "missing $rel"
  got=$(curl -fsSL --retry 3 --retry-delay 5 "$base/$rel" | sha256_of)
  [ "$got" = "$sha" ] || apt_die "SHA256 mismatch for $rel"
  apt_say "ok: $rel"
done <"$tmp/files"

apt_say "verify: OK ($suite)"
