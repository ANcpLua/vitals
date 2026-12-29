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
d=$(dirname "$0")
case "$*" in
"list --json") echo '[{"address":"ruht-1","harness":"claude","reachable":true,"parked":true,"label":"Ruht","ref":"000001"},{"address":"ruht-2","harness":"agy","reachable":true,"parked":true,"label":"Schläft"},{"address":"wach-1","harness":"claude","reachable":true,"label":"Wach"},{"address":"wach-2","harness":"claude","reachable":true,"live":true},{"address":"weg-1","harness":"claude","reachable":true}]' ;;
*"@weg-1 "*) exit 1 ;;
*" send "*) for w in "$@"; do case $w in @*) n=${w#@} ;; esac; done; echo "{\"state\":\"parked\",\"requestID\":\"frage-$n\"}" ;;
*" read") [ -e "$d/geweckt" ] && r=',{"from":"ruht-1","text":"da","in_reply_to":"frage-ruht-1"}'; echo "[{\"from\":\"wach-1\",\"text\":\"da\",\"in_reply_to\":\"frage-wach-1\"}$r]" ;;
esac
MAIL
cat > "$home/.local/bin/claude" <<'CLAUDE'
#!/bin/sh
case "$*" in *'"Ruht [000001]"'*) touch "${0%claude}geweckt"; echo fertig ;; esac
CLAUDE
chmod +x "$home/.local/bin/agent-mail" "$home/.local/bin/claude"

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
for wort in "SIGKILL gesendet" "wach-1.quittiert" "wach-2.arbeitet noch" "ruht-1.liegt im Postfach" "ruht-1.quittiert" "ruht-2.still" "weg-1.Postfach nicht erreicht" "zustand=angehalten"; do
    grep -q "$wort" "${bericht[0]}" || { echo "FEHLER: im Bericht fehlt $wort"; exit 1; }
done
for zeile in "Arbeitet schon, liest es beim nächsten Schritt: wach-2" "Angeschrieben, rührt sich nicht: Schläft" "Nicht erreicht: weg-1"; do
    grep -qxF "$zeile" "$home/fenster.txt" || { echo "FEHLER: im Fenster fehlt: $zeile"; exit 1; }
done
echo "Durchlauf bestanden"
