#!/bin/bash
# Einmal ganz durch, mit erfundenem Vitals und erfundenem agent-mail. Nur in der CI: Auf dem Mac träfe
# launchctl bootout das echte Vitals.
set -euo pipefail
[[ ${CI:-} == true ]] || { echo "probe.sh läuft nur in der CI" >&2; exit 2; }

here="$(cd "$(dirname "$0")" && pwd -P)"
home="$(cd "$RUNNER_TEMP" && pwd -P)/heim"
app="$home/Applications/Vitals.app/Contents/MacOS"
mkdir -p "$app" "$home/.local/bin" "$home/Library"
printf '#include <unistd.h>\nint main(void) { for (;;) pause(); }\n' | clang -x c - -o "$app/vitals"
cat > "$home/.local/bin/agent-mail" <<'MAIL'
#!/bin/sh
case "$1 $2 $3 $4" in "sing --typed --call Alexander ruft mit Friends alle"*) ;; *) echo "agent-mail: $*" >&2; exit 2 ;; esac
echo "  Karte ist wach (1 s)"
echo "Wach: Karte"
echo "Rührt sich nicht: Entwurf"
exit 1
MAIL
chmod +x "$home/.local/bin/agent-mail"

menu=$( ("$app/vitals" bar >/dev/null 2>&1 & echo $!) )
tool=$( ("$app/vitals" checklist >/dev/null 2>&1 & echo $!) )
sleep 0.5
kill -STOP "$menu"     # der Fall vom 29.12.2026: Vitals ist angehalten

CFFIXED_USER_HOME="$home" "$here/../.build/notruf" auslösen | tee "$home/fenster.txt"
if kill -0 "$menu" 2>/dev/null; then echo "FEHLER: das angehaltene Vitals lebt noch"; exit 1; fi
kill -0 "$tool" || { echo "FEHLER: ein anderer Vitals-Befehl wurde beendet"; exit 1; }
kill "$tool"

bericht=("$home/Library/Application Support/Notruf/"*.txt)
grep -v 'ppid=' "${bericht[0]}" | cut -f4-
for wort in "SIGKILL gesendet" "Karte ist wach (1 s)" "Rührt sich nicht: Entwurf" "zustand=angehalten"; do
    grep -qF "$wort" "${bericht[0]}" || { echo "FEHLER: im Bericht fehlt $wort"; exit 1; }
done
for zeile in "Wach: Karte" "Rührt sich nicht: Entwurf"; do
    grep -qxF "$zeile" "$home/fenster.txt" || { echo "FEHLER: im Fenster fehlt: $zeile"; exit 1; }
done
if grep "Problem beim Wecken" "$home/fenster.txt"; then echo "FEHLER: ein Chat, der schläft, ist kein Problem beim Wecken"; exit 1; fi
echo "Durchlauf bestanden"
