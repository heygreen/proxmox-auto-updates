#!/usr/bin/env bash
# Aufruf: update.sh <Name>. Wird vom Listener als eigene systemd-Unit gestartet.
set -uo pipefail
source "$(dirname "$(readlink -f "$0")")/lib.sh"

UPDATE_APPS_URL="${UPDATE_APPS_URL:-https://raw.githubusercontent.com/community-scripts/ProxmoxVE/main/tools/pve/update-apps.sh}"
UPSTREAM_LOG_DIR="${UPSTREAM_LOG_DIR:-/usr/local/community-scripts/update_apps}"

name=${1:-}
find_target "$name" || die "Unbekanntes Ziel: $name"
is_enrolled || die "$name ist nicht freigegeben"

exec 9>"$STATE_DIR/update.lock"
flock -n 9 || { send "⏳ Anderes Update läuft, $name nicht gestartet. Neuen Button holen mit 'retry $name'." 4; exit 1; }

done_flag=0
on_exit() {
  rm -f "${tmp:-}" "${marker:-}"
  ((done_flag)) || send "⚠️ $name: Job unerwartet beendet. Zustand prüfen!" 5
}
trap on_exit EXIT
finish() { done_flag=1; send "$1" "$2"; exit "$3"; }

pvesm status --storage "$BACKUP_STORAGE" 2>/dev/null | awk 'NR==2 && $3=="active"{ok=1} END{exit !ok}' \
  || finish "❌ $name: Storage $BACKUP_STORAGE nicht aktiv. Nichts geändert." 5 1

log="$STATE_DIR/logs/$name-$(date +%Y%m%d-%H%M%S).log"

if [[ $T_KIND == vm ]]; then
  send "💾 Sichere VM $T_ID ($name) auf $BACKUP_STORAGE …"
  vzdump "$T_ID" --mode snapshot --storage "$BACKUP_STORAGE" </dev/null >"$log" 2>&1 \
    || finish "❌ Backup von $name fehlgeschlagen. NICHT updaten. Log: $log" 5 1
  finish "✅ Backup von $name fertig. Jetzt in der HA-Oberfläche updaten, danach 'check $name' senden." 3 0
fi

[[ $(pct status "$T_ID" 2>/dev/null) == "status: running" ]] \
  || finish "❌ $name: LXC $T_ID läuft nicht. Nichts geändert." 5 1

# Bind-Mounts und Mountpoints ohne backup=1 fehlen im Backup
unsaved=$(pct config "$T_ID" | awk -F': ' '/^mp[0-9]+:/ && ($2 ~ /^\// || $2 !~ /(^|,)backup=1(,|$)/) {printf "%s ", $1}')

# Vor einem Update, das ohnehin ungesund startet, abbrechen
( HEALTH_TRIES=2; health_check ) >/dev/null \
  || finish "❌ $name ist schon VOR dem Update ungesund. Abgebrochen." 5 1

tmp=$(mktemp); marker=$(mktemp)
curl -fsSL --max-time 60 "$UPDATE_APPS_URL" -o "$tmp" && [[ -s $tmp ]] && bash -n "$tmp" \
  || finish "❌ $name: update-apps.sh nicht ladbar. Nichts geändert." 5 1

send "🚀 Update $name (LXC $T_ID) startet, Backup auf $BACKUP_STORAGE.${unsaved:+
⚠️ Nicht im Backup: $unsaved}"

var_backup=yes var_backup_storage="$BACKUP_STORAGE" var_container="$T_ID" \
  var_unattended=yes var_skip_confirm=yes var_auto_reboot=no var_continue_on_error=no \
  TERM=dumb bash "$tmp" </dev/null >"$log" 2>&1 9>&-
rc=$?

# Der Exit-Code allein reicht nicht: nach Restore oder Skip ist er 0
status=""
ul=$(find "$UPSTREAM_LOG_DIR" -name '*.log' -newer "$marker" 2>/dev/null | sort | tail -n1)
if [[ -n $ul ]]; then
  status=$(awk -v id="$T_ID" '$1==id && $3 ~ /^(OK|FAILED|RESTORED|SKIPPED|ERROR)$/ {s=$3} END{print s}' "$ul")
  cat "$ul" >>"$log"
fi

health=$(health_check); healthy=$?

case "$status" in
  OK)
    if ((rc == 0 && healthy == 0)); then
      finish "✅ $name aktualisiert (oder bereits aktuell).
$health
Log: $log" 3 0
    fi
    finish "⚠️ $name: Update lief, aber Prüfung fehlgeschlagen (Exit $rc).
$health
Restore bei Bedarf von $BACKUP_STORAGE. Log: $log" 5 1 ;;
  RESTORED) finish "↩️ $name: Update fehlgeschlagen, Backup wurde zurückgespielt.
$health
Log: $log" 5 1 ;;
  SKIPPED) finish "⏭️ $name wurde übersprungen, kein Update.
$health
Log: $log" 4 1 ;;
  *) finish "❌ $name: Update fehlgeschlagen (Exit $rc, Status ${status:-unbekannt}). Ein Restore ist NICHT bestätigt.
$health
Log: $log" 5 1 ;;
esac
