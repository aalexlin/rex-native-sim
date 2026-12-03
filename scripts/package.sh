#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
version=$(sed -n 's/^let toolVersion = "\([^"]*\)"$/\1/p' Sources/main.swift)
printf '%s\n' "$version" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$'
if [ -n "${RELEASE_TAG:-}" ] && [ "$RELEASE_TAG" != "v$version" ]; then
    echo "Tag $RELEASE_TAG does not match binary version $version" >&2
    exit 1
fi
mkdir -p dist
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
source_dir="rex-native-sim-$version"
mkdir "$stage/$source_dir"
# Package tracked build inputs from the working tree, excluding local binaries and caches.
git ls-files -- Makefile Sources lua tests ThirdPartyNotices.txt README.md > "$stage/files"
printf '%s\n' LICENSE README.zh-CN.md scripts/rex-native-sim-setup scripts/with-xcode.sh scripts/update.py >> "$stage/files"
export COPYFILE_DISABLE=1
tar -cf "$stage/inputs.tar" -T "$stage/files"
tar -xf "$stage/inputs.tar" -C "$stage/$source_dir"
archive="$source_dir-source.tar.gz"
tar -czf "dist/$archive" -C "$stage" "$source_dir"
(cd dist && shasum -a 256 "$archive" > SHA256SUMS)
sha=$(cut -d ' ' -f 1 dist/SHA256SUMS)
for file in install.sh rex-native-sim.rb; do
    sed -e "s/@VERSION@/$version/g" -e "s/@SHA256@/$sha/g" "scripts/$file.in" > "dist/$file"
done
