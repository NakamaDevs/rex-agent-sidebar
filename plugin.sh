#!/bin/sh
# rex-agent-sidebar setup   adds the plugin to your Rex config, step by step
# rex-agent-sidebar verify  compares this copy with the signed public release
#
# This is a plain script, so that you can read what it does before you run it.
set -eu

repo=NakamaDevs/rex-agent-sidebar
site=https://github.com/$repo

usage() {
  cat <<END
rex-agent-sidebar setup [--dry-run] [--yes]
    Adds the plugin to your Rex config. It shows each step and asks first.
    --dry-run only shows the steps. --yes does not ask.

rex-agent-sidebar verify
    Downloads the public release of this version, checks its signature, and
    compares each file with your copy. The signature needs GitHub's gh.
END
}

# The folder of this script, also when it was started through a link.
self=$0
while [ -L "$self" ]; do
  link=$(readlink "$self")
  case $link in /*) self=$link ;; *) self=$(dirname "$self")/$link ;; esac
done
root=$(cd "$(dirname "$self")" && pwd -P)
version=$("$root/bin/agent-sidebar" --version | sed 's/.* //')

folder=${XDG_CONFIG_HOME:-$HOME/.config}/rex
config=${REX_CONFIG:-$folder/init.lua}

# How the config loads this copy.
case $root in
  */Cellar/rex-agent-sidebar/*/libexec)
    load="dofile(\"${root%%/Cellar/*}/opt/rex-agent-sidebar/init.lua\")" ;;
  *)
    if [ "$root" = "$(cd "$folder/rex-agent-sidebar" 2>/dev/null && pwd -P)" ]; then
      load='require("rex-agent-sidebar")'
    else
      load="dofile(\"$root/init.lua\")"
    fi ;;
esac

setup() {
  dry='' yes=''
  for option in "$@"; do
    case $option in
      --dry-run) dry=1 ;;
      --yes) yes=1 ;;
      *) usage >&2; exit 64 ;;
    esac
  done
  command -v rex >/dev/null || { echo "The rex command is not in your PATH." >&2; exit 1; }

  work=$(mktemp -d)
  trap 'rm -rf "$work"' EXIT
  if [ -e "$config" ]; then cp "$config" "$work/old"; else : > "$work/old"; fi

  # The line that loads the plugin now, if there is one. Comments don't count.
  found=$(grep -nE '^[^-]*(require|dofile) *\(? *"([^"]*/)?rex-agent-sidebar(/init\.lua)?"' "$work/old" | head -1 || true)
  if [ -z "$found" ]; then
    cp "$work/old" "$work/new"
    [ ! -s "$work/new" ] || echo >> "$work/new"
    printf '%s.setup{}\n' "$load" >> "$work/new"
    change="Add one line at the end of it"
  else
    LOAD=$load awk -v at="${found%%:*}" 'NR == at {
      match($0, /(require|dofile) *\(? *"[^"]*" *\)?/)
      $0 = substr($0, 1, RSTART - 1) ENVIRON["LOAD"] substr($0, RSTART + RLENGTH)
    } { print }' "$work/old" > "$work/new"
    change="Change line ${found%%:*}, which loads another copy. Your options stay as they are"
  fi
  if cmp -s "$work/old" "$work/new"; then
    echo "Your config already loads this copy, in line ${found%%:*} of $config."
    echo "Nothing to do."
    return
  fi

  backup=$config.before-rex-agent-sidebar-$(date +%Y%m%d-%H%M%S)
  echo "rex-agent-sidebar $version, in $root"
  echo
  echo "Setup will do this, and nothing else:"
  if [ -s "$work/old" ]; then
    echo "  1. Copy your config to $backup"
  else
    echo "  1. Create $config, because you don't have one"
  fi
  echo "  2. $change:"
  diff "$work/old" "$work/new" | sed -n 's/^\([<>]\)/       \1/p' | sed 's/</-/; s/>/+/' || true
  echo "  3. Run \"rex config check\". If Rex finds an error, put the old config back"
  echo "  4. Run \"rex config reload\""
  echo
  echo "Before you go on, you can read or check what you installed:"
  echo "  This script     $root/plugin.sh"
  echo "  What Rex loads  $root/init.lua"
  echo "  All the code    $site/tree/v$version"
  echo "  The signature   rex-agent-sidebar verify"
  echo
  [ -z "$dry" ] || { echo "This was a dry run. Nothing changed."; return; }
  if [ -z "$yes" ]; then
    printf 'Go on? [y/N] '
    read -r answer < /dev/tty || answer=
    case $answer in [yY]|[yY][eE][sS]) ;; *) echo "Nothing changed."; return ;; esac
  fi

  mkdir -p "$(dirname "$config")"
  [ ! -s "$work/old" ] || cp -p "$config" "$backup"
  cat "$work/new" > "$config"   # keeps a config that is a link
  if ! rex config check "$config" > "$work/check" 2>&1; then
    if [ -s "$work/old" ]; then cat "$work/old" > "$config"; else rm "$config"; fi
    echo "Rex found an error, so your old config is back:" >&2
    grep -i error "$work/check" >&2 || cat "$work/check" >&2
    exit 1
  fi
  rex config reload > /dev/null
  echo "Done. Press shift+cmd+B in a pane that runs Claude Code or Codex."
  [ ! -s "$work/old" ] || echo "Your old config is in $backup"
}

verify() {
  name=rex-agent-sidebar-macos-arm64.tar.gz
  work=$(mktemp -d)
  trap 'rm -rf "$work"' EXIT
  echo "1. Download $site/releases/download/v$version/$name"
  curl -fsSL "$site/releases/download/v$version/$name" -o "$work/$name"
  echo "   sha256 $(shasum -a 256 "$work/$name" | cut -c1-64)"
  echo "2. Check that GitHub built and signed it from the public code"
  signed=
  if ! command -v gh >/dev/null; then
    echo "   Skipped: this needs gh (brew install gh)."
  elif gh attestation verify "$work/$name" --repo "$repo" \
      --signer-workflow "$repo/.github/workflows/release.yml" \
      --source-ref "refs/tags/v$version" > "$work/log" 2>&1; then
    signed=1
    echo "   The signature is good. Its code: $site/tree/v$version"
  else
    sed 's/^/   /' "$work/log" >&2
    echo "   The signature could not be verified." >&2
    exit 1
  fi
  echo "3. Compare it with $root"
  mkdir "$work/public"
  tar -xzf "$work/$name" -C "$work/public"
  # Homebrew moves these two texts, and Python adds its cache.
  if ! diff -rq -x LICENSE -x README.md -x __pycache__ "$work/public/rex-agent-sidebar" "$root"; then
    echo "   Your copy is different." >&2
    exit 1
  fi
  echo "   Every file is the same."
  [ -n "$signed" ] || { echo "Your copy is the public release, but its signature was not checked."; exit 2; }
}

case ${1:-} in
  setup) shift; setup "$@" ;;
  verify) verify ;;
  --version) echo "rex-agent-sidebar $version" ;;
  *) usage; [ $# -eq 0 ] || [ "$1" = --help ] || exit 64 ;;
esac
