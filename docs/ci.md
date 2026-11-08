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
  `arm-unknown-linux-gnueabihf`. Rust runs on the host; C and the final link
  run through the Raspbian chroot's native gcc (see below). The binary must
  pass the ARMv6 check and run under QEMU. Marked `continue-on-error: true`: a
  Rust cross-build failure must not block the C packages.
- **release** — on a `v*` tag, attaches every built `.deb` to the GitHub
  Release.

## librespot: keeping the binary genuinely ARMv6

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
rootfs's crt objects and `libgcc.a` are ARMv6. The librespot change reuses that
known-good path instead of the host cross linker driver.

`Verify ARMv6` accepts only `Tag_CPU_arch: v6`, `v6K` or `v6KZ`, prints the full
`readelf -A` output, and otherwise fails with an explicit "would crash with
SIGILL on the Pi Zero W" message. A diagnostic step runs on failure
(`if: failure()`, `continue-on-error: true`): it reads the binary, extracts
every `.rlib` from the target `deps` directory and the Rust std lib directory,
extracts `libgcc.a`, and lists the `.o` members whose `Tag_CPU_arch` is not
v6/v6K/v6KZ (first 40). It also reads the chroot gcc's `crt1.o`, `crti.o`,
`crtn.o`, `crtbeginS.o` and `crtendS.o` via `gcc -print-file-name=...`. The
smoke test still runs `librespot --version` inside the chroot under
`QEMU_CPU=arm1176`.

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

- **The current librespot fix is untested.** The first run built the C
  packages but the cross-compiled librespot reported `Tag_CPU_arch: v7`; the
  chroot-native-gcc approach above is the fix, written from that evidence but
  not yet exercised in CI. Treat the next run as a debugging session; the new
  diagnostic step dumps the offending inputs if the attribute is still wrong.
  The C packages are unaffected.
- **Keyring drift.** `make-rootfs.sh` looks for `raspbian-archive-keyring` in
  the pool listings, falling back to a known filename. If both miss, it warns
  and disables GPG verification for the rootfs; fix the URL rather than living
  with that.
- **Cache size.** The rootfs tarball is several hundred MB and lives in the
  Actions cache (10 GB per repository). Delete old entries if the cache
  evicts.
- **librespot / ARMv6.** The v7 result in the first run came from the Ubuntu
  cross toolchain's crt/libgcc objects, not from ring; the build now drives the
  Raspbian chroot's gcc. If the binary is still not v6, the diagnostic step
  names the offending rlib member or toolchain object. If the QEMU smoke test
  dies with SIGILL while the attribute reads v6, patch ring's ARM assembly and
  document it here.
- **Cross sysroot.** The Rust build now compiles C and links with the Raspbian
  rootfs's own compiler, not the runner's. `PKG_CONFIG_LIBDIR` (not
  `PKG_CONFIG_PATH`) restricts pkg-config to the rootfs, and
  `PKG_CONFIG_SYSROOT_DIR` is unset so its flags are valid inside the chroot.
  This approach has not been exercised on CI yet (see below).
- **No versioned `Depends:`.** `ldd` + `dpkg -S` yields package names only. An
  apt upgrade that changes a soname can still break an installed deb; the
  health checks in `docs/updates.md` §3 catch that.
- **Not a complete update path.** This produces packages. Publishing them to
  an apt repository and having the Pis `apt upgrade` is the next step; the
  bench Zero remains the canary.
