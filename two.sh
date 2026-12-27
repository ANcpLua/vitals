#!/bin/bash
# Probe: builds the guard as it is and with the changed rule, both with a trace, and runs two.py. Usage: two.sh DIR
set -euo pipefail
for kind in before after; do
  mkdir -p "$1/$kind"; cp -R core "$1/$kind/src"
  python3 - "$1/$kind/src" $kind <<'P'
import sys, pathlib
src = pathlib.Path(sys.argv[1])
p = src / 'guard/main.c'; s = p.read_text(); a = "        /* A held group goes on and stops again many times a second. */\n"; assert s.count(a) == 1
p.write_text(s.replace(a, '''        static uint64_t was, began;
        if (!began) began = now;
        if (budget.over_since_us[VC_WINDOWS] != was) fprintf(stderr, "TRACE %.1f s: two minutes begin %.1f, purse %.1f ms\\n", (double)(now - began) / 1e6,
            budget.over_since_us[VC_WINDOWS] ? (double)(budget.over_since_us[VC_WINDOWS] - began) / 1e6 : 0.0, (double)budget.left_us[VC_WINDOWS] / 1e3);
        was = budget.over_since_us[VC_WINDOWS];
''' + a))
if sys.argv[2] == 'after':
    p = src / 'rule/rule.c'; s = p.read_text(); a = "            b.over_left_us[g] = left;\n"; assert s.count(a) == 1
    p.write_text(s.replace(a, "            b.over_left_us[g] = left > -2 * VC_RESUME_US ? VC_RESUME_US : left;\n"))
    s = p.read_text(); a = "if (g != VC_MENU_BAR && b.over_since_us[g] != 0\n"; assert s.count(a) == 1
    p.write_text(s.replace(a, "if (g != VC_MENU_BAR && b.paused[g] && b.over_since_us[g] != 0\n"))
P
  python3 -I "$1/$kind/src/seal.py" --break >/dev/null
  "$1/$kind/src/build.sh" "$1/$kind/out"
done
cp "$1/before/out/"{vitals-host,spin} "$1/"
sed 's/alarm(180)/alarm(400)/' core/test/spin.c > "$1/spin.c"
clang -O2 -std=c11 -Icore/rule/include -Icore/platform/include "$1/spin.c" "$1/before/out/platform.o" -lpthread -o "$1/spin"
OTHER="$1/after/out/vitals-guard" ENFORCE=core/test/enforce.py python3 -I two.py "$1/before/out/vitals-guard" "$1/vitals-host" "$1/spin"
