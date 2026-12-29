# Changelog

All notable changes to this project. Format: [Keep a Changelog](https://keepachangelog.com/).

## Unreleased

### Fixed
- endpoints restart shairport-sync when its AirPlay announcement disappears
  from avahi while it keeps running, so the speaker reappears in AirPlay within
  about 6 minutes instead of staying hidden until the next reboot (#17).
- multiroom-update: the nightly check fails, instead of logging "no updates
  pending", when apt fetched no lists from the multiroom repo (network down
  during the check, issue #6).

### Added
- `CLAUDE.md`: pointers, tests and release rules for coding agents.
- endpoints forward their journal to the central VictoriaLogs syslog receiver
  (TCP 514) when `LOG_HOST` is set in `endpoint.env`, with an in-memory queue
  that retries forever; `multiroom-update.service` now starts after `rsyslog`,
  so a failed maintenance/update boot leaves a trace off the device instead of
  only in the RAM journal. Forwarded messages are not also written to
  `/var/log`, and with `LOG_HOST` empty rsyslog stays off (journal only), so
  installing it costs no RAM or SD writes. Source installs get the same
  drop-in from `setup.sh`.
  (petekaik/ollama-workers#17)
- CI: the shared Portfolio checks workflow runs on every pull request and on
  pushes to master (README shape, no private addresses or secrets in tracked text).
- CI: a `pull_request` workflow runs ShellCheck over `scripts/` and the endpoint
  package and pin-bump tests.

### Changed
- shairport-sync 5.6.3 → 5.9: upstream security fixes, a fix for AirPlay sessions that
  dropped now and then, and artwork and remote control on nearby Apple devices. If a
  speaker is already in Apple Home, remove it and add it again (#15).
- librespot: the security audit now covers only the crates the armhf build ships
  (`cargo tree -e normal` with the build's own feature list), and those crates get
  semver-compatible security updates before the build. Issue #1 lists only findings
  that affect the shipped binary.
- The librespot feature list lives in one place, `packaging/pins.sh`.

### Fixed
- `multiroom-update apply` installs the `multiroom-*` packages first and runs the OS
  `dist-upgrade` after them. Since 5 Dec the Raspbian redirector sent the openssl
  3.5.10 download to a mirror that times out, which failed the whole upgrade and
  held matkakajari on 1.0-19. A failed OS upgrade now logs `os-failed(<exit>)` and
  keeps the multiroom packages. Issue #6.
- `multiroom-update apply` writes the output of `apt-get update` and the package
  upgrade to `/boot/firmware/multiroom-update-apt.log`, overwritten on every run, and
  the summary records `failed(apt-update:<exit>)` or `failed(upgrade:<exit>)`. The
  maintenance boot's journal is volatile, so a failed run's reason was lost. Issue #6.
