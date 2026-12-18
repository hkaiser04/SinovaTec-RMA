# Fernwartung (Prototyp)

Fernwartungssoftware für **Windows, Linux und Android**. Eine Person gibt ihr Gerät frei und bestätigt
jede Verbindung selbst, eine zweite Person (Techniker) sieht den Bildschirm, steuert ihn, tauscht Dateien
aus und chattet. Basis: eigener Prototyp, **Flutter/Dart** für die App, **Node.js** für den Server,
**WebRTC** für die Verbindung (direkt per P2P, bei Bedarf über einen TURN-Relay).

> **Ehrlicher Stand:** Der Server ist getestet (16 automatische Tests laufen durch). Auch der Start-Skript-Teil für Linux wurde mit simulierten Sitzungen geprüft. Die Flutter-App und
> die Android-Teile konnten in meiner Umgebung **nicht kompiliert oder auf Geräten ausprobiert werden**
> (kein Flutter/Android-SDK verfügbar). Der Code wurde sorgfältig gegen die flutter_webrtc-API geprüft,
> aber rechne beim ersten Build mit kleineren Korrekturen. Das gilt besonders für den Windows-Dienst
> (C++, nicht kompiliert), die Android-Teile und die Linux-Sitzungserkennung auf echten Desktops.
> Siehe „Bekannte Grenzen“. **Den Dauerzugriff solltest du vor dem Einsatz auf Testgeräten prüfen**, weil
> er sicherheitsrelevant ist.

## Aufbau

```
fernwartung/
├─ server/     Signaling-Server (Node 22, keine Abhängigkeiten) + Tests
├─ deploy/     docker-compose (Server + coturn), Caddyfile (TLS), .env.example
├─ app/        Flutter-App (Host- und Viewer-Modus in einer App, plus Agent-Modus --agent)
│  ├─ lib/                 Dart-Code
│  └─ platform_files/      Android-Kotlin-Teile (werden per Skript eingespielt)
└─ tools/
   ├─ setup_app.py             erzeugt Plattform-Ordner, spielt Android-Teile + Manifest ein
   ├─ windows_service/         Windows-Dienst (C++), build.bat, install_service.ps1
   ├─ linux_service/           systemd-Dienst, Launcher, install_service.sh
   └─ android_managed_setup.sh Device-Owner-Einrichtung per adb
```

## So funktioniert es

1. Beide Geräte verbinden sich mit dem Server (WebSocket, `wss://`) und erhalten eine **9-stellige ID**.
2. Das freigegebene Gerät zeigt zusätzlich eine **6-stellige Einmal-PIN**.
3. Der Techniker gibt ID + PIN ein. Der Server leitet die Anfrage weiter.
4. Am freigegebenen Gerät erscheint ein **Einwilligungsdialog** mit dem Namen des Technikers. Der Nutzer
   wählt, was erlaubt ist: Ansehen (immer), Fernsteuerung, Dateien, Chat. Ohne „Zulassen“ fließt nichts.
5. Danach handeln die Geräte per WebRTC eine Verbindung aus: Bildschirm als Video, drei Datenkanäle
   (`control`, `files`, `chat`). Der Server sieht davon nichts mehr, alles ist DTLS-verschlüsselt.
   Klappt P2P nicht (strenge NATs/Firewalls), nutzt ICE automatisch den TURN-Relay (coturn).

### Sicherheitskonzept

- Zustimmung bei **jeder** Sitzung, PIN danach sofort erneuert, 5 falsche PINs = 60 s Sperre.
- Nur eine Sitzung gleichzeitig; Dialog läuft nach 60 s als „abgelehnt“ ab.
- Dauerhaft sichtbarer roter Hinweis „Sitzung aktiv“ mit Knopf **Sitzung beenden**. Auf Android zusätzlich
  eine nicht wegwischbare Benachrichtigung mit „Beenden“.
