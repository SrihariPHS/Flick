#!/bin/zsh
# Cua Driver (MIT, github.com/trycua/cua), pinned by version and checksum. Fetched once, never installed system-wide.
set -eu
version=0.87.0
sum=41ecbd3418a905c92624c11514ace06728181fbd5d5fde3b46d3e68d311a435a
name=cua-driver-rs-$version-darwin-arm64
into=${1:?where to put it}
if [[ ! -x $into/cua-driver ]]; then
  got=$(mktemp -d)
  trap 'rm -rf "$got"' EXIT
  curl -fsSL -o "$got/$name.tar.gz" "https://github.com/trycua/cua/releases/download/cua-driver-rs-v$version/$name.tar.gz"
  print "$sum  $got/$name.tar.gz" | shasum -a 256 -c - >/dev/null
  tar -xzf "$got/$name.tar.gz" -C "$got"
  mkdir -p "$into"
  cp "$got/$name/cua-driver" "$into/"
fi
