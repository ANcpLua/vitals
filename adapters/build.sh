#!/bin/bash
# Puts the adapters into DIRECTORY as Vitals runs them. An adapter whose program is `run.c` is compiled.
#   adapters/build.sh DIRECTORY [ADAPTER...]
set -euo pipefail
adapters=$(cd "$(dirname "$0")" && pwd -P)
mkdir -p "$1"
out=$(cd "$1" && pwd -P)
shift
(( $# )) || set -- "$adapters"/*/
for adapter; do
    adapter=${adapter%/}
    [[ -x $adapter/run || -f $adapter/run.c ]] || continue
    mkdir -p "$out/${adapter##*/}"
    for file in "$adapter"/*; do
        case ${file##*/} in
            run.c) "${CC:-clang}" -std=gnu11 -O2 -Wall -Wextra -Werror "$file" -lsqlite3 -o "$out/${adapter##*/}/run" ;;
            *) cp -R "$file" "$out/${adapter##*/}/" ;;
        esac
    done
done