- Berechtigungen werden **auf dem freigegebenen Gerät** durchgesetzt, nicht nur in der Oberfläche des Technikers.
- Dateien: jede eingehende Datei muss einzeln bestätigt werden; Dateinamen werden bereinigt (kein Pfad-
  Ausbruch), Ziel ist der Ordner „Fernwartung“ im Download-Verzeichnis, Größenlimit 4 GiB.
- Server: Rate-Limits, Nachrichtengröße begrenzt, Weiterleitung nur zwischen Geräten mit laufender Anfrage,
  Absenderangabe wird serverseitig gesetzt (nicht fälschbar), Browser-Origin gesperrt.
- TURN-Zugangsdaten sind zeitlich begrenzt (HMAC, Standard 1 h) und werden vom Server bei Bedarf erneuert.
- **Dauerzugriff** (ohne Zustimmung pro Sitzung) gibt es nur, wenn der Besitzer ihn am Gerät selbst einrichtet,
  siehe Abschnitt 4. Er lässt sich nicht aus der Ferne einschalten, und jede Sitzung bleibt sichtbar.

> **Ausführliche Anleitungen:** [`docs/INSTALLATION.md`](docs/INSTALLATION.md) (Schritt für Schritt von der
> Entwicklungsumgebung bis zum Dienst), [`docs/TESTANLEITUNG.md`](docs/TESTANLEITUNG.md) (automatische Tests,
> Funktions-, Dauerzugriff- und Sicherheitstests mit Ergebnisprotokoll). Die Kurzfassung steht unten.

## 1. Server aufbauen

Voraussetzung: ein Server mit öffentlicher IP/Domain, Docker.

```bash
cd deploy
cp .env.example .env          # TURN_SECRET (openssl rand -hex 32), TURN_REALM, TURN_URLS eintragen
# turnserver.conf: bei NAT "external-ip=<öffentliche IP>" aktivieren
docker compose up -d --build
```

- Reverse-Proxy für TLS: `Caddyfile` (Domain anpassen), leitet `wss://domain/ws` an `127.0.0.1:8080`.
- Firewall: TCP 80/443, UDP+TCP 3478, UDP 49160–49200 (TURN-Relay).
- Ohne TURN funktioniert die Verbindung nur, wenn beide Seiten direkt erreichbar sind.
- Lokal testen: `cd server && node server.js` (Port 8080), Tests: `node --test test.js`.

Konfiguration per Umgebungsvariable: `PORT`, `STUN_URLS`, `TURN_URLS`, `TURN_SECRET`, `TURN_TTL`,
`TRUST_PROXY=1` (hinter Proxy), `MAX_CONNS_PER_IP`, `ALLOWED_ORIGINS`,
`DEVICE_DB` (Datei für dauerhafte Geräte-IDs, im Docker-Setup das Volume `/data`), `NEW_IDS_PER_HOUR`.

## 2. App bauen

Voraussetzung: Flutter ≥ 3.22 (`flutter doctor` ohne Fehler für die Zielplattform).

```bash
python3 tools/setup_app.py --org com.deinefirma   # flutter create + Android-Teile + Manifest
cd app && flutter pub get
```

Danach von Hand: in `app/android/app/build.gradle(.kts)` **`minSdk = 24`** setzen.

| Plattform | Befehl | Zusätzlich nötig |
|---|---|---|
| Windows (64-Bit) | `flutter build windows` | Visual Studio 2022 mit „Desktopentwicklung mit C++“ |
| Linux | `flutter build linux` | `sudo apt install clang cmake ninja-build libgtk-3-dev libsecret-1-dev libjsoncpp-dev`; zum Freigeben/Steuern **X11** und `xdotool` |
| Android | `flutter build apk` | Android SDK; zum Steuern Bedienungshilfe aktivieren (siehe unten) |

Beim ersten Start unter **Einstellungen** die Server-Adresse (`wss://deine-domain/ws`) und deinen Namen eintragen.

## 3. Bedienung

