# CI pipeline — what runs and why

Three workflows: [`build-debs.yml`](../.github/workflows/build-debs.yml) builds
and publishes the packages, [`promote-stable.yml`](../.github/workflows/promote-stable.yml)
soaks canary and promotes it to stable, and
[`watch-upstream.yml`](../.github/workflows/watch-upstream.yml) watches upstream
and the pinned Rust dependencies. See [`apt.md`](apt.md) for the repository
layout and the suites.

## Triggers

| Event | Workflow / job | Result |
|---|---|---|
| A stable release of librespot, nqptp or shairport-sync | `watch-upstream` → `bump`, daily | `scripts/bump-pins.sh` rewrites the pins, opens (or updates) one `bump/upstream-<date>` PR, and dispatches `build-debs.yml` on that branch |
| A `cargo audit` finding in the pinned librespot | `watch-upstream` → `advisories`, daily | one open issue titled `librespot <version>: cargo audit findings`, updated in place |
| An OS or C-library security fix | **nothing here** | not rebuilt by CI. The device update agent applies Raspberry Pi OS packages from the apt repo on the device (separate work; not implemented here) |
| The start of a new ISO week | `watch-upstream` → `rootfs-freshness`, Monday | dispatches `build-debs.yml`; the cache key includes the ISO year-week, so the rootfs is rebuilt with current Raspbian security updates |
| A push to `master` touching the build inputs, a `v*` tag, or a manual run with `publish=true` | `build-debs` → `publish` | publishes the built debs to the `canary` suite and verifies the served repository |
| Daily at 05:23 UTC | `promote-stable` | promotes canary entries at least 3 days old to `stable`, unless an open `hold` or `canary-regression` issue blocks it |

## Notes

- `scripts/bump-pins.sh` runs locally too:
  `scripts/bump-pins.sh --dry-run`. Exit status is `0` current, `10` changed,
  `2` API or pin lookup failure. `GITHUB_TOKEN` is optional and only raises the
  API rate limit.
- `scripts/test-bump-pins.sh` exercises the bump logic offline with
  `curl file://` fixtures, including the prerelease fallback and dry run.
- Automation never merges. A bump PR is a proposal; the canary endpoint and
  `docs/updates.md` §3–§4 still decide whether it ships.
- `advisories` reports what the pinned tag ships. It never runs `cargo update`
  or edits `Cargo.lock`.
- The weekly rootfs refresh is the only build started without a pin change.
  `rootfs_epoch` still works for a manual cache bust:
  `gh workflow run build-debs.yml -f rootfs_epoch=YYYY-MM-DD`.
- Only the repository `GITHUB_TOKEN` is used; no other secrets.
