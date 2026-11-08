# Phase 2 — keeping the endpoints updated

Three things move independently:

| Component | Upstream | Pinned in | Breaks when |
|---|---|---|---|
| librespot (Rust) | `librespot-org/librespot` | `LIBRESPOT_VERSION` in `config/endpoint.env` / `.example` | Spotify changes its Connect/Session protocol — often |
| nqptp (C) | `mikebrady/nqptp` | `NQPTP_REF` in `scripts/setup.sh` | Apple changes AirPlay 2 timing |
| shairport-sync (C) | `mikebrady/shairport-sync` | `SHAIRPORT_REF` in `scripts/setup.sh` | Apple changes the AirPlay 2 protocol |

OS packages come from apt, and no endpoint has enough CPU/RAM to build librespot
casually: the targets are Pi Zero W (ARMv6, 1 core, 427 MB, trixie 32-bit).
Rule: **OS patches are automatic; component upgrades are human-triggered,
canary-first, and always reversible.** Nothing here auto-builds.

> **Direction (decided 2026-11-08):** building on the Pi (`setup.sh`) is for the proof of concept only.
> Order: (1) PoC working on-device, (2) package the working binaries as a baseline `.deb`,
> (3) CI spike: nqptp + shairport-sync in a Raspberry Pi OS trixie armhf rootfs, then librespot
> (Rust cross-build against a Pi OS sysroot, or a mains-powered Pi 4/5 builder if that fails),
> (4) publish `.deb`s to an apt repo (GitHub Pages) and have the Pis `apt upgrade`; the bench Zero is the canary.
> Debian armhf is ARMv7 and must not be used for builds; only Raspberry Pi OS packages are ARMv6.

## 1. OS security patches (unattended)

```bash
sudo apt-get install -y unattended-upgrades
```

`/etc/apt/apt.conf.d/20auto-upgrades`:

```
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
```

`/etc/apt/apt.conf.d/52multiroom-unattended`:

```
Unattended-Upgrade::Origins-Pattern {
  "origin=Debian,codename=${distro_codename}-security";
};
Unattended-Upgrade::Automatic-Reboot "true";
Unattended-Upgrade::Automatic-Reboot-Time "04:30";
Unattended-Upgrade::Remove-Unused-Dependencies "true";
```

Only Debian security is automatic. Kernel/firmware updates need the reboot,
hence the fixed 04:30 window (endpoints are idle and headless then). Set
`Automatic-Reboot-WithUsers "true"` as well if an SSH session must not block it.
systemd brings `librespot`, `nqptp` and `shairport-sync` back on boot.

Verify once:

```bash
sudo unattended-upgrade --dry-run -d
systemctl status unattended-upgrades apt-daily-upgrade.timer
grep -i reboot /var/log/unattended-upgrades/unattended-upgrades.log
```

Caveat: an apt upgrade of `libssl3`, `libavahi-client3` or `libsoxr0` can break
the source-built binaries if a soname changes. After the first boot following a
security update, run the health check from §3; a broken daemon shows as a
failed unit, which §5's service checks will also catch.

## 2. Upstream release check (report only)

`scripts/check-updates.sh` reads the pins from `scripts/setup.sh` and
`config/endpoint.env` (or `.example`), asks the GitHub API for each project's
latest non-prerelease release, compares tags numerically and prints one line
per component. It never clones or builds.

```bash
./scripts/check-updates.sh
# ok    librespot       0.8.0
# STALE shairport-sync  5.6.2 -> 5.6.3   https://github.com/mikebrady/shairport-sync/releases
# ok    nqptp           1.2.9
```

Exit status: `0` all current, `1` something is behind, `2` check failed
(network, API rate limit, pin line not found). `GITHUB_TOKEN` is supported but
three unauthenticated requests a day are far under GitHub's 60/hour.

Run it daily:

`/etc/systemd/system/multiroom-check-updates.service`

```ini
[Unit]
Description=Check pinned audio component versions

[Service]
Type=oneshot
ExecStart=$HOME/multiroom-audio/scripts/check-updates.sh
```

`/etc/systemd/system/multiroom-check-updates.timer`