**Hilfe bekommen („Dieses Gerät freigeben“):** ID und PIN dem Techniker mitteilen (z. B. am Telefon).
Anfrage prüfen, Berechtigungen wählen, „Zulassen“. Beenden jederzeit mit „Sitzung beenden“.

**Helfen („Mit einem Gerät verbinden“):** ID + PIN eingeben, auf Zustimmung warten. Mit der Maus/Tastatur
steuern (Tastatursymbol schaltet das Senden von Tasten ab), Ordner-Symbol = Dateien, Sprechblase = Chat.

**Android als freigegebenes Gerät:** Beim Zulassen fragt Android nach der Bildschirmaufnahme. Für
Fernsteuerung muss der Nutzer einmalig unter *Einstellungen → Bedienungshilfen → Fernwartung* den Dienst
aktivieren (Android erlaubt das nicht per App). Die App zeigt dafür einen Knopf an.

## 4. Dauerzugriff (unbeaufsichtigt)

**Einrichten (am Gerät selbst):** In „Gerät freigeben“ oben rechts das Schloss-Symbol öffnen. Dort:
Passwort festlegen (mind. 12 Zeichen) und/oder Techniker koppeln, Rechte wählen (Ansehen, Steuern, Dateien, Chat;
Dateien optional ohne Rückfrage), Dauerzugriff einschalten. Das Gerät bekommt dann eine **feste ID**.

**Anmeldung des Technikers:** In „Mit einem Gerät verbinden“ unter *Passwort* oder *Schlüssel* wählen.
- *Passwort:* Challenge-Antwort (PBKDF2-HMAC-SHA256, 210 000 Runden, das Passwort selbst wird nie gesendet).
- *Schlüssel:* Ed25519. Kopplung einmalig bei einer normalen Sitzung (PIN + Zustimmung): Im Dialog
  „Für Dauerzugriff koppeln“ ankreuzen, nachdem dir der Techniker den **Fingerabdruck** seines Schlüssels
  genannt hat (steht bei ihm unter Einstellungen). Danach meldet er sich per Signatur an.

**Schutzmaßnahmen (nicht abschaltbar):**
- Einschalten, Ausschalten, Passwort und Kopplungen ändert nur der Besitzer in der App am Gerät.
- Bei jeder Sitzung kommt das Agent-Fenster in den Vordergrund (Windows/Linux) mit rotem Banner
  „Dauerzugriff-Sitzung“ und **Sitzung beenden**. Der Agent versteckt sich nie.
- 5 Fehlversuche sperren den Dauerzugriff (5, 10, 20 … bis 60 Minuten).
- Zugriffsprotokoll auf dem Gerät (Anmeldungen, Fehlversuche, Sperren, Sitzungsende), einsehbar in der App.
- „Alles widerrufen“ löscht Passwort, Kopplungen und die feste ID.

**Dienste, die den Agenten starten** (jeweils als Administrator/root):
- **Windows:** `tools/windows_service/build.bat` (Visual Studio), dann `install_service.ps1 -BundleDir <Release-Ordner>`.
  Der Dienst startet `fernwartung.exe --agent` in der Sitzung des angemeldeten Benutzers.
- **Linux:** `sudo tools/linux_service/install_service.sh <bundle-Ordner>`. Der systemd-Dienst startet den Agenten in
  der aktiven lokalen X11-Sitzung.
- **Android:** siehe unten. Android lässt Dauerzugriff auf den Bildschirm nicht zu.

**Android (Device-Owner-Modus):** `tools/android_managed_setup.sh <paketname>` macht das Gerät zum verwalteten Gerät
(nur frisch zurückgesetzt und ohne Konten möglich) und aktiviert den Fernsteuerungs-Dienst ohne Handgriffe.
**Die Bildschirmaufnahme muss Android aber bei jeder Sitzung am Gerät bestätigen lassen.** Das gilt laut Android-
Dokumentation für jede Sitzung, und ein Ausweg für Device Owner ist dort nicht beschrieben. Echter Dauerzugriff auf
Android-Bildschirme ist mit Standard-APIs daher nicht möglich. Für unbeaufsichtigte Android-Geräte bleiben
herstellerspezifische MDM-Lösungen (z. B. Samsung Knox).

