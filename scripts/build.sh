#!/bin/sh
# Builds the programs of the plugin for this Mac into bin/.
# Needs the Dart SDK 3.5 or later, and Xcode for the translator.
# DART can name another dart, such as DART="mise x flutter -- dart".
set -eu
cd "$(dirname "$0")/.."
mkdir -p bin
(cd dart && ${DART:-dart} pub get >/dev/null &&
  ${DART:-dart} compile exe bin/agent_sidebar.dart -o ../bin/new)
mv bin/new bin/agent-sidebar  # an open sidebar keeps the old one
if [ "$(uname)" = Darwin ]; then
  swiftc -parse-as-library -O -target "$(uname -m)-apple-macos26.0" \
    swift/translate.swift -o bin/new
  mv bin/new bin/translate
fi
