#!/usr/bin/env bash
set -euo pipefail
tag=${RELEASE_TAG:?Set RELEASE_TAG}
[[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]
archive=$(awk 'NR == 1 {print $2}' dist/SHA256SUMS)
case "$archive" in
    "rex-native-sim-${tag#v}-source.tar.gz"|"rex-native-sim-${tag#v}-macos-arm64.tar.gz") ;;
    *) echo "Unexpected archive for $tag" >&2; exit 1 ;;
esac
(cd dist && sha256sum --check SHA256SUMS)

# Finish an interrupted draft, but never replace assets in a published release.
state=$(gh release view "$tag" --json isDraft --jq 'if .isDraft then "draft" else "published" end' 2>/dev/null || true)
if [[ "$state" != published ]]; then
    if [[ -z "$state" ]]; then
        gh release create "$tag" --verify-tag --draft --title "rex-native-sim $tag" --generate-notes
    fi
    gh release upload "$tag" "dist/$archive" dist/install.sh dist/SHA256SUMS dist/rex-native-sim.rb --clobber
    gh release edit "$tag" --draft=false
fi

# On a retry the rebuilt archive can have a different digest. Always copy the
# formula attached to the published release, never the newly generated local one.
mkdir -p Formula
if [[ -f Formula/rex-native-sim.rb ]]; then
    current=$(sed -n 's/^  version "\([^"]*\)"/\1/p' Formula/rex-native-sim.rb)
    if [[ "$(printf '%s\n' "$current" "${tag#v}" | sort -V | tail -1)" != "${tag#v}" ]]; then
        echo "Leaving the newer tap entry $current in place"
        exit 0
    fi
fi
gh release download "$tag" --pattern rex-native-sim.rb --dir Formula --clobber
git add Formula/rex-native-sim.rb
if ! git diff --cached --quiet; then
    git -c user.name='github-actions[bot]' -c user.email='41898282+github-actions[bot]@users.noreply.github.com' \
        commit -m "chore(brew): update rex-native-sim to $tag"
    git push origin HEAD:main
fi
