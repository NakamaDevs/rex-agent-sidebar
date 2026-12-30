#!/bin/sh
# Builds the plugin and packs it into dist/, ready for a GitHub release.
set -eu
cd "$(dirname "$0")/.."
# The Dart program remembers the folder it was built in. Build in a neutral
# one, so that a release does not show who made it.
here=$PWD
work=/private/tmp/rex-agent-sidebar-build
rm -rf "$work"
mkdir "$work"
cp -R init.lua plugin.sh README.md LICENSE dart icons nvim scripts swift "$work/"
rm -rf "$work/dart/.dart_tool"
cd "$work"
PUB_CACHE="$work/pub" scripts/build.sh
name="rex-agent-sidebar-macos-$(uname -m).tar.gz"
stage=$(mktemp -d)
trap 'rm -rf "$stage" "$work"' EXIT
mkdir -p "$here/dist" "$stage/rex-agent-sidebar/icons" "$stage/rex-agent-sidebar/licenses"
cp -R init.lua plugin.sh README.md LICENSE bin nvim "$stage/rex-agent-sidebar/"
cp icons/*.png "$stage/rex-agent-sidebar/icons/"
# The Dart program contains these packages, so their licenses go with it.
(cd dart && ${DART:-dart} run tool/licenses.dart "$stage/rex-agent-sidebar/licenses")
COPYFILE_DISABLE=1 tar --uid 0 --gid 0 --uname root --gname wheel \
  -czf "$here/dist/$name" -C "$stage" rex-agent-sidebar
if tar -xzOf "$here/dist/$name" | LC_ALL=C grep -aq "/Users/"; then
  echo "The package contains a path of this account. Do not publish it." >&2
  exit 1
fi
cd "$here/dist"
shasum -a 256 "$name" > "$name.sha256"
ls -l
