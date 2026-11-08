#!/bin/bash
# Update one endpoint with the .debs built by .github/workflows/build-debs.yml.
# Run from the workstation; <ssh-host> is an alias from ~/.ssh/config.
#
# usage: scripts/update-endpoint.sh <ssh-host> [--debs <dir>] [--run <run-id>]
#                                   [--keep-writable]
#
#   --debs <dir>     use local multiroom-*.deb files instead of downloading
#   --run <run-id>   download the artifacts of this CI run (default: the latest
#                    successful build-debs run on the default branch)
#   --keep-writable  leave the root writable even if it was read-only before
#
# The whole update is one command: fetch debs, disable the overlay root if it
# is on, back up the installed binaries to ~/binaries-backup/<timestamp>/,
# install, restart and health-check the services. A failed health check
# restores the backup, leaves the root writable and exits nonzero. Only a
# successful update re-enables the overlay and reboots.
#
# Needs: gh (logged in) unless --debs is given; SSH key auth; sudo on the Pi.
# When run from a terminal, ssh allocates a tty so sudo can ask for a password.
set -euo pipefail

prog=update-endpoint
say() { printf '==> %s\n' "$*"; }
die() {
  printf '%s: %s\n' "$prog" "$*" >&2
  exit 1
}
usage() {
  cat <<EOF
usage: $0 <ssh-host> [--debs <dir>] [--run <github-run-id>] [--keep-writable]

  <ssh-host>       host alias from ~/.ssh/config
  --debs <dir>     install multiroom-*.deb found under <dir> (recursive)
  --run <id>       download the debs of this build-debs workflow run
  --keep-writable  do not re-enable the read-only root after a success

Without --debs, the artifacts come from --run, or from the latest successful
build-debs run on the default branch.
EOF
}

host=
debs_dir=
run_id=
keep_writable=no

while [ "$#" -gt 0 ]; do
  case $1 in
    --debs)
      [ "$#" -ge 2 ] || die "--debs needs a directory"
      debs_dir=$2
      shift 2
      ;;
    --run)
      [ "$#" -ge 2 ] || die "--run needs a run id"
      run_id=$2
      shift 2
      ;;
    --keep-writable)
      keep_writable=yes
      shift
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    -*)
      die "unknown option: $1 (try --help)"
      ;;
    *)
      if [ -n "$host" ]; then die "only one <ssh-host> is supported"; fi
      host=$1
      shift
      ;;
  esac
done

[ -n "$host" ] || { usage >&2; exit 2; }
if [ -n "$debs_dir" ] && [ -n "$run_id" ]; then
  die "--debs and --run are mutually exclusive"
fi

root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# A tty lets sudo prompt on the Pi. Without one (CI), passwordless sudo is
# required; key authentication is required for the reboot polling either way.
if [ -t 0 ]; then
  ssh_t() { ssh -t "$@"; }
else
  ssh_t() { ssh "$@"; }
fi

# ---------------------------------------------------------------- debs

deb_files=()
if [ -n "$debs_dir" ]; then
  [ -d "$debs_dir" ] || die "not a directory: $debs_dir"
  src=$debs_dir
else
  command -v gh >/dev/null 2>&1 ||
    die "gh is required to download artifacts; use --debs <dir> instead"
  remote=$(git -C "$root" remote get-url origin 2>/dev/null || true)
  repo=$(printf '%s\n' "$remote" |
    sed -E 's#^git@[^:]+:##; s#^ssh://[^/]+/##; s#^https?://[^/]+/##; s#\.git$##')
  [ -n "$repo" ] || die "cannot derive owner/repo from git remote origin"

  if [ -z "$run_id" ]; then
    say "looking up the latest successful build-debs run on the default branch"
    branch=$(gh repo view "$repo" --json defaultBranchRef --jq '.defaultBranchRef.name') ||
      die "gh repo view failed for $repo"
    run_id=$(gh run list -R "$repo" --workflow build-debs.yml --branch "$branch" \
      --status success --limit 1 --json databaseId --jq '.[0].databaseId') ||
      die "gh run list failed for $repo"
  fi
  [ -n "$run_id" ] && [ "$run_id" != null ] ||
    die "no successful build-debs run found for $repo"

  say "downloading debs from run $run_id ($repo)"
  gh run download "$run_id" -R "$repo" -D "$tmp/debs" ||
    die "gh run download failed"
  src=$tmp/debs
