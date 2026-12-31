# Friends

Bis zum 30.12.2026 hieß es für Alexander Notruf. Der Ordner, das Programm `notruf` und `~/Library/Application Support/Notruf` heißen weiter so.

Der Notruf läuft außerhalb von Vitals und braucht keine Tastatur.
Er sichert kurz den Zustand des Mac, beendet ein hängendes Vitals und weckt die lokalen Agenten über `agent-mail`.

## Bauen und starten

```sh
./notruf/build.sh
```

Das fertige Programm liegt danach unter `.build/notruf`.

- **Einbauen:** `./notruf/install.sh` legt `~/Applications/Friends.app` an und ein Symbol **Friends** auf den Schreibtisch. Es löst nichts aus und überschreibt dort nichts. Danach braucht der Notruf weder diesen Ordner noch Vitals. Liegt in `~/Library/Application Support/Notruf/symbol.png` ein quadratisches Bild, wird es das Symbol, mit rotem Rand.
- **Wache starten:** Doppelklick auf **Friends** auf dem Schreibtisch, oder ⌘Leertaste, `Friends`, Enter. Ein Terminal-Fenster geht auf und bleibt offen.
- **Wache ohne Einbau:** `notruf/Notruf.command` doppelt klicken. Es baut nur, wenn `.build/notruf` fehlt oder älter als der Code ist.
- **Wache im Terminal:** `.build/notruf wache`. Maus 3 Sekunden in eine untere Ecke eines Bildschirms halten, links oder rechts. Zu Beginn ertönt ein kurzer Ton. Wegziehen bricht ab. Ein neues Auslösen ist erst möglich, nachdem die Maus die Ecke verlassen hat. Beenden mit `Ctrl-C`. Es gibt immer nur eine Wache: Eine zweite sagt das und endet.
- **Sofort auslösen:** `.build/notruf auslösen` (oder `ausloesen`). Ohne Argument zeigt das Programm nur die Hilfe.
- **Selbsttest (ohne Wirkung):** `.build/notruf selftest`. Beendet keinen Prozess und verschickt keine Mail.

## Ablauf beim Auslösen

1. Vergibt eine UUID und legt `~/Library/Application Support/Notruf/<zeit>-<nummer>.txt` an (Ordner `0700`, Datei `0600`). Läuft bereits ein Notruf (jünger als 60 s), hängt er nur eine Zeile `gehört dazu` an und tut nichts doppelt.
2. Startet gleichzeitig mit dem Zustandsschnappschuss das Wecken:
   - Jeder erreichbare Chat auf dem Mac bekommt denselben festen Text einzeln, mit seinem Namen. Nicht über `agent-mail all --wake`: Post an alle lässt den einen Chat aus, den keine Regel anfasst, und sagt es nicht. Am 29.12.2026 war das der, vor dem Alexander saß.
   - Chats, die keine Mail weckt, etwa die der Claude-App, stupst ein kurz gestartetes eigenes Claude an (`claude -p`, kleinstes Modell), das nur `SendMessage` und `ListAgents` benutzen darf. Das beginnt dort einen Zug, und der Chat findet die Post, am 29.12.2026 nach sechs bis sieben Sekunden. Ohne Internet, ohne Anmeldung oder bei erschöpftem Kontingent bleibt es bei der Post. Schlafende agy-Chats bekommen nur Post.
   - Als wach gilt nur, wer danach einen Zug beginnt oder antwortet. Das Fenster nennt jeden in diesem Moment, eine Minute lang.
   - Cloud-Chats schreibt der Notruf nicht an. Ihre Verbindung zum Mac hält Pigeon, und sie läuft weiter, wenn Vitals beendet wird.
3. Sichert höchstens 1 Sekunde lang Prozesse (über `libproc`), die vordere App (über `NSWorkspace`) und freien Plattenplatz. Programmargumente und Fenstertitel werden nicht gespeichert. Ein Schreibfehler hält weder das Wecken noch das Beenden auf.
4. Beendet nur eigene Vitals-Prozesse aus `$HOME/Applications/Vitals.app/Contents/MacOS/vitals` mit Elternprozess 1 und ohne erstes Argument oder mit `bar`, dazu deren Kinder innerhalb von `Vitals.app`. Vor jedem `SIGKILL` prüft das Programm PID und Startzeit erneut. Danach ruft es `/bin/launchctl bootout gui/<uid>/dev.ancplua.vitals` mit Zeitgrenze auf.
5. Schreibt am Ende ins Fenster: ob Vitals beendet wurde, wer wach ist, wer schon arbeitet, wer gerade Compact macht, wer sich nicht rührt, wer nicht erreicht wurde, wo der Bericht liegt und wie Vitals zurückkommt. Ein geschlossenes Fenster bricht nichts ab.

