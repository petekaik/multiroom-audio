#!/bin/bash
# Promote canary entries to stable in the multiroom-audio apt repository.
#
# usage: scripts/apt-promote.sh <apt-repo-checkout> [--min-age-days N]
#
# An entry is promoted when stable lists a different, older version of the same
# package and the canary entry's published-at is at least N days old. The
# default N=0 means "old enough now". Pool files already exist, so only
# suites/stable.txt and dists/stable are rewritten and signed.
#
# Prints one comma-separated "package version" summary line on stdout (empty
# when there is nothing to promote); progress goes to stderr.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=apt-lib.sh
. "$here/apt-lib.sh"

repo=${1:?usage: $0 <apt-repo-checkout> [--min-age-days N]}
shift

min_age=0
while [ "$#" -gt 0 ]; do
  case $1 in
    --min-age-days)
      [ "$#" -ge 2 ] || apt_die "--min-age-days needs a value"
      min_age=$2
      shift 2
      ;;
    -h | --help)
      sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *) apt_die "unknown option: $1" ;;
  esac
done
case $min_age in
  '' | *[!0-9]*) apt_die "--min-age-days must be a non-negative integer" ;;
esac

[ -d "$repo" ] || apt_die "not a directory: $repo"
canary=$(apt_suite_file "$repo" canary)
stable=$(apt_suite_file "$repo" stable)
[ -f "$canary" ] || apt_die "no $canary (publish canary first)"

tmp=$(mktemp)
trap 'rm -f "$tmp" "$tmp.new"' EXIT
if [ -f "$stable" ]; then cp "$stable" "$tmp"; fi

now=$(date -u +%s)
promoted=()
while IFS=$'\t' read -r rel at; do
  [ -n "$rel" ] || continue
  pkg=$(apt_package_of "$rel")
  new_ver=$(apt_version_of "$rel")

  cur=$(awk -F '\t' -v pkg="$pkg" '{
      base = $1
      sub(/.*\//, "", base)
      if (index(base, pkg "_") == 1) { print $1; exit }
    }' "$tmp")
  if [ "$cur" = "$rel" ]; then continue; fi
  if [ -n "$cur" ]; then
    cur_ver=$(apt_version_of "$cur")
    if ! dpkg --compare-versions "$new_ver" gt "$cur_ver"; then
      apt_say "skip $pkg $new_ver: stable has $cur_ver"
      continue
    fi
  fi

  if [ "$min_age" -gt 0 ]; then
    [ -n "$at" ] || {
      apt_say "skip $rel: no published-at"
      continue
    }
    ts=$(date -u -d "$at" +%s 2>/dev/null) || {
      apt_say "skip $rel: cannot parse published-at '$at'"
      continue
    }
    if [ $((now - ts)) -lt $((min_age * 86400)) ]; then
      apt_say "skip $pkg $new_ver: younger than $min_age day(s)"
      continue
    fi
  fi

  awk -F '\t' -v pkg="$pkg" '{
      base = $1
      sub(/.*\//, "", base)
      if (index(base, pkg "_") != 1) print
    }' "$tmp" >"$tmp.new"
  printf '%s\t%s\n' "$rel" "$at" >>"$tmp.new"
  LC_ALL=C sort -t "$(printf '\t')" -k1,1 -o "$tmp.new" "$tmp.new"
  mv "$tmp.new" "$tmp"

  apt_say "promote $pkg $new_ver -> stable"
  promoted+=("$pkg $new_ver")
done <"$canary"

if [ "${#promoted[@]}" -eq 0 ]; then
  apt_say "stable is current"
  exit 0
fi

mv "$tmp" "$stable"
apt_regenerate_suite "$repo" stable

summary=
for p in "${promoted[@]}"; do
  summary=${summary:+$summary, }$p
done
printf '%s\n' "$summary"
