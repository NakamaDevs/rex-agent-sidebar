#!/bin/sh
# Tests that the pane of the sidebar finds the plugin on the machine where it
# runs. With a session of another machine, that is not the machine of init.lua.
# Needs lua.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd -P)
work=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$work"' EXIT

is() { # name, expected, actual
  [ "$2" = "$3" ] || { printf 'FAIL %s\nexpected: %s\nactual:   %s\n' "$1" "$2" "$3"; exit 1; }
  echo "ok   $1"
}

# Loads PLUGIN/init.lua with a rex of its own, opens the sidebar, and writes
# the command of the new pane to $work/pane as a shell script.
pane() { # plugin folder, setup options
  lua - "$1" "$2" "$work/pane" <<'LUA'
local folder, given, out = arg[1], arg[2], arg[3]
local actions, command = {}, nil
rex = {
  json = { encode = function() return "{}" end },
  action = function(a) actions[a.name] = a end,
  bind = function() end,
  call = function() end,
  layout = { block = function(b) return b end },
  session = {
    view = function() return { windows = {} } end,
    new_split = function(s) command = s.layout.options.command end,
  },
  block = { call = function(_, method)
    return method == "program_resume_records" and { records = { { program = "claude" } } } or {}
  end },
}
dofile(folder .. "/init.lua").setup(load("return " .. given)())
actions.agent_sidebar_messages.run{ block_id = "block:1", session_id = "session:1" }
local f = assert(io.open(out, "w"))
for _, part in ipairs(command) do
  f:write("'", (part:gsub("'", "'\\''")), "' ")
end
f:close()
LUA
}
run() { HOME="$work/home" XDG_CONFIG_HOME="$work/config" sh "$work/pane" </dev/null 2>&1 || true; }

# The machine of the session has a release in the config folder of Rex.
host=$work/config/rex/rex-agent-sidebar
mkdir -p "$host/bin" "$work/home"
cat > "$host/bin/agent-sidebar" <<'PROGRAM'
#!/bin/sh
echo "PROGRAM $0 $*"
PROGRAM
chmod +x "$host/bin/agent-sidebar"

# A clone has the source code and no compiled program.
clone=$work/clone
mkdir -p "$clone/dart"
cp "$root/init.lua" "$clone/"
touch "$clone/dart/pubspec.yaml"
pane "$clone" '{ dart = { "echo", "DART" } }'
is "a clone runs its source code" \
  "DART $clone/dart/bin/agent_sidebar.dart sidebar block:1 messages --config {}" "$(run)"

pane "$clone" '{ dart = { "no-such-dart" } }'
is "without that dart, uses a compiled program" \
  "PROGRAM $host/bin/agent-sidebar sidebar block:1 messages --config {}" "$(run)"

# The machine of the key has the plugin in a folder that the other one lacks.
mkdir "$work/client"
cp "$root/init.lua" "$work/client/"
pane "$work/client" '{}'
is "uses the plugin of the machine with the session" \
  "PROGRAM $host/bin/agent-sidebar sidebar block:1 messages --config {}" "$(run)"

pane "$work/client" '{ engine = "dart-source" }'
rm -r "$host"
if [ -e /opt/homebrew/opt/rex-agent-sidebar ] || [ -e /usr/local/opt/rex-agent-sidebar ]; then
  echo "skip says so when the plugin is missing (this machine has it from Homebrew)"
else
  case $(run) in
    *"is not installed on"*) echo "ok   says so when the plugin is missing" ;;
    *) echo "FAIL says so when the plugin is missing"; run; exit 1 ;;
  esac
fi
