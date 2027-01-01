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
2. Startet gleichzeitig mit dem Zustandsschnappschuss das Wecken, mit `agent-mail sing --typed --call TEXT` (`mail_sing.py` in `ANcpLua/dotfiles`):
   - Jeder erreichbare Chat auf dem Mac bekommt denselben festen Text einzeln, auch der, vor dem Alexander gerade sitzt.
   - Chats, die keine Mail weckt, etwa die der Claude-App, stupst ein kurz gestartetes eigenes Claude an. Ohne Internet, ohne Anmeldung oder bei erschöpftem Kontingent bleibt es bei der Post. Schlafende agy-Chats ohne Wecker bekommen nur Post.
   - Antworten muss keiner. Als wach gilt, wessen eigenes Protokoll zeigt, dass es nach dem Ruf weiterging. Das Fenster nennt jeden in diesem Moment, eine Minute lang.
   - Cloud-Chats schreibt der Notruf nicht an. Ihre Verbindung zum Mac hält Pigeon, und sie läuft weiter, wenn Vitals beendet wird.
3. Sichert höchstens 1 Sekunde lang Prozesse (über `libproc`), die vordere App (über `NSWorkspace`) und freien Plattenplatz. Programmargumente und Fenstertitel werden nicht gespeichert. Ein Schreibfehler hält weder das Wecken noch das Beenden auf.
4. Beendet nur eigene Vitals-Prozesse aus `$HOME/Applications/Vitals.app/Contents/MacOS/vitals` mit Elternprozess 1 und ohne erstes Argument oder mit `bar`, dazu deren Kinder innerhalb von `Vitals.app`. Vor jedem `SIGKILL` prüft das Programm PID und Startzeit erneut. Danach ruft es `/bin/launchctl bootout gui/<uid>/dev.ancplua.vitals` mit Zeitgrenze auf.
5. Schreibt am Ende ins Fenster: ob Vitals beendet wurde, wer wach ist, wer schon arbeitet, wer gerade Compact macht, bei wem das Modell nicht antwortet, wer sich nicht rührt, wo der Bericht liegt und wie Vitals zurückkommt. Ein geschlossenes Fenster bricht nichts ab.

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
| 7 | Teilnehmer | `-`, `platte`, `vorn`, `pid:200`, `dev.ancplua.vitals` |
| 8 | Ergebnis | `SIGKILL gesendet`, `gehört dazu`, beim Wecken jede Zeile von `agent-mail sing`, etwa `dino ist wach (3 s)` |

Tabs und Zeilenumbrüche in Werten werden durch Leerzeichen ersetzt, damit jedes Ereignis genau eine Zeile bleibt.

## Nach dem Notruf

Vitals bleibt aus, denn eines, das hängt, hängt vielleicht gleich wieder. Im Fenster der Wache startet es wieder mit **Enter** oder
mit einem **Doppelklick** irgendwo im Fenster, für den Fall, dass die Tastatur nichts mehr annimmt. Von selbst startet es erst bei der
nächsten Anmeldung. War das Fenster schon zu, bietet eine neue Wache dasselbe an, und im Terminal tut es `sing vitals`.

## sing

Der sanfte Name für den Alltag (Alexander, 29.12.2026). Seit dem 1.1.2027 gehört er zu agent-mail: Der Befehl `sing`, `/sing` in Claude Code und das Wecken liegen in `ANcpLua/dotfiles`. Bis dahin weckte dieses Programm selbst und ließ sich „da“ antworten. Das Postfach dafür, `notruf`, hielten Vitals und Pigeon für einen Agenten.

| Befehl | Was er tut |
| --- | --- |
| `sing` | ruft alle Chats auf dem Mac, auch die mitten in einer Arbeit, und zeigt, wer wach ist. Vitals bleibt an |
| `sing NAME ...` | ruft nur die genannten |
| `sing loud` | der ganze Notruf, wie die Maus in der Ecke |
| `sing vitals` | startet Vitals wieder |

`loud` und `vitals` reicht der Befehl an dieses Programm weiter. In der Shell eines Chats verweigert es beides ohne `--typed`, das `/sing` mitgibt. Das hält ein Versehen auf, keine Absicht.
