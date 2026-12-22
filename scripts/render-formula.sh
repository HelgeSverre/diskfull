#!/usr/bin/env bash
# Render Formula/diskfull.rb for the homebrew tap from release SHA256s.
# Usage: render-formula.sh <version> <sha_macos_arm64> <sha_macos_x86_64> <sha_linux_x86_64> <sha_linux_arm64>
set -euo pipefail

version="$1"
macos_arm64="$2"
macos_x64="$3"
linux_x64="$4"
linux_arm64="$5"

cat <<EOF
class Diskfull < Formula
  desc "Shows where your disk space went and what is safe to delete"
  homepage "https://github.com/HelgeSverre/diskfull"
  version "${version}"
  if OS.mac?
    if Hardware::CPU.arm?
      url "https://github.com/HelgeSverre/diskfull/releases/download/v${version}/diskfull-macos-arm64.tar.gz"
      sha256 "${macos_arm64}"
    end
    if Hardware::CPU.intel?
      url "https://github.com/HelgeSverre/diskfull/releases/download/v${version}/diskfull-macos-x86_64.tar.gz"
      sha256 "${macos_x64}"
    end
  end
  if OS.linux?
    if Hardware::CPU.arm?
      url "https://github.com/HelgeSverre/diskfull/releases/download/v${version}/diskfull-linux-arm64.tar.gz"
      sha256 "${linux_arm64}"
    end
    if Hardware::CPU.intel?
      url "https://github.com/HelgeSverre/diskfull/releases/download/v${version}/diskfull-linux-x86_64.tar.gz"
      sha256 "${linux_x64}"
    end
  end
  license "MIT"

  def install
    bin.install "diskfull"
    generate_completions_from_executable(bin/"diskfull", "--completions", shells: [:bash, :zsh, :fish])
  end

  test do
    assert_match "diskfull", shell_output("#{bin}/diskfull --version")
  end
end
EOF
