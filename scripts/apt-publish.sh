#!/bin/bash
# Publish .debs to one suite of the multiroom-audio apt repository.
#
# usage: scripts/apt-publish.sh <suite> <debs-dir> <apt-repo-checkout>
#
# For each .deb: copy it to pool/main/<letter>/<package>/, replace that
# package's line in suites/<suite>.txt, prune old pool files, then regenerate
# and sign dists/<suite>.
#
# A version must be strictly greater than the one already in the suite, so an
# accidental re-run of an old workflow cannot downgrade a device. Prints one
# comma-separated "package version" summary line on stdout (empty when every
# package is already current); progress goes to stderr.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=apt-lib.sh
. "$here/apt-lib.sh"

suite=${1:?usage: $0 <suite> <debs-dir> <apt-repo-checkout>}
debs=${2:?usage: $0 <suite> <debs-dir> <apt-repo-checkout>}
repo=${3:?usage: $0 <suite> <debs-dir> <apt-repo-checkout>}

apt_check_suite "$suite"
[ -d "$debs" ] || apt_die "not a directory: $debs"
[ -d "$repo" ] || apt_die "not a directory: $repo"
mkdir -p "$repo/pool/main" "$repo/suites" "$repo/dists"
file=$(apt_suite_file "$repo" "$suite")
: >>"$file"

published=()
while IFS= read -r deb; do
  [ -n "$deb" ] || continue
  pkg=$(dpkg-deb -f "$deb" Package)
  ver=$(dpkg-deb -f "$deb" Version)
  arch=$(dpkg-deb -f "$deb" Architecture)
  [ -n "$pkg" ] && [ -n "$ver" ] ||
    apt_die "cannot read Package/Version from $deb"
  [ "$arch" = "$APT_ARCH" ] || [ "$arch" = "$APT_ALL_ARCH" ] ||
    apt_die "$deb is $arch, expected $APT_ARCH or $APT_ALL_ARCH"

  cur=$(apt_suite_version "$repo" "$suite" "$pkg")
  if [ -n "$cur" ] && ! dpkg --compare-versions "$ver" gt "$cur"; then
    apt_say "skip $pkg $ver: $suite already has $cur"
    continue
  fi

  rel=$(apt_pool_path "$pkg" "$(basename "$deb")")
  mkdir -p "$repo/$(dirname "$rel")"
  cp -f "$deb" "$repo/$rel"

  tmp=$(mktemp)
  awk -F '\t' -v pkg="$pkg" '{
      base = $1
      sub(/.*\//, "", base)
      if (index(base, pkg "_") != 1) print
    }' "$file" >"$tmp"
  printf '%s\t%s\n' "$rel" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >>"$tmp"
  LC_ALL=C sort -t "$(printf '\t')" -k1,1 -o "$file" "$tmp"
  rm -f "$tmp"

  apt_say "publish $pkg $ver -> $suite"
  published+=("$pkg $ver")
done < <(find "$debs" -type f -name '*.deb' | LC_ALL=C sort)

if [ "${#published[@]}" -eq 0 ]; then
  apt_say "nothing newer to publish to $suite"
  exit 0
fi

apt_prune_pool "$repo"
apt_regenerate_suite "$repo" "$suite"

summary=
for p in "${published[@]}"; do
  summary=${summary:+$summary, }$p
done
printf '%s\n' "$summary"
