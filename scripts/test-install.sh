#!/bin/sh
set -eu
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export REX_NATIVE_SIM_PREFIX="$tmp/prefix with spaces"
export REX_CONFIG="$tmp/config/init.lua"
mkdir -p "$tmp/mock-bin"
printf '%s\n' '#!/bin/sh' 'test "$*" = "--autostart=false --timeout 3s config reload"' > "$tmp/mock-bin/rex"
chmod +x "$tmp/mock-bin/rex"
export PATH="$tmp/mock-bin:$PATH"
version=$(./rex-native-sim --version)
archive="dist/rex-native-sim-$version-source.tar.gz"
# Seed the layout used by the v0.1.0 script and verify the same stable paths upgrade.
root="$REX_NATIVE_SIM_PREFIX/share/rex-native-sim"
mkdir -p "$root/v0.1.0-test/bin" "$REX_NATIVE_SIM_PREFIX/bin"
printf '%s\n' rex-native-sim > "$root/.installer"
touch "$root/v0.1.0-test/bin/rex-native-sim"
ln -s v0.1.0-test "$root/current"
ln -s "$root/current/bin/rex-native-sim" "$REX_NATIVE_SIM_PREFIX/bin/rex-native-sim"
tar -tzf "$archive" > "$tmp/files"
grep -Fx "rex-native-sim-$version/Sources/main.swift" "$tmp/files"
if grep -Eq '/(rex-native-sim|layout-test)$' "$tmp/files"; then exit 1; fi
# Exercise the same quarantine attribute a downloaded or AirDropped archive can carry.
cp "$archive" "$tmp/download.tar.gz"
archive="$tmp/download.tar.gz"
xattr -w com.apple.quarantine "0083;$(printf '%x' "$(date +%s)");Safari;$(uuidgen)" "$archive"
# Preserve a symlinked config, migrate the old registration, and keep a top-level return.
mkdir -p "$(dirname "$REX_CONFIG")"
ln -s real.lua "$REX_CONFIG"
printf '%s\n' '-- keep this user setting' > "$tmp/original.lua"
cp "$tmp/original.lua" "$tmp/config/real.lua"
printf 'dofile("%s/current/share/rex-native-sim/init.lua").setup("%s/bin/rex-native-sim")\n' \
    "$root" "$REX_NATIVE_SIM_PREFIX" >> "$tmp/config/real.lua"
printf 'return\n' >> "$tmp/config/real.lua"
printf 'return\n' >> "$tmp/original.lua"
developer=$(sh scripts/with-xcode.sh)
ln -s "$developer/../.." "$tmp/Custom IDE.app"
for pass in 1 2; do
    if [ "$pass" = 2 ]; then export DEVELOPER_DIR="$tmp/Custom IDE.app"; fi
    sh dist/install.sh --archive "$archive"
    [ "$("$REX_NATIVE_SIM_PREFIX/bin/rex-native-sim" --version)" = "$version" ]
    if xattr -p com.apple.quarantine "$root/current/bin/rex-native-sim" >/dev/null 2>&1; then exit 1; fi
    test "$(grep -c '^-- >>> rex-native-sim >>>$' "$REX_CONFIG")" = 1
    cmp lua/rex-native-sim/init.lua "$REX_NATIVE_SIM_PREFIX/share/rex-native-sim/current/share/rex-native-sim/init.lua"
done
unset DEVELOPER_DIR
test "$(cat "$root/current/share/rex-native-sim/developer-dir")" = "$developer"
"$REX_NATIVE_SIM_PREFIX/bin/rex-native-sim" --list | jq -e 'type == "array"'
if DEVELOPER_DIR="$tmp/missing" "$REX_NATIVE_SIM_PREFIX/bin/rex-native-sim" --list 2>"$tmp/error"; then exit 1; fi
grep -F "Invalid DEVELOPER_DIR: $tmp/missing" "$tmp/error"
test -f "$root/v0.1.0-test/bin/rex-native-sim"
touch "$tmp/bad.tar.gz"
if sh dist/install.sh --archive "$tmp/bad.tar.gz"; then exit 1; fi
"$REX_NATIVE_SIM_PREFIX/bin/rex-native-sim" --help
# Exercise the installed update entry point and a real upgrade into the existing prefix.
command_path="$REX_NATIVE_SIM_PREFIX/bin/rex-native-sim"
"$command_path" update --offline dist | grep -F 'already installed'
mkdir -p "$tmp/next/source" "$tmp/next/release"
tar -xzf "$archive" -C "$tmp/next/source"
next="${version%.*}.$((${version##*.} + 1))"
src="$tmp/next/source/rex-native-sim-$version"
sed -i '' "s/^let toolVersion = .*/let toolVersion = \"$next\"/" "$src/Sources/main.swift"
next_archive="$tmp/next/release/rex-native-sim-$next-source.tar.gz"
tar -czf "$next_archive" -C "$tmp/next/source" "rex-native-sim-$version"
sha=$(shasum -a 256 < "$next_archive" | awk '{print $1}')
sed -e "s/@VERSION@/$next/g" -e "s/@SHA256@/$sha/g" scripts/install.sh.in > "$tmp/next/release/install.sh"
mv "$next_archive" "$tmp/valid.tar.gz"
touch "$next_archive"
if "$command_path" update --offline "$tmp/next/release"; then exit 1; fi
test "$("$command_path" --version)" = "$version"
mv "$tmp/valid.tar.gz" "$next_archive"
REX_NATIVE_SIM_PREFIX="$tmp/wrong-prefix" "$command_path" update --offline "$tmp/next/release"
test "$("$command_path" --version)" = "$next"
test ! -e "$tmp/wrong-prefix"
test "$(cat "$root/current/share/rex-native-sim/developer-dir")" = "$developer"
if "$command_path" update --offline dist; then exit 1; fi
sh dist/install.sh --uninstall
test -L "$REX_CONFIG"
cmp "$REX_CONFIG" "$tmp/original.lua"
[ ! -e "$REX_NATIVE_SIM_PREFIX/share/rex-native-sim" ] && [ ! -L "$REX_NATIVE_SIM_PREFIX/bin/rex-native-sim" ]
