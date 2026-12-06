# Changelog

All notable changes to this project. Format: [Keep a Changelog](https://keepachangelog.com/).

## Unreleased

### Changed
- librespot: the security audit now covers only the crates the armhf build ships
  (`cargo tree -e normal` with the build's own feature list), and those crates get
  semver-compatible security updates before the build. Issue #1 lists only findings
  that affect the shipped binary.
- The librespot feature list lives in one place, `packaging/pins.sh`.