```ini
[Unit]
Description=Daily audio component update check

[Timer]
OnCalendar=daily
RandomizedDelaySec=1h
Persistent=true

[Install]
WantedBy=timers.target
```

```bash
sudo systemctl daemon-reload
sudo systemctl enable --now multiroom-check-updates.timer
systemctl list-timers multiroom-check-updates.timer
journalctl -u multiroom-check-updates -n 20
```

A `STALE` report makes the oneshot unit fail, so a pending update also shows in
`systemctl --failed`. That is the notification; no mail agent needed.

## 3. Rebuild and roll back safely

Invariant: `/usr/local/bin/<component>` is a **symlink** into a versioned
directory. Deploying is an atomic rename of that symlink; the old binary stays
on disk, so rollback is another rename.

```
/usr/local/lib/multiroom/
  librespot/0.8.0/librespot
  librespot/0.9.0/librespot
  nqptp/1.2.9/nqptp
  shairport-sync/5.6.2/shairport-sync
/usr/local/bin/librespot       -> /usr/local/lib/multiroom/librespot/0.8.0/librespot
/usr/local/bin/nqptp           -> /usr/local/lib/multiroom/nqptp/1.2.9/nqptp
/usr/local/bin/shairport-sync  -> /usr/local/lib/multiroom/shairport-sync/5.6.2/shairport-sync
```

Build the same way `setup.sh` already does (`cargo build --release
--no-default-features --features 'rustls-tls-webpki-roots alsa-backend
with-avahi'`, or `autoreconf -fi && ./configure ... && make` for the C
projects) in `$HOME/src/<component>-<version>`, but stage the result instead of
`make install`-ing straight over `/usr/local/bin`:

```bash
comp=librespot ver=0.9.0 prev=$(readlink -f "/usr/local/bin/$comp")
sudo install -Dm755 "$HOME/src/librespot-$ver/target/release/librespot" \
  "/usr/local/lib/multiroom/$comp/$ver/librespot"

# atomic swap: rename(2), never a remove-then-create window
sudo ln -sfn "/usr/local/lib/multiroom/$comp/$ver/librespot" "/usr/local/bin/.$comp.new"
sudo mv -Tf "/usr/local/bin/.$comp.new" "/usr/local/bin/$comp"
sudo systemctl restart "$comp"
```

Health check after 10–20 s (mDNS needs a moment to reappear), requiring
`avahi-utils` once: `sudo apt-get install -y avahi-utils`.

```bash
# librespot
systemctl is-active --quiet librespot &&
  grep -q "$DEVICE_NAME" < <(timeout 15 avahi-browse -rt _spotify-connect._tcp 2>/dev/null)

# shairport-sync + nqptp (is-active returns success if *any* listed unit is active)
systemctl is-active --quiet nqptp &&
  systemctl is-active --quiet shairport-sync &&
  grep -q "$DEVICE_NAME" < <(timeout 15 avahi-browse -rt _airplay._tcp 2>/dev/null) &&
  grep -q "$DEVICE_NAME" < <(timeout 15 avahi-browse -rt _raop._tcp 2>/dev/null)
```

Use the advertised name from `DEVICE_NAME` in `config/endpoint.env` (it feeds
both `config/shairport-sync.conf` and `--name` in `config/librespot.service`),
not the hostname. nqptp has no mDNS record of its
own; its health is "service active, and shairport-sync still advertises".

If the check fails, put the previous target back and restart:

```bash
sudo ln -sfn "$prev" "/usr/local/bin/.$comp.old"
sudo mv -Tf "/usr/local/bin/.$comp.old" "/usr/local/bin/$comp"
sudo systemctl restart "$comp"
```

Notes:

- Restart `shairport-sync` after changing `nqptp`; it reconnects to the timing
  daemon only at startup.
- Keep the current and previous version directories; prune older ones by hand.
- After a successful canary rollout, bump the matching pin in `scripts/setup.sh`
  or `config/endpoint.env` so a future `base` run installs the version you
  actually run.
- A full librespot release build on one Zero core is slow: run it under
  `tmux`/`nohup` and do not build on more than one endpoint.

