#!/bin/bash
# Shared logic for the multiroom-audio apt repository. Sourced by
# scripts/apt-publish.sh, scripts/apt-promote.sh and scripts/apt-verify.sh;
# not executed directly.
#
# Layout (one branch, served by GitHub Pages):
#   pool/main/<first-letter>/<package>/<file>.deb
#   suites/<suite>.txt    <repo-relative filename><TAB><ISO8601 published-at>
#   dists/<suite>/{Release,InRelease,Release.gpg}
#   dists/<suite>/main/binary-armhf/Packages{,.gz}   compiled programs
#   dists/<suite>/main/binary-all/Packages{,.gz}     multiroom-endpoint
#
# Release lists both architectures, so apt fetches binary-all for arch:all
# packages automatically; source lists must not restrict Architectures.
#
# The custom domain is the only supported URL: the github.io host redirects to
# http and apt refuses it.
APT_BASE_URL=${APT_BASE_URL:-https://gitpages.morgeweb.com/multiroom-audio-apt}
APT_ORIGIN=${APT_ORIGIN:-multiroom-audio}
APT_ARCH=${APT_ARCH:-armhf}
APT_ALL_ARCH=${APT_ALL_ARCH:-all}

apt_say() { printf '%s\n' "$*" >&2; }
apt_die() {
  apt_say "apt: $*"
  exit 1
}

apt_check_suite() {
  case ${1:-} in
    '' | *[!A-Za-z0-9._-]*) apt_die "invalid suite name: '${1:-}'" ;;
  esac
}

apt_suite_file() { printf '%s/suites/%s.txt\n' "$1" "$2"; }

