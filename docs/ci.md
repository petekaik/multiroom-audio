# CI — building the .deb packages

`.github/workflows/build-debs.yml` builds the three endpoint packages on x86
GitHub runners so a Pi Zero W never runs a compiler:

| Package | Contents |
|---|---|
| `multiroom-nqptp` | `/usr/local/bin/nqptp`, upstream systemd unit |
| `multiroom-shairport-sync` | `/usr/local/bin/shairport-sync`, upstream systemd unit |
| `multiroom-librespot` | `/usr/local/bin/librespot` |

Versions and configure flags are not duplicated in the workflow: everything is
read from `scripts/setup.sh` and `config/endpoint.env` (falling back to
`.example`) by `packaging/pins.sh`.

## Why a Raspbian rootfs

The target is Raspberry Pi OS 13 (trixie) 32-bit on an ARMv6 Zero W. Debian
`armhf` and Ubuntu images are ARMv7, so binaries built there can use
instructions the Zero W does not have. The `rootfs` job therefore runs
`debootstrap --arch=armhf --foreign` against
`http://raspbian.raspberrypi.com/raspbian`, takes the second stage and all
builds through `qemu-user-static`, and caches the tarball keyed on a hash of
`packaging/build-deps.txt`.

Every armhf process is executed with `QEMU_CPU=arm1176`, so a non-ARMv6
instruction faults the build instead of failing later on a device. The smoke
test also asserts `readelf -A` reports `Tag_CPU_arch: v6`.

## Jobs

- **rootfs** — builds and caches `rootfs-trixie-armhf.tar.zst`.
- **audio** — builds nqptp and shairport-sync, packages them with `dpkg-deb`,
  then installs them into a fresh copy of the rootfs and runs
  `shairport-sync -V` (must contain `AirPlay2`), `nqptp --version` when the
  binary supports it, and the ARMv6 check.
- **librespot** — cross-compiles librespot for
  `arm-unknown-linux-gnueabihf` using the Raspbian rootfs as sysroot, then runs
  it under QEMU. Marked `continue-on-error: true`: a Rust cross-build failure
  must not block the C packages.
- **release** — on a `v*` tag, attaches every built `.deb` to the GitHub
  Release.

Runtime `Depends:` are computed inside the chroot with `ldd` + `dpkg -S`
(`packaging/runtime-deps.sh`). Unit files come from the `make install` done by
the pinned `--with-systemd-startup` configure flag. The shairport-sync
`postinst` creates the `shairport-sync` system user (as `make install` does on
a real host). Nothing is enabled or started automatically.

## Running it

```bash
gh workflow run build-debs.yml
gh run list --workflow build-debs.yml
gh run watch <run-id>
gh run download <run-id> -D ci-debs     # artifacts debs-audio, debs-librespot
```

A tag push runs it too and publishes the debs:

```bash
git tag v0.1.0 && git push origin v0.1.0
```

If `build-deps.txt` is unchanged but the Raspbian repository has moved on and
you need a fresh rootfs, dispatch with a new cache epoch:

```bash
gh workflow run build-debs.yml -f rootfs_epoch=2026-11-08
```

## Comparing a CI deb with the on-device baseline

Build the baseline on the Pi from what is actually installed:

```bash
scripts/package-binaries.sh /tmp/baseline-debs
```

On the workstation, compare metadata and contents:

```bash
dpkg-deb -I ci-debs/multiroom-shairport-sync_*.deb
dpkg-deb -I /tmp/baseline-debs/...                 # after copying it back
dpkg-deb -c ci-debs/multiroom-shairport-sync_*.deb
dpkg-deb -c /tmp/baseline-debs/...
```

Compare the binaries themselves, not the .deb bytes (compression and debug
symbols differ):

```bash
d=$(mktemp -d)
dpkg-deb -x ci-debs/multiroom-shairport-sync_*.deb "$d/ci" 2>/dev/null
readelf -A "$d/ci/usr/local/bin/shairport-sync" | grep Tag_CPU_arch
sha256sum "$d/ci/usr/local/bin/shairport-sync"
```

Expected differences:

- The baseline includes this device's rendered `/etc/shairport-sync.conf` and
  rendered `/etc/systemd/system/librespot.service`; CI debs deliberately do not
  ship per-device files.
- `Depends:` may list slightly different package versions; the names should
  match.
- A source rebuild is not byte-reproducible unless `SOURCE_DATE_EPOCH` is set.

To try the CI debs on the canary endpoint:

```bash
sudo dpkg -i multiroom-*.deb
./scripts/setup.sh base     # renders the configs/units, skips the librespot build
shairport-sync -V
sudo systemctl restart nqptp shairport-sync librespot
```

`setup.sh base` sees the installed `librespot` version, so it does not compile.
The librespot .deb deliberately contains only the binary: its unit is a
per-device template rendered by `setup.sh`. `Conflicts/Replaces:
shairport-sync` means the distro package, if present, is removed by this
install.

## Known risks

- **The workflow has not run yet.** This is a spike; treat the first run as a
  debugging session. The most likely failures are the Raspbian keyring URL,
  `debootstrap` flags and the librespot cross-build.
- **Keyring drift.** `make-rootfs.sh` looks for `raspbian-archive-keyring` in
  the pool listings, falling back to a known filename. If both miss, it warns
  and disables GPG verification for the rootfs; fix the URL rather than living
  with that.
- **Cache size.** The rootfs tarball is several hundred MB and lives in the
  Actions cache (10 GB per repository). Delete old entries if the cache
  evicts.
- **ring / ARMv6.** ring's assembly is the historical failure point for Zero
  W builds. The workflow passes `-march=armv6 -mfpu=vfp -mfloat-abi=hard` to
  every C build through a compiler wrapper and uses Rust's ARMv6 target. If the
  QEMU smoke test crashes, patch ring in the build and document it in the
  workflow. `librespot` is allowed to fail for this reason.
- **Cross sysroot.** The Rust build links against the Raspbian rootfs, not the
  runner's libraries. `PKG_CONFIG_LIBDIR` (not `PKG_CONFIG_PATH`) is used so a
  host `libasound` cannot leak in. Cross-compiling a Rust program this way is
  less battle-tested than the C builds.
- **No versioned `Depends:`.** `ldd` + `dpkg -S` yields package names only. An
  apt upgrade that changes a soname can still break an installed deb; the
  health checks in `docs/updates.md` §3 catch that.
- **Not a complete update path.** This produces packages. Publishing them to
  an apt repository and having the Pis `apt upgrade` is the next step; the
  bench Zero remains the canary.
