#!/usr/bin/env bash
# Decide whether an AUR package needs an update.
#
#   check.sh <pkgname> <upstream owner/repo> [pkgver] [pkgrel]
#
# Compares the version on the AUR with the latest upstream GitHub release (or
# with the pkgver/pkgrel given, for a manual run). Prints key=value lines:
#
#   current=<AUR pkgver-pkgrel>  pkgver=<target>  pkgrel=<target>  update=true|false
#
# Uses GITHUB_TOKEN for the GitHub API when it is set (higher rate limit).
set -euo pipefail

pkgname=$1 upstream=$2 want_ver=${3:-} want_rel=${4:-}

die() { echo "check: $*" >&2; exit 1; }

gh_api() {
    curl -fsSL --retry 3 \
        -H 'Accept: application/vnd.github+json' \
        ${GITHUB_TOKEN:+-H "Authorization: Bearer ${GITHUB_TOKEN}"} \
        "https://api.github.com/$1"
}

current=$(curl -fsSL --retry 3 "https://aur.archlinux.org/rpc/v5/info?arg%5B%5D=${pkgname}" \
    | jq -r '.results[0].Version // empty')
[ -n "$current" ] || die "${pkgname} not found on the AUR"
# like the target below, it's passed on as job outputs: only a plain version
[[ $current =~ ^[A-Za-z0-9._+~]+-[0-9]+(\.[0-9]+)?$ ]] || die "refusing AUR version '${current}'"
current_ver=${current%-*} current_rel=${current##*-}

if [ -n "$want_ver" ]; then
    pkgver=$want_ver
else
    # releases/latest skips drafts and pre-releases
    tag=$(gh_api "repos/${upstream}/releases/latest" | jq -r '.tag_name // empty')
    [ -n "$tag" ] || die "no release found for ${upstream}"
    pkgver=${tag#v}
fi

# these end up in sed expressions and shell commands: allow only what a
# pkgver/pkgrel may contain, so an odd upstream tag can't inject anything
[[ $pkgver =~ ^[A-Za-z0-9._+~]+$ ]] || die "refusing pkgver '${pkgver}'"

if [ -n "$want_rel" ]; then
    pkgrel=$want_rel
elif [ "$pkgver" = "$current_ver" ]; then
    pkgrel=$current_rel
else
    pkgrel=1
fi
[[ $pkgrel =~ ^[0-9]+(\.[0-9]+)?$ ]] || die "refusing pkgrel '${pkgrel}'"

target="${pkgver}-${pkgrel}"
# update only when the target is strictly newer than the AUR (sort -V agrees
# with vercmp for plain release versions like these)
newest=$(printf '%s\n%s\n' "$current" "$target" | sort -V | tail -n1)
if [ "$target" != "$current" ] && [ "$newest" = "$target" ]; then
    update=true
else
    update=false
fi

echo "==> ${pkgname}: AUR ${current}, target ${target}, update ${update}" >&2
printf 'current=%s\npkgver=%s\npkgrel=%s\nupdate=%s\n' "$current" "$pkgver" "$pkgrel" "$update"
