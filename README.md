# aur_autoupdate

GitHub Actions that keep these AUR packages on the latest upstream release:

| AUR package         | Upstream                                                   |
| ------------------- | ---------------------------------------------------------- |
| `grafana-alloy-bin` | [grafana/alloy](https://github.com/grafana/alloy)          |
| `rune-ide`          | [unstablebuild/rune](https://github.com/unstablebuild/rune) |
| `rune-ide-bin`      | [unstablebuild/rune](https://github.com/unstablebuild/rune) |
| `strata-app`        | [Niko1221/Strata](https://github.com/Niko1221/Strata)      |

The AUR repos stay the source of truth. The CI clones them and runs each
package's own Makefile, the same three steps as by hand:

1. **Detect**: every 6 hours, [`ci/check.sh`](ci/check.sh) compares the AUR
   version (AUR RPC) with the upstream `releases/latest` tag (no drafts, no
   pre-releases). A newer upstream version becomes `pkgver`, with `pkgrel=1`.
2. **Sources**: `make sources pkgver=… pkgrel=…` bumps the version, refreshes
   the checksums (or Strata's pins), and regenerates `.SRCINFO`. The result is
   saved as a patch.
3. **Build and test**: in a fresh container, the patch is applied to a clean
   clone, built with `makepkg -s`, linted with `namcap` (warnings only), then
   `make -o build test`: the Makefile's own install, smoke test and remove,
   minus its `extra-x86_64-build` step (the fresh container is the clean
   chroot). It runs under `xvfb-run` so GUI binaries have a display.
4. **Publish**: in another fresh container, the patch is applied to a fresh
   SSH clone and `make publish` commits it ("Bump package to x-y") and pushes.
   If the AUR moved since step 2, it stops instead.

Every step runs in its own `archlinux:base-devel` container. The build runs
upstream code, so it never sees the SSH key, the patch that gets published,
or the scripts that run after it.

The patch and the built packages are kept as a workflow artifact for 14 days.

## Setup

1. Push this folder to a GitHub repo. A private repo works, but scheduled
   runs then count against the Actions minutes.
2. Make an SSH key just for this CI, with no passphrase:
   `ssh-keygen -t ed25519 -N '' -C aur-autoupdate -f aur-autoupdate`.
   Add `aur-autoupdate.pub` to your AUR account under **My Account → SSH
   Public Key** (one per line, alongside your own key). The AUR has no
   per-package keys, so this key can push to every package you maintain.
3. In the GitHub repo, **Settings → Secrets and variables → Actions**:
   - secret `AUR_SSH_PRIVATE_KEY`: the contents of `aur-autoupdate`
   - optional variables `AUR_GIT_NAME` and `AUR_GIT_EMAIL`: the commit author.
     Without them, the CI uses the author of the package's last AUR commit.
4. Do a manual **Run workflow** with **dry run** ticked, to check the build
   and test steps first.

GitHub disables scheduled workflows after 60 days without repo activity.
The Actions tab then shows a button to turn the schedule back on.

## Manual runs

**Actions → AUR auto-update → Run workflow** takes these inputs:

- `package`: one package, or `all`
- `pkgver`: package this version instead of the latest release
- `pkgrel`: set it to rebuild the current `pkgver` (for example `2`)
- `dry_run`: build and test, but don't push

Nothing is published unless `pkgver-pkgrel` is newer than what is on the AUR.

## Running locally

The same scripts run with podman or docker:

```bash
ci/check.sh strata-app Niko1221/Strata
```

```bash
CONTAINER_ENGINE=podman ci/run.sh sources strata-app 0.2.44 1
```

```bash
CONTAINER_ENGINE=podman ci/run.sh build strata-app
```

The output goes to `_work/<pkgname>/`. `ci/run.sh publish <pkgname>` pushes
to the AUR, with `AUR_SSH_PRIVATE_KEY` set in the environment.

## Adding a package

The package needs a Makefile with the same `sources`, `test` (via `install`)
and `publish` targets as the others. Then add it to the `matrix` and the
`package` options in
[`.github/workflows/aur-autoupdate.yml`](.github/workflows/aur-autoupdate.yml).

## Notes

- Only `x86_64` is built and tested. The `aarch64` checksums of the `-bin`
  packages are refreshed by `updpkgsums`, but they are not tested.
- `strata-app` gets the runner's disk space freed first. Its Rust, Node and
  Python build is the slow one.
- `update-pins.sh` calls the GitHub API without a token. Shared runner IPs
  can hit the 60 requests/hour limit. If that happens, give it an
  `Authorization` header when `GITHUB_TOKEN` is set, and pass the token into
  the `sources` container.
