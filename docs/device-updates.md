# Device-side updates

The endpoints run with a read-only overlay root: apt can write, but everything
lands in a RAM layer and is lost at reboot. The update agent therefore does the
work in a **writable maintenance boot** with the overlay switched off, then puts
the overlay back. `/boot/firmware` (FAT) is persistent and carries the state
between boots.

The signed apt repository is built and published separately. This document
covers the device side only: how it is configured and what it does.

## Flow

1. `multiroom-update-check.timer` fires daily at `UPDATE_WINDOW_HOUR` local time,
   plus up to 30 random minutes, and starts `multiroom-update check`.
2. `check` exits immediately when `UPDATE_CHANNEL=off`. Otherwise it skips while
   audio is playing (any `/proc/asound/card*/pcm*p/sub*/status` says `RUNNING`)
   so a stream is never cut off; the next timer run tries again.
3. It runs `apt-get update` (the package lists live in RAM on the overlay root)
   and compares the candidates. With `AUTO_OS_UPDATES=yes` any upgradable
   package counts; with `no`, only `multiroom-librespot`,
   `multiroom-shairport-sync`, `multiroom-nqptp` and `multiroom-endpoint`.
4. If nothing is pending, it logs `no updates pending` and exits 0.
5. If something is pending, it writes `/boot/firmware/multiroom-update-pending`
   (timestamp, attempt number, candidate hash), disables the overlay with
   `readonly-root.sh off`, and reboots.
6. On the writable boot, `multiroom-update.service` runs
   `multiroom-update apply` because the pending flag exists. `apply` backs up
   `/usr/local/bin/{librespot,shairport-sync,nqptp}` to
   `/var/backups/multiroom/<timestamp>/`, then runs
   `install --only-upgrade multiroom-*` (which includes `multiroom-endpoint`)
   and, with `AUTO_OS_UPDATES=yes`, a full `dist-upgrade` after it. A failed
   `dist-upgrade` keeps the new multiroom packages: the summary says
   `os-failed(<exit>)` and the hash still counts toward the 3-attempt cap, so
   a broken Raspbian mirror cannot hold the multiroom packages back. dpkg replaces
   the running script by rename, so a `multiroom-update` that upgrades its own
   package finishes on the old inode; the new script takes effect on the next
   run. The maintenance boot reboots anyway. The output of `apt-get update`
   and of the upgrade is also written to
   `/boot/firmware/multiroom-update-apt.log`.
7. It restarts the three services, waits 8 s, and runs the same health check as
   `scripts/update-endpoint.sh`: all three units active, `shairport-sync -V`
   mentions `AirPlay2`, `librespot --version` runs, and mDNS advertises the
   name when `avahi-browse` is installed.
8. On a failed health check (or a failed apt run) it restores the backed-up
   binaries, restarts the services and appends the candidate hash to
   `/boot/firmware/multiroom-update-failed`.
9. Whatever the result, `apply` removes the pending flag, appends a summary to
   `/boot/firmware/multiroom-update.log`, re-enables the overlay with
   `readonly-root.sh on`, and reboots. The endpoint never stays writable.
10. A candidate set that has failed three times is not attempted a fourth time;
    `check` refuses it and records the hash. A newer candidate set (new
    versions) has a different hash and is tried normally.
11. A pending flag older than 24 h means the maintenance boot never completed.
    The next run drops it, re-enables the overlay and reboots.

A `flock` on `/run/lock/multiroom-update.lock` makes `check` and `apply` mutually
exclusive. Every step is logged with a `multiroom-update:` prefix to the journal
(and on the terminal for a manual run).

## Configuration

Set these in `/etc/multiroom/endpoint.env` (the package) or
`config/endpoint.env` (a source checkout), then run `sudo multiroom-configure`
or `scripts/setup.sh base`.

| Variable | Default | Meaning |
|---|---|---|
| `UPDATE_CHANNEL` | `off` | `off`, `stable` or `canary`. `off` installs no apt source and disables the timer. |
| `UPDATE_WINDOW_HOUR` | `3` | Local hour (0-23) of the daily check; the timer adds 0-30 random minutes. |
| `AUTO_OS_UPDATES` | `yes` | `yes` applies all apt upgradable packages; `no` only `multiroom-*`. |
| `APT_REPO_URL` | the project repository | Base URL of the signed repository. Empty leaves the agent uninstalled. |
| `APT_KEYRING` | `/usr/share/multiroom/multiroom-archive.gpg` | Public keyring; a relative path is resolved from the repository root by `setup.sh`. |

The package ships `multiroom-update`, `readonly-root.sh` and the static units.
`multiroom-configure` installs the runtime pieces only when `UPDATE_CHANNEL` is
not `off` and `APT_REPO_URL` is set. It writes:

