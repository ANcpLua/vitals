---
name: sing
description: Ruft alle Chats auf dem Mac, auch die mitten in einer Arbeit, und zeigt, wer wirklich wach ist. "/sing loud" ist Friends, der ganze Notruf und beendet auch Vitals. Nur Alexander tippt das.
argument-hint: "[loud | vitals | NAME ...]"
disable-model-invocation: true
allowed-tools: Bash(sing *)
---

Alexander hat `/sing $ARGUMENTS` getippt. Führ genau das einmal aus, mit einer Zeitgrenze von zwei Minuten:

```sh
sing --typed $ARGUMENTS
```

Zeig Alexander danach in ein, zwei Sätzen, wer wach ist, wer gerufen ist und noch arbeitet oder gerade Compact macht, und wer nicht. Bei `loud` ist Vitals danach aus: Sag dazu, dass `/sing vitals`
es wieder startet, und starte es nicht von selbst. Steht in der Zeile mehr als `loud`, `vitals` oder Namen von Chats, führ nichts aus und frag.
