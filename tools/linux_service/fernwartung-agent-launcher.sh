#!/usr/bin/env bash
# Startet den Fernwartung-Agenten in der aktiven lokalen X11-Sitzung (läuft als systemd-Systemdienst, root).
# Der Agent selbst läuft mit den Rechten des angemeldeten Benutzers. Dieser Dienst nimmt keine Verbindungen an.
#
# Grenzen: nur X11 (kein Wayland), nur lokale Sitzungen, kein Login-Bildschirm.
# Testmodus: FERNWARTUNG_DRYRUN=1 gibt nur aus, was gestartet würde.
set -u

APP="${FERNWARTUNG_BIN:-/opt/fernwartung/fernwartung}"
POLL="${FERNWARTUNG_POLL:-5}"
DRYRUN="${FERNWARTUNG_DRYRUN:-0}"

log() { echo "[fernwartung-agent] $*" >&2; }

# Gibt "sitzung uid name leader" der aktiven lokalen X11-Sitzung aus, sonst Fehlercode 1.
find_session() {
  local sid line k v active type class remote name uid leader
  while read -r sid _; do
    [ -n "$sid" ] || continue
    active= type= class= remote= name= uid= leader=
    while IFS='=' read -r k v; do
      case "$k" in
        Active) active=$v ;; Type) type=$v ;; Class) class=$v ;; Remote) remote=$v ;;
        Name) name=$v ;; User) uid=$v ;; Leader) leader=$v ;;
      esac
    done < <(loginctl show-session "$sid" -p Active -p Type -p Class -p Remote -p Name -p User -p Leader 2>/dev/null)
    if [ "$active" = yes ] && [ "$type" = x11 ] && [ "$class" = user ] && [ "$remote" = no ] \
       && [ -n "$name" ] && [ -n "$uid" ] && [ -n "$leader" ]; then
      echo "$sid $uid $name $leader"
      return 0
    fi
  done < <(loginctl list-sessions --no-legend 2>/dev/null)
  return 1
}

# Liest eine Umgebungsvariable aus dem Sitzungs-Leiter-Prozess.
leader_env() {
  local pid=$1 var=$2
  [ -r "/proc/$pid/environ" ] || return 1
  tr '\0' '\n' < "/proc/$pid/environ" | sed -n "s/^${var}=//p" | head -n1
}

child=0
cur_sid=""
last_start=0
next_allowed=0

stop_child() {
  if [ "$child" -gt 0 ] && kill -0 "$child" 2>/dev/null; then
    kill "$child" 2>/dev/null
    wait "$child" 2>/dev/null
  fi
  child=0
  cur_sid=""
}

start_child() {
  local sid=$1 uid=$2 name=$3 leader=$4 gid home display xauth dbus
  gid=$(id -g "$name" 2>/dev/null) || return 1
  home=$(getent passwd "$name" | cut -d: -f6)
  display=$(leader_env "$leader" DISPLAY); display=${display:-:0}
  xauth=$(leader_env "$leader" XAUTHORITY); xauth=${xauth:-$home/.Xauthority}
  dbus=$(leader_env "$leader" DBUS_SESSION_BUS_ADDRESS); dbus=${dbus:-unix:path=/run/user/$uid/bus}

  if [ "$DRYRUN" = 1 ]; then
    echo "START user=$name uid=$uid gid=$gid DISPLAY=$display XAUTHORITY=$xauth DBUS=$dbus CMD=$APP --agent"
    return 0
  fi
  setpriv --reuid="$uid" --regid="$gid" --init-groups \
    env DISPLAY="$display" XAUTHORITY="$xauth" HOME="$home" XDG_RUNTIME_DIR="/run/user/$uid" \
        DBUS_SESSION_BUS_ADDRESS="$dbus" "$APP" --agent &
  child=$!
  cur_sid=$sid
  last_start=$(date +%s)
  log "Agent gestartet (PID $child) für Benutzer $name in Sitzung $sid"
}

trap 'stop_child; exit 0' TERM INT

while true; do
  now=$(date +%s)
  if info=$(find_session); then
    read -r sid uid name leader <<<"$info"
    if [ "$child" -gt 0 ] && ! kill -0 "$child" 2>/dev/null; then
      wait "$child" 2>/dev/null
      code=$?
      child=0
      # Schnell beendet oder "nicht eingerichtet" (Code 0): nicht im Takt neu starten
      if [ $((now - last_start)) -lt 30 ] || [ "$code" -eq 0 ]; then next_allowed=$((now + 60)); else next_allowed=$((now + 10)); fi
      cur_sid=""
    fi
    if [ "$child" -gt 0 ] && [ "$sid" != "$cur_sid" ]; then
      stop_child
      next_allowed=0
    fi
    if [ "$child" -le 0 ] && [ "$now" -ge "$next_allowed" ]; then
      start_child "$sid" "$uid" "$name" "$leader" || next_allowed=$((now + 10))
    fi
  else
    stop_child
  fi
  [ "$DRYRUN" = 1 ] && exit 0
  sleep "$POLL" &
  wait $!
done
