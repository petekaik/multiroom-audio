# Changelog

All notable changes to this project. Format: [Keep a Changelog](https://keepachangelog.com/).

## Unreleased

### Changed
- librespot: the security audit now covers only the crates the armhf build ships
  (`cargo tree -e normal` with the build's own feature list), and those crates get
  semver-compatible security updates before the build. Issue #1 lists only findings
  that affect the shipped binary.
- The librespot feature list lives in one place, `packaging/pins.sh`.

### Fixed
- `multiroom-update apply` writes the output of `apt-get update` and the package
  upgrade to `/boot/firmware/multiroom-update-apt.log`, overwritten on every run, and
  the summary records `failed(apt-update:<exit>)` or `failed(upgrade:<exit>)`. The
  maintenance boot's journal is volatile, so a failed run's reason was lost. Issue #6.
