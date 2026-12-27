# aur_autoupdate

GitHub Actions that keep these AUR packages on the latest upstream release.
The list is in [`packages.json`](packages.json):

| AUR package         | Upstream                                                   |
| ------------------- | ---------------------------------------------------------- |
| `grafana-alloy-bin` | [grafana/alloy](https://github.com/grafana/alloy)          |
| `rune-ide`          | [unstablebuild/rune](https://github.com/unstablebuild/rune) |
| `rune-ide-bin`      | [unstablebuild/rune](https://github.com/unstablebuild/rune) |
| `strata-app`        | [Niko1221/Strata](https://github.com/Niko1221/Strata)      |

The AUR repos stay the source of truth. The CI clones them and runs each
package's own Makefile, the same three steps as by hand.

## How it works

The workflow runs every 6 hours, as three jobs:

1. **check**: [`ci/check-all.sh`](ci/check-all.sh) compares each package's
   AUR version (AUR RPC) with the upstream `releases/latest` tag (no drafts,
   no pre-releases). A newer upstream version becomes `pkgver`, with
   `pkgrel=1`. Only the packages that need an update go on to the next jobs.
2. **build**, one VM per package:
   - `make sources pkgver=… pkgrel=…` bumps the version, refreshes the
     checksums (or Strata's pins), and regenerates `.SRCINFO`. The result is
     uploaded as the `patch-<pkgname>` artifact.
   - In a fresh container, the patch is applied to a clean clone and built
     with `makepkg -s`. `namcap` lints it (advisory only; the full report is
     in the `packages-<pkgname>` artifact).
   - `make -o build test` runs the Makefile's own install, smoke test and
     remove, minus its `extra-x86_64-build` step: the fresh container is
     already a clean chroot. It runs under `xvfb-run` so GUI binaries have a
     display.
3. **publish**, on a fresh VM, for each package whose build passed:
   - It runs `make sources` again and checks that the result is the same
     patch as the one built and tested. If upstream or the AUR changed in
     between, it stops.
   - In a fresh container, `make publish` commits it ("Bump package to x-y")
     and pushes it over SSH.

The patch and the packages are kept as artifacts for 14 days.

## Where the key can and can't go

The AUR key can push to every package you maintain, so it stays away from
anything upstream controls:

- Only the publish job gets the `AUR_SSH_PRIVATE_KEY` secret. That job never
  runs `makepkg` or upstream code: `make publish` only reads the PKGBUILD
  with `awk`.
- Upstream's build code only runs in the build job, on another VM, as root
  in a container. That container has the patch read-only and can't touch the
  scripts. Even if it broke out of its container, the most it could do is
  make the publish job's patch check fail.
- The workflow has no `pull_request` triggers, so forks and PRs never get
  the secret. Only people with write access can start a manual run. The
  token is read-only (`contents: read`) and isn't kept in `.git/config`.
- The AUR host keys are pinned in [`ci/aur_known_hosts`](ci/aur_known_hosts).
  The actions are pinned by commit SHA (Dependabot keeps them current), and
  the Arch image by digest.
- Versions from the AUR and upstream must match a strict pattern before
  they go into job outputs or commands.

## Setup

1. Push this folder to a GitHub repo. A private repo works, but scheduled
   runs then count against the Actions minutes.
2. Make an SSH key just for this CI, with no passphrase, outside the repo:
   `ssh-keygen -t ed25519 -N '' -C aur-autoupdate -f ~/.ssh/aur-autoupdate`.
   Add `~/.ssh/aur-autoupdate.pub` to your AUR account under **My Account →
   SSH Public Key** (one per line, next to your own key). A dedicated key can
   be revoked without breaking your own pushes.
3. In the GitHub repo, **Settings → Secrets and variables → Actions**:
   - repository secret `AUR_SSH_PRIVATE_KEY`: the private key file as it is,
     from `-----BEGIN` to `-----END` (not base64)
   - optional repository variables `AUR_GIT_NAME` and `AUR_GIT_EMAIL`: the
     commit author. Without them, the CI uses the author of the package's
     last AUR commit.
4. Do a manual **Run workflow** with **dry run** ticked, to check the build
   and test steps first.

GitHub disables scheduled workflows after 60 days without repo activity.
The Actions tab then shows a button to turn the schedule back on.
Dependabot's pull requests count as activity.

## Manual runs

**Actions → AUR auto-update → Run workflow** takes these inputs:

- `package`: one package, or `all`
- `pkgver`: package this version instead of the latest release
- `pkgrel`: set it to rebuild the current `pkgver` (for example `2`)
- `dry_run`: build and test, but don't push

`pkgver` and `pkgrel` need a single package. Nothing is published unless
`pkgver-pkgrel` is newer than what is on the AUR.

## Running locally

The same scripts run with podman or docker:

```bash
ci/check-all.sh
```

```bash
CONTAINER_ENGINE=podman ci/run.sh sources strata-app 0.2.44 1
```

```bash
CONTAINER_ENGINE=podman ci/run.sh build strata-app
```

The output goes to `_work/<pkgname>/`. `ci/run.sh publish <pkgname>` pushes
to the AUR, with `AUR_SSH_PRIVATE_KEY` set in the environment.

## Maintenance

- **Adding a package**: it needs a Makefile with the same `sources`, `test`
  (via `install`) and `publish` targets as the others. Add it to
  [`packages.json`](packages.json) and to the `package` options in
  [`.github/workflows/aur-autoupdate.yml`](.github/workflows/aur-autoupdate.yml).
- **Moving the Arch image on**: every container runs `pacman -Syu`, so the
  pinned image only needs an occasional bump to keep the upgrade small. Run
  `podman pull docker.io/archlinux/archlinux:base-devel`, then put the digest
  from `podman image inspect --format '{{.Digest}}' docker.io/archlinux/archlinux:base-devel`
  into `image=` in [`ci/run.sh`](ci/run.sh).

## Notes

- Only `x86_64` is built and tested. The `aarch64` checksums of the `-bin`
  packages are refreshed by `updpkgsums`, but they are not tested.
- `strata-app` gets the runner's disk space freed first. Its Rust, Node and
  Python build is the slow one.
- `update-pins.sh` calls the GitHub API without a token. Shared runner IPs
  can hit the 60 requests/hour limit. If that happens, give it an
  `Authorization` header when `GITHUB_TOKEN` is set, and pass the token into
  the `sources` container.
