# CI — building the .deb packages

`.github/workflows/build-debs.yml` builds the four endpoint packages on x86
GitHub runners so a Pi Zero W never runs a compiler:

| Package | Arch | Contents |
|---|---|---|
| `multiroom-nqptp` | armhf | `/usr/local/bin/nqptp`, upstream systemd unit |
| `multiroom-shairport-sync` | armhf | `/usr/local/bin/shairport-sync`, upstream systemd unit |
| `multiroom-librespot` | armhf | `/usr/local/bin/librespot` |
| `multiroom-endpoint` | all | helper scripts, chimes, static units, sudoers/tmpfiles, config templates, apt key, `multiroom-configure` |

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
instruction faults the build instead of failing later on a device. The
nqptp/shairport-sync smoke test also asserts `readelf -A` reports
`Tag_CPU_arch: v6`; librespot uses the input-based policy described below.

## Jobs

- **rootfs** — builds and caches `rootfs-trixie-armhf.tar.zst`.
- **audio** — builds nqptp and shairport-sync, packages them with `dpkg-deb`,
  then installs them into a fresh copy of the rootfs and runs
  `shairport-sync -V` (must contain `AirPlay2`), `nqptp --version` when the
  binary supports it, and the ARMv6 check.
- **librespot** — cross-compiles librespot for
  `arm-unknown-linux-gnueabihf`. Rust runs on the host; C and the final link
  run through the Raspbian chroot's native gcc (see below). The binary must
  pass the input-based ARMv6 policy and run under QEMU. Marked
  `continue-on-error: true`: a Rust cross-build failure must not block the C
  packages.
- **endpoint** — runs on `ubuntu-24.04` with no rootfs and no qemu. It builds
  `multiroom-endpoint_<VERSION>-<run>_all.deb` with
  `scripts/build-endpoint-deb.sh`, then lints it: `dpkg-deb -I` and
  `dpkg-deb -c`, `bash -n` on the maintainer scripts and every shell script
  extracted with `dpkg-deb -x`, and a scan that fails if any file contains the
  private string or a private IPv4 address. The artifact is `debs-endpoint`.
- **release** — on a `v*` tag, attaches every built `.deb` to the GitHub
  Release.
- **publish** — publishes the built debs to the `canary` suite of the apt
  repository on a default-branch push, a `v*` tag, or a manual run with
  `publish=true`. It needs `audio` and `endpoint` to have succeeded; a failed
  `librespot` only means that package is left out. The endpoint deb is
  architecture-independent and goes to `binary-all`. The deploy key and
  signing key setup, the push retry and the post-publish verification are
  described in [`apt.md`](apt.md).

## librespot: keeping the binary safe on ARMv6

The first CI run cross-compiled with Ubuntu's `arm-linux-gnueabihf-gcc`, with
`--sysroot` pointing at the Raspbian rootfs. It built and linked, but
`readelf -A` reported `Tag_CPU_arch: v7`, `Tag_THUMB_ISA_use: Thumb-2` and
`Tag_FP_arch: VFPv3` instead of v6/VFPv2. The ELF attribute is the **maximum
over every linked input**, so one ARMv7 object is enough. ring's C objects
were compiled with `-march=armv6`; the v7 input came from the cross toolchain
itself. `--sysroot` changes where headers and libraries are searched, but GCC
still supplies its own `crtbeginS.o`, `crtendS.o` and `libgcc.a`, built for
armv7-a with Thumb-2, because the Raspbian GCC version directory does not
match. Those objects, not the project code, raised the attribute.

The build now uses the **Raspbian chroot's own gcc** as compiler and linker
driver:

- `CC_arm_unknown_linux_gnueabihf`, `CXX_...` and
  `CARGO_TARGET_ARM_UNKNOWN_LINUX_GNUEABIHF_LINKER` point at small wrapper
  scripts. Each wrapper rewrites host paths under the rootfs to their chroot
  equivalents and executes `/usr/bin/gcc` (or `g++`) through
  `packaging/with-chroot.sh`, i.e. under `QEMU_CPU=arm1176`. Every crt object,
  `libgcc.a`, `libc_nonshared.a` and libc is therefore the Raspbian ARMv6 one.
- Rust still compiles on the host, using rustup's prebuilt
  `arm-unknown-linux-gnueabihf` std, which is ARMv6. The build tree lives under
  `rootfs/build/` so the chroot can see it; `~/.rustup` and `~/.cargo` are
  bind-mounted into the rootfs at the same paths because rustc passes the std
  rlib paths straight to the linker.
- `PKG_CONFIG_SYSROOT_DIR` is deliberately unset: with a native chroot gcc the
  `-I`/`-L` flags from the Raspbian `.pc` files must stay chroot-absolute
  (`/usr/include`, `/usr/lib/arm-linux-gnueabihf`). `PKG_CONFIG_LIBDIR` still
  restricts pkg-config to the rootfs.

The `audio` job already compiles nqptp and shairport-sync with this same
native chroot gcc and its `readelf -A` check passes as v6, which confirms the
rootfs's crt objects and `libgcc.a` are ARMv6. The librespot build reuses that
known-good path instead of the host cross linker driver.

### Acceptance policy

The final librespot binary does **not** read `Tag_CPU_arch: v6`, and that is
expected. `readelf` reports the maximum attribute over every linked input, and
the ring crate ships ARM assembly objects built for ARMv7 (`Tag_CPU_arch: v7`,
NEON, Thumb-2). ring selects those paths at run time from the CPU capabilities
and falls back to its ARMv4/ARMv6 paths otherwise, so they are not executed on
an ARM1176. The evidence:

