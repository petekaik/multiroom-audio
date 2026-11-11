# Alpine packages spike — uncertainties

Built by `alpine/packages/build.sh` (host wrapper around the Dockerfile). Output:
`alpine/out/multiroom-audio-alpine-armv6.tar.gz`, containing the installed
binaries (normally `/usr/bin/nqptp`, `/usr/bin/shairport-sync`, and
`/usr/bin/librespot` when available) plus every shared library `ldd` resolves
(`/lib`, `/usr/lib`), with absolute paths preserved.

## What is not verified

- **Package availability.** Written without network access. `nqptp`,
  `shairport-sync` and `librespot` are expected in Alpine community, but
  `librespot` is the least certain on armhf: if it is absent from the release's
  community, the script prints a warning and the tarball omits it. Enable
  `edge/community` or compile it only after checking that the musl versions
  match the base image.
- **AirPlay 2 in Alpine's shairport-sync.** The package may be older than the
  pin (5.6.2) or built without AirPlay 2. The script checks
  `shairport-sync -V` for `AirPlay2` and falls back to compiling both pinned
  sources if it is missing. If it passes, the packaged version is used, not the
  pin.
- **librespot version/features.** Alpine's package is unlikely to be the pinned
  0.8.0; the script only warns. Its build may omit the ALSA backend or Avahi
  zeroconf. Check `librespot --backend alsa` and discovery before use.
- **Not run.** Docker is not available in the authoring environment. The
  reviewer must run `alpine/packages/build.sh`; `buildx` plus ARM binfmt/QEMU
  must be registered (Docker Desktop provides this).
- **Build cost.** Source fallback compiles under QEMU armv6. `JOBS` defaults to
  2 to avoid OOM kills; expect a long build.

## Deliberate differences from the device build

- `--with-systemd-startup` is stripped from the pinned configure flags: Alpine
  uses OpenRC and the tarball has no init integration. All other flags from
  `packaging/pins.sh` are used, including `--with-airplay-2`.
- Sources are configured with `--prefix=/usr`, so compiled binaries land in the
  same paths as Alpine packages (the device build uses `/usr/local`).
- Only binaries and their directly resolved shared objects are shipped. Not
  included: `/etc` config, ALSA plugins and config, Avahi/D-Bus setup, CA
  certificates, OpenRC units, and nqptp's runtime privileges/shared memory
  setup. AirPlay 2 still needs a running nqptp and the normal endpoint config.
- The tarball is musl/armv6 only; it is not usable on Raspberry Pi OS (glibc).