- `/etc/multiroom/update.env` (the runtime copy of the variables above)
- `/usr/share/keyrings/multiroom-archive.gpg`
- `/etc/apt/sources.list.d/multiroom.sources` (deb822, `Suites:
  $UPDATE_CHANNEL`, no `Architectures:` line)
- `/etc/systemd/system/multiroom-update-check.timer` (rendered with the window
  hour)

and enables `multiroom-update.service` and the daily timer. With `off` it
removes the apt source it wrote (a source added by hand, as the install
instructions do, stays) and disables both units. It never enables the
read-only root.

The repository public key is `config/multiroom-archive.gpg`; the package
installs it as `/usr/share/multiroom/multiroom-archive.gpg`, and a source
checkout copies it to the same path during `setup.sh base`.

## Files under /boot/firmware

All three are plain text on the FAT boot partition, so they survive reboots and
power cuts.

| File | Written by | Contents |
|---|---|---|
| `multiroom-update-pending` | `check` | `timestamp=<epoch>`, `attempts=<n>`, `hash=<sha256>`. Existence triggers the maintenance boot. Removed by `apply`. |
| `multiroom-update-failed` | `apply`, `check` | One candidate hash per failed attempt. Three identical lines block that candidate set. |
| `multiroom-update.log` | `apply` | One summary line per attempt: UTC time, `ok`/`failed`/`failed(apt-update:<exit>)`/`failed(upgrade:<exit>)`/`os-failed(<exit>)`, old -> new versions of the three multiroom packages, short hash. Trimmed to the last 200 lines. |
| `multiroom-update-apt.log` | `apply` | Full output of `apt-get update` and the package upgrade from the last attempt, overwritten on every run. Read it when a summary says `failed(apt-update:...)` or `failed(upgrade:...)`. |

Read them with, for example:

```bash
sudo cat /boot/firmware/multiroom-update-pending
sudo tail -n 20 /boot/firmware/multiroom-update.log
sudo cat /boot/firmware/multiroom-update-apt.log
sudo cat /boot/firmware/multiroom-update-failed
journalctl -t multiroom-update -b --no-pager
journalctl -u multiroom-update -b --no-pager
journalctl -u multiroom-update-check -b --no-pager
```

The journal may be lost at reboot on the overlay root; the logs under
`/boot/firmware` are the durable record.

## Run a check by hand

```bash
sudo multiroom-update check --force
```

`--force` only bypasses the "audio is playing" guard; it can still schedule a
maintenance boot and reboot if updates are pending. To preview without
rebooting:

```bash
sudo apt-get update
apt-get -s dist-upgrade
```

If the root is already writable, `check` applies directly instead of rebooting.

## Disable updates

Set `UPDATE_CHANNEL=off` in `/etc/multiroom/endpoint.env`, run
`sudo multiroom-configure`, then reboot. It disables and stops the timer,
disables the apply unit, and removes
`/etc/apt/sources.list.d/multiroom.sources`. (A source checkout does the same
via `scripts/setup.sh base`.)

To stop only the schedule without removing the repository:

```bash
sudo systemctl disable --now multiroom-update-check.timer
```

A pending flag already on disk still starts the apply unit at boot. With
`UPDATE_CHANNEL=off` that run only drops the flag and puts the overlay back;
remove it yourself with `sudo rm /boot/firmware/multiroom-update-pending` if
you are disabling mid-update.

## What is not covered

- **OS package rollback.** Kernel, firmware and library upgrades are applied by
  `dist-upgrade` like any other package. If one of them breaks the endpoint,
  there is no automatic rollback; only the three compiled multiroom binaries
  are backed up and restored. A bad kernel is found when the maintenance boot
  reboots into the new kernel, and needs an SD-card reader or serial console to
  recover.
- **`multiroom-endpoint` rollback.** The scripts and templates in the endpoint
  package are not restored by the binary rollback. A bad config or unit change
  is fixed with `sudo apt install --reinstall multiroom-endpoint=<version>`
  and `sudo multiroom-configure`.
- **The apt repository and its signing.** Publishing, signing and the key
  rotation process are built separately. This agent only consumes the URL and
  keyring path from the config.
- **Power loss during the maintenance boot.** The root is writable until
  `apply` finishes. If power is cut first, the endpoint comes back writable and
  the pending flag makes `apply` run again. If the flag is gone but the overlay
  is still off, re-enable it by hand:
  `sudo readonly-root.sh on && sudo reboot`.
- **A/B or image rollback.** There is one root filesystem and one kernel; this
  is not an atomic image-update system.
- **Canary promotion.** The channel selects the apt suite, but nothing promotes
  a package from `canary` to `stable`; that stays a repository-side decision.

## Status

Implemented, but not yet exercised on a real endpoint: the overlay
disable/reboot cycle, the apt transaction and the rollback path in this script
have not run against a device. The endpoint package itself has passed local
layout/render tests and CI packaging, not a real installation.
