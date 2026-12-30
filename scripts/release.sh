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
cp -R init.lua plugin.sh README.md LICENSE dart icons nvim python scripts swift "$work/"
rm -rf "$work/dart/.dart_tool"
cd "$work"
PUB_CACHE="$work/pub" scripts/build.sh
name="rex-agent-sidebar-macos-$(uname -m).tar.gz"
stage=$(mktemp -d)
trap 'rm -rf "$stage" "$work"' EXIT
mkdir -p "$here/dist" "$stage/rex-agent-sidebar/icons" "$stage/rex-agent-sidebar/licenses"
cp -R init.lua plugin.sh README.md LICENSE bin nvim python "$stage/rex-agent-sidebar/"
cp icons/*.png "$stage/rex-agent-sidebar/icons/"
rm -rf "$stage/rex-agent-sidebar/python/__pycache__"
# The Dart program contains these packages, so their licenses go with it.
python3 - "$stage/rex-agent-sidebar/licenses" <<'PY'
import json, pathlib, shutil, sys, urllib.parse
root = pathlib.Path("dart/.dart_tool")
used = {"highlight", "image", "archive", "xml", "petitparser", "collection", "meta",
        "path", "typed_data", "crypto", "posix", "ffi"}
for p in json.loads((root / "package_config.json").read_text())["packages"]:
    if p["name"] in used:
        folder = pathlib.Path(urllib.parse.unquote(urllib.parse.urlparse(p["rootUri"]).path))
        shutil.copy(folder / "LICENSE", pathlib.Path(sys.argv[1]) / (p["name"] + ".txt"))
PY
COPYFILE_DISABLE=1 tar --uid 0 --gid 0 --uname root --gname wheel \
  -czf "$here/dist/$name" -C "$stage" rex-agent-sidebar
if tar -xzOf "$here/dist/$name" | LC_ALL=C grep -aq "/Users/"; then
  echo "The package contains a path of this account. Do not publish it." >&2
  exit 1
fi
cd "$here/dist"
shasum -a 256 "$name" > "$name.sha256"
ls -l
