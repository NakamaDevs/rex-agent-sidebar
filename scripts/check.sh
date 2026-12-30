#!/bin/sh
# Looks for secrets and checks the format and the code. CI runs it too.
#   scripts/check.sh           everything, with the whole history
#   scripts/check.sh --staged  only what the next commit has, for the hook
set -eu
cd "$(dirname "$0")/.."
if [ "${1:-}" = --staged ]; then
  gitleaks git --staged --no-banner --redact
else
  gitleaks git --no-banner --redact
fi
(cd dart
  [ -f .dart_tool/package_config.json ] || dart pub get >/dev/null
  dart format --output=none --set-exit-if-changed .
  dart analyze --fatal-infos)
shellcheck plugin.sh scripts/*.sh tests/*.sh .githooks/*
