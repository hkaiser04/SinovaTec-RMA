#!/usr/bin/env bash
# Installiert den Fernwartung-Dienst (Dauerzugriff) unter Linux. Als root ausführen.
#
#   sudo ./install_service.sh ../../app/build/linux/x64/release/bundle
#   sudo ./install_service.sh --uninstall
set -euo pipefail

DIR=/opt/fernwartung
UNIT=/etc/systemd/system/fernwartung-agent.service
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

[ "$(id -u)" -eq 0 ] || { echo "Bitte als root ausführen (sudo)." >&2; exit 1; }

if [ "${1:-}" = "--uninstall" ]; then
  systemctl disable --now fernwartung-agent.service 2>/dev/null || true
  rm -f "$UNIT"
  rm -rf "$DIR"
  systemctl daemon-reload
  echo "Dienst und Programmdateien entfernt."
  exit 0
fi

BUNDLE="${1:-}"
[ -n "$BUNDLE" ] && [ -x "$BUNDLE/fernwartung" ] || { echo "Aufruf: $0 <Flutter-Bundle-Ordner mit 'fernwartung'>" >&2; exit 2; }

command -v xdotool >/dev/null || echo "Hinweis: xdotool fehlt – ohne es ist keine Fernsteuerung möglich (apt install xdotool)."
command -v setpriv >/dev/null || { echo "setpriv (util-linux) fehlt." >&2; exit 1; }
command -v loginctl >/dev/null || { echo "loginctl (systemd) fehlt." >&2; exit 1; }

rm -rf "$DIR"
mkdir -p "$DIR"
cp -a "$BUNDLE"/. "$DIR"/
install -m 0755 "$HERE/fernwartung-agent-launcher.sh" "$DIR/fernwartung-agent-launcher.sh"
# Nur root darf die Programmdateien ändern
chown -R root:root "$DIR"
chmod -R go-w "$DIR"
install -m 0644 "$HERE/fernwartung-agent.service" "$UNIT"

systemctl daemon-reload
systemctl enable --now fernwartung-agent.service
echo "Dienst installiert und gestartet."
echo "Dauerzugriff selbst richtet der Benutzer in der App ein (Symbol oben rechts in 'Gerät freigeben')."
