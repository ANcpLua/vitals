#!/bin/bash
# Builds the core with nothing but the C compiler. Sealed.
#   core/build.sh DIRECTORY    writes vitals-guard, vitals-host and the test programs check and spin
set -euo pipefail
core=$(cd "$(dirname "$0")" && pwd -P)
mkdir -p "$1"
out=$(cd "$1" && pwd -P)
python3 -I "$core/seal.py"
cd "$core"
flags=(-O2 -Wall -Wextra -Wconversion -Werror -Irule/include -Iplatform/include)
c=("${CC:-clang}" -std=c11 "${flags[@]}")

seal=rule/seal.cpp
if ! printf '#if !defined(__has_embed)\n#error\n#endif\n' | "${CXX:-clang++}" -std=c++20 -x c++ -E - >/dev/null 2>&1; then
    # Linux with a compiler from before #embed. The check is the same with the bytes put in by hand.
    python3 -I seal.py --expanded > "$out/seal.cpp"
    seal=$out/seal.cpp
fi
"${CXX:-clang++}" -std=c++20 "${flags[@]}" -Irule -c "$seal" -o "$out/seal.o"
"${c[@]}" -c rule/rule.c -o "$out/rule.o"
"${c[@]}" -c platform/platform.c -o "$out/platform.o"
"${c[@]}" guard/main.c "$out"/{platform,rule,seal}.o -o "$out/vitals-guard" &
"${c[@]}" host/main.c "$out"/{platform,rule,seal}.o -o "$out/vitals-host" &
"${c[@]}" test/spin.c "$out/platform.o" -lpthread -o "$out/spin" &
"${c[@]}" test/check.c "$out/rule.o" -o "$out/check" &
for job in $(jobs -p); do wait "$job"; done
