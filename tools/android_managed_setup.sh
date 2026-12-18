#!/usr/bin/env bash
# Richtet ein Android-Gerät als VERWALTETES Gerät (Device Owner) für Fernwartung ein.
# Nur für firmeneigene Geräte gedacht. Voraussetzungen:
#   - USB-Debugging aktiv, Gerät per adb verbunden
#   - Gerät frisch zurückgesetzt und OHNE Konten (sonst verweigert Android set-device-owner)
#   - Fernwartung-APK ist bereits installiert
# Aufruf:  tools/android_managed_setup.sh <paketname>      z. B. org.fernwartung.fernwartung
#
# Was das bringt: Der Fernsteuerungs-Dienst und die Benachrichtigungs-Berechtigung werden ohne
# Handgriffe am Gerät aktiviert. Was es NICHT bringt: Android verlangt für die Bildschirmaufnahme
# weiterhin bei jeder Sitzung eine Bestätigung am Gerät. Dafür gibt es keinen dokumentierten Ausweg.
set -euo pipefail

PKG="${1:-}"
[ -n "$PKG" ] || { echo "Aufruf: $0 <paketname>" >&2; exit 2; }
command -v adb >/dev/null || { echo "adb nicht gefunden (Android Platform Tools installieren)." >&2; exit 1; }
adb get-state >/dev/null 2>&1 || { echo "Kein Gerät per adb verbunden." >&2; exit 1; }
adb shell pm list packages "$PKG" | grep -q "package:$PKG\$" || { echo "App $PKG ist nicht installiert." >&2; exit 1; }

ADMIN="$PKG/.FernwartungAdminReceiver"

echo "1/3 Device Owner setzen ($ADMIN) ..."
adb shell dpm set-device-owner "$ADMIN"

echo "2/3 Berechtigungen vergeben ..."
adb shell pm grant "$PKG" android.permission.WRITE_SECURE_SETTINGS || echo "  (WRITE_SECURE_SETTINGS konnte nicht vergeben werden)"
adb shell pm grant "$PKG" android.permission.POST_NOTIFICATIONS 2>/dev/null || true

echo "3/3 Akku-Optimierung für die App ausnehmen ..."
adb shell dumpsys deviceidle whitelist +"$PKG" >/dev/null || true

echo "Fertig. Beim nächsten Start der App wird der Fernsteuerungs-Dienst automatisch aktiviert."
echo "Zurücknehmen: adb shell dpm remove-active-admin $ADMIN"