- The last CI run's final binary reads `Tag_CPU_arch: v7` with the same ring
  objects, while every other input — `crt*.o`, `libgcc.a`, other rlib members
  and std — is ARMv6, confirming the chroot-gcc link works.
- The only non-ARMv6 inputs are seven ring crate asm objects in a
  `libring-*.rlib`: `*-armv4-mont-linux32.o`,
  `*-bsaes-armv7-linux32.o`, `*-chacha-armv4-linux32.o`,
  `*-ghash-armv4-linux32.o`, `*-sha256-armv4-linux32.o`,
  `*-sha512-armv4-linux32.o` and `*-vpaes-armv7-linux32.o`.
- A librespot binary built natively on a real Raspberry Pi Zero W reads
  `Tag_CPU_arch: v7` with the same ring objects and runs correctly, which is
  the same reason.

A blanket "must be v6" assertion is therefore wrong for librespot. The
`Verify ARMv6 (ring runtime dispatch allowed)` step runs

```bash
packaging/diagnose-arch.sh --allow-ring <binary> <target-release-dir> \
    <rust-std-lib-dir> <rootfs>
```

and passes **if and only if** every non-ARMv6 input found by the scan is a
ring crate asm object whose name matches `(armv4|armv7)-.*linux32\.o` as a
substring (the names carry an algorithm prefix, e.g.
`bsaes-armv7-linux32.o`) and that sits inside a `libring-*.rlib`. Every other input — `crt1.o`, `crti.o`,
`crtn.o`, `crtbeginS.o`, `crtendS.o`, every member of `libgcc.a`, every other
rlib member and std — must be v6/v6K/v6KZ. Anything else fails with the list
of offending objects and an explicit "would crash with SIGILL on the Pi Zero
W" message. On success the script prints
`accepted: only ring runtime-dispatched asm is ARMv7`.

The same script without `--allow-ring` is the diagnostic step, which still
runs on any job failure (`if: failure()`, `continue-on-error: true`) and lists
the offending inputs. The strict `readelf -A` v6 assertion for shairport-sync
and nqptp is unchanged: those binaries must remain pure v6.

`librespot --version` still runs inside the chroot under `QEMU_CPU=arm1176`
before packaging, so a binary that uses a non-ARMv6 instruction at startup
fails the smoke test even if the attribute policy passes. It is mandatory; the
deb build, artifact upload and release job all run only after it succeeds.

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
gh run download <run-id> -D ci-debs     # debs-audio, debs-librespot, debs-endpoint
```

A tag push runs it too, attaches the debs to the GitHub Release and publishes
them to the apt `canary` suite:

```bash
git tag v0.1.0 && git push origin v0.1.0
```

Every compiled deb version is `<upstream>-<GITHUB_RUN_NUMBER>` (for example
`5.6.2-57`). `multiroom-endpoint` uses the top-level `VERSION` file, so it is
`<major.minor>-<GITHUB_RUN_NUMBER>` (for example `1.0-57`). Local builds use
`-0local`.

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

To try the CI debs on the canary endpoint (the final acceptance test for the
librespot ARMv6 policy — install and play audio):

```bash
sudo dpkg -i multiroom-*.deb
sudo multiroom-configure     # from multiroom-endpoint; uses /etc/multiroom/endpoint.env
shairport-sync -V
librespot --version
sudo systemctl restart nqptp shairport-sync librespot
# then play audio to the canary over AirPlay and listen
```

`multiroom-endpoint` installs the config templates and the configure command;
its postinst seeds `/etc/multiroom/endpoint.env` and renders the units. The
librespot .deb deliberately contains only the binary. `Conflicts/Replaces:
shairport-sync` means the distro package, if present, is removed by this
install.

## Known risks

- **The final proof is on hardware.** CI verifies the input policy and that
  `librespot --version` runs under `QEMU_CPU=arm1176`, but QEMU is not an
  ARM1176. The real acceptance test is installing the CI
  `multiroom-librespot` deb on the canary Pi Zero W and playing audio (see
  below). Treat that run as the proof; the policy only makes a regression
  visible earlier.
- **Keyring drift.** `make-rootfs.sh` looks for `raspbian-archive-keyring` in
  the pool listings, falling back to a known filename. If both miss, it warns
  and disables GPG verification for the rootfs; fix the URL rather than living
  with that.
- **Cache size.** The rootfs tarball is several hundred MB and lives in the
  Actions cache (10 GB per repository). Delete old entries if the cache
  evicts.
- **librespot / ARMv6.** The binary deliberately reads `Tag_CPU_arch: v7`
  because of ring's run-time-dispatched ARM asm; see the acceptance policy
  above. The diagnostic step names any non-ARMv6 input that is not such asm.
  If the QEMU smoke test dies with SIGILL, the failing input is not a path ring
  dispatches around: patch ring's ARM assembly and document it here.
- **Cross sysroot.** The Rust build now compiles C and links with the Raspbian
  rootfs's own compiler, not the runner's. `PKG_CONFIG_LIBDIR` (not
  `PKG_CONFIG_PATH`) restricts pkg-config to the rootfs, and
  `PKG_CONFIG_SYSROOT_DIR` is unset so its flags are valid inside the chroot.
  The chroot-gcc link is confirmed by the last CI run: all non-ring inputs are
  ARMv6.
- **No versioned `Depends:`.** `ldd` + `dpkg -S` yields package names only. An
  apt upgrade that changes a soname can still break an installed deb; the
  health checks in `docs/updates.md` §3 catch that.
- **Publishing is separate from building.** The `publish` job commits debs to
  the apt repository, but it does not prove they run on a Pi. The bench Zero
  remains the canary; promotion to `stable` waits for the soak and for the
  `hold` label. See [`apt.md`](apt.md).
