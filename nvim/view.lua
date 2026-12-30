-- Shows a tool call in Nvim: the call above, and its output below.
--
-- The output of a command often has several things in it. Each one gets its own
-- buffer with its own language: Markdown, JSON, a diff or plain text. The bar
-- above the output lists them. Nothing here changes a file.
--
-- The sidebar runs it with: nvim -R -o CALL OUTPUT -c "luafile view.lua"
-- It needs Nvim 0.10 or later.

local M = {}

local MOST = 20 -- parts. More than this would not be easier to read.
local TEXTS = 8 -- texts inside JSON that get their own part
local EXTENSION = { markdown = "md", json = "json", diff = "diff", xml = "xml", html = "html" }

-- JSON ------------------------------------------------------------------

--- Follows the brackets of a line of JSON. A nil depth means it is not JSON.
local function brackets(line, depth)
  local i, text = 1, false
  while i <= #line do
    local c = line:sub(i, i)
    if text then
      if c == "\\" then i = i + 1 elseif c == '"' then text = false end
    elseif c == '"' then
      text = true
    elseif c == "{" or c == "[" then
      depth = depth + 1
    elseif c == "}" or c == "]" then
      depth = depth - 1
      if depth == 0 and line:find("%S", i + 1) then return nil end
    end
    i = i + 1
  end
  return not text and depth or nil
end

--- The last line of the JSON value that starts at a line, or nil.
local function json_end(lines, first)
  local start = lines[first]
  if not (start:find('^%s*{%s*["}]') or start:find("^%s*{%s*$") or start:find('^%s*%[%s*[%[{"%d%-tfn%]]')
      or start:find("^%s*%[%s*$")) then
    return nil
  end
  local depth = 0
  for last = first, #lines do
    depth = brackets(lines[last], depth)
    if not depth then return nil end
    if depth == 0 then
      local text = table.concat(lines, "\n", first, last)
      return pcall(vim.json.decode, text) and last or nil
    end
  end
end

