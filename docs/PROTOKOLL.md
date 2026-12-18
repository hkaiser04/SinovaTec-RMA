# Protokoll

## Signaling (WebSocket, Pfad `/ws`, JSON-Textnachrichten, max. 64 KiB)

Die erste Nachricht muss `register` sein (innerhalb von 10 s). Das Feld `from` setzt immer der Server.

| Richtung | Nachricht | Zweck |
|---|---|---|
| Client → Server | `{t:"register"}` | zufällige ID für diese Verbindung anfordern |
| Client → Server | `{t:"register", persistent:true, secret, id?}` | dauerhafte ID (Dauerzugriff). `secret` = 32+ Zeichen, nur sein SHA-256-Hash wird gespeichert. Ohne `id`: neu anlegen (max. 20/h je IP). Fehler: `unknown-id`, `bad-credentials`. Gültige Zugangsdaten lösen eine alte Verbindung ab. |
| Server → Client | `{t:"registered", id, persistent, iceServers, ttl}` | 9-stellige ID, STUN/TURN-Daten |
| Client → Server | `{t:"ice"}` → `{t:"ice", iceServers, ttl}` | TURN-Zugangsdaten erneuern |
| Viewer → Host | `{t:"connect.request", to, name, pin?, mode?, pub?}` | Anfrage (max. 10/min je Sender und Ziel). `mode:"unattended"` = Dauerzugriff (ohne PIN), `pub` = öffentlicher Ed25519-Schlüssel (base64url) |
| Host → Viewer | `{t:"auth.challenge", to, data:{nonce, methods, salt?, iter?}}` | nur im Dauerzugriff |
| Viewer → Host | `{t:"auth.response", to, data:{method:"password", proof}}` oder `{method:"key", pub, sig}` | Antwort auf die Challenge (max. 4 KiB) |
| Host → Viewer | `{t:"connect.accept", to, caps:{control,files,chat}}` | Zustimmung mit Berechtigungen |
| Host → Viewer | `{t:"connect.deny", to, reason}` | `bad-pin`, `busy`, `declined`, `blocked`, `start-failed`, `auth-failed`, `locked`, `not-enabled` |
| beide | `{t:"signal", to, data}` | SDP-Angebot/-Antwort, ICE-Kandidaten |
| beide | `{t:"bye", to, reason}` | Sitzung beenden |
| Server → Client | `{t:"peer.gone", from}` | Gegenstelle getrennt |
| Server → Client | `{t:"error", code, to?}` | `peer-not-found`, `not-allowed`, `rate-limited`, `bad-message` |

`signal`, `accept`, `deny` und `bye` leitet der Server nur weiter, wenn vorher eine `connect.request`
zwischen genau diesen beiden IDs stattgefunden hat.

## WebRTC

Der Host sendet das Angebot (Bildschirm-Video + Datenkanäle `control`, `files`, `chat`), der Viewer antwortet.

### Kanal `control` (Viewer → Host, nur mit Berechtigung)
- `{t:"mouse", x, y}` – normalisierte Position 0..1 im Videobild
- `{t:"btn", b:0|1|2, d:bool, x, y}` – Taste (links/rechts/Mitte) gedrückt/losgelassen
- `{t:"wheel", dx, dy}`
- `{t:"key", k, d:bool, c?}` – Tastenname (W3C-Stil), gedrückt?, getipptes Zeichen

### Kanal `files` (beide Richtungen)
`offer{id,name,size}` → `accept|reject{id}` → Binärblöcke (16 KiB) → `end{id}`; `cancel{id}` bricht ab.
Eine Übertragung gleichzeitig pro Richtung, Empfänger bestätigt jede Datei.

### Kanal `chat`
Reiner Text (max. 2000 Zeichen), nur bei erteilter Chat-Berechtigung.

## Dauerzugriff: Anmeldung

Der Host prüft nie ein Passwort im Klartext. Er sendet eine zufällige `nonce`; der Techniker antwortet mit
- **Passwort:** `proof = HMAC-SHA256(PBKDF2(passwort, salt, iter), "fw-auth-v1|<hostId>|<viewerId>|<nonce>")`
  (`iter` wird beim Techniker auf 100 000..1 000 000 begrenzt),
- **Schlüssel:** `sig = Ed25519(seed, "fw-auth-key-v1|<hostId>|<viewerId>|<nonce>")`, nur für gekoppelte `pub`.

`hostId` und `viewerId` stammen aus der serverseitig gesetzten Absenderangabe und binden die Antwort an genau
dieses Gerätepaar. Antwortfrist 30 s. Nach erfolgreicher Anmeldung läuft der Verbindungsaufbau wie bei einer normalen
Sitzung, nur ohne Zustimmungsdialog; Rechte stammen aus den Einstellungen des Besitzers.
