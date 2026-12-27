#!/usr/bin/env bash
# Befehle: approve|enroll <Name> <Code> | retry <Name> | check <Name> | list | status
set -uo pipefail
source "$(dirname "$(readlink -f "$0")")/lib.sh"

job_running() { systemctl is-active --quiet semi-update-job.service; }

approve() { # $1 = Name, $2 = Code
  local file="$STATE_DIR/codes/$1" code expires target
  [[ -f $file ]] || { send "❌ Keine offene Freigabe für $1."; return; }
  read -r code expires target <"$file"
  [[ $2 == "$code" ]] || { send "❌ Falscher Freigabecode für $1." 4; return; }
  (( $(date +%s) <= expires )) || { rm -f "$file" "$STATE_DIR/notified-$1"; send "⌛ Freigabe für $1 abgelaufen. Beim nächsten Check kommt eine neue."; return; }
  job_running && { send "⏳ Es läuft schon ein Job. Drücke den Button von $1 danach erneut (oder 'retry $1')."; return; }
  # Eigene Unit: ein Neustart des Listeners bricht kein Update/Restore ab
  if systemd-run --quiet --collect --unit=semi-update-job "$DIR/update.sh" "$1" </dev/null; then
    rm -f "$file"   # Code ist nur einmal gültig
  else
    send "❌ Job für $1 konnte nicht gestartet werden." 5
  fi
}

add_target() { # $1 = Name, $2 = Code
  local file="$STATE_DIR/enroll/$1" code expires _t
  [[ -f $file ]] || { send "❌ Keine offene Aufnahme für $1."; return; }
  read -r code expires _t <"$file"
  [[ $2 == "$code" ]] && (( $(date +%s) <= expires )) || { send "❌ Code für $1 falsch oder abgelaufen." 4; return; }
  enroll && rm -f "$file"
  send "➕ $1 aufgenommen. Prüfe auf Updates …"
  "$DIR/check-updates.sh" </dev/null
}

handle() {
  local cmd name code extra
  read -r cmd name code extra <<<"$1"
  [[ -z ${extra:-} ]] || return 0
  if [[ $cmd == status && -z $name ]]; then
    send "🟢 Listener läuft.$(job_running && echo ' Ein Job ist aktiv.')"; return
  fi
  if [[ $cmd == list && -z $name ]]; then
    local out="" n k i
    while IFS='|' read -r n k i _; do
      find_target "$n"; out+="$(is_enrolled && echo ✅ || echo ▫️) $n ($k $i)"$'\n'
    done <"$INVENTORY"
    send "${out:-Nichts erkannt.}"; return
  fi
  # Strenge Prüfung: nur erkannte Namen
  [[ $name =~ ^[A-Za-z0-9_-]+$ ]] && find_target "$name" || return 0
  case $cmd in
    approve) [[ $code =~ ^[0-9a-f]{32}$ ]] && is_enrolled && approve "$name" "$code" ;;
    enroll)  [[ $code =~ ^[0-9a-f]{32}$ ]] && add_target "$name" "$code" ;;
    retry)   # erzeugt nur eine neue Meldung mit neuem Button, führt nichts aus
             rm -f "$STATE_DIR/notified-$name"
             "$DIR/check-updates.sh" </dev/null ;;
    check)   local r; r=$(HEALTH_TRIES=2; health_check </dev/null); send "Check $name:
$r" ;;
  esac
}

since=$(date +%s)
while true; do
  while IFS= read -r line; do
    [[ $(jq -r '.event // empty' <<<"$line" 2>/dev/null) == message ]] || continue
    id=$(jq -r '.id' <<<"$line"); since=$id
    handle "$(jq -r '.message // empty' <<<"$line")" </dev/null
  done < <(ncurl -fsS -N --speed-limit 1 --speed-time 120 \
             "${NTFY_URL%/}/$TOPIC_CMD/json?since=$since")
  sleep 10
done
