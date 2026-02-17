#!/usr/bin/env bash
set -euo pipefail

# Release helper for credscat-cli
#
# What this script does:
# 1) Verifies you are on a clean git working tree
# 2) Builds a local release binary and packages a zip (useful for quick testing)
# 3) Prints the exact git tag / push commands you should run
# 4) Prints SHA256 commands for the generated zips
#
# Notes:
# - The official multi-arch release zips are built by GitHub Actions on tag push.
# - Homebrew formula should reference the GitHub Release assets and their sha256.

VERSION="${1:-}"
if [[ -z "${VERSION}" ]]; then
  echo "Usage: scripts/release.sh <version>"
  echo "Example: scripts/release.sh 1.0.0"
  exit 1
fi

TAG="v${VERSION}"

echo "==> Checking git status"
if [[ -n "$(git status --porcelain)" ]]; then
  echo "Working tree is not clean. Commit or stash changes before releasing."
  git status --porcelain
  exit 1
fi

echo "==> Building local release (this is for quick validation only)"
swift build -c release

echo "==> Packaging local zip"
rm -rf dist
mkdir -p dist
cp .build/release/credscat dist/credscat
(cd dist && zip -r "../credscat-v${VERSION}-macos-$(uname -m).zip" credscat)

echo
echo "==> Local artifact created: credscat-v${VERSION}-macos-$(uname -m).zip"
echo

echo "==> Next: create and push a tag to trigger GitHub Actions release workflow"
echo "git tag ${TAG}"
echo "git push origin ${TAG}"

echo
echo "==> After GitHub Actions uploads assets, compute sha256 for Homebrew formula"
echo "(download the uploaded zips, then run:)"
echo "shasum -a 256 credscat-v${VERSION}-macos-arm64.zip"
echo "shasum -a 256 credscat-v${VERSION}-macos-x86_64.zip"
echo

echo "==> Homebrew tap install check"
echo "brew install BarryBuitelaar/tap/credscat"
