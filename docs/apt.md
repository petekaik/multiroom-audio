# The apt repository

CI builds the four `multiroom-*` debs and publishes them to a separate,
public repository: [`petekaik/multiroom-audio-apt`](https://github.com/petekaik/multiroom-audio-apt),
served by GitHub Pages. It is stateless: no `reprepro`, no database, just
files and a plain-text suite list, so a publish is a normal commit.

## Layout

```
pool/main/m/multiroom-nqptp/multiroom-nqptp_1.2.9-57_armhf.deb
pool/main/m/multiroom-shairport-sync/multiroom-shairport-sync_5.6.2-57_armhf.deb
pool/main/m/multiroom-librespot/multiroom-librespot_0.8.0-57_armhf.deb
pool/main/m/multiroom-endpoint/multiroom-endpoint_1.0-57_all.deb
suites/canary.txt
suites/stable.txt
dists/canary/Release
dists/canary/InRelease
dists/canary/Release.gpg
dists/canary/main/binary-armhf/Packages
dists/canary/main/binary-armhf/Packages.gz
dists/canary/main/binary-all/Packages
dists/canary/main/binary-all/Packages.gz
dists/stable/...
```

- `pool/main/<first letter>/<package>/<file>.deb` holds every published deb.
- `suites/<suite>.txt` has one line per package:
  `<repo-relative filename><TAB><ISO8601 published-at>`. A suite holds one
  version of each package.
- `dists/<suite>/` is generated from the suite file. `Release` carries
  `Origin`, `Label`, `Suite`, `Codename`, `Architectures: armhf all`,
  `Components: main`, `Date` and the file hashes. There is deliberately **no
  `Valid-Until`**: an endpoint can be offline for months.
- `InRelease` is the clearsigned `Release`; `Release.gpg` is a detached armored
  signature. Both are made with the key whose public half is committed as
  `config/multiroom-archive.gpg`.
- The compiled packages are `armhf` because the target is Raspberry Pi OS
  trixie 32-bit on an ARMv6 Zero W. `multiroom-endpoint` is pure shell and
  config, so it is `Architecture: all` and lives in `binary-all`. Both indices
  are generated from the same suite file; `apt-ftparchive` output is split on
  the `Architecture` field. There are no source packages.

## Suites and versioning

| Suite | Published | Purpose |
|---|---|---|
| `canary` | every publish | the bench endpoint |
| `stable` | by promotion | the other endpoints |

A compiled deb version is `<upstream>-<GITHUB_RUN_NUMBER>`, for example
`5.6.2-57` or `0.8.0-57`. `multiroom-endpoint` uses the top-level `VERSION`
file instead, so its version is `<major.minor>-<GITHUB_RUN_NUMBER>`, for
example `1.0-57`. The run number makes every CI build strictly newer than the
last, which is what apt needs. Local builds use `-0local`, which sorts below
every CI version and is never published by CI. Versions stay readable through
`packaging/pins.sh`:

```bash
packaging/pins.sh shairport-ref        # 5.6.2
packaging/pins.sh deb-version shairport-sync   # 5.6.2-57 in CI, 5.6.2-0local locally
packaging/pins.sh deb-version endpoint         # 1.0-57 in CI, 1.0-0local locally
```

`scripts/apt-publish.sh` refuses to replace a suite entry with an equal or
older version, so re-running an old workflow cannot downgrade a device.

## Publishing canary

`.github/workflows/build-debs.yml` has a `publish` job that runs only when all
of these hold:

- a push to the source repository's default branch (`master`) touching
  `scripts/setup.sh`, `config/endpoint.env.example`, `packaging/**` or the
  workflow itself;
- a `v*` tag push;
- a manual run with `publish=true`.

It never runs on a pull request or another branch. The job downloads the
`debs-audio` and `debs-endpoint` artifacts and, when the librespot job
succeeded, `debs-librespot`. A failed librespot build does not stop the other
packages from being published; a failed audio or endpoint job does.

The job clones the apt repository over SSH with the `APT_DEPLOY_KEY` secret,
runs

```bash
bash scripts/apt-publish.sh canary <debs-dir> <apt-repo-checkout>
```

and signs with the `APT_SIGNING_KEY` secret. It then commits as
`petekaik <43112785+petekaik@users.noreply.github.com>` with a message such as
`canary: multiroom-nqptp 1.2.9-57, multiroom-shairport-sync 5.6.2-57`, pushes
with a three-attempt rebase retry, waits 60 seconds for Pages, and runs
`scripts/apt-verify.sh`. The deploy key file is removed in an `always()` step.

Publishing also prunes: a pool file no `suites/*.txt` references is removed,
except that the three newest versions of each package are always kept as local
rollback targets.

Manual publish of an existing build:

```bash
gh workflow run build-debs.yml -f publish=true
```

## Soak, hold, and promote now

`.github/workflows/promote-stable.yml` runs daily at 05:23 UTC and on demand.
It copies canary entries into stable only when

- the canary version is newer than stable's, and
- the canary entry's `published-at` is at least `soak_days` old (default 3).

Pool files already exist, so promotion only rewrites `suites/stable.txt`,
regenerates and signs `dists/stable`, commits `stable: ...`, and pushes.

**A human blocks promotion by opening an issue in this repository with the
label `hold`** (or `canary-regression`). While any such issue is open the
workflow logs the reason and does nothing. Close the issue to unblock.

Promote immediately, skipping the soak:

```bash
gh workflow run promote-stable.yml -f now=true
```

Or choose a different soak:

```bash
gh workflow run promote-stable.yml -f soak_days=7
```

## Adding the repository on a device

The canonical deb822 example is in the
[apt repository README](https://github.com/petekaik/multiroom-audio-apt).
In short, copy the public key from this repository and add a source:

```bash
sudo install -d -m 755 /usr/share/keyrings
sudo install -m 644 config/multiroom-archive.gpg \
  /usr/share/keyrings/multiroom-archive.gpg

sudo tee /etc/apt/sources.list.d/multiroom.sources >/dev/null <<'EOF'
Types: deb
URIs: https://gitpages.morgeweb.com/multiroom-audio-apt/
Suites: stable
Components: main
Signed-By: /usr/share/keyrings/multiroom-archive.gpg
EOF

sudo apt update
sudo apt install multiroom-endpoint
```

Do not add `Architectures: armhf`: the Release lists `armhf all`, and apt
fetches `binary-all` for the architecture-independent endpoint package on its
own. Use `Suites: canary` on the bench endpoint.

`multiroom-endpoint` depends on the three compiled packages, so this one
command installs the whole endpoint. It then renders the per-device config;
edit `/etc/multiroom/endpoint.env` and run `sudo multiroom-configure`. The
development path (`scripts/setup.sh base`) renders the same files through the
same command.

To hold a device on one suite, keep its `.sources` file pointed at that suite.
Do not add both suites: apt would pick the highest version from either.

## Verifying a publish

Both publishing workflows end with a 60-second wait for Pages and then:

```bash
scripts/apt-verify.sh https://gitpages.morgeweb.com/multiroom-audio-apt canary
```

The script downloads `InRelease`, verifies it with `gpgv` against
`config/multiroom-archive.gpg`, checks each `Packages.gz` listed in the signed
text (`binary-armhf` and, when present, `binary-all`) against its SHA256, then
HEADs every listed `Filename` and checks its SHA256. Any failure exits nonzero.
It can be run from a workstation too:

```bash
. scripts/apt-lib.sh
scripts/apt-verify.sh "$APT_BASE_URL" stable
```

## The Pages URL

Always use **`https://gitpages.morgeweb.com/multiroom-audio-apt/`**. The
`github.io` hostname redirects to plain HTTP, and apt refuses a repository
served over HTTP without `trusted=yes`. `APT_BASE_URL` in
`scripts/apt-lib.sh` is the single definition; the workflows source that file
instead of repeating the URL.

GitHub Pages must keep serving the apt repository's `main` branch. If the
custom domain or Pages publishing stops, new debs are still committed but
devices cannot fetch them; `apt-verify.sh` fails first.

## Key rotation outline

The current signing key is RSA 3072, no passphrase, fingerprint
`FC4EBB55680B953889FC45FDD7AB43C06442791B`. To rotate:

1. Generate the new key offline and export its public half.
2. Put **both** public keys in `config/multiroom-archive.gpg` (a keyring may
   contain several) and get that file onto every device. This is the awkward
   step: the device must trust the new key before the repository starts
   signing with it. Deliver it in a release signed by the old key, or copy it
   by hand.
3. Update the `APT_SIGNING_KEY` secret with the new private key and, if more
   than one secret key could be imported, set
   `APT_SIGNING_KEY_FINGERPRINT` to the new primary fingerprint. Publish once
   and confirm `apt-verify.sh` passes on `canary`.
4. After every device has the new keyring, remove the old public key from
   `config/multiroom-archive.gpg` and the old private key from the secret.

`scripts/apt-lib.sh` derives the fingerprint from the imported key when
`APT_SIGNING_KEY_FINGERPRINT` is not set.

## Files

| File | Role |
|---|---|
| `scripts/apt-lib.sh` | shared layout, prune, regenerate and signing logic; defines `APT_BASE_URL` |
| `scripts/apt-publish.sh` | publish debs to one suite |
| `scripts/apt-promote.sh` | copy eligible canary entries to stable |
| `scripts/apt-verify.sh` | verify a served suite over https |
| `scripts/build-endpoint-deb.sh` | build the arch:all endpoint deb locally |
| `.github/workflows/build-debs.yml` | build and publish canary |
| `.github/workflows/promote-stable.yml` | daily soak and promotion |
