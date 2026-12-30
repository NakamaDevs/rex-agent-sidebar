#!/bin/sh
# Tests "plugin.sh setup" with a config and a rex of its own.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd -P)
work=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin"
cat > "$work/bin/rex" <<'REX'
#!/bin/sh
case "$2" in
  check) ! grep -q BROKEN "$3" || { echo "error: broken"; exit 1; } ;;
  reload) echo reload >> "$REX_LOG" ;;
esac
REX
chmod +x "$work/bin/rex"
export PATH="$work/bin:$PATH" REX_CONFIG="$work/rex/init.lua" REX_LOG="$work/log"
export XDG_CONFIG_HOME="$work"
line="dofile(\"$root/init.lua\")"

is() { # name, expected, actual
  [ "$2" = "$3" ] || { printf 'FAIL %s\nexpected: %s\nactual:   %s\n' "$1" "$2" "$3"; exit 1; }
  echo "ok   $1"
}
config() { mkdir -p "$work/rex"; rm -f "$work"/rex/*; [ $# -eq 0 ] || printf '%s\n' "$@" > "$REX_CONFIG"; }
setup() { "$root/plugin.sh" setup "$@" > "$work/out" 2>&1; }

config
setup --yes
is "creates a config" "$line.setup{}" "$(cat "$REX_CONFIG")"
is "reloads it" reload "$(cat "$REX_LOG")"
setup --yes
is "does nothing the second time" "$line.setup{}" "$(cat "$REX_CONFIG")"

config '-- mine' 'rex.bind("a", "b")'
setup --dry-run
is "a dry run changes nothing" "-- mine
rex.bind(\"a\", \"b\")" "$(cat "$REX_CONFIG")"
setup --yes
is "adds a line to a config" "-- mine
rex.bind(\"a\", \"b\")

$line.setup{}" "$(cat "$REX_CONFIG")"
is "keeps a copy" "-- mine
rex.bind(\"a\", \"b\")" "$(cat "$REX_CONFIG".before-*)"

config '-- require("rex-agent-sidebar")' 'require("rex-agent-sidebar").setup{' '  side = "right",' '}'
setup --yes
is "keeps the options" "-- require(\"rex-agent-sidebar\")
$line.setup{
  side = \"right\",
}" "$(cat "$REX_CONFIG")"

is "the versions agree" "$(sed -n 's/^version: //p' "$root/dart/pubspec.yaml")" \
  "$(sed -n 's/^local M = { version = "\(.*\)" }$/\1/p' "$root/init.lua")"

config 'BROKEN'
setup --yes && { echo "FAIL a broken config passed"; exit 1; }
is "puts the old config back" BROKEN "$(cat "$REX_CONFIG")"
