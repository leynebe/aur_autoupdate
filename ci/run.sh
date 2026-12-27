#!/usr/bin/env bash
# Run one step of container.sh in a fresh Arch container, with only the
# mounts that step needs:
#
#   run.sh sources <pkgname> <pkgver> <pkgrel>
#   run.sh build   <pkgname>
#   run.sh publish <pkgname>      # needs AUR_SSH_PRIVATE_KEY in the environment
#
# State goes in $WORK_DIR/<pkgname>/ (default ./_work): sources/ holds the
# patch made by `sources`, packages/ the packages made by `build`.
# CONTAINER_ENGINE picks docker (default) or podman; IMAGE the Arch image.
set -euo pipefail

step=${1:?step} pkgname=${2:?pkgname}
[[ $pkgname =~ ^[a-z0-9@._+-]+$ ]] || { echo "run: bad pkgname '${pkgname}'" >&2; exit 2; }

ci=$(dirname "$(readlink -f "$0")")
engine=${CONTAINER_ENGINE:-docker}
# pinned: the publish container holds the AUR key. To move it on, see README
image=${IMAGE:-docker.io/archlinux/archlinux:base-devel@sha256:d102cfba75dd1761f26586e604200ae35019981b79452744c7b2285b17b5db9c}
work=${WORK_DIR:-$PWD/_work}/${pkgname}
mkdir -p "${work}/sources" "${work}/packages"

args=(run --rm -v "${ci}:/ci:ro")
case "$step" in
# the read-only workflow token, for update-pins.sh's GitHub API call; only
# here, never in the build container that runs upstream code
sources) args+=(-v "${work}/sources:/out" -e GITHUB_TOKEN) ;;
build)   args+=(-v "${work}/sources:/in:ro" -v "${work}/packages:/out") ;;
# -e NAME passes the variable through only when it is set here
publish) args+=(-v "${work}/sources:/in:ro" -e AUR_SSH_PRIVATE_KEY -e AUR_GIT_NAME -e AUR_GIT_EMAIL) ;;
*) echo "run: unknown step '${step}'" >&2; exit 2 ;;
esac

exec "$engine" "${args[@]}" "$image" bash /ci/container.sh "$@"
