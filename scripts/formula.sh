#!/bin/sh
# Prints the Homebrew formula for the package in dist/. After a release, put
# it in Formula/rex-agent-sidebar.rb of NakamaDevs/homebrew-tap.
set -eu
cd "$(dirname "$0")/.."
version=$(sed -n 's/^version: //p' dart/pubspec.yaml)
sha=$(cut -c1-64 dist/rex-agent-sidebar-macos-arm64.tar.gz.sha256)
cat <<RUBY
class RexAgentSidebar < Formula
  desc "Sidebar for Rex with only the messages of Claude Code or Codex"
  homepage "https://github.com/NakamaDevs/rex-agent-sidebar"
  url "https://github.com/NakamaDevs/rex-agent-sidebar/releases/download/v$version/rex-agent-sidebar-macos-arm64.tar.gz"
  sha256 "$sha"
  license "MIT"

  depends_on arch: :arm64
  depends_on :macos

  def install
    libexec.install Dir["*"]
    bin.install_symlink libexec/"bin/agent-sidebar"
    (prefix/"init.lua").write <<~LUA
      return dofile("#{opt_libexec}/init.lua")
    LUA
  end

  def caveats
    <<~EOS
      Add this line to ~/.config/rex/init.lua, and run "rex config reload":
        dofile("#{opt_prefix}/init.lua").setup{}
    EOS
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/agent-sidebar --version")
  end
end
RUBY