## Textformat

Die Protokolldatei ist UTF-8. Jede Zeile ist ein Ereignis mit acht Feldern, getrennt durch Tab (`\t`):

| Spalte | Bedeutung | Beispiel |
| --- | --- | --- |
| 1 | Version | `1` |
| 2 | Nummer (UUID) | `00000000-0000-4000-8000-000000000001` |
| 3 | Zeit (ISO 8601 UTC mit Millisekunden) | `2026-12-29T04:31:05.123Z` |
| 4 | Millisekunden seit dem Auslösen | `18` |
| 5 | Eingang | `maus` oder `terminal` |
| 6 | Schritt | `start`, `sperre`, `zustand`, `vitals`, `wecken`, `ende` |
| 7 | Teilnehmer | `-`, `platte`, `vorn`, `pid:200`, `dev.ancplua.vitals`, `agent-alpha` |
| 8 | Ergebnis | `SIGKILL gesendet`, `quittiert`, `aufgewacht`, `arbeitet noch`, `macht Compact`, `still`, `liegt im Postfach`, `Postfach nicht erreicht`, `gehört dazu` |

Tabs und Zeilenumbrüche in Werten werden durch Leerzeichen ersetzt, damit jedes Ereignis genau eine Zeile bleibt.

## Nach dem Notruf

Vitals bleibt aus, denn eines, das hängt, hängt vielleicht gleich wieder. Im Fenster der Wache startet es wieder mit **Enter** oder
mit einem **Doppelklick** irgendwo im Fenster, für den Fall, dass die Tastatur nichts mehr annimmt. Von selbst startet es erst bei der
nächsten Anmeldung. War das Fenster schon zu, bietet eine neue Wache dasselbe an, und im Terminal tut es `sing vitals`.

## sing

Derselbe Weg mit sanfterem Namen, für den Alltag (Alexander, 29.12.2026). `install.sh` legt den Befehl nach `~/.local/bin/sing` und `/sing` nach `~/.claude/skills/sing`.

| Befehl | Was er tut |
| --- | --- |
| `sing` | ruft alle Chats auf dem Mac, auch die mitten in einer Arbeit, und zeigt, wer wach ist. Vitals bleibt an |
| `sing NAME ...` | ruft nur die genannten |
| `sing loud` | der ganze Notruf, wie die Maus in der Ecke |
| `sing vitals` | startet Vitals wieder |

Seit dem 29.12.2026 überspringt `sing` arbeitende Chats nicht mehr („ein notruf UNTERBRICHT ALLES“, Alexander). Ohne Namen lässt es nur den Chat aus, in dem es läuft, erkannt an seiner Sitzung; `sing NAME` und `sing loud` lassen auch den nicht aus. Ein Claude-Code-Chat, der arbeitet, liest den Ruf nach seinem nächsten Tool-Schritt und macht danach weiter. Ein laufender Befehl wird nicht abgebrochen. Ein Compact unterbricht er auch nicht: Der Chat liest ihn direkt danach, am 29.12.2026 nach gut vier Minuten, und `sing` nennt ihn so lange „macht gerade Compact“ (seit 31.12.2026, `agent-mail` sagt es in seiner Liste). `sing` wartet bis zu 60 Sekunden, solange ein Chat fehlt, der beim Ruf nicht gearbeitet hat und gerade kein Compact macht. Fehlen nur noch die anderen, hört es auf, sobald seit dem Start zehn Sekunden um sind, und nennt sie als gerufen: Wer selbst gerade singt oder ein Compact macht, kann so lange nicht antworten.

Jeder Weckruf kostet jeden Chat einen Zug. Darum lädt Claude Code den Skill nur, wenn Alexander `/sing` tippt (`disable-model-invocation`), und in der Shell eines Chats verweigert `sing` ohne `--typed`. Das hält ein Versehen auf, keine Absicht. Der Skill liegt hier und nicht in `ANcpLua/claude-skills`: Er braucht diesen Mac, und claude.ai nimmt keinen Skill mit diesem Schlüssel an.
