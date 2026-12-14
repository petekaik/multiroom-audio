# multiroom-audio

Turn a Raspberry Pi Zero W and a USB DAC into an AirPlay 2 + Spotify Connect
endpoint for an existing amp or powered speaker. Two identical Pis can join the
same AirPlay 2 group; Spotify Connect covers one room at a time.

A device installs **one package**, `multiroom-endpoint`, from the signed apt
repository, plus the three compiled programs it depends on. No repo checkout
and no compiler on the Pi. The package and a source checkout share the same
configuration command, `multiroom-configure`.

## 1. What you get

| Service | Role |
|---|---|
| `shairport-sync` | AirPlay 2 receiver; joins multiroom groups |
| `nqptp` | AirPlay 2 timing daemon required by shairport-sync |
| `librespot` | Spotify Connect receiver |
| `audio-claim` | lets the most recent stream take the DAC |
| `ready-chime` | plays a chime on boot once the audio services are up |
| `multiroom-configure` | renders per-device config from `/etc/multiroom/endpoint.env` |
| `multiroom-update` | optional scheduled apt update in a writable maintenance boot |

Both players share the DAC through an ALSA `dmix`, but there is still one DAC,
so the last stream to start wins: `audio-claim` records the owner in
`/run/multiroom/owner` and restarts the other service through a narrow sudo
rule. The old sender falls back to its previous output and reconnects later.
Restart-based preemption is deliberate: a few lines of shell that behave
predictably on one core.

### Hardware

- Raspberry Pi Zero W (ARMv6, one core, 512 MB). The original Zero W, not the
  Zero 2 W.
- microSD card, 8 GB minimum, 16 GB recommended (class 10 / A1).
- USB audio DAC. A class-compliant `S16_LE` 44.1/48 kHz stereo DAC is what was
  tested; most USB DACs work.
- 5 V power supply, at least 1 A continuous (the official 2.5 A supply is fine).
- Amp or powered speaker wired to the DAC's line/aux output.
- Mac or Linux workstation with an SD card reader and `ssh`.

### Known limits

- **Spotify Connect cannot multiroom across brands.** Spotify's grouping covers
  only its own Connect ecosystem, not mixed implementations. Use AirPlay 2 for
  whole-house audio.
- **AirPlay 2 does multiroom.** shairport-sync + nqptp join an existing AirPlay 2
  group from an iPhone or Mac, including other brands' speakers.
- **ARMv6 means Raspberry Pi OS only, never Debian `armhf`.** Debian's `armhf`
  packages are ARMv7 and crash on a Zero. The apt repository is built for
  Raspberry Pi OS trixie on ARMv6.
- **The Zero W is 2.4 GHz WiFi only.** It cannot see a 5 GHz-only SSID; a weak
  or busy 2.4 GHz link is the usual cause of stutter.
- **Preemption is restart-based.** Starting a stream stops the other service
  rather than pausing it.
- **AirPlay 2 on a Zero W is marginal.** Grouped playback was stable in testing
  (about 14% CPU for shairport-sync, 7% for nqptp), but a busy WiFi link can
  stutter. Use a Zero 2 W if that matters.
- **Updates are opt-in.** A device-side agent can apply apt and `multiroom-*`
  upgrades in a scheduled maintenance boot (channels `stable`/`canary`); with
  the default `UPDATE_CHANNEL=off` component upgrades stay manual and
  canary-first.

## 2. Image the SD card

Use Raspberry Pi Imager on the workstation.

1. **Choose device:** `Raspberry Pi Zero` (original, not `Raspberry Pi Zero 2 W`).
2. **Choose OS:** `Raspberry Pi OS (other)` -> `Raspberry Pi OS Lite (32-bit)`.
   This is Debian 13 (trixie) for ARMv6.
3. **Choose storage:** the SD card.
4. Open **OS customisation** and set the hostname `<hostname>`, username
   `<user>` and password, WiFi SSID/password/country, locale and timezone. On
   the **Services** tab enable SSH, prefer public-key authentication, and paste
   your `~/.ssh/<key>.pub`.
