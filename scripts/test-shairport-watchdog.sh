#!/bin/bash
# Local checks for config/shairport-watchdog.
#
# Runs the watchdog with stub systemctl, avahi-browse, timeout, sleep and
# logger commands on PATH, so it is exercised without systemd or avahi.
set -euo pipefail

DIR=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

fail() {
  echo "test-shairport-watchdog: $*" >&2
  exit 1
}

stubs=$tmp/bin
mkdir -p "$stubs"

cat >"$stubs/systemctl" <<'EOF'
#!/bin/sh
case "$3" in
  MainPID) echo "${MAINPID:-0}" ;;
  ActiveEnterTimestampMonotonic) echo "${ACTIVE_ENTER_US:-0}" ;;
  *) [ "$1" = restart ] && echo restart >>"${RESTART_FILE:?}" ;;
esac
EOF

cat >"$stubs/avahi-browse" <<'EOF'
#!/bin/sh
for arg in "$@"; do
  case " ${ANNOUNCED:-} " in
    *" $arg "*) echo "+;lo;IPv4;$arg;local"; exit 0 ;;
  esac
done
EOF

cat >"$stubs/timeout" <<'EOF'
#!/bin/sh
shift
exec "$@"
EOF

printf '#!/bin/sh\nexit 0\n' >"$stubs/sleep"
printf '#!/bin/sh\nexit 0\n' >"$stubs/logger"
chmod +x "$stubs"/*

uptime_file=$tmp/uptime
echo "10000.00 0.00" >"$uptime_file"

check() { # <name> <started-us> <announced types> <expected restarts>
  local name=$1 started=$2 announced=$3 want=$4 restarts=$tmp/restarts got
  : >"$restarts"
  PATH="$stubs:$PATH" \
    UPTIME_FILE="$uptime_file" \
    MAINPID=4242 \
    ACTIVE_ENTER_US="$started" \
    ANNOUNCED="$announced" \
    RESTART_FILE="$restarts" \
    bash "$DIR/config/shairport-watchdog" ||
    fail "$name: watchdog exited non-zero"
  got=$(grep -c '^restart$' "$restarts" || true)
  [ "$got" = "$want" ] || fail "$name: $got restarts, want $want"
}

# Old service, both AirPlay services announced: leave it alone.
check "both announced, service old" 5000000000 "_airplay._tcp _raop._tcp" 0
# Old service, _raop._tcp missing even after the second look: restart.
check "raop missing, service old" 5000000000 "_airplay._tcp" 1
# Fresh service gets time to announce: no restart, even with nothing announced.
check "fresh service, nothing announced" 9900000000 "" 0

echo ok
