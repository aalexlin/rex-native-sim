#!/bin/sh
# Run on a clean macOS CI runner. Exercise the formula before publishing the tag.
set -eu
tmp=$(mktemp -d)
tap=ci/rex-native-sim
formula="$tap/rex-native-sim"
mkdir -p "$tmp/Formula"
cp dist/rex-native-sim.rb "$tmp/Formula/"
git -C "$tmp" init -q
git -C "$tmp" add Formula
git -C "$tmp" -c user.name=CI -c user.email=ci@localhost commit -qm "Test formula"
brew tap "$tap" "$tmp"
cleanup() {
    if brew list --formula "$formula" >/dev/null 2>&1; then brew uninstall --formula "$formula"; fi
    brew untap "$tap"
    rm -rf "$tmp"
}
trap cleanup EXIT
if brew command trust >/dev/null 2>&1; then brew trust --formula "$formula"; fi
cache=$(brew --cache --formula "$formula")
mkdir -p "$(dirname "$cache")"
cp "dist/rex-native-sim-$(./rex-native-sim --version)-source.tar.gz" "$cache"
brew install --formula "$formula"
test "$("$(brew --prefix)/bin/rex-native-sim" --version)" = "$(./rex-native-sim --version)"
cmp lua/rex-native-sim/init.lua "$(brew --prefix)/share/rex-native-sim/init.lua"
brew uninstall --formula "$formula"
