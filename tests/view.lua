-- Tests nvim/view.lua: nvim --clean --headless -i NONE -l tests/view.lua
vim.g.sidebar_test = true
local view = dofile(vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(arg[0]))) .. "/nvim/view.lua")
local failed = 0
local function check(what, got, want)
  local ok = vim.deep_equal(got, want)
  if not ok then failed = failed + 1 end
  print((ok and "ok   " or "FAIL ") .. what .. (ok and "" or "\n" .. vim.inspect(got)))
end
local function names(text)
  return vim.tbl_map(function(p) return (select(2, view.describe(p))) end, view.split(vim.split(text, "\n")))
end

check("plain text stays in one part", names("one\ntwo\n\n[INFO] three\n- four"), { "output.txt" })
check("titles split and name the parts", names("a\n== NOTES\n# B\n\n- c\n=== More things ===\nd"),
  { "output.txt", "NOTES.md", "More things.txt" })
check("a title can be a file", names("==> src/a.py <==\nx = 1\n\n==> b.md <==\nhi"), { "a.py", "b.md" })
check("a heading with a line below is no title", names("Name\n======\ntext"), { "output.txt" })
check("finds JSON between text", names('a\n{\n  "b": 1\n}\nc'), { "output.txt", "output.json", "output.txt" })
check("a short value stays in the text", names("a\n[1]\nb"), { "output.txt" })
check("a fence is not split", names('# A\n```json\n{\n  "b": 1\n}\n```\n- c'), { "output.md" })
check("JSON Lines stay together", names(('{"text": "%s"}\n'):rep(3):format(("x"):rep(50), ("y"):rep(50), ("z"):rep(50))),
  { "output.json" })
check("a diff ends where its hunk does",
  names("diff --git a/x b/x\n--- a/x\n+++ b/x\n@@ -1,2 +1,2 @@\n k\n-o\n+n\n- a list\n- of text"),
  { "output.diff", "output.txt" })
check("broken JSON is text", names('{"a": 1,\n"b": }\nlast'), { "output.txt" })
check("JSON keeps its order, numbers and text", view.format_json([[{"b":1.50,"a":[],"s":"{\"x\", y}","n":12345678901234567890}]]),
  '{\n  "b": 1.50,\n  "a": [],\n  "s": "{\\"x\\", y}",\n  "n": 12345678901234567890\n}')
check("shows the texts inside JSON on their own",
  names([[{"results":"# Found\n\n- **one**\n- two","page":"The end\n","raw":"{\"a\": 1, \"b\": \"a somewhat longer text inside\"}"}]]),
  { "results.md", "raw.json", "output.json" })
check("a heading is enough for Markdown inside JSON",
  names([[{"results":"# Search Results for: \n\nNo results found.\n","pagination_info":"End of results.\n"}]]),
  { "results.md", "output.json" })
check("lines up a table", view.format_tables({ "| a | long |", "|--|:-:|", "| x\\|y | é |", "end" }, 80),
  { "| a    | long |", "| ---- | :--: |", "| x\\|y | é    |", "end" })
check("leaves a table that would not fit", view.format_tables({ "| a | b |", "|-|-|" }, 5), { "| a | b |", "|-|-|" })
check("knows the file that a command prints", { view.printed("sed -n 1,9p docs/a.md") }, { "a.md", "markdown" })
check("other commands print no file", { view.printed("cat a.md; ls") }, {})
print(failed == 0 and "All passed" or failed .. " failed")
os.exit(failed == 0 and 0 or 1)
