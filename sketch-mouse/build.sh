#!/bin/bash
# Builds "Vitals Sketch.app" into DIRECTORY and runs its check.
#   sketch-mouse/build.sh DIRECTORY
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
app="$1/Vitals Sketch.app"
flags=(-std=c11 -O2 -Wall -Wextra -Werror -framework ApplicationServices)
clang "${flags[@]}" -DCHECK "$here/main.c" -o "$1/sketch-mouse-check"
"$1/sketch-mouse-check"
mkdir -p "$app/Contents/MacOS"
clang "${flags[@]}" "$here/main.c" -o "$app/Contents/MacOS/VitalsSketch"
# install.sh keeps the installed program, and with it the right it was given, until these sources change.
digest=$(cat "$here/main.c" "$here/Info.plist" "$here/build.sh" | shasum -a 256 | cut -d ' ' -f 1)
plutil -insert VitalsSketchDigest -string "$digest" -o "$app/Contents/Info.plist" "$here/Info.plist"
# Ad hoc, so that no other binary can pass for it. The hardened runtime keeps foreign libraries and debuggers out.
codesign --force --options runtime --sign - "$app"
codesign --verify --strict "$app"
