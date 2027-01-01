#!/bin/bash
# Legt Friends.app in ~/Applications und ein Symbol "Friends" auf den Schreibtisch. Bis zum 30.12.2026 hieß es Notruf. Startet keine Wache und löst nichts aus.
# Danach braucht der Notruf weder diesen Ordner noch Vitals.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd -P)"
root="$(cd "$here/.." && pwd -P)"
app="$HOME/Applications/Friends.app"
icon="$HOME/Desktop/Friends"

"$here/build.sh"
"$root/.build/notruf" selftest >/dev/null
# Das Wecken macht agent-mail. Eines, das `sing` noch nicht kennt, ließe im Notfall alle schlafen.
"$HOME/.local/bin/agent-mail" sing --help >/dev/null 2>&1 || {
    echo "agent-mail kennt hier noch kein sing. Zuerst: chezmoi apply ~/.agents/skills/agent-messaging" >&2
    exit 1
}
stage="$(mktemp -d "${TMPDIR:-/tmp}/notruf.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
new="$stage/Friends.app"
mkdir -p "$new/Contents/MacOS" "$new/Contents/Resources"
swiftc -O -swift-version 6 -warnings-as-errors "$here/start.swift" -o "$new/Contents/MacOS/Friends"
cp "$root/.build/notruf" "$new/Contents/Resources/notruf"
printf '#!/bin/bash\nclear\nexec "$(dirname "$0")/notruf" wache\n' > "$new/Contents/Resources/Friends.command"
chmod 0755 "$new/Contents/Resources/Friends.command"
# Ein eigenes Bild bleibt auf dem Mac: Das Repo ist öffentlich.
own="$HOME/Library/Application Support/Notruf/symbol.png"
if [ -e "$own" ]; then swift "$here/icon.swift" "$stage/Friends.iconset" "$own"; else swift "$here/icon.swift" "$stage/Friends.iconset"; fi
iconutil -c icns "$stage/Friends.iconset" -o "$new/Contents/Resources/Friends.icns"
cat > "$new/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>dev.ancplua.notruf</string>
    <key>CFBundleName</key><string>Friends</string>
    <key>CFBundleExecutable</key><string>Friends</string>
    <key>CFBundleIconFile</key><string>Friends</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>LSMinimumSystemVersion</key><string>27.0</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST
plutil -lint -s "$new/Contents/Info.plist"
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

# Was unter dem alten Namen liegt, zeigt auf das alte Programm. Nur eigene Verweise gehen weg, das Programm in den Papierkorb.
# `sing` und `/sing` lagen bis zum 1.1.2027 hier und kommen seither aus den dotfiles.
old="$HOME/Applications/Notruf.app"
for link in "$HOME/Desktop/Notruf" "$HOME/.local/bin/sing" "$HOME/.claude/skills/sing"; do
    case "$(readlink "$link" 2>/dev/null || true)" in "$old"|"$old"/*|"$app"/*) rm "$link" ;; esac
done
if [ -d "$old" ]; then mv "$old" "$HOME/.Trash/Notruf $(date +%Y-%m-%d-%H%M%S).app"; fi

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
