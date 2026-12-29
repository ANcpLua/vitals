#!/bin/bash
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd -P)"
root="$(cd "$here/.." && pwd -P)"
out_dir="$root/.build"
out_bin="$out_dir/notruf"
tmp_bin="$out_dir/notruf.tmp.$$"

mkdir -p "$out_dir"
trap 'rm -f "$tmp_bin"' EXIT

swiftc \
    -O \
    -swift-version 6 \
    -warnings-as-errors \
    "$here/notruf.swift" \
    -o "$tmp_bin"

mv -f "$tmp_bin" "$out_bin"
trap - EXIT
chmod 0755 "$out_bin"
