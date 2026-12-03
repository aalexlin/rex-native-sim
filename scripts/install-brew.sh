#!/bin/sh
# Private Releases require authentication; prime only this formula's verified archive.
set -eu
repo=aalexlin/rex-native-sim
formula="$repo/rex-native-sim"
tap=$(brew --repo "$repo")
file="$tap/Formula/rex-native-sim.rb"
version=$(sed -n 's/^  version "\([^"]*\)"/\1/p' "$file")
sha=$(sed -n 's/^  sha256 "\([0-9a-f]*\)"/\1/p' "$file")
[ -n "$version" ] && [ "${#sha}" = 64 ] || { echo "Missing release metadata in $file" >&2; exit 1; }
# The checked-in formula may still reference the previous binary release.
archive=$(sed -n 's|^  url ".*/\([^/"]*\)"$|\1|p' "$file")
case "$archive" in
    "rex-native-sim-$version-source.tar.gz"|"rex-native-sim-$version-macos-arm64.tar.gz") ;;
    *) echo "Unexpected release archive in $file" >&2; exit 1 ;;
esac
# Homebrew 6+ requires explicit trust for some read-only commands on a new tap.
if brew command trust >/dev/null 2>&1; then brew trust --formula "$formula"; fi
cache=$(brew --cache --formula "$formula")
[ -n "$cache" ] || { echo "Homebrew does not support this release on your platform" >&2; exit 1; }
mkdir -p "$(dirname "$cache")"
tmp=$(mktemp "$cache.XXXXXXXX")
trap 'rm -f "$tmp"' EXIT
if ! curl -q -fsSL --proto '=https' "https://github.com/$repo/releases/download/v$version/$archive" -o "$tmp"; then
    command -v gh >/dev/null || { echo "Private release: sign in with gh to download $archive" >&2; exit 1; }
    gh release download "v$version" --repo "$repo" --pattern "$archive" --output "$tmp" --clobber
fi
actual=$(shasum -a 256 < "$tmp" | awk '{print $1}')
[ "$actual" = "$sha" ] || { echo "Archive SHA-256 mismatch" >&2; exit 1; }
mv -f "$tmp" "$cache"
if brew list --formula "$formula" >/dev/null 2>&1; then
    HOMEBREW_NO_AUTO_UPDATE=1 brew upgrade --formula "$formula"
else
    HOMEBREW_NO_AUTO_UPDATE=1 brew install --formula "$formula"
fi
helper="$(brew --prefix)/bin/rex-native-sim-setup"
if [ -x "$helper" ]; then "$helper"; fi
