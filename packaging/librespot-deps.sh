#!/bin/bash
# Patch librespot's Cargo.lock for advisories on the crates our build actually
# links, then print what is left. Run from inside a librespot checkout:
# build-debs.yml calls it before cargo build, watch-upstream.yml before it
# files the security issue, so both look at the same dependency graph.
#
# usage: packaging/librespot-deps.sh [target]
# The target defaults to arm-unknown-linux-gnueabihf. The feature set comes
# from `packaging/pins.sh librespot-features`, the same list the build uses.
#
# Writes the filtered `cargo audit` result to librespot-audit.json in the
# checkout; watch-upstream.yml copies it into the issue.
set -euo pipefail
[ -f Cargo.toml ] || { echo "librespot-deps: run inside a librespot checkout" >&2; exit 2; }

TARGET=${1:-arm-unknown-linux-gnueabihf}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
FEATURES=$(bash "$ROOT/packaging/pins.sh" librespot-features)
REPORT=librespot-audit.json

# Crates the shipped binary links: normal dependencies for the cross target
# with the build's features. Build-only and host (proc-macro) crates never
# enter the binary, so their advisories cannot ship.
built=$(cargo tree --target "$TARGET" --no-default-features \
  --features "$FEATURES" -e normal --prefix none | awk '{print $1}' | sort -u)

# Audit the whole lock file, keep only findings on built crates, write the
# same subset to $REPORT and leave one TSV line per finding in $rows.
audit_built() {
  local raw
  raw=$(mktemp)
  (cargo audit --json || true) > "$raw"
  python3 - "$raw" "$REPORT" "$built" <<'PY'
import json, sys

raw, report, built = sys.argv[1], sys.argv[2], set(sys.argv[3].split())
with open(raw, encoding="utf-8") as f:
    data = json.load(f)
vulns = data.get("vulnerabilities") or {}
items = [i for i in vulns.get("list") or []
         if (i.get("package") or {}).get("name") in built]
vulns["list"] = items
vulns["count"] = len(items)
with open(report, "w", encoding="utf-8") as f:
    json.dump(data, f)
for i in items:
    adv, pkg = i.get("advisory") or {}, i.get("package") or {}
    print("\t".join(str(x) for x in (
        adv.get("id", "?"), pkg.get("name", "?"), pkg.get("version", "?"),
        adv.get("title", ""), adv.get("url", ""))))
PY
  rm -f "$raw"
}

echo "librespot-deps: $TARGET, features: $FEATURES" >&2
rows=$(audit_built)
printf 'librespot-deps: %s advisory finding(s) in built crates\n' \
  "$(printf '%s\n' "$rows" | awk 'NF {n++} END {print n+0}')" >&2

# Newest semver-compatible release for each affected crate. No --precise:
# crossing a major needs a newer upstream librespot, so those stay reported.
while IFS=$'\t' read -r id name version title url; do
  [ -n "$name" ] || continue
  if cargo update -p "$name@$version" >/dev/null 2>&1; then
    echo "librespot-deps: updated $name $version" >&2
  fi
done <<< "$rows"

rows=$(audit_built)
if [ -z "$(printf '%s\n' "$rows" | sed '/^$/d')" ]; then
  echo "librespot-deps: no advisories left in the build graph" >&2
else
  echo "librespot-deps: remaining advisories in built crates:" >&2
  printf '%s\n' "$rows" | awk -F '\t' \
    '{printf "  %s %s %s: %s %s\n", $1, $2, $3, $4, $5}' >&2
fi
