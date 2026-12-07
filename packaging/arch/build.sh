#!/usr/bin/env bash
# Builds the Arch Linux package: dist/freesia-<version>-<pkgrel>-x86_64.pkg.tar.zst
# Run on Arch (or a derivative) with base-devel and Node.js installed, then
# install it with: sudo pacman -U dist/freesia-*.pkg.tar.zst
set -euo pipefail
cd "$(dirname "$0")/../.."

[ -d node_modules ] || npm ci
npx electron-builder --linux dir --x64 --publish never

export FREESIA_ROOT="$PWD"
FREESIA_VERSION="$(node -p "require('./package.json').version")"
export FREESIA_VERSION
build="$(mktemp -d)"
trap 'rm -rf "$build"' EXIT
cp packaging/arch/PKGBUILD "$build/"
(cd "$build" && PKGDEST="$FREESIA_ROOT/dist" makepkg --force --nodeps)
ls -1 dist/freesia-*.pkg.tar.zst
