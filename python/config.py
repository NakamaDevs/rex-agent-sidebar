"""Settings from the plugin's setup{}, given as --config JSON."""
import json
import os
import sys

SOURCE = "{}"
if "--config" in sys.argv[:-1]:
    at = sys.argv.index("--config")
    SOURCE = sys.argv[at + 1]
    del sys.argv[at:at + 2]
given = json.loads(SOURCE)

EXPLAIN = given.get("explain") is True
LANGUAGE = (given.get("language") or "").lower()  # the first one in the list
TRANSLATOR = given.get("translator") or ("apple" if sys.platform == "darwin" else "claude")
MODEL = given.get("model") or "haiku"
ICONS = [f for f in (given.get("icons") or "").split(":") if f]
VIEW = given.get("view") or ""  # the script that arranges a tool call in Nvim
HELPER = given.get("helper") or ""
EDITOR = given.get("editor") or ""  # opens a tool call, such as "nvim"
KEY = given.get("key") or "q"      # the shortcut of this sidebar
HELP = given.get("help") or {}     # the shortcuts and settings, by language
DATA = given.get("data") or os.path.join(
    os.environ.get("XDG_DATA_HOME") or os.path.expanduser("~/.local/share"), "rex-agent-sidebar")

# The claude program. The sidebar changes it to the one that runs in the pane.
claude = "claude"

# The name of the agent in the pane: Claude or Codex.
agent = "Claude"

# Languages of the translate button: name in English, and in the language.
LANGUAGES = {
    "en": ("English", "English"),
    "es": ("Latin American Spanish", "Español"), "pt": ("Brazilian Portuguese", "Português"),
    "fr": ("French", "Français"), "de": ("German", "Deutsch"), "it": ("Italian", "Italiano"),
    "ja": ("Japanese", "日本語"), "ko": ("Korean", "한국어"), "zh": ("Simplified Chinese", "中文"),
}
# The ones in the list of the button. Empty for no button.
CHOICES = list(dict.fromkeys(
    ([LANGUAGE] if LANGUAGE and given.get("languages") is not False else [])
    + [code.lower() for code in given.get("languages", LANGUAGES) or []]))


def language_names(code):
    return LANGUAGES.get(code, (code, code))