# Package name from a Debian filename: multiroom-nqptp_1.2.9-57_armhf.deb
apt_package_of() {
  local base=${1##*/}
  printf '%s\n' "${base%%_*}"
}

# Version from a Debian filename: multiroom-nqptp_1.2.9-57_armhf.deb
apt_version_of() {
  local base=${1##*/}
  base=${base#*_}
  printf '%s\n' "${base%_*}"
}

apt_pool_path() {
  local pkg=$1 file=$2
  printf 'pool/main/%s/%s/%s\n' "${pkg:0:1}" "$pkg" "$file"
}

# The version of $3 currently listed in suite $2 of repository $1.
apt_suite_version() {
  local repo=$1 suite=$2 pkg=$3 file
  file=$(apt_suite_file "$repo" "$suite")
  [ -f "$file" ] || return 0
  awk -F '\t' -v pkg="$pkg" '
    {
      base = $1
      sub(/.*\//, "", base)
      if (index(base, pkg "_") == 1) {
        base = substr(base, length(pkg) + 2)
        sub(/_(armhf|all)\.deb$/, "", base)
        print base
        exit
      }
    }' "$file"
}

# Remove pool files no suite references, except the three newest versions of
# each package (a local rollback target).
apt_prune_pool() {
  local repo=$1 refs pkgdir pkg f base rest ver rel
  refs=$(mktemp)
  cat "$repo"/suites/*.txt 2>/dev/null | cut -f1 | LC_ALL=C sort -u >"$refs" || true
  for pkgdir in "$repo"/pool/main/*/*; do
    [ -d "$pkgdir" ] || continue
    pkg=$(basename "$pkgdir")
    # sort -V is exact for our <upstream>-<run> versions (numeric parts only).
    for f in "$pkgdir"/*.deb; do
      [ -e "$f" ] || continue
      base=$(basename "$f")
      rest=${base#"${pkg}_"}
      ver=${rest%.deb}
      ver=${ver%_armhf}
      ver=${ver%_all}
      printf '%s\t%s\n' "$ver" "$f"
    done | LC_ALL=C sort -V -r | tail -n +4 | cut -f2- |
      while IFS= read -r f; do
        rel="pool/main/${pkg:0:1}/$pkg/$(basename "$f")"
        grep -qxF "$rel" "$refs" && continue
        apt_say "prune $rel"
        rm -f "$f"
      done
  done
  rm -f "$refs"
}

# Sign Release in $1 with the key in APT_SIGNING_KEY. The key is imported into
# a throwaway GNUPGHOME; the primary fingerprint is used with --default-key.
apt_sign_release() {
  local dir=$1 home fpr
  [ -n "${APT_SIGNING_KEY:-}" ] || apt_die "APT_SIGNING_KEY is not set"
  command -v gpg >/dev/null 2>&1 || apt_die "gpg is required to sign the repository"

  home=$(mktemp -d)
  chmod 700 "$home"
  if ! printf '%s\n' "$APT_SIGNING_KEY" |
    GNUPGHOME=$home gpg --batch --quiet --import; then
    rm -rf "$home"
    apt_die "could not import APT_SIGNING_KEY"
  fi

  fpr=${APT_SIGNING_KEY_FINGERPRINT:-}
  if [ -z "$fpr" ]; then
    fpr=$(GNUPGHOME=$home gpg --batch --with-colons --list-secret-keys |
      awk -F: '/^fpr:/ { print $10; exit }')
  fi
  if [ -z "$fpr" ]; then
    GNUPGHOME=$home gpgconf --kill gpg-agent 2>/dev/null || true
    rm -rf "$home"
    apt_die "APT_SIGNING_KEY has no secret key"
  fi

  if (
    cd "$dir" || exit 1
    GNUPGHOME=$home gpg --batch --yes --pinentry-mode loopback \
      --default-key "$fpr" --clearsign -o InRelease Release &&
      GNUPGHOME=$home gpg --batch --yes --pinentry-mode loopback \
        --default-key "$fpr" --detach-sign --armor -o Release.gpg Release
  ); then
    GNUPGHOME=$home gpgconf --kill gpg-agent 2>/dev/null || true
    rm -rf "$home"
  else
    GNUPGHOME=$home gpgconf --kill gpg-agent 2>/dev/null || true
    rm -rf "$home"
    apt_die "signing $dir failed"
  fi
}

# Regenerate dists/<suite> from suites/<suite>.txt: stage only the referenced
# pool files, run apt-ftparchive packages over the stage and release over the
# result, then sign. No Valid-Until: endpoints may be offline for a long time.
apt_regenerate_suite() {
  local repo=$1 suite=$2 file stage base release_tmp rel at all
  apt_check_suite "$suite"
  file=$(apt_suite_file "$repo" "$suite")
  [ -f "$file" ] || apt_die "missing $file"
  command -v apt-ftparchive >/dev/null 2>&1 ||
    apt_die "apt-ftparchive is required (install apt-utils)"

  stage=$(mktemp -d)
  base=$repo/dists/$suite
  release_tmp=$(mktemp)
  rm -rf "$base"
  mkdir -p "$base/main/binary-$APT_ARCH" "$base/main/binary-$APT_ALL_ARCH"
  : >"$base/main/binary-$APT_ARCH/Packages"
  : >"$base/main/binary-$APT_ALL_ARCH/Packages"

  while IFS=$'\t' read -r rel at; do
    [ -n "$rel" ] || continue
    if [ ! -f "$repo/$rel" ]; then
      rm -rf "$stage" "$release_tmp"
      apt_die "suite $suite references missing $rel"
    fi
    mkdir -p "$stage/$(dirname "$rel")"
    cp "$repo/$rel" "$stage/$rel"
  done <"$file"

  # apt-ftparchive emits one stanza per deb, with a Filename relative to the
  # scanned tree. Split that stream by Architecture so each index gets its own
  # packages and the Filename stays pool/... in both.
  all=$(mktemp)
  if ! (cd "$stage" && apt-ftparchive packages pool) >"$all"; then
    rm -rf "$stage" "$release_tmp" "$all"
    apt_die "apt-ftparchive packages failed"
  fi
  if ! awk -v dir="$base/main" -v arch="$APT_ARCH" -v all="$APT_ALL_ARCH" '
    BEGIN { RS = ""; FS = "\n"; bad = 0 }
    {
      a = ""
      for (i = 1; i <= NF; i++)
        if ($i ~ /^Architecture: /) { a = substr($i, 15); break }
      if (a == "") a = arch
      if (a != arch && a != all) {
        printf "unsupported architecture %s\n", a > "/dev/stderr"
        bad = 1
        exit
      }
      print $0 "\n" >> (dir "/binary-" a "/Packages")
      close(dir "/binary-" a "/Packages")
    }
    END { exit bad }
  ' "$all"; then
    rm -rf "$stage" "$release_tmp" "$all"
    apt_die "unsupported architecture in $suite"
  fi
  rm -f "$all"

  gzip -9n -c "$base/main/binary-$APT_ARCH/Packages" \
    >"$base/main/binary-$APT_ARCH/Packages.gz"
  gzip -9n -c "$base/main/binary-$APT_ALL_ARCH/Packages" \
    >"$base/main/binary-$APT_ALL_ARCH/Packages.gz"

  # Redirect outside the scanned tree: Release must not hash itself.
  if ! (
    cd "$base" || exit 1
    apt-ftparchive \
      -o "APT::FTPArchive::Release::Origin=$APT_ORIGIN" \
      -o "APT::FTPArchive::Release::Label=$APT_ORIGIN" \
      -o "APT::FTPArchive::Release::Suite=$suite" \
      -o "APT::FTPArchive::Release::Codename=$suite" \
      -o "APT::FTPArchive::Release::Architectures=$APT_ARCH $APT_ALL_ARCH" \
      -o "APT::FTPArchive::Release::Components=main" \
      release . >"$release_tmp"
  ); then
    rm -rf "$stage" "$release_tmp"
    apt_die "apt-ftparchive release failed"
  fi
  mv "$release_tmp" "$base/Release"
  rm -rf "$stage"

  apt_sign_release "$base"
  apt_say "regenerated and signed dists/$suite"
}
