# Alpine SD image (spike)

A RAM-booted Alpine Linux image for the same hardware as the main project: a
Raspberry Pi Zero W (ARMv6, 512 MB) with a USB DAC. Alpine's `armhf` port is
ARMv6, so this is an alternative to Raspberry Pi OS rather than to Debian
`armhf` (which is ARMv7 and crashes on a Zero).

The card carries **one FAT32 partition and no root filesystem**. At boot the Pi
firmware loads Alpine's kernel and initramfs, the initramfs runs from RAM, and
the persistent configuration is applied from `multiroom.apkovl.tar.gz` on the
same partition. Nothing is written to the card during normal operation, so
pulling the power is safe and rolling back is a card swap.

## Build

Requirements: Docker (running), `curl`, and about 1 GB of free disk. The image
is assembled with `mkfs.vfat` + `mtools` inside a container, so there are no
loop mounts and no `sudo`; macOS and Linux use the same path.

```bash
./alpine/build.sh
```

It downloads the pinned Alpine RPi tarball into `alpine/build/cache/`, verifies
its SHA-256, and writes `alpine/out/alpine-multiroom.img.xz`.

The inputs are built by the endpoint packaging step and must already exist:

| File | Contents |
|---|---|
| `alpine/out/multiroom.apkovl.tar.gz` | persistent `/etc` overlay: endpoint config, network config, first-boot scripts |
| `alpine/out/multiroom-packages.tar.gz` | the APKs and the install script the apkovl runs on first boot |

`PACKAGES_TGZ=/path/to/file.tar.gz` overrides the second name. Both files land
in the FAT root, where the diskless initramfs and the apkovl's first-boot
script expect them.

### Pins

`alpine/build.sh` pins `ALPINE_VERSION` and `ALPINE_SHA256`. The checksum in
the script is a placeholder, and the build refuses to continue until it
matches. Fill it in from the `.sha256` published next to the tarball, or pass
it for one run:

```bash
ALPINE_SHA256=<hash> ./alpine/build.sh
```

Other knobs: `PART_MB` (default 256) and `DOCKER_IMAGE` (default `alpine:3.22`).

### What ends up on the card

- Alpine's own boot files: firmware, kernel, initramfs, modloop, device trees.
- `config.txt` with the headless additions appended:
  `dtparam=audio=off`, `dtoverlay=disable-bt`, `disable_splash=1`,
  `hdmi_ignore_hotplug=1`, `gpu_mem=16`. The USB DAC is unaffected.
- `cmdline.txt` with `apkovl=multiroom.apkovl.tar.gz` appended.
- `multiroom.apkovl.tar.gz` and `multiroom-packages.tar.gz`.

## Flash

Identify the card first; `dd` overwrites the device you name and nothing asks
twice.

macOS:

```bash
diskutil list
diskutil unmountDisk /dev/diskN
xz -dc alpine/out/alpine-multiroom.img.xz | sudo dd of=/dev/rdiskN bs=4m
diskutil eject /dev/diskN
```

Linux:

```bash
xz -dc alpine/out/alpine-multiroom.img.xz |
  sudo dd of=/dev/sdX bs=4M conv=fsync status=progress
```

Use the raw device on macOS (`rdiskN`, not `diskN`) and unmount it first. The
card needs no formatting afterwards: the image starts with the partition table.

## Configure

Configuration is whatever the apkovl carries. Build it from the tracked
`config/` plus your untracked per-device values:

- `DEVICE_NAME`, `DAC_CARD`, `DAC_MIXER`, `DAC_VOLUME` and the rest of
  `config/endpoint.env.example` live in `/etc/multiroom/endpoint.env` inside
  the apkovl. The apkovl's first-boot script runs `multiroom-configure` to
  render them, with the same variables the main README documents.
- The hostname and Wi-Fi credentials also belong in the apkovl (for example in
  the network config its first-boot script installs).

Real hostnames, SSIDs, passwords and keys stay in untracked inputs such as
`config/endpoint.env`; tracked files use placeholders. Rebuild the apkovl,
rerun `./alpine/build.sh`, and reflash to change any of it.

The initramfs unpacks `/etc` into RAM, so changes made on a running device
(`sudoedit /etc/multiroom/endpoint.env`, `multiroom-configure`) are lost at the
next reboot. `sudo lbu commit -d` writes the current `/etc` back to the card as
an apkovl, but check that it updated `multiroom.apkovl.tar.gz` rather than
creating a second, differently named one. For this spike, rebuild and reflash
is the supported path.

If the device never appears on the network, the apkovl's network config is the
first suspect: power off, fix the input, rebuild, reflash.

## Rollback

Power off, pull the card, put the previous card back. The old card still holds
the old system: the root is unpacked into RAM, so a normal run changes nothing
on the card (only `lbu commit` writes to it). Keep one known-good card per
device; a failed experiment costs a reboot, not a recovery session.

## Not covered

- Device-side updates: there is no apt here. Update by rebuilding the image,
  or by replacing the two tarballs on the FAT partition of a powered-off card.
- Read-only root: unnecessary, the root is already in RAM.
- The main project's systemd units: the Alpine packages must ship OpenRC
  service scripts. That is the packaging step's job, not this image's.
