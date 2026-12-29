#!/bin/bash
# Legt Notruf.app in ~/Applications und ein Symbol "Notruf" auf den Schreibtisch. Startet keine Wache und löst nichts aus.
# Danach braucht der Notruf weder diesen Ordner noch Vitals.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd -P)"
root="$(cd "$here/.." && pwd -P)"
app="$HOME/Applications/Notruf.app"
icon="$HOME/Desktop/Notruf"

"$here/build.sh"
"$root/.build/notruf" selftest >/dev/null
stage="$(mktemp -d "${TMPDIR:-/tmp}/notruf.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
new="$stage/Notruf.app"
mkdir -p "$new/Contents/MacOS" "$new/Contents/Resources"
swiftc -O -swift-version 6 -warnings-as-errors "$here/start.swift" -o "$new/Contents/MacOS/Notruf"
cp "$root/.build/notruf" "$new/Contents/Resources/notruf"
printf '#!/bin/bash\nclear\nexec "$(dirname "$0")/notruf" wache\n' > "$new/Contents/Resources/Notruf.command"
chmod 0755 "$new/Contents/Resources/Notruf.command"
# Ein eigenes Bild bleibt auf dem Mac: Das Repo ist öffentlich.
own="$HOME/Library/Application Support/Notruf/symbol.png"
if [ -e "$own" ]; then swift "$here/icon.swift" "$stage/Notruf.iconset" "$own"; else swift "$here/icon.swift" "$stage/Notruf.iconset"; fi
iconutil -c icns "$stage/Notruf.iconset" -o "$new/Contents/Resources/Notruf.icns"
cat > "$new/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>dev.ancplua.notruf</string>
    <key>CFBundleName</key><string>Notruf</string>
    <key>CFBundleExecutable</key><string>Notruf</string>
    <key>CFBundleIconFile</key><string>Notruf</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>LSMinimumSystemVersion</key><string>27.0</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST
plutil -lint -s "$new/Contents/Info.plist"
cp -R "$here/skill" "$new/Contents/Resources/skill"
printf '#!/bin/bash\nexec "%s/Contents/Resources/notruf" sing "$@"\n' "$app" > "$new/Contents/Resources/sing"
chmod 0755 "$new/Contents/Resources/sing"
codesign --force --sign - "$new/Contents/Resources/notruf"
codesign --force --sign - "$new"
codesign --verify --strict "$new"

# Eine laufende Wache behält ihr Programm, auch wenn hier ein neues an seine Stelle kommt.
mkdir -p "$HOME/Applications"
if [ -e "$app" ]; then mv "$app" "$stage/alt.app"; fi
mv "$new" "$app"
# Finder und Spotlight sollen das neue Bild nehmen und nicht das gemerkte.
touch "$app"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$app"
echo "Installiert: $app"

lege() {  # ZIEL ORT NAME
    if [ "$(readlink "$2" 2>/dev/null || true)" = "$1" ]; then
        echo "$3 liegt schon da."
    elif [ -e "$2" ] || [ -L "$2" ]; then
        echo "Unter $2 liegt schon etwas anderes. Es bleibt, wie es ist."
    else
        ln -s "$1" "$2"
        echo "$3: $2"
    fi
}
lege "$app" "$icon" "Symbol auf dem Schreibtisch"
lege "$app/Contents/Resources/sing" "$HOME/.local/bin/sing" "Befehl sing"
lege "$app/Contents/Resources/skill" "$HOME/.claude/skills/sing" "/sing in Claude Code"
