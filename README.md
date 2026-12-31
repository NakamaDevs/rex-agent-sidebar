# rex-agent-sidebar

**Read what Claude Code or Codex tells you, without the wall of tool calls.** A sidebar for the [Rex](https://www.superlogical.com/rex) terminal that shows only the conversation, next to the pane where the agent keeps working.

![Claude Code, and next to it the sidebar with only its messages and an explanation of a permission request](docs/messages.png)

It works the same with Codex:

![The sidebar with only the messages of Codex and an explanation of a permission request, and next to it Codex](docs/codex.png)

A long agent session is mostly commands and output. The few lines meant for you, such as a question or a result, scroll away between them. This plugin puts those lines in their own pane:

- **Only the messages**, with times, icons and alternating backgrounds. Questions for you are yellow.
- **Your queued messages.** With Claude Code, a message that it has not read yet shows as queued.
- **Tool calls when you want them.** One button shows them in place, one line each, with a red mark on those that failed. A double click opens the input and output in full, in the sidebar's own window or in your editor. In Nvim, the output is split into its parts, such as Markdown, JSON and diffs, each with its colors and formatted.
- **Permission requests stand out.** Each one shows whether it was approved or denied, and when. As an option, Claude explains it in plain words.
- **Write and answer from the sidebar.** Send a message to the agent, and approve or reject what it asks for. Before it sends anything, the sidebar checks that the agent is still there, and that the request is the one you saw.
- **Double-click anything to open it large**: messages, tool calls and images.
- **Translate button.** It shows the last 20 messages in one language, both yours and those of the agent. The models of Apple do it on your Mac.

It types into the agent's pane only when you send a message or answer a request. With `write = false` it only reads.

## Install

You need Rex on a Mac with Apple silicon. Install the plugin in one of two ways, then press <kbd>⇧⌘B</kbd> in a pane that runs Claude Code or Codex.

### With Homebrew

```sh
brew install nakamadevs/tap/rex-agent-sidebar
rex-agent-sidebar setup
```

`setup` adds the plugin to your Rex config. It first shows each step, and where to read the code. Then it asks, keeps a copy of your config, and puts it back if Rex finds an error. `--dry-run` only shows the steps.

Or do it yourself. Add one line to `~/.config/rex/init.lua` (create the file if you don't have it), and run `rex config reload`:

```lua
dofile("/opt/homebrew/opt/rex-agent-sidebar/init.lua").setup{}
```

To update it, run this, then close and open the sidebar. Without `brew update`, Homebrew can miss a new version for a day:

```sh
brew update && brew upgrade rex-agent-sidebar && rex config reload
```

If Homebrew refuses to load the formula "from untrusted tap", run `brew trust --formula nakamadevs/tap/rex-agent-sidebar` first.

### Without Homebrew

There is nothing else to install.

```sh
curl -fsSL https://github.com/NakamaDevs/rex-agent-sidebar/releases/latest/download/rex-agent-sidebar-macos-arm64.tar.gz | tar xz -C ~/.config/rex
```

Add this line to `~/.config/rex/init.lua` instead:

```lua
require("rex-agent-sidebar").setup{}
```

Then load it:

```sh
rex config reload
```

To update, run the first and the last command again, then close and open the sidebar.

A click on the shortcut in the bottom row of the sidebar shows your version and how to update it.

### Check what you installed

GitHub builds each release from the public code, and [signs it](https://docs.github.com/actions/security-for-github-actions/using-artifact-attestations). The build is in [release.yml](.github/workflows/release.yml). This checks the signature, and compares each file with your copy:

```sh
rex-agent-sidebar verify                        # with Homebrew
~/.config/rex/rex-agent-sidebar/plugin.sh verify  # without
```

It needs [`gh`](https://cli.github.com) for the signature. Releases before 0.3.0 are not signed.

### With a session of another machine

The sidebar runs on the machine that has the session, because the transcript of the agent is there. Install the plugin on that machine too, in the same version. The pane looks for it in the folder that your `init.lua` loads, then in `~/.config/rex/rex-agent-sidebar`, then in Homebrew. If it finds none, the pane says so.

Your keys and settings come from the machine where you press the key. A folder for `icons` must exist on the machine with the session.

### If it finds no session

> **"No Claude Code or Codex session found"?** For Claude Code, Rex learns which session a pane has from its own Claude Code hook. Run **Install Rex for Agents** from Rex's command palette, and start Claude again. Codex needs no setup.

## Use

| Key | What it does |
| --- | --- |
| <kbd>⇧⌘B</kbd> | Show or hide the messages |
| <kbd>⇧⌘E</kbd> | Show or hide a sidebar with only the tool calls, in full |
| Double-click, or <kbd>⌥</kbd> click | Open a message, tool call or image large. <kbd>Esc</kbd> closes it |
| Drag | Select text. It is copied when you let go, and the bottom row says how much |
| Click the line at the bottom, or <kbd>i</kbd> | Write to the agent. <kbd>Enter</kbd> sends, <kbd>⌥</kbd> <kbd>Enter</kbd> adds a line, <kbd>Esc</kbd> leaves |
| **Approve**, **Reject** | Answer a request. Approve asks you again, and allows only that one time |
| Wheel, <kbd>j</kbd> <kbd>k</kbd>, <kbd>G</kbd> | Scroll, and go to the end |
| <kbd>Tab</kbd>, or click its name | In Nvim, show the next part of an output |
| <kbd>q</kbd> <kbd>q</kbd> <kbd>q</kbd> | Close the sidebar, or a tool call in Nvim |

The bottom row has the buttons. Click the shortcut there to see all the keys and your current settings.

| Tool calls in place | Approved, and what came after | Translated on your Mac |
| --- | --- | --- |
| ![The sidebar with tool calls between the messages](docs/tools.png) | ![A request marked as approved, with the time](docs/approved.png) | ![The same conversation in Spanish](docs/spanish.png) |

## Options

These are the defaults. Give only the ones you want to change. With Homebrew, the first line is the `dofile` one.

```lua
require("rex-agent-sidebar").setup{
  keys = {
    messages = "cmd+shift+b",
    tools = "cmd+shift+e",
  },
  side = "left",          -- of the agent pane: "left" or "right"
  width = 0.45,           -- share of the pane that the sidebar takes
  explain = false,        -- explain each permission request, with Claude
  language = "",          -- the first one in the list of the translate button
  languages = { "en", "es", "pt", "fr", "de", "it", "ja", "ko", "zh" },  -- the list. {} for no button
  translator = "apple",   -- "apple" (on this Mac) or "claude"
  model = "haiku",        -- the Claude model for explain and translator
  write = true,           -- write to the agent and answer its requests in the sidebar
  editor = "",            -- opens a tool call on a double click, such as "nvim". Empty for a pop-up
  icons = "",             -- a folder with your own agent.png, codex.png, you.png, tool.png
  engine = "",            -- "dart" (compiled), "dart-source", or empty to choose by itself
}
```

An explanation can be wrong. Read the command before you approve something that matters.

Apple's translator needs macOS 26 or later, and the language in **System Settings > General > Language & Region > Translation Languages**. It is private and free, but it can get technical words wrong. Claude translates its own explanations of permission requests, and `translator = "claude"` uses it for everything. The interface itself is in English and Spanish.

### Run the source code

A release has the compiled program, which needs nothing else. A clone of the repository runs its source code with your own Dart SDK instead, so that a change shows as soon as you open the sidebar again. See [Develop](#develop).

Up to version 0.5 there was a Python version too. `engine = "python"` now starts the Dart one.

## Tested with

| | Version |
| --- | --- |
| Rex server and CLI | 1.1.0-snapshot.3930 |
| Rex app | 1.0.3-snapshot.2535 |
| Claude Code | 2.1.358 |
| Codex CLI | 0.173.0 and 0.180.0 |
| macOS | 27.2.1, Apple silicon |
| Dart SDK, to build | 3.11.5 |

Not tested: Intel Macs and Linux. The colors are made for a dark theme.

With Codex, a tool call shows once it has finished, because Codex writes it down only then.

Rex and the formats of the transcripts still change often. If an update breaks something, please [open an issue](https://github.com/NakamaDevs/rex-agent-sidebar/issues) with your versions.

## Privacy

- It reads the agent's transcript of the pane, in `~/.claude/projects` or `~/.codex/sessions`. It changes nothing there.
- **By default nothing leaves your Mac.** There is no telemetry.
- While the agent waits for a permission, it can read the prompt on that pane's screen, to show what the request is. It reads that screen too before it sends a message or an answer.
- `explain = true` sends each action that needs your permission to Claude, also the ones of Codex, through your own `claude` program and account. It counts toward your usage.
- `translator = "claude"` sends the messages you translate in the same way. `"apple"` does not.
- It writes one small file in `~/.local/share/rex-agent-sidebar`: the state of the translate button. An item you open large goes through a private temporary file, which is deleted at once.

## Uninstall

Remove the line of the plugin from `init.lua`, run `rex config reload`, and then:

```sh
brew uninstall rex-agent-sidebar   # with Homebrew
```

Or, without Homebrew:

```sh
rm -r ~/.config/rex/rex-agent-sidebar ~/.local/share/rex-agent-sidebar
rex config reload
```

## Other agents

It works with Claude Code and Codex. What knows the format of each one is in [`dart/lib/claude.dart`](dart/lib/claude.dart) and [`dart/lib/codex.dart`](dart/lib/codex.dart), so another agent is mostly another file like them.

## Develop

Clone the repository, build it once for the translator, and turn on the check before each commit:

```sh
git clone https://github.com/NakamaDevs/rex-agent-sidebar
cd rex-agent-sidebar
mise install   # Dart, gitleaks and shellcheck. Or install them yourself
scripts/build.sh
git config core.hooksPath .githooks
```

This needs Xcode too. In Rex's `init.lua`, load the clone in place of the release:

```lua
dofile("/path/to/rex-agent-sidebar/init.lua").setup{
  -- Only to attach a debugger. It lets any program on this Mac in.
  dart = { "dart", "--enable-vm-service=8181", "--disable-service-auth-codes" },
}
```

A clone runs the source code. After a change, close the sidebar and open it again. To debug, attach your editor to `http://127.0.0.1:8181`. Only one sidebar at a time can use that port. If `dart` needs a version manager, give the whole command, such as `dart = { "mise", "x", "flutter@3.41.9", "--", "dart" }`. To try the compiled program, run `scripts/build.sh` and set `engine = "dart"`.

| Check | What it does |
| --- | --- |
| `scripts/check.sh` | Looks for secrets with gitleaks, and checks the format and the code. The commit hook and CI run it |
| `dart test`, in `dart/` | Tests the parts |
| `dart run tool/e2e.dart`, in `dart/` | Tests the compiled sidebar in Rex, with a scripted agent. Add `--source` to test the source code |
| `dart run tool/e2e.dart live`, in `dart/` | The same with real Claude Code and Codex, which uses your accounts |
| `tests/setup.sh` | Tests the setup command |
| `tests/remote.sh` | Tests that the pane finds the plugin on the machine where it runs. Needs `lua` |
| `nvim --clean --headless -i NONE -l tests/view.lua` | Tests the Nvim view |

The tests in Rex open sessions, click in them, and close them at the end.

## License

[MIT](LICENSE), by Nakama Devs. The screenshots are drawn from the real output of a demo session.

This is an unofficial project. It is not made or endorsed by Anthropic or Superlogical. Claude is a trademark of Anthropic.