5. Write the card.

These values go **only** into Imager and your own `~/.ssh/config`. Never put a
real hostname, WiFi SSID/password, username or key in this repository; tracked
files use placeholders such as `<hostname>`, `<user>` and `<ssh-host>`.

## 3. First boot

1. Insert the card and power the Pi. The first boot takes a few minutes:
   Raspberry Pi OS resizes the filesystem, then cloud-init applies the Imager
   settings.
2. Find the Pi:

   ```bash
   ping -c 3 <hostname>.local
   ```

   If mDNS does not answer, check the router's DHCP lease list, or browse from
   macOS with `dns-sd -B _ssh._tcp`.
3. Log in with `ssh <user>@<hostname>.local`.
4. Add an alias in `~/.ssh/config` so later commands stay short:

   ```bash
   Host <ssh-host>
       HostName <hostname>.local
       User <user>
       IdentityFile ~/.ssh/<key>
   ```

5. If key authentication was not configured in Imager, install the key now
   (`ssh-copy-id -i ~/.ssh/<key>.pub <ssh-host>`) and test a new session before
   disabling password authentication.
6. Update the OS. This takes 20–40 minutes on a Zero; run it inside `tmux`:

   ```bash
   sudo apt update && sudo apt full-upgrade -y
   sudo reboot   # after a kernel or firmware upgrade
   ```

## 4. Plug in the DAC

Connect the DAC before the next steps. Find its card and mixer:

```bash
aplay -l
cat /proc/asound/cards
# card 1: Device [USB Audio Device], device 0: USB Audio [USB Audio]
amixer -c Device scontrols
# Simple mixer control 'Speaker',0
```

`Device` is the card **id** (the short name in brackets) and `Speaker` is the
mixer. Use the id, not the card number: USB enumeration order can change.

Test a tone, then set the hardware volume:

```bash
speaker-test -D plughw:Device,0 -t sine -f 440 -c 2 -l 1
# or: aplay -D plughw:Device,0 /usr/share/sounds/alsa/Front_Center.wav
amixer -c Device sset Speaker 70%
```

If it is silent, run `alsamixer -c Device`, unmute with `m`, and raise the
level. `multiroom-configure` applies `DAC_VOLUME` and stores it with `alsactl`.

## 5. Install the package

