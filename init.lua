-- rex-agent-sidebar: read a coding agent without the noise.
--
--   require("rex-agent-sidebar").setup{}
--
-- It puts a sidebar next to the focused agent pane. The agent keeps running
-- and keeps the keyboard focus. See the README for the options.

local M = { version = "0.5.0" }

local terminal = "com.superlogical.terminal"
local prefixes = { messages = "agent messages ", tools = "agent tools " }
local root = debug.getinfo(1, "S").source:gsub("^@", ""):gsub("[^/]*$", "")
local data = (os.getenv("XDG_DATA_HOME") or (os.getenv("HOME") .. "/.local/share"))
  .. "/rex-agent-sidebar"

local options = {
  engine = "dart",       -- "dart", "python" or "dart-source"
  keys = { messages = "cmd+shift+b", tools = "cmd+shift+e" },
  side = "left",         -- of the agent pane: "left" or "right"
  width = 0.45,          -- share of the pane that the sidebar takes
  language = "",         -- the first one in the list of the translate button
  languages = { "en", "es", "pt", "fr", "de", "it", "ja", "ko", "zh" },  -- {} for no button
  translator = "apple",  -- "apple" (on this Mac) or "claude"
  explain = false,       -- explain permission requests, with Claude
  model = "haiku",       -- the Claude model for explain and translator
  editor = "",           -- opens a tool call, such as "nvim". Empty for a pop-up
  icons = "",            -- a folder with your own agent.png, you.png, tool.png
  python = { "python3" },
  dart = { "dart" },
}

local function read(path)
  local f = io.open(path, "r")
  if not f then return nil end
  local text = f:read("*a")
  f:close()
  return text
end

-- The engine that the switch action chose, or the one in the options.
local function engine()
  local chosen = (read(data .. "/engine") or ""):match("%S+")
  return chosen or options.engine
end

