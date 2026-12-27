#!/usr/bin/env bash
# Gemeinsame Funktionen
export LC_ALL=C.UTF-8
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:${PATH:-}"
umask 077

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=config.sh
source "$DIR/config.sh"
STATE_DIR="${STATE_DIR:-/var/lib/semi-auto-updates}"
mkdir -p "$STATE_DIR/codes" "$STATE_DIR/logs"

die() { echo "FEHLER: $*" >&2; exit 1; }
[[ $TOPIC_ALERT != CHANGE_ME && $TOPIC_CMD != CHANGE_ME ]] || die "Topics in config.sh setzen"

# Token nicht als Argument übergeben (sonst in 'ps' sichtbar)
ncurl() {
  if [[ -n $NTFY_TOKEN ]]; then
    curl -H @<(printf 'Authorization: Bearer %s\n' "$NTFY_TOKEN") "$@"
  else
    curl "$@"
  fi
}

# send <Text> [Priorität 1-5] [Actions als JSON-Array]
send() {
  local payload
  payload=$(jq -n --arg t "$TOPIC_ALERT" --arg m "${1:0:1800}" \
    --argjson p "${2:-3}" --argjson a "${3:-[]}" \
    '{topic:$t, message:$m, priority:$p, tags:["house"], actions:$a}') || return 1
  ncurl -fsS --max-time 20 --retry 3 -d "$payload" "${NTFY_URL%/}/" >/dev/null \
    || { echo "$(date -Is) ntfy-Versand fehlgeschlagen: $1" >&2; return 1; }
}

INVENTORY="$STATE_DIR/inventory"   # Name|Art|ID|Slug|Repo|AppKey|Health-URL
mkdir -p "$STATE_DIR/enrolled" "$STATE_DIR/enroll"

# find_target <Name>: setzt T_KIND T_NAME T_ID T_SLUG T_REPO T_APP T_URL
find_target() {
  local line
  line=$(awk -F'|' -v n="$1" '$1==n {print; exit}' "$INVENTORY" 2>/dev/null)
  [[ -n $line ]] || return 1
  IFS='|' read -r T_NAME T_KIND T_ID T_SLUG T_REPO T_APP T_URL <<<"$line"
}

# Freigabe gilt nur für genau diese Kombination (ID neu vergeben = neu freigeben)
is_enrolled() {
  [[ $(cat "$STATE_DIR/enrolled/$T_NAME" 2>/dev/null) == "$T_KIND $T_ID $T_SLUG" ]]
}
enroll() { echo "$T_KIND $T_ID $T_SLUG" >"$STATE_DIR/enrolled/$T_NAME"; }

# Nutzt die von find_target gesetzten Variablen
health_check() {
  local cmd=pct i code=000
  [[ $T_KIND == vm ]] && cmd=qm
  for ((i = 1; i <= HEALTH_TRIES; i++)); do
    if [[ $($cmd status "$T_ID" 2>/dev/null) == "status: running" ]]; then
      [[ $T_URL == "-" ]] && { echo "✅ $T_KIND $T_ID läuft"; return 0; }
      code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$T_URL")
      [[ $code =~ ^[23] ]] && { echo "✅ $T_URL → HTTP $code"; return 0; }
    fi
    ((i < HEALTH_TRIES)) && sleep "$HEALTH_WAIT"
  done
  echo "❌ $T_NAME ($T_KIND $T_ID) nicht gesund, letzter HTTP-Code: $code"
  return 1
}
