#!/bin/bash
# Bump the pinned upstream components to their latest stable GitHub release.
#
# Pins rewritten in place:
#   NQPTP_REF, SHAIRPORT_REF     scripts/setup.sh
#   LIBRESPOT_VERSION default    config/endpoint.env.example
#
# "Stable" is the release GitHub marks latest, provided its tag contains none of
# dev/rc/alpha/beta. If it does, the release list is scanned instead and the
# highest tag by `sort -V` wins.
#
# usage: scripts/bump-pins.sh [--dry-run]
# exit:  0 = pins current, 10 = pins changed, 2 = API or pin lookup failure
# env:   GITHUB_TOKEN (optional; raises the API rate limit)
#        GITHUB_API (default https://api.github.com)
#        SETUP, ENDPOINT_EXAMPLE (override paths; used by the test)
set -euo pipefail

DIR=$(cd "$(dirname "$0")/.." && pwd)
SETUP=${SETUP:-$DIR/scripts/setup.sh}
EXAMPLE=${ENDPOINT_EXAMPLE:-$DIR/config/endpoint.env.example}
API=${GITHUB_API:-https://api.github.com}
UA=multiroom-audio-bump-pins
dry=0

case ${1:-} in
  '') ;;
  --dry-run) dry=1 ;;
  -h | --help) echo "usage: $0 [--dry-run]"; exit 0 ;;
  *) echo "usage: $0 [--dry-run]" >&2; exit 2 ;;
esac

for f in "$SETUP" "$EXAMPLE"; do
  [ -r "$f" ] || { echo "bump-pins: cannot read $f" >&2; exit 2; }
done

# Value of a KEY=VALUE line, minus any trailing comment/whitespace.
pin() {
  sed -n "s/^$1=//p" "$2" | sed -n '1p' |
    sed 's/[[:space:]]*#.*//; s/[[:space:]]*$//'
}

api_get() { # path
  local args=(-fsSL --max-time 20
    -H 'Accept: application/vnd.github+json'
    -H "User-Agent: $UA")
  if [ -n "${GITHUB_TOKEN:-}" ]; then
    args+=(-H "Authorization: Bearer $GITHUB_TOKEN")
  fi
  curl "${args[@]}" "$API$1"
}

banned() { # prerelease-looking tag?
  case $(printf '%s' "$1" | tr '[:upper:]' '[:lower:]') in
    *dev* | *rc* | *alpha* | *beta*) return 0 ;;
  esac
  return 1
}

tag_names() {
  sed -n 's/.*"tag_name":[[:space:]]*"\([^"]*\)".*/\1/p'
}

latest_tag() { # repo -> tag on stdout
  local repo=$1 json tag
  # A missing "latest" is expected on repos without releases; the list below
  # reports the real error if that fetch fails too.
  if json=$(api_get "/repos/$repo/releases/latest" 2>/dev/null); then
    tag=$(printf '%s\n' "$json" | tag_names | sed -n '1p')
    if [ -n "$tag" ] && ! banned "$tag"; then
      printf '%s\n' "$tag"
      return 0
    fi
  fi
  # No usable "latest": scan the release list and take the highest stable tag.
  json=$(api_get "/repos/$repo/releases") || return 1
  printf '%s\n' "$json" | tag_names |
    grep -Eiv '(dev|rc|alpha|beta)' |
    grep -E '^v?[0-9]' |
    sort -V |
    tail -n1
}

norm() { printf '%s' "$1" | sed 's/^v//'; }

is_newer() { # $2 is strictly newer than $1
  [ "$1" != "$2" ] &&
    [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n1)" = "$2" ]
}

set_pin() { # file key value
  local file=$1 key=$2 val=$3 tmp
  tmp=$(mktemp)
  # Replace only the value token, so a trailing comment survives.
  sed -E "s|^($key=)[^[:space:]]+|\1$val|" "$file" > "$tmp"
  cat "$tmp" > "$file"
  rm -f "$tmp"
}

names=() olds=() news=() files=() keys=()

check() { # name repo file key
  local name=$1 repo=$2 file=$3 key=$4 cur latest
  cur=$(pin "$key" "$file")
  if [ -z "$cur" ]; then
    echo "bump-pins: $key not found in $file" >&2
    return 1
  fi
  if ! latest=$(latest_tag "$repo"); then
    echo "bump-pins: GitHub API request failed for $repo" >&2
    return 1
  fi
  latest=$(norm "$latest")
  cur=$(norm "$cur")
  if [ -z "$latest" ]; then
    echo "bump-pins: no stable release found for $repo" >&2
    return 1
  fi
  if is_newer "$cur" "$latest"; then
    names+=("$name")
    olds+=("$cur")
    news+=("$latest")
    files+=("$file")
    keys+=("$key")
  fi
}

failed=0
check librespot librespot-org/librespot "$EXAMPLE" LIBRESPOT_VERSION || failed=1
check nqptp mikebrady/nqptp "$SETUP" NQPTP_REF || failed=1
check shairport-sync mikebrady/shairport-sync "$SETUP" SHAIRPORT_REF || failed=1
[ "$failed" = 0 ] || exit 2

[ "${#names[@]}" -gt 0 ] || exit 0

for i in "${!names[@]}"; do
  printf '%s %s -> %s\n' "${names[$i]}" "${olds[$i]}" "${news[$i]}"
  if [ "$dry" = 0 ]; then
    if ! set_pin "${files[$i]}" "${keys[$i]}" "${news[$i]}"; then
      echo "bump-pins: could not rewrite ${files[$i]}" >&2
      exit 2
    fi
  fi
done

exit 10