**Passwort-Sicherheit, ehrlich:** Das Passwort wird nie übertragen, aber der Signaling-Server leitet Challenge und
Antwort weiter. Ein manipulierter Server könnte beides mitschneiden und offline raten. Darum: langes, nur hierfür
genutztes Passwort, oder besser die Schlüssel-Anmeldung. Auf dem Gerät liegt statt des Passworts dessen Ableitung;
wer sie dort auslesen kann, könnte sich damit anmelden (er hat dann aber schon Zugriff auf das Gerät).

## Bekannte Grenzen

- **Nicht kompiliert/getestet:** App und Android-Code (siehe oben). Server: getestet.
- **Windows:** Steuerung greift nicht in Fenster mit Administratorrechten (UAC), auf den Sperr- und
  Anmeldebildschirm ein. Der Dienst startet den Agenten bewusst nur mit den Rechten des angemeldeten Benutzers;
  Zugriff auf diese geschützten Bereiche bräuchte einen Agenten mit SYSTEM-Rechten und Desktop-Wechsel, was
  ohne Testgeräte ein Sicherheitsrisiko wäre. Ohne angemeldeten Benutzer ist das Gerät nicht erreichbar. Nur Hauptbildschirm.
- **Linux:** Der Dienst findet nur aktive lokale X11-Sitzungen (kein Anmeldebildschirm). Fernsteuerung nur unter X11 mit `xdotool`. Unter **Wayland** ist keine Steuerung möglich und die
  Bildschirmaufnahme benötigt PipeWire/Portal, was flutter_webrtc dort nur eingeschränkt unterstützt.
- **Android:** Steuerung über Gesten (Tippen, Wischen, Zurück/Home) und Text an das fokussierte Feld; kein
  „echter“ Cursor. Einige Apps (Banking, Passwortfelder) sperren Aufnahme oder Eingabe absichtlich.
  Ab Android 14 ist die Aufnahme des ganzen Bildschirms vorgegeben (so im Code gesetzt).
  Aufnahme läuft nur, solange der Vordergrunddienst läuft.
- Fehlversuch-Sperre und Zugriffsprotokoll gelten pro Gerät; die Sperre geht bei einem Neustart der App verloren.
- Fällt die Geräte-Datenbank des Servers weg, bekommen Geräte mit Dauerzugriff eine neue ID und müssen sie neu mitteilen.
- Kein Ton, keine Zwischenablage-Synchronisation, keine Mehrbildschirm-Auswahl, kein macOS/iOS.
- Der Techniker-Name ist selbst eingetragen und nicht verifiziert. Der Nutzer sollte nur Personen zulassen,
  die ihn selbst kontaktiert haben (Hinweis steht im Dialog).
- Veröffentlichung im Play Store: Der Zugriff auf Bedienungshilfen und MediaProjection unterliegt
  Google-Richtlinien (Offenlegung, Begründung). Für interne Nutzung per APK-Installation unproblematisch.

## Weiterentwicklung (sinnvolle nächste Schritte)

1. Ersten Build auf allen drei Plattformen durchführen und Compilerfehler beheben, Dauerzugriff auf Testgeräten prüfen.
2. Wayland-Unterstützung (xdg-desktop-portal RemoteDesktop); Windows-Agent für UAC/Anmeldebildschirm (nur mit Testgeräten).
3. Echte PAKE-Anmeldung (z. B. OPAQUE) statt Challenge-Antwort, signierte Installer, serverseitiges Audit-Log.
4. Ton und Zwischenablage als zusätzliche, einzeln freigebbare Berechtigungen.

Protokolldetails: `docs/PROTOKOLL.md`.
