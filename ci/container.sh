#!/usr/bin/env bash
# One step of an AUR package update. Runs as root inside a fresh
# archlinux:base-devel container (started by run.sh), and does the work as an
# unprivileged "builder" user through the package's own Makefile:
#
#   sources <pkgname> <pkgver> <pkgrel>
#       Clone the AUR repo, run `make sources` (bump, checksums, pins,
#       .SRCINFO), and write the result to /out: update.patch (against the
#       commit in base), version.
#   build <pkgname>
#       Fresh clone at /in/base, apply /in/update.patch, build with makepkg,
#       lint with namcap, then `make test` (install, smoke-test, remove).
#       The built packages go to /out.
#   publish <pkgname>
#       Fresh SSH clone, apply /in/update.patch, `make publish` (commit, push).
#       Needs AUR_SSH_PRIVATE_KEY; AUR_GIT_NAME/AUR_GIT_EMAIL are optional and
#       default to the author of the last AUR commit.
#
# Each step gets its own container, and only `sources` and `publish` see
# anything that is kept: `build` runs upstream's build code, so it gets the
# patch read-only and can't touch what is published or the scripts run later.
set -euo pipefail

step=$1 pkgname=$2
here=$(dirname "$(readlink -f "$0")")
repo=/home/builder/pkg

log() { printf '\033[0;33m==>\033[1;37m %s\033[0m\n' "$*"; }
as_builder() { runuser -u builder -- env HOME=/home/builder "$@"; }

setup() {
    log "Preparing the container"
    sed -i 's/^#\?ParallelDownloads.*/ParallelDownloads = 8/' /etc/pacman.conf
    # the image is pinned and ages: refresh the keyring first, so packages
    # signed by newer keys still verify
    pacman -Sy --noconfirm --needed archlinux-keyring
    pacman -Su --noconfirm --needed git openssh pacman-contrib jq "$@"
    useradd -m builder
    git config --system --add safe.directory '*'
}

clone() {
    log "Cloning ${pkgname} from the AUR"
    as_builder git clone "$1" "$repo"
}

apply_patch() {
    local base
    base=$(cat /in/base)
    if [ "$(git -C "$repo" rev-parse HEAD)" != "$base" ]; then
        echo "The AUR moved since the update was prepared (now $(git -C "$repo" rev-parse --short HEAD), prepared on ${base:0:7})" >&2
        exit 1
    fi
    # not --index: `make commit` stages its own list of files, as it does locally
    as_builder git -C "$repo" apply /in/update.patch
    git -C "$repo" status --short
}

case "$step" in
sources)
    pkgver=$3 pkgrel=$4
    setup
    clone "https://aur.archlinux.org/${pkgname}.git"
    cd "$repo"
    git rev-parse HEAD > /out/base

    log "make sources pkgver=${pkgver} pkgrel=${pkgrel}"
    as_builder make sources pkgver="$pkgver" pkgrel="$pkgrel"

    got=$(awk -F ' = ' '$1 ~ /^\tpkgver$/ { v=$2 } $1 ~ /^\tpkgrel$/ { r=$2 } END { print v "-" r }' .SRCINFO)
    [ "$got" = "${pkgver}-${pkgrel}" ] || { echo ".SRCINFO says ${got}, expected ${pkgver}-${pkgrel}" >&2; exit 1; }
    echo "$got" > /out/version

    # everything not ignored, new files included
    as_builder git add -A
    git diff --cached --stat
    git diff --cached --binary > /out/update.patch
    [ -s /out/update.patch ] || { echo "make sources changed nothing" >&2; exit 1; }
    ;;

build)
    setup namcap xorg-server-xvfb
    # makepkg -s and `make test` install and remove packages with sudo
    echo 'builder ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/builder
    clone "https://aur.archlinux.org/${pkgname}.git"
    as_builder git -C "$repo" checkout -q --detach "$(cat /in/base)"
    apply_patch
    cd "$repo"

    log "Building with makepkg"
    as_builder makepkg --syncdeps --noconfirm

    # advisory only; bundled runtimes (strata-app) give thousands of warnings,
    # so the log shows the errors and the full report goes to /out
    log "namcap (advisory, full report in namcap.log)"
    mapfile -t pkgs < <(as_builder makepkg --packagelist)
    for f in PKGBUILD "${pkgs[@]}"; do
        [ -f "$f" ] && { as_builder namcap "$f" || true; }
    done > /out/namcap.log 2>&1
    grep ' E: ' /out/namcap.log | cut -c1-300 || true
    echo "namcap: $(grep -c ' E: ' /out/namcap.log) errors, $(grep -c ' W: ' /out/namcap.log) warnings"

    # the Makefile's test target, minus its clean-chroot build (makepkg above
    # built in this fresh container instead): pacman -U, run the binary,
    # pacman -R. yes answers pacman's prompts; xvfb gives GUI apps a display
    log "make test"
    as_builder bash -c 'yes | xvfb-run -a make -o build test'

    for p in "${pkgs[@]}"; do
        [ -f "$p" ] && cp "$p" /out/
    done
    ;;

publish)
    [ -n "${AUR_SSH_PRIVATE_KEY:-}" ] || { echo "AUR_SSH_PRIVATE_KEY is not set" >&2; exit 1; }
    setup
    install -d -m700 -o builder -g builder /home/builder/.ssh
    # created 0600, not chmod-ed after the fact
    (umask 077 && printf '%s\n' "$AUR_SSH_PRIVATE_KEY" > /home/builder/.ssh/aur)
    install -m644 "${here}/aur_known_hosts" /home/builder/.ssh/known_hosts
    cat > /home/builder/.ssh/config <<'EOF'
Host aur.archlinux.org
    User aur
    IdentityFile ~/.ssh/aur
    IdentitiesOnly yes
    StrictHostKeyChecking yes
EOF
    chown -R builder:builder /home/builder/.ssh
    chmod 600 /home/builder/.ssh/aur

    clone "ssh://aur@aur.archlinux.org/${pkgname}.git"
    apply_patch
    cd "$repo"
    as_builder git config user.name "${AUR_GIT_NAME:-$(git log -1 --format=%an)}"
    as_builder git config user.email "${AUR_GIT_EMAIL:-$(git log -1 --format=%ae)}"

    log "make publish"
    as_builder make publish
    git log -1 --stat
    ;;

*)
    echo "usage: $0 sources|build|publish <pkgname> [pkgver pkgrel]" >&2
    exit 2
    ;;
esac
