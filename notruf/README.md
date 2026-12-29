# Notruf

Der Notruf läuft außerhalb von Vitals und braucht keine Tastatur.
Er sichert kurz den Zustand des Mac, beendet ein hängendes Vitals und weckt die lokalen Agenten über `agent-mail`.

## Bauen und starten

```sh
./notruf/build.sh
```

Das fertige Programm liegt danach unter `.build/notruf`.

- **Einbauen:** `./notruf/install.sh` legt `~/Applications/Notruf.app` an und ein Symbol **Notruf** auf den Schreibtisch. Es löst nichts aus und überschreibt dort nichts. Danach braucht der Notruf weder diesen Ordner noch Vitals.
- **Wache starten:** Doppelklick auf **Notruf** auf dem Schreibtisch, oder ⌘Leertaste, `Notruf`, Enter. Ein Terminal-Fenster geht auf und bleibt offen.
- **Wache ohne Einbau:** `notruf/Notruf.command` doppelt klicken. Es baut nur, wenn `.build/notruf` fehlt oder älter als der Code ist.
- **Wache im Terminal:** `.build/notruf wache`. Maus 3 Sekunden in eine untere Ecke eines Bildschirms halten, links oder rechts. Zu Beginn ertönt ein kurzer Ton. Wegziehen bricht ab. Ein neues Auslösen ist erst möglich, nachdem die Maus die Ecke verlassen hat. Beenden mit `Ctrl-C`. Es gibt immer nur eine Wache: Eine zweite sagt das und endet.
- **Sofort auslösen:** `.build/notruf auslösen` (oder `ausloesen`). Ohne Argument zeigt das Programm nur die Hilfe.
- **Selbsttest (ohne Wirkung):** `.build/notruf selftest`. Beendet keinen Prozess und verschickt keine Mail.

## Ablauf beim Auslösen

1. Vergibt eine UUID und legt `~/Library/Application Support/Notruf/<zeit>-<nummer>.txt` an (Ordner `0700`, Datei `0600`). Läuft bereits ein Notruf (jünger als 60 s), hängt er nur eine Zeile `gehört dazu` an und tut nichts doppelt.
2. Startet das Wecken gleichzeitig mit dem Zustandsschnappschuss, auf zwei Wegen:
   - `$HOME/.local/bin/agent-mail --app notruf all --wake --minutes 1 "<fester Text>"` erreicht arbeitende und weckbare Agenten, die einzeln quittieren.
   - Schlafende Chats, etwa die der Claude-App, weckt keine Mail. Sie bekommen denselben Text ins Postfach. Dann startet der Notruf kurz ein eigenes Claude (`claude -p`, kleinstes Modell), das nur `SendMessage` benutzen darf und jedem schlafenden Claude-Chat eine feste Zeile schickt. Das beginnt dort einen Zug, und der Chat findet die Post (am 29.12.2026 an einem Chat der Claude-App gesehen: eine Sekunde nach der Nachricht, vier Sekunden nach dem Start). Ohne Internet, ohne Anmeldung oder bei erschöpftem Kontingent klappt das nicht; dann bleibt es bei der Post. Schlafende agy-Chats bekommen nur Post.
   - Cloud-Chats schreibt diese Version nicht an. Ihre Verbindung zum Mac hält Pigeon, und sie läuft weiter, wenn Vitals beendet wird.
3. Sichert höchstens 1 Sekunde lang Prozesse (über `libproc`), die vordere App (über `NSWorkspace`) und freien Plattenplatz. Programmargumente und Fenstertitel werden nicht gespeichert. Ein Schreibfehler hält weder das Wecken noch das Beenden auf.
4. Beendet nur eigene Vitals-Prozesse aus `$HOME/Applications/Vitals.app/Contents/MacOS/vitals` mit Elternprozess 1 und ohne erstes Argument oder mit `bar`, dazu deren Kinder innerhalb von `Vitals.app`. Vor jedem `SIGKILL` prüft das Programm PID und Startzeit erneut. Danach ruft es `/bin/launchctl bootout gui/<uid>/dev.ancplua.vitals` mit Zeitgrenze auf.
5. Schreibt am Ende ins Fenster: ob Vitals beendet wurde, wer wach ist und geantwortet hat, wer geweckt ist, wer weiterschläft und nur Post hat, wer nicht erreicht wurde, wie Vitals zurückkommt und wo der Bericht liegt.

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
| 8 | Ergebnis | `SIGKILL gesendet`, `quittiert`, `still`, `geweckt`, `nicht erreicht`, `liegt im Postfach`, `gehört dazu` |

Tabs und Zeilenumbrüche in Werten werden durch Leerzeichen ersetzt, damit jedes Ereignis genau eine Zeile bleibt.

## Nach dem Notruf

Vitals bleibt aus, denn eines, das hängt, hängt vielleicht gleich wieder. Im Fenster der Wache startet es wieder mit **Enter** oder
mit einem **Doppelklick** irgendwo im Fenster, für den Fall, dass die Tastatur nichts mehr annimmt. Von selbst startet es erst bei der
nächsten Anmeldung. Im Terminal tut `notruf vitals` dasselbe.
