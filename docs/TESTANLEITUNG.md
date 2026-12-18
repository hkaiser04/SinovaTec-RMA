# Testanleitung

Diese Anleitung prüft die Fernwartung systematisch, vom automatischen Server-Test bis zu den Sicherheitsprüfungen
beim Dauerzugriff. Installiert wird nach `docs/INSTALLATION.md`.

**Vorgehen:** Arbeite die Teile der Reihe nach ab. Wenn ein Test fehlschlägt, notiere die Nummer, die Meldung auf dem
Bildschirm und den Log-Auszug (Abschnitt F) und schick mir das; die Nummern sind dafür gedacht.

## Inhalt

- [Vorbereitung](#vorbereitung)
- [A. Automatische Tests](#a-automatische-tests-ohne-geräte)
- [B. Server und TURN prüfen](#b-server-und-turn-prüfen)
- [C. Funktionstests (normale Sitzung)](#c-funktionstests-normale-sitzung)
- [D. Dauerzugriff](#d-dauerzugriff)
- [E. Sicherheitsprüfungen](#e-sicherheitsprüfungen)
- [F. Logs und Fehlermeldung](#f-logs-und-fehlermeldung)
- [G. Ergebnisprotokoll](#g-ergebnisprotokoll)

---

## Vorbereitung

**Benötigt**
- Server läuft (Installationsanleitung, Abschnitt 2) und ist von den Testgeräten erreichbar.
- Mindestens **zwei Geräte**: Gerät **A** (wird freigegeben, „Host“) und Gerät **B** (Techniker, „Viewer“).
  Ideal: A und B auf verschiedenen Betriebssystemen und eines davon in einem anderen Netz (z. B. Handy im Mobilfunk).
- Eine Testdatei (ca. 5 MB) und eine große Datei (ca. 1 GB, z. B. `fallocate -l 1G gross.bin` bzw. `fsutil file createnew gross.bin 1073741824`).

**Schnelltest mit nur einem Rechner:** Die **fertige App** (`flutter build …`) zweimal starten (zwei Instanzen derselben EXE bzw. desselben Programms). Eine Instanz gibt frei, die andere verbindet. Das Bild zeigt dann sich selbst (Spiegeleffekt);
Verbindung, Dialoge, Chat und Dateien lassen sich so prüfen. **Fernsteuerung** sollte auf getrennten Geräten getestet werden,
sonst steuert man sich selbst.

**Empfohlene Testmatrix** (mindestens je Paarung eine Sitzung, Teil C komplett für die erste Paarung):

| Host (A) → Viewer (B) | Zweck |
|---|---|
| Windows → Linux | Windows-Eingabe (SendInput) |
| Linux (X11) → Windows | Linux-Eingabe (xdotool) |
| Android → Windows/Linux | Bildschirmaufnahme, Gesten, Foreground-Dienst |
| Windows/Linux → Android | Android als Viewer (Touch statt Maus) |

**Konventionen:** „Erwartet“ nennt das Ergebnis, das du sehen musst. Alles andere ist ein Fehler.
Teile mit `[W]`, `[L]`, `[A]` gelten nur für Windows, Linux bzw. Android.

---

## A. Automatische Tests (ohne Geräte)

### A1. Server-Testsuite

```bash
cd fernwartung/server
node --test --test-reporter=spec test.js
```

**Erwartet:** alle Zeilen mit ✔, am Ende `tests 16`, `pass 16`, `fail 0`. Dauer unter 2 Sekunden.
Die Tests decken ab: Registrierung, Verbindungsablauf, Weiterleitungsregeln, Rate-Limits, Nachrichtengröße,
Protokollfehler, Browser-Origin, dauerhafte IDs samt Neustart, Ablösen alter Verbindungen, Auth-Nachrichten.

### A2. Skripte auf Syntaxfehler prüfen

```bash
python3 -m py_compile tools/setup_app.py
bash -n tools/android_managed_setup.sh tools/linux_service/*.sh
```

**Erwartet:** keine Ausgabe (= keine Fehler).

### A3. Linux-Launcher mit simulierten Sitzungen (Trockenlauf)

```bash
FERNWARTUNG_DRYRUN=1 FERNWARTUNG_BIN=/opt/fernwartung/fernwartung tools/linux_service/fernwartung-agent-launcher.sh
```

**Erwartet** (als root, bei angemeldetem Benutzer unter X11): eine Zeile `START user=<name> uid=… DISPLAY=… CMD=… --agent`.
Unter Wayland, am Anmeldebildschirm oder ohne Sitzung: keine Ausgabe.

### A4. Dart-Analyse

```bash
cd app && flutter analyze
```

**Erwartet:** `No issues found!` (bzw. nur Hinweise der Stufe `info`). Jeder `error` ist ein Fehler im Code, bitte melden.

---

## B. Server und TURN prüfen

### B1. Erreichbarkeit

```bash
curl https://remote.example.org/healthz         # ok   (im Test: http://<IP>:8080/healthz)
```

### B2. Registrierung und TURN-Zugang

```bash
node -e "const w=new WebSocket('wss://remote.example.org/ws');w.onopen=()=>w.send(JSON.stringify({t:'register'}));w.onmessage=e=>{console.log(e.data);process.exit(0)}"
```

**Erwartet:** `{"t":"registered","id":"123456789",…,"iceServers":[{"urls":["stun:…"]},{"urls":["turn:…"],"username":"…:123456789","credential":"…"}],…}`.
Für den Betrieb über das Internet muss der zweite Eintrag (TURN) vorhanden sein.

### B3. TURN wirklich testen (Relay-Kandidat)

1. Aus B2 `urls`, `username` und `credential` des TURN-Eintrags kopieren (die Zugangsdaten gelten ca. 1 Stunde).
2. In einer Trickle-ICE-Testseite für WebRTC (z. B. die „Trickle ICE“-Beispielseite des WebRTC-Projekts) den TURN-Server mit diesen Daten eintragen und „Gather candidates“ drücken.
3. **Erwartet:** mindestens ein Kandidat vom Typ **`relay`**. Fehlt er: Ports 3478 und 49160–49200/UDP, `external-ip` und `TURN_SECRET` prüfen.

### B4. Netzwerkpfad-Test (zeigt, ob TURN gebraucht wird)

Verbinde A und B (Test C2) einmal im selben WLAN und einmal mit B im Mobilfunk. Funktionieren beide, ist alles in Ordnung.
Klappt nur der erste Fall, fehlt der TURN-Relay (B3).

---

## C. Funktionstests (normale Sitzung)

Vorher auf beiden Geräten die Server-Adresse eintragen (Installationsanleitung 8.1).

### C1. Start und Registrierung

| # | Schritte | Erwartet |
|---|---|---|
| C1.1 | A: „Dieses Gerät freigeben“ öffnen. | Oben grün „Mit dem Server verbunden“, eine 9-stellige **ID** und eine 6-stellige **PIN** erscheinen. |
| C1.2 | A: Server beenden (oder Netzwerk aus), 10 s warten, wieder starten. | Anzeige wechselt auf „Server nicht erreichbar – neuer Versuch …“ und danach wieder auf grün. Eine **neue ID** (nur ohne Dauerzugriff). |
| C1.3 | A: Kopier-Symbol bei ID/PIN, Aktualisieren-Symbol bei PIN. | Kopieren funktioniert; „Neue PIN“ erzeugt eine andere PIN. |

### C2. Verbindung mit Zustimmung

| # | Schritte | Erwartet |
|---|---|---|
| C2.1 | B: „Mit einem Gerät verbinden“, Modus **Einmal-PIN**, ID und PIN von A eingeben, „Verbinden“. | B zeigt „Warte auf Bestätigung am anderen Gerät …“. |
| C2.2 | A: Dialog „Zugriff zulassen?“ prüfen. | Name von B und dessen ID stehen im Dialog. Nur „Bildschirm ansehen“ ist angehakt (grau, nicht abwählbar), „Chat“ vorgewählt, Steuerung und Dateien **nicht** angehakt. |
| C2.3 | A: Nichts außer „Zulassen“ drücken. | B zeigt nach wenigen Sekunden **den Bildschirm von A**. A zeigt einen **roten Kasten** „Sitzung aktiv: … sieht deinen Bildschirm“ mit „Sitzung beenden“. |
| C2.4 | B: Mit Maus/Tastatur im Bild klicken und tippen. | **Nichts passiert** auf A. B zeigt unten „Nur Ansicht“. |
| C2.5 | Bildqualität: A bewegt Fenster, spielt ein Video ab. | Flüssig genug (ca. 15–30 Bilder/s), Latenz im LAN unter ca. 300 ms, kein dauerhaftes Einfrieren. |
| C2.6 | Seitenverhältnis: A in Querformat/Hochformat (bei Android drehen). | Bild bleibt unverzerrt (schwarze Ränder statt Verzerrung). |

### C3. Ablehnen, falsche PIN, Sperre, Zeitüberschreitung

| # | Schritte | Erwartet |
|---|---|---|
| C3.1 | B verbindet, A drückt **Ablehnen**. | B: „Die Verbindung wurde abgelehnt.“ A: Status „Anfrage von … abgelehnt“. Kein Bild. |
| C3.2 | B verbindet mit **falscher PIN**. | B: „Falsche PIN.“ Auf A erscheint **kein** Dialog. |
| C3.3 | B gibt 5× eine falsche PIN ein. | Nach dem 5. Mal: A zeigt „Zu viele falsche PINs – 60 Sekunden gesperrt“, die PIN auf A ändert sich. B meldet beim nächsten Versuch „Zu viele Fehlversuche. Bitte später erneut versuchen.“ Nach 60 s geht es mit der **neuen** PIN wieder. |
| C3.4 | B verbindet, A lässt den Dialog 60 s stehen. | Dialog schließt sich selbst, B: „Die Verbindung wurde abgelehnt.“ |
| C3.5 | B gibt eine nicht existierende ID ein. | B: „Diese ID wurde nicht gefunden (Gerät offline?).“ |
| C3.6 | B gibt eine ID mit 8 Ziffern ein. | B: „Die ID besteht aus 9 Ziffern.“ |
| C3.7 | Während Sitzung läuft, versucht ein **dritter** Viewer C zu verbinden (richtige PIN). | C: „Das Gerät ist bereits in einer Sitzung.“ Laufende Sitzung bleibt unberührt. |

### C4. Fernsteuerung

Neue Sitzung, im Dialog **„Fernsteuerung“ anhaken** (auf [A] zuerst Abschnitt „Android“ unten beachten).

| # | Schritte | Erwartet |
|---|---|---|
| C4.1 | B: Maus über das Bild bewegen. | Zeiger auf A folgt (leichte Verzögerung ok). |
| C4.2 | B: Linksklick auf ein Desktop-Symbol/Menü. | A reagiert wie bei einem Klick. Genauigkeit: Klick landet auf dem angeklickten Ziel (kein Versatz). |
| C4.3 | B: Rechtsklick, Doppelklick, Ziehen eines Fensters. | Kontextmenü, Öffnen und Verschieben funktionieren. |
| C4.4 | B: Mausrad in einem Browser/Dokument. | A scrollt in die richtige Richtung. |
| C4.5 | B: Text tippen in ein Textfeld auf A: „Hallo Welt 123“, dann Umschalt-Buchstaben, Enter, Backspace, Pfeiltasten, Tab. | Text erscheint korrekt; Sondertasten funktionieren. |
| C4.6 | B: Sonderzeichen: `ä ö ü ß @ € / \ ? ! "`. | Zeichen erscheinen korrekt (nicht zwingend bei allen Tastaturbelegungen; Abweichungen notieren). |
| C4.7 | B: Tastenkombination Strg+C / Strg+V in A. | Funktioniert (Zwischenablage ist lokal auf A, es wird nichts synchronisiert). |
| C4.8 | B: Tastatur-Symbol unten ausschalten, tippen. | Nichts wird gesendet. Wieder einschalten: geht wieder. |
| C4.9 | B hält eine Taste/Maustaste gedrückt und **trennt** die Sitzung. | Auf A bleibt **keine Taste hängen** (Strg/Umschalt/Maustaste wirken nicht weiter). |
| C4.10 | [L] A unter **Wayland**: Sitzung mit Fernsteuerung. | Im Dialog ist „Fernsteuerung“ deaktiviert mit Hinweis auf Wayland/xdotool. |
| C4.11 | [W] Auf A ist ein Fenster mit **Administratorrechten** im Vordergrund. | Klicks/Tasten gehen dort nicht durch (bekannte Grenze, siehe README). Normale Fenster funktionieren. |

**Android als Host [A]:** Fernsteuerung nur nach Aktivierung des Bedienungshilfe-Dienstes (Installationsanleitung 7.2).
- Ohne Dienst: roter Hinweis „Fernsteuerung noch nicht möglich“ mit Knopf zu den Einstellungen.
- Mit Dienst: Linksklick = Tippen, Gedrückt-halten-und-ziehen = Wischen, Rechtsklick = Zurück, `Esc` = Zurück, `Pos1` = Startbildschirm,
  `F3` = Übersicht, Mausrad = Scrollen, Text landet im fokussierten Eingabefeld (Cursor muss im Feld stehen).

**Android als Viewer [A]:** Tippen auf das Bild = Linksklick, Ziehen = Mausbewegung mit gedrückter Taste. Prüfen, ob Treffer genau sitzen.

### C5. Chat

| # | Schritte | Erwartet |
|---|---|---|
| C5.1 | Sitzung mit Chat, B sendet „Test 1“. | Erscheint auf A im Chat (Knopf „Chat“ im roten Kasten) als empfangene Nachricht. |
| C5.2 | A antwortet. | Erscheint bei B rechts bzw. links entsprechend (eigene Nachrichten rechts). |
| C5.3 | Sitzung **ohne** Chat-Haken. | Chat-Knopf fehlt auf beiden Seiten. |
| C5.4 | Nachricht mit 3000 Zeichen senden. | Eingabe ist auf 2000 begrenzt. |

### C6. Dateiübertragung

Sitzung mit **Dateien** angehakt.

| # | Schritte | Erwartet |
|---|---|---|
| C6.1 | B: Ordner-Symbol → „Datei senden …“ → 5-MB-Datei wählen. | B: „Warte auf Bestätigung …“. A: Dialog „Datei empfangen?“ mit Name und Größe. |
| C6.2 | A: **Annehmen**. | Fortschrittsbalken auf beiden Seiten; am Ende „Gespeichert: …“ bzw. „Gesendet“. Datei liegt im Ordner **`Downloads/Fernwartung`** von A. [A]: Android hat für Apps keinen freien Downloads-Ordner, dort liegt sie im Dokumentenordner der App (`Android/data/<Paket>/…`, per Dateimanager oder `adb pull` erreichbar). |
| C6.3 | Prüfsumme vergleichen (`sha256sum` / `Get-FileHash`). | Identisch mit dem Original. |
| C6.4 | A sendet eine Datei an B (Ordner-Symbol im roten Kasten). | B bekommt denselben Dialog; Ergebnis in B’s Ordner `Downloads/Fernwartung`. |
| C6.5 | Dieselbe Datei nochmal senden. | Zweite Datei heißt `name (1).ext`, nichts wird überschrieben. |
| C6.6 | A lehnt eine Datei ab. | B: „Abgelehnt“, auf A entsteht keine Datei. |
| C6.7 | Eine **1-GB-Datei** senden. | Läuft ohne Absturz durch; Speicherverbrauch der App bleibt moderat (keine GB-Spitze). Dauer notieren. |
| C6.8 | Während der Übertragung die Sitzung beenden. | Übertragung bricht ab, auf dem Empfänger bleibt **keine Teildatei** zurück. |
| C6.9 | Sitzung **ohne** Dateien-Haken. | Dateien-Knopf fehlt; Datei-Angebote werden nicht angenommen. |
| C6.10 | Datei mit Umlauten/Leerzeichen im Namen (`Bericht Ärger.pdf`). | Name bleibt lesbar erhalten. |

### C7. Beenden und Verbindungsverlust

| # | Schritte | Erwartet |
|---|---|---|
| C7.1 | A: „Sitzung beenden“. | B: „Die Sitzung wurde vom anderen Gerät beendet.“ A: Status „Du hast die Sitzung beendet“, **neue PIN**. |
| C7.2 | B: „Trennen“. | A: „Gegenstelle hat die Sitzung beendet“, neue PIN, Android-Benachrichtigung verschwindet. |
| C7.3 | [A] Bei laufender Sitzung in der Benachrichtigung **Beenden** tippen. | Sitzung endet, Benachrichtigung verschwindet, B wird informiert. |
| C7.4 | WLAN von B für ca. 5 s aus und wieder an. | Bild friert kurz ein und läuft weiter (Wiederverbindung der Datenströme). |
| C7.5 | WLAN von B für > 30 s aus. | Beide Seiten beenden die Sitzung mit „Verbindung getrennt“. |
| C7.6 | App auf A während Sitzung schließen. | B bekommt „…beendet“; A: Bildschirmfreigabe ist wirklich aus (Android: Aufnahme-Symbol in der Statusleiste weg). |
| C7.7 | Signaling-Server während laufender Sitzung neu starten. | Die **laufende Sitzung bleibt bestehen** (läuft peer-to-peer). Neue Verbindungen sind erst nach erneuter Registrierung (wenige Sekunden) möglich. |

### C8. Wiederholung und Aufräumen

| # | Schritte | Erwartet |
|---|---|---|
| C8.1 | 10 Sitzungen hintereinander (verbinden, 10 s, beenden). | Jede klappt; kein wachsender Speicher-/CPU-Verbrauch im Leerlauf (Task-Manager/`top`). |
| C8.2 | Nach dem Beenden: Prozessauslastung und Netzwerkaktivität von A. | Keine Bildschirmaufnahme läuft mehr, CPU im Leerlauf. |

---

## D. Dauerzugriff

Voraussetzung: C-Tests der Paarung bestanden. Gerät A ist das Gerät mit Dauerzugriff (Windows oder Linux; Android siehe D12).

### D1. Einrichten und Warnung

| # | Schritte | Erwartet |
|---|---|---|
| D1.1 | A: Schloss-Symbol → Passwort `kurz123` speichern. | Fehler: „Das Passwort braucht mindestens 12 Zeichen.“ |
| D1.2 | A: Passwort mit 12+ Zeichen speichern. | „Passwort gespeichert.“ (Dauer: ca. 1–3 s). |
| D1.3 | A: Schalter „Dauerzugriff aktiv“ **ohne** Passwort/Schlüssel (vorher „Passwort entfernen“). | Hinweis, dass zuerst eine Anmeldemethode eingerichtet werden muss; Schalter bleibt aus. |
| D1.4 | A: Mit Passwort Schalter einschalten. | Warndialog „Dauerzugriff einschalten?“. Erst nach „Einschalten“ aktiv. |
| D1.5 | A: Zurück zu „Gerät freigeben“. | Karte „Dauerzugriff ist aktiv“, Label **„Deine feste ID“**. |
| D1.6 | A: App komplett beenden und neu starten, „Gerät freigeben“ öffnen. | **Dieselbe ID** wie zuvor. Auch nach Neustart des Servers (C7.7) bleibt sie gleich. |

### D2. Anmeldung mit Passwort (ohne Dialog)

| # | Schritte | Erwartet |
|---|---|---|
| D2.1 | B: Modus **Passwort**, ID von A, Passwort, „Verbinden“. | B: „Anmeldung läuft …“ (1–3 s). **Auf A erscheint kein Zustimmungsdialog.** B sieht den Bildschirm. |
| D2.2 | A während der Sitzung. | **Roter Kasten „Dauerzugriff-Sitzung: … sieht deinen Bildschirm“** mit Chip „Ohne Bestätigung angemeldet“ und „Sitzung beenden“. Im Agent-Betrieb kommt das Fenster **in den Vordergrund und bleibt oben**. |
| D2.3 | Rechte prüfen: Steuern, Chat, Dateien entsprechend der Einstellung. | Genau die in den Dauerzugriff-Einstellungen aktivierten Rechte stehen zur Verfügung, keine weiteren. |
| D2.4 | A: „Sitzung beenden“. | Sitzung endet sofort, B zeigt „…beendet“, Agent-Fenster wird wieder minimiert. |

### D3. Falsche Anmeldung und Sperre

| # | Schritte | Erwartet |
|---|---|---|
| D3.1 | B: Falsches Passwort. | B: „Anmeldung abgelehnt (Passwort oder Schlüssel nicht akzeptiert).“ Auf A **nichts** sichtbar außer Protokolleintrag. |
| D3.2 | B: 5 Fehlversuche. | A: Status „Dauerzugriff nach Fehlversuchen für 5 Minuten gesperrt“. Weitere Versuche (auch mit **richtigem** Passwort): B: „Der Dauerzugriff ist nach Fehlversuchen vorübergehend gesperrt.“ |
| D3.3 | Nach Ablauf (5 min) mit richtigem Passwort. | Anmeldung klappt wieder. Eine zweite Sperrserie dauert länger (10 min). |
| D3.4 | A: Schloss-Symbol → Zugriffsprotokoll. | Einträge `dauerzugriff-fehlgeschlagen`, `dauerzugriff-sperre`, `dauerzugriff-ok`, `sitzung-ende` mit Zeit und Name. |

### D4. Kopplung per Schlüssel

| # | Schritte | Erwartet |
|---|---|---|
| D4.1 | B: Zahnrad → Einstellungen → **Techniker-Fingerabdruck** notieren (z. B. `a1b2 c3d4 e5f6 7890 abcd`). | Fingerabdruck wird angezeigt. |
| D4.2 | B verbindet normal (Einmal-PIN). A: im Dialog erscheint **„Für Dauerzugriff koppeln“** mit Fingerabdruck. | Der Fingerabdruck **stimmt mit D4.1 überein** (so erkennt der Besitzer, dass es wirklich dieser Techniker ist). |
| D4.3 | A: Haken setzen, Zulassen, Sitzung beenden. | Im Dauerzugriff-Bildschirm erscheint unter „Gekoppelte Techniker“ der Eintrag mit Name, Fingerabdruck und Datum. |
| D4.4 | B: Modus **Schlüssel**, ID von A, „Verbinden“ (Dauerzugriff muss an sein). | Anmeldung ohne Passwort und ohne Dialog; roter Kasten auf A zeigt den gekoppelten Namen. |
| D4.5 | Ein **anderer** Techniker-Rechner (anderer Schlüssel) versucht Schlüssel-Anmeldung. | „Anmeldung abgelehnt …“. |
| D4.6 | A: Kopplung per Papierkorb-Symbol entfernen. | B: Schlüssel-Anmeldung scheitert wieder. |

### D5. Rechte und Optionen

| # | Schritte | Erwartet |
|---|---|---|
| D5.1 | A: „Fernsteuerung“ in den Dauerzugriff-Rechten abwählen. | Neue Sitzung von B: „Nur Ansicht“, Eingaben wirken nicht. |
| D5.2 | A: „Dateien“ an, „Dateien ohne Rückfrage annehmen“ **aus**. B sendet Datei, niemand klickt. | Nach ca. 90 s bei B: „Abgelehnt“. |
| D5.3 | A: „Dateien ohne Rückfrage annehmen“ **an**. B sendet Datei. | Datei landet ohne Dialog in `Downloads/Fernwartung`; im roten Kasten sichtbar. |
| D5.4 | A: „Chat“ abwählen. | Kein Chat in der Sitzung. |

### D6. Ausschalten und Widerrufen

| # | Schritte | Erwartet |
|---|---|---|
| D6.1 | A: Schalter „Dauerzugriff aktiv“ aus. | B (Passwort/Schlüssel): „Auf diesem Gerät ist kein Dauerzugriff eingerichtet.“ Normale PIN-Sitzung geht weiter wie vorher. |
| D6.2 | A: wieder an, dann „**Alles widerrufen und löschen**“ bestätigen. | Dauerzugriff aus, Passwort und Kopplungen weg. Nach Neustart der Freigabe hat A eine **neue, zufällige ID**. Altes Passwort/alter Schlüssel funktionieren nicht mehr. |
| D6.3 | Änderung bei laufender Sitzung. | Hinweis, dass sie erst nach Neustart der Freigabe gilt; laufende Sitzung bleibt unberührt. |

### D7. Dienst unter Windows [W]

| # | Schritte | Erwartet |
|---|---|---|
| D7.1 | Dienst installiert (Installationsanleitung 5.2), Benutzer ist angemeldet, **Dauerzugriff eingerichtet**. App ist nicht geöffnet. | Prozess `fernwartung.exe` läuft (Task-Manager, Benutzer = der angemeldete Benutzer), Fenster **minimiert in der Taskleiste**. |
| D7.2 | B: Passwort-Anmeldung mit ID von A. | Funktioniert ohne dass jemand an A etwas tut; A-Fenster springt in den Vordergrund (roter Kasten). |
| D7.3 | A neu starten, anmelden. | Nach der Anmeldung läuft der Agent wieder (ggf. bis ca. 1 Minute) und ist unter **derselben ID** erreichbar. |
| D7.4 | Benutzer abmelden. | Agent läuft nicht mehr; B: „Diese ID wurde nicht gefunden“. Das ist erwartet (Anmeldebildschirm nicht abgedeckt). |
| D7.5 | Anderer Benutzer ohne Dauerzugriff meldet sich an. | Agent startet kurz und beendet sich sofort; keine Freigabe. |
| D7.6 | Dienst stoppen: `Stop-Service FernwartungAgent`. | Agent-Prozess endet; keine Erreichbarkeit mehr. |
| D7.7 | Während einer Sitzung: Benutzer sperrt den Bildschirm (Win+L). | Dokumentiert beobachten: Bild ist ggf. schwarz/gesperrt, Steuerung greift nicht auf Sperrbildschirm (bekannte Grenze). |

### D8. Dienst unter Linux [L]

| # | Schritte | Erwartet |
|---|---|---|
| D8.1 | Dienst installiert (6.2), Benutzer in **X11-Sitzung** angemeldet, Dauerzugriff eingerichtet. | `systemctl status fernwartung-agent` = active; Log: „Agent gestartet (PID …) für Benutzer …“; `pgrep -af "fernwartung --agent"` zeigt einen Prozess unter dem **Benutzer** (nicht root): `ps -o user= -p <PID>`. |
| D8.2 | B: Passwort-/Schlüssel-Anmeldung. | Funktioniert; Fenster kommt nach vorn; Fernsteuerung per xdotool funktioniert. |
| D8.3 | Abmelden. | Agent wird beendet. |
| D8.4 | Wayland-Sitzung anmelden. | Kein Agent wird gestartet (Log: nichts). |
| D8.5 | `sudo systemctl stop fernwartung-agent`. | Agent endet. |
| D8.6 | Nach Neustart des Rechners und Anmeldung. | Agent läuft wieder. |

### D9. Parallelbetrieb

| # | Schritte | Erwartet |
|---|---|---|
| D9.1 | Dauerzugriff-Sitzung läuft, zweiter Techniker versucht PIN-Verbindung. | „Das Gerät ist bereits in einer Sitzung.“ |
| D9.2 | PIN-Sitzung läuft, zweiter Techniker versucht Passwort-Anmeldung. | Ebenfalls „bereits in einer Sitzung“. |

### D10. Sichtbarkeit (nicht verhandelbar)

Wiederhole diese Prüfung bei **jedem** Betriebssystem. Fällt ein Punkt durch, ist das ein **Sicherheitsfehler** und hat Vorrang.

| # | Erwartet bei jeder Dauerzugriff-Sitzung |
|---|---|
| D10.1 | Auf dem Gerät erscheint sichtbar der **rote Kasten** mit dem Namen des Technikers (Windows/Linux: Fenster nach vorn, always-on-top). |
| D10.2 | „Sitzung beenden“ beendet die Sitzung **sofort** (Bild bei B weg). |
| D10.3 | Es gibt **keine Einstellung**, die den Hinweis ausblendet. |
| D10.4 | Jede Sitzung steht im Zugriffsprotokoll. |
| D10.5 | Der Dauerzugriff lässt sich per Netzwerk/Viewer **nicht einschalten oder verändern** (es gibt dafür keine Nachricht). |

### D11. Passwort-Verhalten

| # | Schritte | Erwartet |
|---|---|---|
| D11.1 | Netzwerkmitschnitt (z. B. Wireshark am Server, oder Browser-Entwicklertools bei einem Testclient) einer Passwort-Anmeldung. | Das **Passwort kommt nirgends im Klartext** vor, nur Nonce und Beweiswert (Base64). |
| D11.2 | Neues Passwort setzen, mit dem alten anmelden. | Scheitert. |

### D12. Android [A]

| # | Schritte | Erwartet |
|---|---|---|
| D12.1 | Dauerzugriff am Android-Gerät einrichten; Hinweis im Dauerzugriff-Bildschirm. | Der Bildschirm zeigt die **Android-Grenze** (Bestätigung bei jeder Sitzung nötig). |
| D12.2 | App im Vordergrund, B meldet sich per Passwort an. | Anmeldung klappt, dann fragt Android am Gerät nach der Bildschirmaufnahme. **Bestätigen**: Sitzung läuft. **Nicht bestätigen/abbrechen**: B erhält „Die Freigabe konnte auf dem Gerät nicht gestartet werden.“ |
| D12.3 | App im Hintergrund oder Bildschirm aus, B meldet sich an. | Nicht zuverlässig möglich (Android beendet Hintergrund-Apps). Verhalten notieren; ist keine Funktion des Prototyps. |
| D12.4 | Verwaltetes Gerät (Installationsanleitung 7.4): App starten, Fernsteuerung anfordern. | Bedienungshilfe-Dienst ist **ohne manuelles Einschalten** aktiv. Die Aufnahme-Abfrage erscheint trotzdem (erwartet). |

---

## E. Sicherheitsprüfungen

| # | Prüfung | Erwartet |
|---|---|---|
| E1 | **Ohne Zustimmung kein Bild:** B verbindet mit richtiger PIN, A lässt den Dialog offen. | B sieht nichts, bis A „Zulassen“ drückt. |
| E2 | **Rechte werden auf A durchgesetzt:** Sitzung ohne Steuerung. Manipulierter Client sendet trotzdem Eingaben (z. B. B ändert den Code oder per Testskript über den Datenkanal). | Eingaben ohne Berechtigung werden ignoriert (bei normalem Test: C2.4). |
| E3 | **Server speichert keine Geheimnisse:** auf dem Server `cat /var/lib/docker/volumes/<projekt>_signaling-data/_data/devices.json` (bzw. `server/data/devices.json`). | Pro Gerät nur ID, Hash (`h`) und Zeitstempel; kein Klartext-Geheimnis. |
| E4 | **Origin-Sperre:** `curl -i -H "Connection: Upgrade" -H "Upgrade: websocket" -H "Sec-WebSocket-Version: 13" -H "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==" -H "Origin: https://evil.example" https://remote.example.org/ws` | `403 Forbidden`. |
| E5 | **Anfragen-Limit:** B sendet > 10 Verbindungsanfragen in einer Minute an dieselbe ID. | Danach „Zu viele Anfragen. Bitte kurz warten.“ |
| E6 | **Dateinamen:** A sendet eine Datei mit Namen `..\..\evil.txt` oder `../../evil.txt` (Datei vorher so benennen bzw. per Testskript anbieten). | Landet nur als `evil.txt` im Ordner „Fernwartung“, nie außerhalb. |
| E7 | **Geheimnisse auf der Platte:** [L] `ls -l ~/.local/share/*/secrets.json` | Falls vorhanden: Rechte `-rw-------`. [W] Keine Klartext-Passwörter im App-Datenordner (`findstr /s /i "<dein Passwort>" %APPDATA%\*`). |
| E8 | **Programmdateien vor Manipulation geschützt:** [W] Im Ordner `C:\Program Files\Fernwartung` als normaler Benutzer eine Datei ändern. [L] `/opt/fernwartung` als normaler Benutzer beschreiben. | Zugriff verweigert. |
| E9 | **Agent läuft nicht mit Systemrechten:** [W] Task-Manager → Details → Benutzername von `fernwartung.exe`. [L] `ps -o user= -p <PID>`. | Der angemeldete Benutzer, **nicht** SYSTEM/root. |
| E10 | **Widerruf wirkt:** Nach D6.2 alte Zugangsdaten verwenden. | Keine Anmeldung möglich. |
| E11 | **Zertifikat:** `wss://` mit abgelaufener/falscher Uhrzeit auf dem Gerät. | Verbindung scheitert (TLS-Prüfung ist aktiv und nicht abgeschaltet). |

---

## F. Logs und Fehlermeldung

Sammle bei einem Fehler **diese Angaben**:

1. Testnummer (z. B. `D3.2`), Gerät/Betriebssystem/Version von A und B.
2. Was du gesehen hast (genauer Text der Meldung, Screenshot).
3. Log-Auszug der betroffenen Seite:

| Quelle | Befehl |
|---|---|
| App (Desktop) | Mit `flutter run -v -d windows` bzw. `-d linux` starten, Ausgabe kopieren |
| Android | `adb logcat -d | grep -i -E "flutter|fernwartung|webrtc"` |
| Server (Docker) | `docker compose logs --since 10m signaling coturn` |
| Server (direkt) | Terminalausgabe von `node server.js` |
| Linux-Dienst | `journalctl -u fernwartung-agent --since "10 min ago"` |
| Windows-Dienst | `sc query FernwartungAgent`, Ereignisanzeige → System |
| Zugriffsprotokoll | App → Dauerzugriff → Zugriffsprotokoll |

Gib **keine** Passwörter, PINs oder TURN-Geheimnisse weiter; schwärze sie in Logs.

---

## G. Ergebnisprotokoll

Kopiere diese Tabelle und trage deine Ergebnisse ein (✔ bestanden, ✖ Fehler, – nicht getestet).

| Test | Windows→Linux | Linux→Windows | Android→PC | PC→Android | Bemerkung |
|---|---|---|---|---|---|
| A1 Server-Tests | | | | | |
| B2 Registrierung/TURN | | | | | |
| B3 Relay-Kandidat | | | | | |
| C2 Verbindung/Zustimmung | | | | | |
| C3 PIN/Sperre/Ablehnen | | | | | |
| C4 Fernsteuerung | | | | | |
| C5 Chat | | | | | |
| C6 Dateien | | | | | |
| C7 Beenden/Verbindungsverlust | | | | | |
| D2 Passwort-Anmeldung | | | | | |
| D3 Sperre | | | | | |
| D4 Kopplung/Schlüssel | | | | | |
| D7/D8 Dienst | | | | | |
| D10 Sichtbarkeit | | | | | |
| E Sicherheitsprüfungen | | | | | |

**Freigabe für den Einsatz:** Der Dauerzugriff sollte erst eingesetzt werden, wenn **alle D10- und E-Prüfungen** bestanden sind
und Teil C auf den Zielplattformen fehlerfrei läuft.