--- The JSON with one value on each line. The order, the numbers and the text
--- stay as they are, which decoding would not promise.
function M.format_json(text)
  local out, depth, i = {}, 0, 1
  local function newline() out[#out + 1] = "\n" .. ("  "):rep(depth) end
  while i <= #text do
    local c = text:sub(i, i)
    if c == '"' then
      local j = i + 1
      while text:sub(j, j) ~= '"' do j = j + (text:sub(j, j) == "\\" and 2 or 1) end
      out[#out + 1] = text:sub(i, j)
      i = j
    elseif c == "{" or c == "[" then
      local close = text:match("^%s*([}%]])", i + 1)
      if close then
        out[#out + 1] = c .. close
        i = text:find(close, i + 1, true)
      else
        out[#out + 1] = c
        depth = depth + 1
        newline()
      end
    elseif c == "}" or c == "]" then
      depth = depth - 1
      newline()
      out[#out + 1] = c
    elseif c == "," then
      out[#out + 1] = c
      newline()
    elseif c == ":" then
      out[#out + 1] = ": "
    elseif not c:find("%s") then
      out[#out + 1] = c
    end
    i = i + 1
  end
  return table.concat(out)
end

--- The texts inside JSON that are hard to read there, because they have many
--- lines or are JSON themselves: { name, text }, in their order.
function M.texts(json)
  local out, key, i = {}, "", 1
  while #out < TEXTS do
    i = json:find('"', i, true)
    if not i then break end
    local j = i + 1
    while json:sub(j, j) ~= '"' do j = j + (json:sub(j, j) == "\\" and 2 or 1) end
    local ok, text = pcall(vim.json.decode, json:sub(i, j))
    text = ok and vim.trim(text) or ""
    if json:find("^%s*:", j + 1) then
      key = text
    elseif select(2, text:gsub("\n", "")) > 1
        or #text >= 40 and text:find("^[{%[]") and pcall(vim.json.decode, text) then
      out[#out + 1] = { name = key, text = text }
    end
    i = j + 1
  end
  return out
end

-- Other languages -------------------------------------------------------

--- The last line of the diff that starts at a line, or nil.
local function diff_end(lines, first)
  local git = lines[first]:find("^diff %-%-git ")
  if not git and not (lines[first]:find("^%-%-%- ") and (lines[first + 1] or ""):find("^%+%+%+ ")
      and (lines[first + 2] or ""):find("^@@")) then
    return nil
  end
  local i, last, old, new = first, first, 0, 0
  while i <= #lines do
    local line = lines[i]
    local a, b = line:match("^@@ %-%d+,?(%d*) %+%d+,?(%d*) @@")
    if a then
      old, new = tonumber(a) or 1, tonumber(b) or 1
    elseif old > 0 or new > 0 then -- in a hunk, which says how long it is
      local mark = line:sub(1, 1)
      if mark == "-" then old = old - 1
      elseif mark == "+" then new = new - 1
      elseif mark == " " or mark == "" then old, new = old - 1, new - 1
      elseif mark ~= "\\" then break end
    elseif not (line:find("^diff %-%-git ") or line:find("^index %x") or line:find("^%-%-%- ")
        or line:find("^%+%+%+ ") or line:find("^new file") or line:find("^deleted file")
        or line:find("^old mode") or line:find("^new mode") or line:find("^similarity ")
        or line:find("^rename ") or line:find("^copy ") or line:find("^Binary files") or line:find("^\\ No")) then
      break
    end
    last, i = i, i + 1
  end
  return last > first and last or nil
end

--- A line that names what follows, such as "== NOTES" or "==> a.md <==".
local function title(line, before)
  local file = line:match("^==> (.+) <==$")
  if file then return file end
  local name = line:match("^==+%s*([^=%s].-)%s*=*$") or line:match("^%-%-%-+%s+(%S.-)%s+%-%-%-+$")
  if name then return name end
  -- Under text, it would underline a heading.
  if line:find("^===+$") and before:find("^%s*$") then return "" end
end

--- Whether text is Markdown: it has two of its signs or more.
local function is_markdown(lines)
  local signs = {}
  for _, line in ipairs(lines) do
    if line:find("^#+ %S") then signs.heading = true end
    if line:find("^%s*[-*] %S") or line:find("^%s*%d+%. %S") then signs.list = true end
    if line:find("%*%*%S.-%*%*") then signs.bold = true end
    if line:find("%[[^%]]+%]%(%S+%)") then signs.link = true end
    if line:find("^|.*|%s*$") then signs.table = true end
    if line:find("^%s*```") then signs.fence = true end
  end
  return vim.tbl_count(signs) >= 2
end

--- Lines up the columns of the tables, where the result fits in a width.
function M.format_tables(lines, room)
  local out, i, fence = {}, 1, false
  while i <= #lines do
    if lines[i]:find("^%s*```") then fence = not fence end
    local rows, wide = {}, {}
    while not fence and (lines[i + #rows] or ""):find("^|.*|%s*$") do
      -- A \| does not end a cell.
      local cells = {}
      for cell in vim.trim(lines[i + #rows]):sub(2):gsub("\\|", "\1"):gmatch("([^|]*)|") do
        cells[#cells + 1] = vim.trim((cell:gsub("\1", "\\|")))
      end
      rows[#rows + 1] = cells
    end
    local rule = rows[2] and not vim.iter(rows[2]):any(function(c) return not c:find("^:?%-+:?$") end)
    if rule then
      for r, cells in ipairs(rows) do
        for c, cell in ipairs(cells) do
          wide[c] = math.max(wide[c] or 3, r == 2 and 3 or vim.fn.strdisplaywidth(cell))
        end
      end
    end
    local total = 1
    for _, w in ipairs(wide) do total = total + w + 3 end
    for r, cells in ipairs(rows) do
      if rule and total <= room then
        for c, cell in ipairs(cells) do
          local missing = wide[c] - vim.fn.strdisplaywidth(cell)
          cells[c] = r == 2 and cell:gsub("%-+", ("-"):rep(wide[c] - #cell:gsub("%-", ""))) or cell .. (" "):rep(missing)
        end
        out[#out + 1] = "| " .. table.concat(cells, " | ") .. " |"
      else
        out[#out + 1] = lines[i + r - 1]
      end
    end
    if #rows == 0 then out[#out + 1] = lines[i] end
    i = i + math.max(#rows, 1)
  end
  return out
end

-- Parts -----------------------------------------------------------------

--- Splits an output into parts: { name, language, lines }.
function M.split(lines)
  local parts, open, name = {}, {}, ""
  local function close()
    while open[1] and open[1]:find("^%s*$") do table.remove(open, 1) end
    while open[#open] and open[#open]:find("^%s*$") do table.remove(open) end
    if #open > 0 then
      local language = is_markdown(open) and "markdown" or nil
      local first = open[1]:lower()
      if first:find("^%s*<!doctype html") or first:find("^%s*<html") then language = "html" end
      if first:find("^%s*<%?xml") then language = "xml" end
      parts[#parts + 1] = { name = name, language = language, lines = open }
    end
    open = {}
  end
  local function add(language, first, last)
    local text = vim.list_slice(lines, first, last)
    local inside = {}
    if language == "json" then
      local raw = table.concat(text, "\n")
      text = vim.split(M.format_json(raw), "\n")
      for _, found in ipairs(M.texts(raw)) do
        for _, part in ipairs(M.split(vim.split(found.text, "\r?\n"))) do
          if part.name == "" then part.name = found.name end
          -- In a script, this line would be a comment. Here it is a heading.
          if not part.language and part.lines[1]:find("^#+ %S") then part.language = "markdown" end
          inside[#inside + 1] = part
        end
      end
    end
    local before = parts[#parts]
    close()
    -- Values one after another stay together, such as JSON Lines.
    if parts[#parts] == before and before and before.language == language and before.name == name then
      vim.list_extend(before.lines, text)
      table.remove(parts)
      vim.list_extend(parts, inside)
      parts[#parts + 1] = before
    else
      vim.list_extend(parts, inside) -- first, as they are easier to read
      parts[#parts + 1] = { name = name, language = language, lines = text }
    end
  end

  local i, fence = 1, false
  while i <= #lines do
    local line = lines[i]
    if line:find("^%s*```") then fence = not fence end
    local last, named
    if not fence then
      last = diff_end(lines, i)
      if last then
        add("diff", i, last)
      else
        last = json_end(lines, i)
        -- A short value, such as [1], reads better where it is.
        if last and last == i and #line < 40 and #lines > 1 then last = nil end
        if last then add("json", i, last) else named = title(line, lines[i - 1] or "") end
      end
    end
    if named then
      close()
      name = named
    elseif not last then
      open[#open + 1] = line
    end
    i = (last or i) + 1
  end
  close()
  if #parts > MOST then return { { name = "", lines = lines } } end
  return parts
end

--- The file that a command prints, if that is all that it does.
function M.printed(command)
  if command:find("[;|&<>`$\n]") then return end
  local program, rest = command:match("^%s*(%a+)%s+(.+)$")
  if not vim.tbl_contains({ "cat", "head", "tail", "sed", "bat" }, program) then return end
  local file = rest:match("([^%s'\"]+)['\"]?%s*$")
  local language = file and vim.filetype.match({ filename = file })
  if language then return vim.fs.basename(file), language end
end

--- The language of a part, and a name for it that ends like a file.
function M.describe(part)
  local name = part.name:gsub("[%c/]+$", "")
  -- A title can be a file: "==> src/a.py <==".
  local file = not name:find("%s") and vim.filetype.match({ filename = name })
  if file and file ~= "conf" then
    return file, vim.fs.basename(name)
  end
  local language = part.language or "text"
  name = vim.fn.strcharpart(vim.trim((name:gsub("[%c/]", " "))), 0, 28)
  if name == "" then name = "output" end
  return language, name .. "." .. (EXTENSION[language] or language == "text" and "txt" or language)
end

-- The window ------------------------------------------------------------

local tabs, shown, below = {}, 1, nil

local function bar()
  local out = {}
  for i, tab in ipairs(tabs) do
    out[i] = ("%%#%s#%%%d@v:lua.SidebarPart@ %s %%X"):format(
      i == shown and "TabLineSel" or "Normal", i, (tab.name:gsub("%%", "%%%%")))
  end
  return table.concat(out, "%#TabLineFill# ") .. "%#TabLineFill#%=%#Comment# Tab: next "
end

local function look(window)
  -- Markdown reads better without its marks. JSON needs its quotes.
  local markdown = vim.bo[vim.api.nvim_win_get_buf(window)].filetype == "markdown"
  for option, value in pairs({ wrap = true, linebreak = true, spell = false,
    conceallevel = markdown and 2 or 0 }) do
    vim.api.nvim_set_option_value(option, value, { win = window, scope = "local" })
  end
end

--- The rows that a window needs for all of its text.
local function height(window)
  return vim.api.nvim_win_text_height(window, {}).all
end

--- Gives each window the rows that it needs. If there are too few, the call
--- gets a third, or what the output leaves free.
local function fit()
  local above = vim.fn.win_getid(1)
  if not below or not vim.api.nvim_win_is_valid(below) or above == below then return end
  local all = vim.api.nvim_win_get_height(above) + vim.api.nvim_win_get_height(below)
  local rest = height(below) + (#tabs > 1 and 1 or 0)
  vim.api.nvim_win_set_height(above, math.max(1, math.min(
    height(above), math.max(math.floor(all / 3), all - rest), all - 1)))
end

local function show(i)
  shown = (i - 1) % #tabs + 1
  vim.api.nvim_win_set_buf(below, tabs[shown].buffer)
  look(below)
  if #tabs > 1 then vim.wo[below][0].winbar = bar() end
  vim.api.nvim_set_current_win(below)
end
_G.SidebarPart = function(i) show(i) end

local presses = {}
local function keys(buffer)
  local function map(key, run) vim.keymap.set("n", key, run, { buffer = buffer, nowait = true, silent = true }) end
  -- One q does nothing: it would start to record a macro.
  map("q", function()
    presses[#presses + 1] = vim.uv.now()
    if #presses > 2 and presses[#presses] - presses[#presses - 2] < 1000 then vim.cmd("qa!") end
  end)
  if #tabs > 1 then
    for _, key in ipairs({ "<Tab>", "L" }) do map(key, function() show(shown + 1) end) end
    for _, key in ipairs({ "<S-Tab>", "H" }) do map(key, function() show(shown - 1) end) end
  end
end

--- Formats a script with the formatter of the user, if there is one.
local function format(buffer)
  local ok, conform = pcall(require, "conform")
  if not ok then return end
  pcall(conform.format, { bufnr = buffer, async = true, quiet = true, lsp_format = "never" }, function()
    vim.schedule(fit)
  end)
end

local function open(part, room)
  local language, name = part.file and part.language, part.file
  if not language then language, name = M.describe(part) end
  local lines = language == "markdown" and M.format_tables(part.lines, room) or part.lines
  local buffer = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buffer, 0, -1, false, lines)
  vim.api.nvim_buf_set_name(buffer, ("sidebar://%d/%s"):format(#tabs + 1, name))
  vim.bo[buffer].filetype = language
  pcall(vim.treesitter.start, buffer)
  tabs[#tabs + 1] = { name = name, buffer = buffer }
end

function M.start()
  local windows = vim.api.nvim_tabpage_list_wins(0)
  for _, window in ipairs(windows) do
    look(window)
    local buffer = vim.api.nvim_win_get_buf(window)
    vim.bo[buffer].buflisted = false
    vim.bo[buffer].buftype = "nofile" -- so that it closes without a question
    vim.bo[buffer].readonly = false
  end
  local last = windows[#windows]
  local buffer = vim.api.nvim_win_get_buf(last)
  local name = vim.fs.basename(vim.api.nvim_buf_get_name(buffer))
  local lines = vim.api.nvim_buf_get_lines(buffer, 0, -1, false)
  below = #windows > 1 and last or nil
  if name == "output.txt" or name == "error.txt" then
    below = last
    local room = vim.api.nvim_win_get_width(last) - vim.fn.getwininfo(last)[1].textoff - 2
    local parts = M.split(lines)
    local command = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(windows[1]), 0, -1, false)
    if (command[1] or ""):find("^# ") then table.remove(command, 1) end
    local file, language = M.printed(table.concat(command, "\n"))
    if file and name == "output.txt" and not (#parts == 1 and parts[1].language == "json") then
      parts = { { file = file, language = language, lines = lines } }
    end
    for _, part in ipairs(parts) do open(part, room) end
  elseif name:find("%.json$") and json_end(lines, 1) == #lines then
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false,
      vim.split(M.format_json(table.concat(lines, "\n")), "\n"))
  end
  for _, window in ipairs(windows) do keys(vim.api.nvim_win_get_buf(window)) end
  for _, tab in ipairs(tabs) do keys(tab.buffer) end
  if #tabs > 0 then show(1) end
  local above = vim.api.nvim_win_get_buf(windows[1])
  if vim.fs.basename(vim.api.nvim_buf_get_name(above)) == "command.sh" then format(above) end
  if below then vim.api.nvim_set_current_win(below) end
  vim.schedule(fit)
  -- Plugins that load later can change the width of the margin.
  vim.defer_fn(function()
    for _, window in ipairs(vim.api.nvim_tabpage_list_wins(0)) do look(window) end
    fit()
  end, 300)
end

if not vim.g.sidebar_test then M.start() end
return M
