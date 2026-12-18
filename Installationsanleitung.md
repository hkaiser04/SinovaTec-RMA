# Installationsanleitung

Diese Anleitung führt Schritt für Schritt von „nichts installiert“ bis zur laufenden Fernwartung auf Windows, Linux
und Android. Danach geht es mit `docs/TESTANLEITUNG.md` weiter.

> **Wichtig:** Die App und die Android-/Windows-Teile wurden noch nie kompiliert. Plane beim ersten Build Zeit für
> kleine Korrekturen ein (siehe Abschnitt 9, „Wenn etwas nicht klappt“). Der Server ist getestet.

## Inhalt

1. [Überblick: Was wird installiert?](#1-überblick-was-wird-installiert)
2. [Server einrichten](#2-server-einrichten)
3. [Entwicklungsumgebung einrichten](#3-entwicklungsumgebung-einrichten)
4. [Projekt vorbereiten](#4-projekt-vorbereiten)
5. [Windows](#5-windows)
6. [Linux](#6-linux)
7. [Android](#7-android)
8. [Erststart und Grundeinstellungen](#8-erststart-und-grundeinstellungen)
9. [Wenn etwas nicht klappt](#9-wenn-etwas-nicht-klappt)
10. [Deinstallation](#10-deinstallation)

---

## 1. Überblick: Was wird installiert?

| Teil | Wo | Wozu |
|---|---|---|
| **Server** (Node.js, optional Docker) | Ein Rechner mit fester Adresse im Internet (z. B. gemietete VM) | Vermittelt IDs und Verbindungsanfragen. Sieht keine Bildschirm-, Datei- oder Chatdaten. |
| **TURN-Relay** (coturn) | Derselbe Rechner | Fallback, wenn zwei Geräte keine direkte Verbindung aufbauen können. |
| **App** (Flutter) | Auf jedem Gerät, das freigegeben wird oder helfen soll | Eine App für beide Rollen. |
| **Dienst** (optional) | Windows/Linux-Geräte mit Dauerzugriff | Startet den Agenten in der Sitzung des angemeldeten Benutzers. |

Ein Gerät kann beide Rollen haben. Der Server muss von **beiden** Geräten per Internet (oder im gleichen Netz) erreichbar sein.

**Für einen ersten Test reicht:** ein Rechner mit Node.js (Server lokal, ohne TLS) und zwei Geräte im selben WLAN.
Den Aufwand mit Domain, TLS und TURN brauchst du erst für den echten Einsatz über das Internet.

---

## 2. Server einrichten

### Variante A: Schnelltest im lokalen Netz (ohne Docker, ohne TLS)

Voraussetzung: Node.js 22 oder neuer (`node --version`).

```bash
cd fernwartung/server
node server.js
```

Erwartete Ausgabe: `Fernwartung-Server läuft auf 0.0.0.0:8080 …` (dazu zwei Warnungen wegen fehlendem TURN, das ist hier in Ordnung).

Prüfen (zweites Terminal):

```bash
curl http://localhost:8080/healthz      # Antwort: ok
```

Server-Adresse für die Apps: `ws://<IP-des-Rechners>:8080/ws` (IP mit `ip a` bzw. `ipconfig` ermitteln, z. B. `ws://192.168.1.20:8080/ws`).
Firewall: TCP-Port 8080 im lokalen Netz freigeben.

> Unverschlüsseltes `ws://` ist nur für Tests im eigenen Netz gedacht. Android blockiert es standardmäßig,
> siehe [Abschnitt 7.3](#73-nur-für-tests-ws-ohne-tls-auf-android-erlauben).
> Auf dem **Android-Emulator** erreichst du den Rechner unter `ws://10.0.2.2:8080/ws`.

### Variante B: Echter Betrieb mit Docker, TLS und TURN

Voraussetzungen:
- Ein Linux-Server (z. B. Ubuntu 22.04/24.04) mit **öffentlicher IP**.
- Eine **Domain** (z. B. `remote.example.org`), deren A-Eintrag auf diese IP zeigt.
- Docker mit Compose-Plugin (`docker compose version`).
- Root-/sudo-Zugriff.

**Schritt 1: Dateien auf den Server kopieren**

```bash
scp Fernwartung.zip benutzer@remote.example.org:~
ssh benutzer@remote.example.org
unzip Fernwartung.zip && cd fernwartung/deploy
```

**Schritt 2: Firewall öffnen**

| Port | Protokoll | Wofür |
|---|---|---|
| 80, 443 | TCP | TLS-Zertifikat und `wss://` (Caddy) |
| 3478 | UDP und TCP | TURN |
| 49160–49200 | UDP | TURN-Relay-Ports |

Beispiel mit ufw:

```bash
sudo ufw allow 80,443/tcp
sudo ufw allow 3478
sudo ufw allow 49160:49200/udp
```

Bei Cloud-Anbietern zusätzlich in der Firewall/den Security-Groups des Anbieters freigeben.

**Schritt 3: Konfiguration**

```bash
cp .env.example .env
openssl rand -hex 32          # Ausgabe als TURN_SECRET in .env eintragen
nano .env
```

In `.env` anpassen:

```
TURN_SECRET=<die erzeugte Zeichenfolge>
TURN_REALM=remote.example.org
TURN_URLS=turn:remote.example.org:3478?transport=udp,turn:remote.example.org:3478?transport=tcp
```

Steht der Server **hinter NAT** (typisch bei Cloud-VMs mit privater IP), in `turnserver.conf` die Zeile
`external-ip=<öffentliche IP>` aktivieren (Kommentarzeichen entfernen und IP eintragen).

**Schritt 4: Starten**

```bash
docker compose up -d --build
docker compose ps              # beide Dienste: running
docker compose logs -f signaling
```

**Schritt 5: TLS mit Caddy**

```bash
sudo apt install -y caddy
sudo cp Caddyfile /etc/caddy/Caddyfile
sudo nano /etc/caddy/Caddyfile        # Domain eintragen
sudo systemctl reload caddy
```

**Schritt 6: Prüfen**

```bash
curl https://remote.example.org/healthz        # Antwort: ok
node -e "const w=new WebSocket('wss://remote.example.org/ws');w.onopen=()=>w.send(JSON.stringify({t:'register'}));w.onmessage=e=>{console.log(e.data);process.exit(0)};w.onerror=e=>{console.log('Fehler',e.message);process.exit(1)}"
```

Die zweite Ausgabe muss eine Zeile `{"t":"registered","id":"…","iceServers":[…]}` zeigen, in `iceServers` mit einem
Eintrag mit `username` und `credential` (das ist der TURN-Zugang). Fehlt er, stimmen `TURN_URLS`/`TURN_SECRET` nicht.

Server-Adresse für die Apps: **`wss://remote.example.org/ws`**.

**Aktualisieren** des Servers: neue Dateien kopieren, dann `docker compose up -d --build`.
Die dauerhaften Geräte-IDs (für Dauerzugriff) liegen im Docker-Volume `signaling-data` und bleiben erhalten.
Sichere dieses Volume, sonst bekommen Geräte mit Dauerzugriff nach einem Verlust neue IDs.

---

## 3. Entwicklungsumgebung einrichten

Du baust die App auf dem jeweiligen Zielsystem (Windows-App unter Windows, Linux-App unter Linux, Android-APK
auf einem der beiden). Gemeinsam für alle: **Flutter (stabile Version) und Python 3**.

### Flutter installieren

Anleitung des Herstellers: <https://docs.flutter.dev/get-started/install>. Danach:

```bash
flutter --version
flutter doctor -v
```

`flutter doctor` muss für deine Zielplattform ein grünes Häkchen zeigen. Verwende eine **aktuelle stabile Version**;
das Projekt verlangt mindestens Dart 3.4 (Flutter 3.22). Falls `flutter pub get` später über eine zu alte
SDK-Version klagt, `flutter upgrade` ausführen.

### Zusätzlich je Zielsystem

**Windows**
- Visual Studio 2022 (Community reicht) mit Arbeitslast **„Desktopentwicklung mit C++“** (liefert auch den Compiler für den Dienst).
- **Entwicklermodus aktivieren** (Einstellungen → System → Für Entwickler). Flutter braucht ihn für die Plugins.
- Python 3 (`python --version`) und Git.

**Linux** (Ubuntu/Debian):

```bash
sudo apt install -y clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev \
                    libsecret-1-dev libjsoncpp-dev xdotool python3
```

Zum **Freigeben/Steuern** brauchst du eine **X11-Sitzung** (am Anmeldebildschirm unter dem Zahnrad „Ubuntu on Xorg“
bzw. „X11“ wählen). Wayland wird nicht unterstützt.

**Android**
- Android Studio (liefert SDK und Platform-Tools) oder die Kommandozeilen-Tools.
- Lizenzen akzeptieren: `flutter doctor --android-licenses`
- Ein Android-Gerät ab **Android 7 (API 24)** mit aktiviertem USB-Debugging (Einstellungen → Telefoninfo → 7× auf
  „Build-Nummer“ tippen → Entwickleroptionen → USB-Debugging) oder ein Emulator.
- Prüfen: `adb devices` zeigt das Gerät als `device`.

---

## 4. Projekt vorbereiten

```bash
unzip Fernwartung.zip
cd fernwartung
python3 tools/setup_app.py --org com.deinefirma        # Windows: python tools\setup_app.py --org com.deinefirma
```

`--org` ist deine Organisations-Kennung in umgekehrter Schreibweise. Daraus entsteht der Android-Paketname
(`com.deinefirma.fernwartung`). Wähle sie **jetzt endgültig**; ein späterer Wechsel macht Neuinstallation nötig.

Was das Skript tut:
1. `flutter create` erzeugt die Ordner für Windows, Linux und Android (unser Dart-Code wird danach unverändert wiederhergestellt).
2. Kopiert die Android-Teile (Bildschirmfreigabe, Fernsteuerung, Device-Owner-Hilfen) in das Android-Projekt.
3. Trägt Berechtigungen und Dienste in `AndroidManifest.xml` ein und setzt `minSdk` auf 24.
4. Entfernt die generierte Beispiel-Testdatei, die mit unserem Code nicht zusammenpasst.

Danach:

```bash
cd app
flutter pub get
flutter analyze
```

`flutter pub get` lädt die Pakete. `flutter analyze` prüft den Code. **Da der Code noch nie kompiliert wurde, kann er hier
Fehler melden.** Sammle die Meldungen (Text kopieren) und schick sie mir, dann behebe ich sie. Warnungen (`info`/`warning`)
darfst du zunächst ignorieren; nur `error` blockiert den Build.

---

## 5. Windows

### 5.1 App bauen und starten

```powershell
cd app
flutter run -d windows                 # zum Ausprobieren (Debug)
flutter build windows --release        # fertige App
```

Ergebnis: `app\build\windows\x64\runner\Release\` (enthält `fernwartung.exe` und DLLs). Ordner **vollständig** kopieren,
die EXE läuft nicht allein.

> Beim ersten Start fragt die Windows-Firewall evtl. nach Netzwerkzugriff: **zulassen** (nur ausgehend nötig).

### 5.2 Dienst für Dauerzugriff (optional)

Nur nötig, wenn das Gerät ohne Bedienung erreichbar sein soll. Der Benutzer muss den Dauerzugriff zusätzlich in der App
einrichten (Abschnitt 8.3).

1. **Dienst bauen:** „x64 Native Tools Command Prompt for VS 2022“ öffnen:
   ```bat
   cd fernwartung\tools\windows_service
   build.bat
   ```
   Ergebnis: `fernwartung_service.exe`.
2. **Installieren:** PowerShell **als Administrator**:
   ```powershell
   cd fernwartung\tools\windows_service
   Set-ExecutionPolicy -Scope Process Bypass
   .\install_service.ps1 -BundleDir ..\..\app\build\windows\x64\runner\Release
   ```
   Das kopiert alles nach `C:\Program Files\Fernwartung`, legt den Dienst `FernwartungAgent` an (Autostart) und startet ihn.
3. **Prüfen:**
   ```powershell
   sc query FernwartungAgent               # STATE: RUNNING
   Get-Process fernwartung                  # läuft, sobald ein Benutzer angemeldet ist
   ```

Der Agent startet **minimiert** in der Taskleiste. Hat der angemeldete Benutzer keinen Dauerzugriff eingerichtet,
beendet sich der Agent sofort wieder (der Dienst versucht es nach etwa einer Minute erneut). Das ist Absicht.

---

## 6. Linux

### 6.1 App bauen und starten

```bash
cd app
flutter run -d linux                   # zum Ausprobieren
flutter build linux --release          # fertige App
```

Ergebnis: `app/build/linux/x64/release/bundle/` (Programm `fernwartung` mit Ordnern `lib/` und `data/`).
Auf ARM-Rechnern heißt der Ordner `arm64` statt `x64`.

Fernsteuerung braucht `xdotool` und eine X11-Sitzung; prüfen mit `echo $XDG_SESSION_TYPE` (muss `x11` ausgeben).

### 6.2 Dienst für Dauerzugriff (optional)

```bash
sudo tools/linux_service/install_service.sh app/build/linux/x64/release/bundle
```

Das installiert nach `/opt/fernwartung`, legt den systemd-Dienst `fernwartung-agent` an und startet ihn.

Prüfen:

```bash
systemctl status fernwartung-agent
journalctl -u fernwartung-agent -f            # zeigt "Agent gestartet (PID …)" sobald jemand in X11 angemeldet ist
pgrep -af "fernwartung --agent"
```

Der Dienst startet den Agenten nur in einer **aktiven, lokalen X11-Sitzung** mit den Rechten dieses Benutzers.
Am Anmeldebildschirm, unter Wayland oder in Fernsitzungen startet er nichts.

> Ohne entsperrten Schlüsselbund speichert die App Geheimnisse in einer Datei nur für den Benutzer
> (`secrets.json`, Rechte 600) statt im Schlüsselbund. Das ist gewollt, damit der Agent auch ohne Schlüsselbund-Zugriff läuft.

---

## 7. Android

### 7.1 App bauen und installieren

Gerät per USB verbinden (`adb devices` muss es zeigen):

```bash
cd app
flutter run -d <geräte-id>             # Debug-Version zum Ausprobieren (Geräte-ID aus "flutter devices")
flutter build apk --release            # fertige APK
adb install -r build/app/outputs/flutter-apk/app-release.apk
```

Die APK kann auch per Datei übertragen und auf dem Gerät installiert werden (dafür „Installation aus unbekannten
Quellen“ für den Dateimanager erlauben).

> Die Release-APK ist mit dem Debug-Schlüssel signiert. Für eine Veröffentlichung musst du eine eigene Signatur
> einrichten (siehe Flutter-Dokumentation „Build and release an Android app“).

### 7.2 Fernsteuerung aktivieren (einmal pro Gerät)

Die Bildschirm-**Ansicht** funktioniert sofort. Für **Fernsteuerung** muss der Besitzer des Geräts den Dienst selbst einschalten:

1. In der App unter „Gerät freigeben“ eine Sitzung mit Fernsteuerung zulassen (oder direkt:)
2. Einstellungen → **Bedienungshilfen** → **Fernwartung (Fernsteuerung)** → einschalten → Warnhinweis bestätigen.

Die App zeigt dafür auch einen Knopf „Bedienungshilfe-Einstellungen öffnen“. Auf manchen Geräten (Android 13+) muss man
bei App-Info → ⋮ → „Eingeschränkte Einstellungen zulassen“ aktivieren, wenn die APK nicht aus dem Play Store stammt.

Bei der **ersten Sitzung** fragt Android außerdem nach der Bildschirmaufnahme („Jetzt starten“) und evtl. nach
Benachrichtigungen (zulassen). Während der Sitzung zeigt eine dauerhafte Benachrichtigung „Bildschirm wird freigegeben“
mit dem Knopf **Beenden**.

### 7.3 Nur für Tests: `ws://` ohne TLS auf Android erlauben

Android blockiert unverschlüsselte Verbindungen. Für Tests mit `ws://` (Variante A) in
`app/android/app/src/main/AndroidManifest.xml` im Tag `<application …>` ergänzen:

```xml
android:usesCleartextTraffic="true"
```

Danach neu bauen. **Vor dem echten Einsatz wieder entfernen** und `wss://` verwenden.

### 7.4 Optional: verwaltetes Gerät (Device Owner)

Nur für firmeneigene Geräte. Spart das manuelle Einschalten des Fernsteuerungs-Dienstes. **Die Bestätigung für die
Bildschirmaufnahme bleibt trotzdem bei jeder Sitzung nötig** (Android-Vorgabe).

Voraussetzungen: Gerät **frisch zurückgesetzt, noch kein Konto eingerichtet**, USB-Debugging an, App installiert.

```bash
tools/android_managed_setup.sh com.deinefirma.fernwartung
```

Rückgängig machen: `adb shell dpm remove-active-admin com.deinefirma.fernwartung/.FernwartungAdminReceiver`

---

## 8. Erststart und Grundeinstellungen

### 8.1 Server-Adresse eintragen

Auf **jedem** Gerät: Startseite → Zahnrad **Einstellungen**:
- **Server-Adresse:** `wss://remote.example.org/ws` (oder `ws://192.168.1.20:8080/ws` im Test).
- **Dein Name:** erscheint dem Nutzer in der Anfrage („Anna Techniker möchte sich verbinden“). Wähle einen Namen, den der Nutzer erkennt.

Ein roter Hinweis auf der Startseite verschwindet, sobald die Adresse geändert ist. Danach beim Öffnen von
„Gerät freigeben“: oben muss **„Mit dem Server verbunden“** (grün) stehen und eine 9-stellige ID erscheinen.

### 8.2 Normale Sitzung (mit Zustimmung)

1. Gerät A (wird freigegeben): „Dieses Gerät freigeben“ → ID und PIN ablesen.
2. Gerät B (Techniker): „Mit einem Gerät verbinden“ → ID und PIN eingeben → „Verbinden“.
3. Gerät A: Anfrage prüfen, Rechte wählen, **Zulassen**.

### 8.3 Dauerzugriff einrichten (am freigegebenen Gerät)

1. „Dieses Gerät freigeben“ → Schloss-Symbol oben rechts.
2. **Passwort** festlegen (mindestens 12 Zeichen) und speichern, und/oder einen Techniker **koppeln**
   (einmalig bei einer normalen Sitzung, siehe Testanleitung D4).
3. **Rechte** wählen. Optional „Dateien ohne Rückfrage annehmen“.
4. Schalter **Dauerzugriff aktiv** einschalten und die Warnung bestätigen.
5. Unter Windows/Linux den **Dienst** installieren (Abschnitt 5.2/6.2), damit der Agent nach dem Anmelden von selbst läuft.

Das Gerät hat danach eine **feste ID**. Techniker wählen auf ihrem Gerät „Passwort“ bzw. „Schlüssel“ statt „Einmal-PIN“.

---

## 9. Wenn etwas nicht klappt

| Problem | Ursache und Lösung |
|---|---|
| `flutter pub get`: „requires SDK version …“ | Flutter zu alt: `flutter upgrade`. Bei Paketkonflikten die Meldung schicken. |
| `flutter analyze` zeigt `error` | Erwartbar beim ersten Build: Meldung kopieren und schicken. |
| Windows: „Building with plugins requires symlink support“ | Entwicklermodus in den Windows-Einstellungen aktivieren. |
| Windows: `build.bat`: „cl ist kein Befehl“ | Nicht in der „x64 Native Tools Command Prompt“ gestartet. |
| Windows: `install_service.ps1` wird blockiert | `Set-ExecutionPolicy -Scope Process Bypass` in derselben PowerShell, als Administrator. |
| Linux: Build bricht mit `libsecret`/`jsoncpp` ab | `sudo apt install libsecret-1-dev libjsoncpp-dev` |
| Linux: Fernsteuerung meldet „Wayland“ | Am Anmeldebildschirm eine X11-Sitzung wählen. |
| Linux: „xdotool ist nicht installiert“ | `sudo apt install xdotool` |
| Android: Build bricht mit minSdk-Fehler ab | In `app/android/app/build.gradle(.kts)` `minSdk = 24` setzen. |
| Android: App erreicht den Server nicht (`ws://`) | Cleartext erlauben (7.3) oder `wss://` nutzen. Emulator: `10.0.2.2` statt `localhost`. |
| App zeigt „Server nicht erreichbar“ | Adresse prüfen, `curl …/healthz` vom selben Gerät/Netz, Firewall/Port, bei `wss://` das Zertifikat (Uhrzeit des Geräts!). |
| „Diese ID wurde nicht gefunden“ | Gerät hat „Gerät freigeben“ nicht geöffnet oder ist offline. IDs ändern sich bei jedem Start, außer bei Dauerzugriff. |
| Verbindung bleibt bei „wird aufgebaut“ / „fehlgeschlagen“ | Kein direkter Weg und kein TURN: `TURN_URLS`/`TURN_SECRET` und Ports 3478 sowie 49160–49200/UDP prüfen (Abschnitt 2, Schritt 6). |
| Schwarzes Bild | Auf dem freigegebenen Gerät wurde die Aufnahme nicht erlaubt, oder das Gerät ist gesperrt/Bildschirm aus. |
| Android: Fernsteuerung reagiert nicht | Bedienungshilfe-Dienst aktiv? (7.2). Manche Apps (Banking, Passwortfelder) sperren Eingaben. |
| Dauerzugriff: „kein Dauerzugriff eingerichtet“ | Am Gerät nicht eingeschaltet, kein Passwort/Schlüssel, oder der Agent läuft nicht (Dienst prüfen). |

**Logs sammeln, wenn du mir einen Fehler meldest:**
- App: `flutter run -v` (Ausgabe kopieren).
- Android: `adb logcat | grep -i -E "flutter|fernwartung"`.
- Server: `docker compose logs signaling` bzw. Terminalausgabe von `node server.js`.
- Linux-Dienst: `journalctl -u fernwartung-agent --since "10 min ago"`.
- Windows-Dienst: `sc query FernwartungAgent` und Ereignisanzeige → Windows-Protokolle → System.

---

## 10. Deinstallation

| Was | Befehl |
|---|---|
| Windows-Dienst und Dateien | PowerShell (Administrator): `.\install_service.ps1 -Uninstall` |
| Linux-Dienst und Dateien | `sudo tools/linux_service/install_service.sh --uninstall` |
| Android-App | App deinstallieren; Bedienungshilfe wird mit entfernt. Device Owner zuvor entfernen (7.4). |
| Server (Docker) | `cd deploy && docker compose down` (Daten zusätzlich löschen: `docker compose down -v`) |
| Gespeicherte Daten der App | Windows: `%APPDATA%\<org>\fernwartung`; Linux: `~/.local/share/<org>.fernwartung`. Dort liegen Zugriffsprotokoll und ggf. `secrets.json`. |

Vor der Deinstallation am Gerät in der App unter Dauerzugriff **„Alles widerrufen und löschen“** ausführen, damit
Passwort, Kopplungen und die feste ID verworfen sind.
