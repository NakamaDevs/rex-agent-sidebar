#!/usr/bin/env python3
"""The Python engine of rex-agent-sidebar. It takes the same arguments as the
Dart engine:

  agent_sidebar.py sidebar BLOCK messages|tools [--config JSON]
  agent_sidebar.py popup FILE [--config JSON]
  agent_sidebar.py print TRANSCRIPT messages|all|tools
"""
import os
import subprocess
import sys

import config  # noqa: F401  (takes --config out of sys.argv)
import popup
import sidebar


def main():
    args = sys.argv[1:]
    if len(args) == 3 and args[0] == "sidebar":
        sidebar.run(args[1], tools=args[2] == "tools")
    elif len(args) == 2 and args[0] == "popup":
        popup.run(args[1])
    elif len(args) == 3 and args[0] == "print":
        sidebar.show(args[1], args[2])
        return
    else:
        sys.exit(__doc__)
    # Close the pane, also where Rex would keep it open.
    if os.environ.get("REX_BLOCK"):
        subprocess.run(["rex", "block", "close", os.environ["REX_BLOCK"]], capture_output=True)


if __name__ == "__main__":
    main()