fi

# Recursive so both a flat --debs dir and a gh download (one subdir per
# artifact) work. No -maxdepth: BSD find on macOS does not have it.
while IFS= read -r f; do deb_files+=("$f"); done < <(
  find "$src" -type f -name 'multiroom-*.deb' | sort
)
[ "${#deb_files[@]}" -gt 0 ] ||
  die "no multiroom-*.deb found under $src"

remote_debs=()
pkg_names=
for f in "${deb_files[@]}"; do
  remote_debs+=("/tmp/$(basename "$f")")
  pkg_names="$pkg_names $(basename "$f")"
done
say "packages:$pkg_names"

# ---------------------------------------------------------------- versions

versions() {
  ssh -o ConnectTimeout=10 "$host" 'sh -s' <<'EOF'
for b in librespot shairport-sync nqptp; do
  case $b in
    librespot) v=$(/usr/local/bin/librespot --version 2>/dev/null | awk 'NR==1{print $2}') ;;
    shairport-sync) v=$(/usr/local/bin/shairport-sync -V 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n1) ;;
    nqptp) v=$(timeout 5 /usr/local/bin/nqptp --version 2>/dev/null | awk 'NR==1{print $NF}') ;;
  esac
  printf '%s=%s\n' "$b" "${v:-?}"
done
EOF
}

format_versions() {
  awk -F= '
    NR == FNR { old[$1] = $2; next }
    {
      was = ($1 in old ? old[$1] : "?")
      printf "%s%s %s", (n++ ? ", " : ""), $1,
        (was == $2 ? $2 : was " -> " $2)
    }' "$1" "$2"
}

# ---------------------------------------------------------------- ssh / root

say "checking $host"
fs=$(ssh -o ConnectTimeout=10 "$host" 'findmnt -n -o FSTYPE /') ||
  die "cannot ssh to $host"
say "root filesystem: $fs"

was_overlay=no
if [ "$fs" = overlay ]; then was_overlay=yes; fi

versions >"$tmp/old_versions" || die "cannot read installed versions on $host"

wait_root() { # wait_root overlay|writable, up to 5 minutes
  local want=$1 t=0 got
  while [ "$t" -lt 300 ]; do
    if got=$(ssh -o ConnectTimeout=5 -o BatchMode=yes "$host" \
      'findmnt -n -o FSTYPE /' 2>/dev/null); then
      case $want in
        overlay) [ "$got" = overlay ] && return 0 ;;
        writable) [ -n "$got" ] && [ "$got" != overlay ] && return 0 ;;
      esac
    fi
    sleep 5
    t=$((t + 5))
  done
  return 1
}

wait_services() { # all three units active, up to 60 s
  local t=0
  while [ "$t" -lt 60 ]; do
    if ssh -o ConnectTimeout=5 -o BatchMode=yes "$host" \
      'systemctl is-active --quiet nqptp &&
       systemctl is-active --quiet shairport-sync &&
       systemctl is-active --quiet librespot' 2>/dev/null; then
      return 0
    fi
    sleep 5
    t=$((t + 5))
  done
  return 1
}

if [ "$was_overlay" = yes ]; then
  say "read-only root is active; disabling it for the update"
  scp -q "$root/scripts/readonly-root.sh" "$host:/tmp/readonly-root.sh" ||
    die "could not copy readonly-root.sh to $host"
  ssh_t "$host" 'sudo sh -c "sh /tmp/readonly-root.sh off && systemctl reboot"' || true
  say "waiting for $host to reboot with a writable root (up to 5 min)"
  wait_root writable ||
    die "$host did not come back writable; read-only root may still be on"
  say "root is writable again"
fi

# ---------------------------------------------------------------- apply on the Pi

ts=$(date +%Y%m%d-%H%M%S)
apply="$tmp/multiroom-update-apply.sh"
cat >"$apply" <<'REMOTE'
#!/bin/sh
# Generated by scripts/update-endpoint.sh; runs on the Pi as the login user
# (sudo is called for the privileged steps).
set -eu
ts=$1
shift
[ "$#" -gt 0 ] || { echo "FAIL: no package paths given" >&2; exit 2; }
backup="$HOME/binaries-backup/$ts"
mkdir -p "$backup"
for b in librespot shairport-sync nqptp; do
  if [ -e "/usr/local/bin/$b" ]; then cp -a "/usr/local/bin/$b" "$backup/"; fi