## 4. Canary-first rollout

Binary compatibility is per OS/arch. These endpoints are all trixie 32-bit
ARMv6, so one build runs on all of them. A Pi Zero 2 W (arm64) or a reflashed
endpoint is a different target — build or package separately.

When the CI debs exist, `bash scripts/update-endpoint.sh <ssh-host>` automates the
install and the §3 health check for one endpoint (latest successful
`build-debs` run, or `--run`/`--debs`). It disables the overlay root for the
update, backs up the installed binaries, restores them on a failed check, and
re-enables the overlay only after a success. Use it canary-first: one host,
listen, then the others.

1. Build and deploy to **one** canary endpoint (pick the least-used room), apply
   the §3 health check, then use it for a day: a Spotify session and a grouped
   AirPlay session.
2. Only if the canary is healthy, use `scripts/clone-binaries.sh <canary>
   <other-pi>` to copy the binaries to the other identical Pis, one at a time,
   health-checking each. Stop at the first failure and roll back only that host.
3. Never push to all endpoints in one pass. The canary stays one version ahead
   and is the place where a broken upstream release is discovered.

```bash
ver=0.9.0 host=<host>
ssh "$host" "sudo mkdir -p /usr/local/lib/multiroom/librespot/$ver"
rsync -a --rsync-path='sudo rsync' --chmod=F755 \
  "/usr/local/lib/multiroom/librespot/$ver/librespot" \
  "$host:/usr/local/lib/multiroom/librespot/$ver/"

ssh "$host" "
  sudo ln -sfn /usr/local/lib/multiroom/librespot/$ver/librespot /usr/local/bin/.librespot.new &&
  sudo mv -Tf /usr/local/bin/.librespot.new /usr/local/bin/librespot &&
  sudo systemctl restart librespot"
```

Then run the same health check against `$host`. Do not rsync with `--delete`
into the shared version directory, and do not copy the build tree — only the
staged binaries.

## 5. Detecting that Spotify or AirPlay broke

Work from the symptom down; the first two commands usually separate "upstream
changed" from "this endpoint is locally broken".

```bash
systemctl status librespot shairport-sync nqptp
journalctl -u librespot -b -p warning --no-pager | tail -50
journalctl -u shairport-sync -b -p warning --no-pager | tail -50
journalctl -u nqptp -b --no-pager | tail -50
```

| Symptom | Likely cause / next check |
|---|---|
| Spotify device absent from the app | `librespot` down; `avahi-browse -rt _spotify-connect._tcp` |
| Device visible, playback fails immediately | librespot auth/session/player errors after a Spotify change — check `journalctl -u librespot`, then `check-updates.sh` |
| AirPlay receiver absent on iPhone/Mac | `shairport-sync` or `nqptp` down, avahi broken — `avahi-browse -rt _airplay._tcp` |
| AirPlay device visible but handshake/playback fails | old shairport-sync vs. a new Apple protocol — check `journalctl -u shairport-sync` for RTSP/handshake errors, then upgrade |
| Stutter, dropouts, rooms out of sync | local: ALSA `underrun`/`Device or resource busy` (dmix), CPU load (`top`), WiFi; nqptp log if timing-related |
| Only grouped AirPlay fails | nqptp; confirm exactly one `nqptp` runs, and restart it together with shairport-sync |

Spotify-side signatures: authentication/credential failures, HTTP 4xx/5xx from
Spotify, player/session `InvalidArgument`-style errors soon after a Spotify app
update. Local signatures: ALSA open/busy/underrun errors, connection errors to
Spotify (network/DNS), service crash loops.

Apple-side signatures: the receiver advertises but the RTSP handshake never
completes, or AirPlay connections terminate immediately — the classic "old
shairport-sync against new Apple protocol" case. Upgrade shairport-sync and
nqptp together (upstream maintains them as a pair) on the canary first.

Acceptance test for a new build is still a real client: the endpoint appears in
the iPhone AirPlay list, plays 10 s, and joins a group with another AirPlay 2
speaker; Spotify shows the device and plays 10 s. If either fails, roll back per
§3 rather than debugging on a live endpoint.
