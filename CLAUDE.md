# multiroom-audio

AirPlay 2 and Spotify Connect endpoints on Raspberry Pi Zero W. **This repo is public**: no hostnames, addresses or
Wi-Fi details; per-device values live in the git-ignored `config/endpoint.env`.

| For | Read |
|---|---|
| Building a device, troubleshooting | `README.md` |
| What CI builds, publishes and promotes | `docs/pipeline.md`, `docs/ci.md` |
| Repository layout, suites, hold and promote | `docs/apt.md` |
| How a device updates itself | `docs/device-updates.md`, `docs/updates.md` |

- **Test:** `shellcheck -x --source-path=SCRIPTDIR -e SC2015 scripts/*`, `scripts/test-bump-pins.sh`,
  `scripts/test-endpoint-package.sh`, and `bash scripts/check-public.sh` before every push.
  It always flags the shell code in `config/net-backend.sh` (a false alarm); anything else is a real leak.
- **A merge to master is a release to `canary`**, and canary moves to `stable` after 3 days unless an open issue
  labelled `hold` or `canary-regression` stops it. Don't merge a pin bump nobody has played audio through.
- **ARMv6 only.** Debian `armhf` packages are ARMv7 and crash on a Zero W.
- Device work goes over ssh, on the canary device first. The journal is volatile: log long upgrades to disk.