local function append(list, ...)
  local out = { (table.unpack or unpack)(list) }
  for _, item in ipairs({ ... }) do out[#out + 1] = item end
  return out
end

-- A key as macOS writes it: "cmd+shift+b" is ⇧⌘B.
local function pretty(key)
  local marks = { { "ctrl", "⌃" }, { "control", "⌃" }, { "alt", "⌥" }, { "opt", "⌥" },
    { "option", "⌥" }, { "shift", "⇧" }, { "cmd", "⌘" }, { "super", "⌘" } }
  local parts, out = {}, ""
  for part in key:gmatch("[^+]+") do parts[#parts + 1] = part end
  if #parts < 2 or key:find(">", 1, true) then return key end
  local letter = table.remove(parts)
  for _, mark in ipairs(marks) do
    for _, part in ipairs(parts) do
      if part == mark[1] then out = out .. mark[2] end
    end
  end
  return out .. letter:upper()
end

-- What a click on the shortcut in the bottom row opens.
local function help(name)
  local keys, home = options.keys or {}, os.getenv("HOME")
  local folder = (os.getenv("XDG_CONFIG_HOME") or home .. "/.config") .. "/rex/"
  local config = os.getenv("REX_CONFIG") or folder .. "init.lua"
  -- Homebrew has the plugin in its own folder.
  local brew = root:match("^(.*)/libexec/$")
  local load = brew and 'dofile("' .. brew .. '/init.lua")' or 'require("rex-agent-sidebar")'
  local update = "curl -fsSL https://github.com/NakamaDevs/rex-agent-sidebar/releases/latest/download/"
    .. "rex-agent-sidebar-macos-arm64.tar.gz | tar xz -C ~/.config/rex"
  if brew then
    update = "brew update && brew upgrade rex-agent-sidebar"
  elseif read(root .. "dart/pubspec.yaml") then  -- a clone of the repository
    update = "cd " .. root .. " && git pull && scripts/build.sh"
  end
  update = "```sh\n" .. update .. " && rex config reload\n```"
  config = config:gsub("^" .. home:gsub("%p", "%%%0"), "~")
  local function key(which, none) return keys[which] and "**" .. pretty(keys[which]) .. "**" or none end
  local function value(which) return keys[which] and '"' .. keys[which] .. '"' or "false" end
  local setup = table.concat({
    "```lua",
    load .. ".setup{",
    "  keys = {",
    "    messages = " .. value("messages") .. ",",
    "    tools = " .. value("tools") .. ",",
    "    engine = " .. value("engine") .. ",",
    "  },",
    '  side = "' .. options.side .. '",',
    "  width = " .. options.width .. ",",
    '  engine = "' .. options.engine .. '",',
    '  language = "' .. options.language .. '",',
    "  languages = { " .. (#options.languages > 0 and '"' .. table.concat(options.languages, '", "') .. '" ' or "") .. "},",
    '  translator = "' .. options.translator .. '",',
    "  explain = " .. tostring(options.explain) .. ",",
    '  editor = "' .. options.editor .. '",',
    '  icons = "' .. options.icons .. '",',
    "}",
    "```" }, "\n")
  return {
    en = table.concat({
      "# Shortcuts", "",
      "- " .. key("messages", "(no key)") .. " shows or hides the messages",
      "- " .. key("tools", "(no key)") .. " shows or hides the tool calls",
      "- " .. key("engine", "(no key)") .. " changes between the Dart and the Python version. Now: " .. name,
      "- **q** closes the sidebar, **G** goes to the end, and a double click (or ⌥ click) opens an item large",
      "- Drag over text to select it. It is copied when you let go", "",
      "# Update", "",
      "You have version **" .. M.version .. "**. To get the latest one, run this in a terminal:", "", update, "",
      "Then close the sidebar and open it again.", "",
      "# Customize", "",
      "Edit `" .. config .. "`. These are your settings now:", "", setup, "",
      "Then run `rex config reload`, and open the sidebar again.", "",
      "- **keys:** `false` leaves an action without a key",
      "- **side:** `left` or `right` of the agent",
      "- **width:** the share of the pane that the sidebar takes, from 0 to 1",
      "- **languages:** the list of the Translate button, which shows the last 20 messages in one language. `{}` for no button",
      "- **language:** the first one in that list",
      "- **translator:** `apple` translates on this Mac, `claude` sends the messages to Claude",
      "- **explain:** `true` explains each permission request in plain words, with Claude",
      "- **editor:** opens a tool call on a double click, such as `nvim`. Empty for a pop-up",
      "- **icons:** a folder with your own `agent.png`, `codex.png`, `you.png` and `tool.png`" }, "\n"),
    es = table.concat({
      "# Atajos", "",
      "- " .. key("messages", "(sin tecla)") .. " muestra u oculta los mensajes",
      "- " .. key("tools", "(sin tecla)") .. " muestra u oculta las herramientas",
      "- " .. key("engine", "(sin tecla)") .. " cambia entre la versión de Dart y la de Python. Ahora: " .. name,
      "- **q** cierra la barra, **G** va al final y un doble clic (o ⌥ clic) abre un elemento en grande",
      "- Arrastra sobre el texto para seleccionarlo. Se copia al soltar", "",
      "# Actualizar", "",
      "Tienes la versión **" .. M.version .. "**. Para obtener la última, ejecuta esto en una terminal:", "", update, "",
      "Después cierra la barra y vuelve a abrirla.", "",
      "# Personalizar", "",
      "Edita `" .. config .. "`. Estos son tus ajustes actuales:", "", setup, "",
      "Después ejecuta `rex config reload` y vuelve a abrir la barra.", "",
      "- **keys:** `false` deja una acción sin tecla",
      "- **side:** el lado del agente donde se abre la barra: `left` (izquierda) o `right` (derecha)",
      "- **width:** la parte del panel que ocupa la barra, de 0 a 1",
      "- **languages:** la lista del botón de traducir, que muestra los últimos 20 mensajes en un solo idioma. `{}` para no tener el botón",
      "- **language:** el primero de esa lista",
      "- **translator:** `apple` traduce en este Mac, `claude` envía los mensajes a Claude",
      "- **explain:** `true` explica cada permiso en palabras sencillas, con Claude",
      "- **editor:** abre una herramienta con doble clic, como `nvim`. Vacío para verla en una ventana de la barra",
      "- **icons:** una carpeta con tus propios `agent.png`, `codex.png`, `you.png` y `tool.png`" }, "\n"),
  }
end

local function command(kind, target)
  local name = engine()
  local start
  if name == "python" then
    start = append(options.python, root .. "python/agent_sidebar.py")
  elseif name == "dart-source" then
    start = append(options.dart, root .. "dart/bin/agent_sidebar.dart")
  elseif name == "dart" then
    start = { root .. "bin/agent-sidebar" }
    if not read(start[1]) then
      error("rex-agent-sidebar: bin/agent-sidebar is missing. Install a release, or run scripts/build.sh.", 0)
    end
  else
    error('rex-agent-sidebar: engine must be "dart", "python" or "dart-source".', 0)
  end
  local own = options.icons:gsub("^~", os.getenv("HOME"))
  local config = rex.json.encode({
    explain = options.explain, language = options.language,
    languages = #options.languages > 0 and options.languages or false,
    editor = options.editor, translator = options.translator, model = options.model,
    icons = (own ~= "" and own .. ":" or "") .. root .. "icons",
    helper = root .. "bin/translate", view = root .. "nvim/view.lua", data = data,
    key = options.keys and options.keys[kind] and pretty(options.keys[kind]) or "qqq",
    help = help(name),
  })
  return append(start, "sidebar", target, kind, "--config", config)
end

-- The kind and the agent pane that a sidebar's label names.
local function parse(label)
  for kind, prefix in pairs(prefixes) do
    if label:sub(1, #prefix) == prefix then return kind, label:sub(#prefix + 1) end
  end
end

local function open(kind, target)
  local left = options.side == "left"
  local _, err = rex.session.new_split{
    anchor_id = target, direction = "horizontal", side = left and "before" or "after",
    ratio = left and options.width or 1 - options.width, focus = false,
    layout = rex.layout.block{
      flavor = terminal .. ".shell", label = prefixes[kind] .. target,
      options = { command = command(kind, target) },
    },
  }
  if err ~= nil then error(err, 0) end
end

-- The agent pane that ctx is about, and its sidebars. In a sidebar, that is
-- the pane it belongs to.
local function find(ctx)
  if not ctx.block_id then error("No pane is focused.", 0) end
  local view, err = rex.session.view{}
  if err ~= nil then error(err, 0) end
  local target, all, mine = ctx.block_id, {}, {}
  for _, w in ipairs(view.windows) do
    for _, l in ipairs(w.layers) do
      for _, b in ipairs(l.blocks or {}) do
        local kind, agent = parse(b.label or "")
        if kind then
          all[#all + 1] = { kind = kind, agent = agent, block_id = b.block_id }
          if b.block_id == ctx.block_id then target = agent end
        end
      end
    end
  end
  for _, s in ipairs(all) do
    if s.agent == target then mine[#mine + 1] = s end
  end
  return target, mine
end

local function close(ctx, sidebars)
  for _, s in ipairs(sidebars) do
    local _, err = rex.call("block.close",
      { session_id = ctx.session_id, block_id = s.block_id })
    if err ~= nil then error(err, 0) end
  end
end

local function toggle(kind)
  return function(ctx)
    local target, sidebars = find(ctx)
    close(ctx, sidebars)
    for _, s in ipairs(sidebars) do
      if s.kind == kind then return { [kind] = "off" } end
    end
    -- Codex reports what it does, and Claude Code its session.
    local status = rex.block.call(terminal, "program_status", { block_id = target })
    for _, r in ipairs(status and status.records or {}) do
      if r.app == "codex" then
        open(kind, target)
        return { [kind] = "on" }
      end
    end
    local records = rex.block.call(terminal, "program_resume_records", { block_id = target })
    for _, r in ipairs(records and records.records or {}) do
      if r.program == "claude" then
        open(kind, target)
        return { [kind] = "on" }
      end
    end
    error("No Claude Code or Codex session found in this pane. If Claude is running here, run "
      .. '"Install Rex for Agents" from the command palette and start Claude again.', 0)
  end
end

-- Changes between the Dart and the Python engine, and opens the sidebar of
-- this pane again.
local function switch(ctx)
  local name = engine() == "python" and "dart" or "python"
  rex.fs.mkdir(data)
  local f = assert(io.open(data .. "/engine", "w"))
  f:write(name, "\n")
  f:close()
  local target, sidebars = find(ctx)
  close(ctx, sidebars)
  if sidebars[1] then open(sidebars[1].kind, target) end
  return { engine = name }
end

function M.setup(given)
  for key, value in pairs(given or {}) do
    if options[key] == nil then
      error("rex-agent-sidebar: unknown option " .. tostring(key), 2)
    end
    options[key] = value
  end
  if type(options.languages) ~= "table" then
    error('rex-agent-sidebar: languages must be a list, such as { "en", "es" }', 2)
  end
  if options.side ~= "left" and options.side ~= "right" then
    error('rex-agent-sidebar: side must be "left" or "right"', 2)
  end
  rex.action{
    name = "agent_sidebar_messages",
    title = "Toggle Agent Messages Sidebar",
    description = "Show the agent's messages beside its pane, without the tool calls",
    keywords = "claude codex filter focus noise side panel",
    run = toggle("messages"),
  }
  rex.action{
    name = "agent_sidebar_tools",
    title = "Toggle Agent Tool Calls Sidebar",
    description = "Show the agent's tool calls beside its pane, in full",
    keywords = "claude codex filter tools expanded verbose output side panel",
    run = toggle("tools"),
  }
  rex.action{
    name = "agent_sidebar_engine",
    title = "Switch Agent Sidebar Engine",
    description = "Change between the Dart and the Python version of the sidebar",
    keywords = "claude codex dart python",
    run = switch,
  }
  local keys = options.keys or {}
  if keys.messages then rex.bind(keys.messages, "agent_sidebar_messages") end
  if keys.tools then rex.bind(keys.tools, "agent_sidebar_tools") end
  if keys.engine then rex.bind(keys.engine, "agent_sidebar_engine") end
end

return M