done
echo "backup: $backup"

restore() {
  echo "restoring previous binaries from $backup"
  for b in librespot shairport-sync nqptp; do
    if [ -e "$backup/$b" ]; then sudo cp -a "$backup/$b" "/usr/local/bin/$b"; fi
  done
  sudo systemctl restart nqptp shairport-sync librespot || true
}

echo "installing: $*"
if ! sudo apt-get install -y "$@"; then
  echo "FAIL: apt-get install failed"
  restore
  exit 1
fi

sudo systemctl restart nqptp shairport-sync librespot
sleep 8

fails=0
for s in nqptp shairport-sync librespot; do
  if systemctl is-active --quiet "$s"; then
    echo "ok: $s active"
  else
    echo "FAIL: $s is not active"
    fails=1
  fi
done

v=$(shairport-sync -V 2>&1 || true)
if printf '%s\n' "$v" | grep -q 'AirPlay2'; then
  echo "ok: shairport-sync $(printf '%s\n' "$v" | head -n1)"
else
  echo "FAIL: shairport-sync -V does not mention AirPlay2"
  fails=1
fi

if v=$(librespot --version 2>&1); then
  echo "ok: $v"
else
  echo "FAIL: librespot --version failed"
  fails=1
fi

if command -v avahi-browse >/dev/null 2>&1; then
  name=$(sed -n 's/^[[:space:]]*name[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' \
    /etc/shairport-sync.conf 2>/dev/null | head -n1)
  [ -n "$name" ] || name=$(hostname)
  if timeout 15 avahi-browse -rt _airplay._tcp 2>/dev/null | grep -qF -- "$name"; then
    echo "ok: mDNS advertises $name"
  else
    echo "FAIL: mDNS does not advertise $name"
    fails=1
  fi
else
  echo "skip: avahi-browse missing; mDNS check skipped"
fi

if [ "$fails" -ne 0 ]; then
  echo "FAIL: health check failed"
  restore
  exit 1
fi

rm -f "$@"
echo "ok: update applied"
REMOTE

say "uploading packages and applying the update"
scp -q "${deb_files[@]}" "$apply" "$host:/tmp/" ||
  die "could not copy the debs to $host"

# The remote script is a file, so sudo's password prompt (if any) reads the
# terminal instead of competing with a script on stdin.
remote_cmd="bash /tmp/multiroom-update-apply.sh $(printf '%q ' "$ts" "${remote_debs[@]}")"
if ! ssh_t "$host" "$remote_cmd" 2>&1 | tee "$tmp/apply.log"; then
  printf '%s: update FAILED on %s\n' "$prog" "$host" >&2
  if [ "$was_overlay" = yes ]; then
    printf '  the root was left writable and the overlay is not re-enabled;\n' >&2
    printf '  the log above says whether the previous binaries were restored.\n' >&2
    printf '  after investigating: scp scripts/readonly-root.sh %s:/tmp/ && ssh -t %s "sudo sh /tmp/readonly-root.sh on && sudo reboot"\n' \
      "$host" "$host" >&2
  fi
  exit 1
fi

versions >"$tmp/new_versions" || die "cannot read versions after the update"
summary=$(format_versions "$tmp/old_versions" "$tmp/new_versions")

# ---------------------------------------------------------------- restore overlay

if [ "$was_overlay" = yes ] && [ "$keep_writable" = no ]; then
  say "re-enabling the read-only root"
  scp -q "$root/scripts/readonly-root.sh" "$host:/tmp/readonly-root.sh" ||
    die "could not copy readonly-root.sh to $host"
  ssh_t "$host" 'sudo sh -c "sh /tmp/readonly-root.sh on && systemctl reboot"' || true
  say "waiting for $host to reboot with the overlay root (up to 5 min)"
  wait_root overlay ||
    die "$host did not come back with an overlay root; check it by hand"
  wait_services ||
    die "$host came back but not all services are active; check it by hand"
elif [ "$was_overlay" = yes ]; then
  say "left writable (--keep-writable)"
fi

printf '%s: %s updated: %s\n' "$prog" "$host" "$summary"