The package is served from the signed apt repository described in
[`docs/apt.md`](docs/apt.md). The deb822 format below is the same as the
[apt repository README](https://gitpages.morgeweb.com/multiroom-audio-apt/).

On the workstation, copy the archive's public key to the Pi:

```bash
scp config/multiroom-archive.gpg <ssh-host>:/tmp/
```

On the Pi, trust the key and add the `stable` suite:

```bash
sudo install -d -m 755 /usr/share/keyrings
sudo install -m 644 /tmp/multiroom-archive.gpg \
  /usr/share/keyrings/multiroom-archive.gpg

sudo tee /etc/apt/sources.list.d/multiroom.sources >/dev/null <<'EOF'
Types: deb
URIs: https://gitpages.morgeweb.com/multiroom-audio-apt/
Suites: stable
Components: main
Signed-By: /usr/share/keyrings/multiroom-archive.gpg
EOF

sudo apt update
sudo apt install multiroom-endpoint
```

Do **not** add an `Architectures:` line. The Release file lists
`Architectures: armhf all`, so apt fetches the ARMv6 binaries and the
architecture-independent endpoint package from the same suite.

`multiroom-endpoint` depends on `multiroom-nqptp`, `multiroom-shairport-sync`
and `multiroom-librespot`, so apt installs all four. Use `Suites: canary` on
the bench endpoint if you want to test releases first.

## 6. Configure the endpoint

Per-device configuration lives **only** in `/etc/multiroom/endpoint.env`. The
package creates it on first install from
`/usr/share/multiroom/endpoint.env.example` and never overwrites it.

```bash
sudoedit /etc/multiroom/endpoint.env
```

Values are shell syntax: quote anything containing spaces, and leave a value
empty to use its default.

| Variable | Default | Meaning |
|---|---|---|
| `DEVICE_NAME` | hostname | Name shown in AirPlay and Spotify Connect; unique per room |
| `DAC_CARD` | `Device` | ALSA card id from `aplay -l` / `/proc/asound/cards` |
| `DAC_MIXER` | `Speaker` | ALSA mixer control from `amixer scontrols` |
| `DAC_VOLUME` | `70` | DAC hardware volume in percent |
| `SPOTIFY_BITRATE` | `160` | Spotify bitrate in kbit/s: 96, 160 or 320 |
| `BOOT_TRIM` | `yes` | Run `boot-trim.sh`; `no` leaves boot services alone |
| `UPDATE_CHANNEL` | `off` | Update channel: `off`, `stable` or `canary`; see [`docs/device-updates.md`](docs/device-updates.md) |
| `UPDATE_WINDOW_HOUR` | `3` | Local hour (0-23) of the daily update check |
| `AUTO_OS_UPDATES` | `yes` | Also apply Raspberry Pi OS packages, not only `multiroom-*` |
| `LOG_HOST` | empty (off) | Forward the journal to this syslog receiver over TCP port 514; empty removes the forward |
| `APT_REPO_URL` | the project repository | Signed apt repository URL |
| `APT_KEYRING` | `/usr/share/multiroom/multiroom-archive.gpg` | Repository public keyring |
| `LIBRESPOT_VERSION` | `0.8.0` | Source builds only; the package ignores it |
| `LIBRESPOT_BIN` | empty | Source builds only; the package ignores it |

Then render and apply the configuration:

```bash
sudo multiroom-configure
```

It writes `/etc/asound.conf`, `/etc/shairport-sync.conf`,
`/etc/systemd/system/librespot.service`, the update timer and
`/etc/multiroom/update.env`; applies the DAC volume; creates the `librespot`
user and cache; optionally runs `boot-trim.sh` and `zero-tuning.sh`; and
enables/restarts the audio units. With `LOG_HOST` set it also writes
`/etc/rsyslog.d/50-multiroom.conf` and enables `rsyslog`; an empty value
removes the drop-in. It never enables the read-only root. Re-run it after
every change to `endpoint.env`; it is idempotent.

Set `UPDATE_CHANNEL=stable` or `canary` if you want the device-side update
agent. `multiroom-configure` then installs the apt source and keyring and
enables the daily timer; with `off` it removes the source it wrote (the one
you added by hand in section 5 stays) and disables the timer. Re-running the
command after setting the channel restores the managed source.

## 7. Verify

```bash
systemctl is-active nqptp shairport-sync librespot
```

`systemctl is-active` with several units returns success if **any** is active,
so read all three lines (or check each unit separately). Browse mDNS (install
`avahi-utils` once) or use `dns-sd -B` on a Mac:

```bash
avahi-browse -rt _airplay._tcp
avahi-browse -rt _spotify-connect._tcp
```

Then test with real clients:

1. **AirPlay:** open the AirPlay picker on an iPhone or Mac, choose
   `<DEVICE_NAME>`, and play 10 seconds.
2. **Spotify:** pick `<DEVICE_NAME>` in the Spotify app's device list and play
   10 seconds.
3. **Multiroom:** add the endpoint to an AirPlay 2 group with another speaker;
   both rooms should play in sync.
4. **Preemption:** start AirPlay, then Spotify. AirPlay should drop and Spotify
   play. Repeat in the other order.
5. **Boot chime:** `sudo reboot` and listen. The chime plays about 100 seconds
   after power-up; a low double beep means the services were not all up within
   3 minutes.

## 8. Add more Pis

Flash and first-boot each new Pi the same way, with its own hostname. Then
repeat section 5 and set `DEVICE_NAME` in `/etc/multiroom/endpoint.env` before
running `sudo multiroom-configure`. Nothing is compiled on the new Pi and no
repo checkout is needed.

Do not copy binaries from a Zero 2 W (arm64), a different OS release, or
Debian. The apt repository is built for the original Zero W.

## 9. Development / no apt access

Use this path only when you cannot use the apt repository (offline development,
a fork, or changing the audio build itself). It builds nqptp, shairport-sync
and librespot natively on the Pi and then runs the same
`multiroom-configure`.

```bash
cp config/endpoint.env.example config/endpoint.env
$EDITOR config/endpoint.env
scripts/provision.sh <ssh-host>
```

`provision.sh` rsyncs the repo (without `.git`) to `~/multiroom-audio` on the
Pi and runs `./scripts/setup.sh all`: first `base` (scripts, units, users,
librespot), then `build` (nqptp and shairport-sync from source). The build is
native on purpose.

`config/endpoint.env` is gitignored and is the source of truth for this path;
`setup.sh` passes it to `multiroom-configure`. The installed command keeps
working later, but reads `/etc/multiroom/endpoint.env`, which this path does
not create.

Realistic durations on a Zero W: 40–60 minutes for nqptp + shairport-sync,
about 1 hour for librespot, roughly 2 hours for one full run.

Run the phases separately so a failure does not force both again:

```bash
scripts/provision.sh <ssh-host> base    # scripts, units, config, librespot
scripts/provision.sh <ssh-host> build   # nqptp + shairport-sync
```

`provision.sh` keeps an SSH session open for the whole build. If the connection
drops, the build can die with it. Use `tmux` or `screen` on the workstation:

```bash
tmux new -s provision
scripts/provision.sh <ssh-host> base
# detach with Ctrl-b d; reattach with: tmux attach -t provision
```

If the link is flaky, copy the repo once and run `setup.sh` on the Pi under
`nohup`:

```bash
rsync -a --exclude .git ./ <ssh-host>:multiroom-audio/
ssh <ssh-host>
cd multiroom-audio
nohup ./scripts/setup.sh build > setup-build.log 2>&1 &
tail -f setup-build.log
```

### Swap

Raspberry Pi OS trixie manages swap with `rpi-swap`: configuration is
`/etc/rpi/swap.conf`, with drop-ins in `/etc/rpi/swap.conf.d/`. The default
(about 420 MB) was enough to build librespot on a Zero W here.

If the linker is OOM-killed (`free -h` shows swap full, `dmesg | grep -i oom`
names `ld` or `rustc`), add a drop-in with a larger size and reboot:

```bash
sudo install -d /etc/rpi/swap.conf.d
sudoedit /etc/rpi/swap.conf.d/10-size.conf   # size key: see swap.conf(5)
sudo reboot
free -h
```

`man 5 swap.conf` on the Pi documents the keys. Build only one endpoint at a
time; two simultaneous librespot builds will not fit.

## 10. Powering from a battery and boot time

A Zero W with a USB DAC draws roughly 150–250 mA average, with peaks at boot
and during WiFi activity. Use a regulated 5 V source good for at least 1 A and
check for undervoltage:

```bash
vcgencmd get_throttled
```

`0x0` is healthy. Bit 0 means undervoltage now; bit 16 means it happened since
boot. A power bank that sags under load causes stutter and card corruption.

Unclean power loss can corrupt the SD card, so run the endpoint with a read-only root (next section).

### Read-only root (survives pulling the plug)

The package installs `readonly-root.sh` in `/usr/local/bin`:

```bash
sudo readonly-root.sh on
sudo reboot
```

Uses the Raspberry Pi OS overlay (`overlayroot`, `overlayroot=tmpfs` in `cmdline.txt`): the SD card is mounted
read-only and everything written after boot lives in a RAM layer (about 210 MB on a Zero W) that is discarded
at reboot. Verified on a Zero W: the endpoint was playing Spotify, the plug was pulled, and it booted cleanly,
chimed and was connectable again. Boot time is unchanged.

What this means in practice:
- The Spotify login cache (`/var/cache/librespot`), local logs and anything else written at runtime are lost at every reboot.
  With `LOG_HOST` set, the journal is also forwarded to the central syslog, so those lines survive the reboot.
  Playback does not resume after a power cut; re-select the device in the app.
- The DAC volume, WiFi profile and installed software live on the SD card and survive.
- `systemd-remount-fs` logs a failure at boot; this is harmless with an overlay root.
- To update or re-provision: `readonly-root.sh off`, reboot, do the work, `on`, reboot. `multiroom-configure`
  and `setup.sh` refuse to run against an overlay root so changes cannot silently vanish.
- The update agent manages the overlay by itself: it switches it off for the maintenance boot and back on when done.

### Boot time

On a Zero W the chime plays about 75 s after power-up (kernel 12 s, SD card ~15 s, NetworkManager ~25 s).
Measured on one Zero W: 2:03 untouched -> 1:41 with `boot-trim.sh` (run by `multiroom-configure`, skip with
`BOOT_TRIM=no`; disables cloud-init and unused services) -> 1:14 after converting the WiFi profile.

Imager stores the WiFi profile as a netplan file, and `netplan generate` costs ~12 s per run on a Zero.
`wifi-to-keyfile.sh` (installed in `/usr/local/bin`; run on the Pi as root) copies the generated profile to a
native NetworkManager keyfile without printing the password; reboot, confirm
`nmcli -t -f NAME,DEVICE connection show --active` shows `wifi:wlan0`, then run it again with `--finish` to
move the netplan file aside (it is kept in `/root/netplan-backup`). Do this once, by hand, with an SD-card
reader within reach. Do not mask the netplan generator or remove `netplan.io` (it takes NetworkManager with it).

**Faster still: `NETWORK_BACKEND=networkd`.** Set it in `/etc/multiroom/endpoint.env` (after the keyfile step above, in a
maintenance boot) and `multiroom-configure` runs `net-backend.sh`: NetworkManager is replaced by `systemd-networkd` +
`wpa_supplicant@wlan0`, the Wi-Fi driver is loaded early, and Wi-Fi power save stays off. Measured on a Zero W: boot
1:32 -> 1:13, shairport-sync starts ~8 s earlier. It is not the default. Safety net: if there is no default route 2 minutes
after boot, `net-fallback.service` starts NetworkManager again (runtime only), so a bad Wi-Fi profile does not strand the
device. `NETWORK_BACKEND=nm` and a maintenance boot switch back. The remaining boot time is mostly SD-card reads and the single core.

## 11. Troubleshooting

| Symptom | What to check |
|---|---|
| No sound | Wrong `DAC_CARD` or `DAC_MIXER`: `aplay -l`, `cat /proc/asound/cards`, `amixer -c <card> scontrols`. Volume low or muted: raise `DAC_VOLUME`, run `alsamixer -c <card>`, re-run `sudo multiroom-configure`. Test directly with `speaker-test -D plughw:<card>,0 -t sine -f 440 -c 2 -l 1`. |
| Not visible in Spotify/AirPlay | mDNS: `avahi-browse -rt _airplay._tcp` / `_spotify-connect._tcp`. Client and Pi must be on the same subnet; guest WiFi and client isolation block multicast. |
| `multiroom-configure` refuses to run | The root is an overlay. Run `sudo readonly-root.sh off`, reboot, configure, then `sudo readonly-root.sh on`, reboot. |
| Package install has no audio | Check `dpkg -l 'multiroom-*'`, `systemctl status nqptp shairport-sync librespot`, and `journalctl -u librespot -u shairport-sync -b`. |
| Stutter | Throttled? `vcgencmd get_throttled` (want `0x0`). Weak 2.4 GHz signal: `nmcli device wifi` or `iwconfig`; move the Pi or the AP. |
| OOM during a source build | `free -h`, `dmesg | grep -i oom`. Enlarge swap via `/etc/rpi/swap.conf.d/`, reboot, build one endpoint at a time. |
| Name collision | Two devices share `DEVICE_NAME`. Give each its own name and re-run `sudo multiroom-configure`. |
| Preemption not working | Check `/run/multiroom/owner` permissions (`0775 root:audio` directory, `0664` file), `sudo -l -U librespot`, and `journalctl -u shairport-sync -u librespot`. |

## 12. Updating

The apt repository is the normal update path. CI publishes `canary` on every
build and promotes to `stable` after a soak; see [`docs/apt.md`](docs/apt.md).

```bash
sudo apt update
sudo apt install --only-upgrade 'multiroom-*'
sudo multiroom-configure   # only needed when a template or the env file changed
```

The endpoint package is architecture-independent and is published and
promoted together with the three compiled programs.

### Automatic updates on the device

With `UPDATE_CHANNEL=stable` or `canary` in `/etc/multiroom/endpoint.env` and
`sudo multiroom-configure`, the daily timer upgrades packages in a writable
maintenance boot and health-checks the endpoint before putting the overlay
back. The agent also upgrades `multiroom-endpoint`. The default is `off`. See
[`docs/device-updates.md`](docs/device-updates.md) for the flow, the files
under `/boot/firmware`, and the rollback limits.

With `LOG_HOST` set, the maintenance boot's journal is forwarded to the
central syslog receiver, so a failed update can be read from another machine
even though that boot's own journal is lost at reboot.

### Development source updates

Pins are `LIBRESPOT_VERSION` in `config/endpoint.env` and `NQPTP_REF` /
`SHAIRPORT_REF` in `scripts/setup.sh`. Check them against upstream:

```bash
scripts/check-updates.sh
```

Exit status is `0` current, `1` something behind, `2` check failed. It never
clones, builds or installs. Rebuild and roll back safely, canary-first, as
described in [`docs/updates.md`](docs/updates.md).

### Updating an endpoint from CI artifacts

Once CI has built the debs, one command installs them on a Pi, restarts and
health-checks the three services, and puts the read-only root back:

```bash
bash scripts/update-endpoint.sh <ssh-host>                  # latest successful CI run
bash scripts/update-endpoint.sh <ssh-host> --run <run-id>   # a specific run
bash scripts/update-endpoint.sh <ssh-host> --debs <dir>     # local multiroom-*.deb
```

It backs the installed binaries up to `~/binaries-backup/<timestamp>/`, restores
them if the health check fails (leaving the root writable), and re-enables the
overlay only after a success. Needs `gh` (logged in) unless `--debs` is given,
SSH key authentication, and `sudo` on the Pi. Run it on one endpoint, listen,
then the others.

## 13. Security and secrets

Tracked files must never contain real deployment values. `.gitignore` covers
`config/endpoint.env`, `.env*`, `*.local`, `*.pem`, `id_*`, `devices*.md` and
`*.log`.

Run the public-data check before every push:

```bash
scripts/check-public.sh
```

It flags private IPv4 addresses; WiFi network-name, pre-shared-key and
password assignments; credential assignments; provider tokens; private-key
headers; and `.local` hostnames other than `<hostname>.local`. The same checks
run on the contents of the endpoint deb in CI.

Never commit WiFi SSID/password or WPA pre-shared keys, SSH private keys,
`~/.ssh/config` or `known_hosts`, real hostnames or LAN addresses, per-device
notes such as `devices*.md`, or logs. Use placeholders
(`<hostname>`, `<user>`, `<ssh-host>`, `<key>`) in tracked files.
If a secret is committed, rotate it first; removing it from history is not
enough.

## License

MIT, see [`LICENSE`](LICENSE).
