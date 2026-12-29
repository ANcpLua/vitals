#!/bin/bash
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd -P)"
root="$(cd "$here/.." && pwd -P)"
bin="$root/.build/notruf"

if [ ! -x "$bin" ] || [ "$here/notruf.swift" -nt "$bin" ]; then
    echo "notruf wird gebaut..."
    "$here/build.sh"
fi

exec "$bin" wache
