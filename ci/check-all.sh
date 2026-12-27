#!/usr/bin/env bash
# Run check.sh for the packages in packages.json and print, as one line of
# JSON, the ones to update (the build/publish matrix):
#
#   check-all.sh [pkgname|all] [pkgver] [pkgrel]
#   -> [{"pkgname":…,"upstream":…,"pkgver":…,"pkgrel":…,"current":…}, …]
#
# A table of every package goes to $GITHUB_STEP_SUMMARY when it is set
# (stderr otherwise). If a check fails, the others are still printed and the
# exit status is 1.
set -euo pipefail

only=${1:-all} want_ver=${2:-} want_rel=${3:-}
ci=$(dirname "$(readlink -f "$0")")
list="${ci}/../packages.json"

if [ "$only" = all ] && { [ -n "$want_ver" ] || [ -n "$want_rel" ]; }; then
    echo "check-all: pkgver and pkgrel need a single package, not all" >&2
    exit 2
fi
if [ "$only" != all ] && ! jq -e --arg p "$only" 'any(.[]; .pkgname == $p)' "$list" >/dev/null; then
    echo "check-all: ${only} is not in packages.json" >&2
    exit 2
fi

updates='[]' failed=0
summary=('| Package | AUR | Target | Update |' '| --- | --- | --- | --- |')
while IFS= read -r pkg; do
    pkgname=$(jq -r .pkgname <<<"$pkg")
    upstream=$(jq -r .upstream <<<"$pkg")
    if [ "$only" != all ] && [ "$only" != "$pkgname" ]; then
        continue
    fi
    if ! out=$("${ci}/check.sh" "$pkgname" "$upstream" "$want_ver" "$want_rel"); then
        failed=1
        summary+=("| ${pkgname} | | | **check failed** |")
        continue
    fi
    current=$(sed -n 's/^current=//p' <<<"$out")
    pkgver=$(sed -n 's/^pkgver=//p' <<<"$out")
    pkgrel=$(sed -n 's/^pkgrel=//p' <<<"$out")
    update=$(sed -n 's/^update=//p' <<<"$out")
    summary+=("| ${pkgname} | ${current} | ${pkgver}-${pkgrel} | ${update} |")
    if [ "$update" = true ]; then
        updates=$(jq -c --argjson p "$pkg" --arg v "$pkgver" --arg r "$pkgrel" --arg c "$current" \
            '. + [$p + {pkgver: $v, pkgrel: $r, current: $c}]' <<<"$updates")
    fi
done < <(jq -c '.[]' "$list")

printf '%s\n' "${summary[@]}" >> "${GITHUB_STEP_SUMMARY:-/dev/stderr}"
echo "$updates"
exit "$failed"
