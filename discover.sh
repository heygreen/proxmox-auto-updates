#!/usr/bin/env bash
# Erkennt alle LXCs und VMs dieses Nodes und schreibt das Inventar
set -uo pipefail
source "$(dirname "$(readlink -f "$0")")/lib.sh"

RAW="https://raw.githubusercontent.com/community-scripts/ProxmoxVE/main/ct"
new=$(mktemp "$STATE_DIR/inventory.XXXXXX"); tmp=$(mktemp)
trap 'rm -f "$new" "$tmp"' EXIT

ignored() { [[ " ${IGNORE_IDS[*]} " == *" $1 "* ]]; }
clean() { local n; n=$(tr -c 'A-Za-z0-9_-' '-' <<<"${1:-x}"); echo "${n%-}"; }
previous() { awk -F'|' -v k="$1" -v i="$2" '$2==k && $3==i {print; exit}' "$INVENTORY" 2>/dev/null; }

# Slug aus /usr/bin/update, gleiche Muster wie in update-apps.sh
slug_of() {
  local s q="[\"']?"
  : >"$tmp"
  pct pull "$1" /usr/bin/update "$tmp" >/dev/null 2>&1 || return 0
  s=$(sed -nE "s/^[[:space:]]*export[[:space:]]+(UPDATE_SCRIPT_NAME|SCRIPT_SLUG)=$q([a-zA-Z0-9._-]+).*/\2/p" "$tmp" | head -n1)
  [[ -n $s ]] || s=$(grep -oE '/ct/[a-zA-Z0-9._-]+\.sh' "$tmp" | head -n1 | sed 's|.*/ct/||; s|\.sh$||')
  echo "$s"
}

# Ausgabe: "AppName|owner/repo" aus dem ct-Script
repo_of() {
  local script pairs hit
  script=$(curl -fsSL --max-time 30 "$RAW/$1.sh") || return 1
  pairs=$(sed -nE 's/.*check_for_gh_release[[:space:]]+"([^"$|]+)"[[:space:]]+"([A-Za-z0-9._-]+\/[A-Za-z0-9._-]+)".*/\1|\2/p' <<<"$script")
  # Bevorzugt der Eintrag, der zum Slug passt (nicht eine Hilfskomponente)
  hit=$(awk -F'|' -v s="${1//-/}" '{a=tolower($1); gsub(/[ _-]/,"",a)} a==s {print; exit}' <<<"$pairs")
  echo "${hit:-$(head -n1 <<<"$pairs")}"
}

ip_of() { pct exec "$1" -- hostname -I 2>/dev/null </dev/null | awk '{print $1}'; }

list=$(pct list) || die "pct list fehlgeschlagen"
while read -r id _; do
  ignored "$id" && continue
  cfg=$(pct config "$id") || continue
  grep -q '^template: 1' <<<"$cfg" && continue
  host=$(awk '/^hostname:/ {print $2}' <<<"$cfg")
  IFS='|' read -r _ _ _ oslug orepo oapp ourl <<<"$(previous lxc "$id")"
  slug=$(slug_of "$id"); [[ -n $slug ]] || slug=${oslug:-}
  repo="" app=""
  if [[ -n $slug ]]; then
    if pair=$(repo_of "$slug"); then IFS='|' read -r app repo <<<"$pair"
    else repo=${orepo:-}; app=${oapp:-}; fi
    app=$(tr -d ' ' <<<"${app:-$slug}" | tr '[:upper:]' '[:lower:]')
  fi
  repo=${REPO_OVERRIDES[$id]:-$repo}
  url=${HEALTH_URLS[$id]:--}
  if [[ $url == *"{IP}"* ]]; then
    ip=$(ip_of "$id")
    if [[ -n $ip ]]; then url=${url//\{IP\}/$ip}; else url=${ourl:--}; fi
  fi
  echo "$(clean "$host")-$id|lxc|$id|$slug|$repo|$app|$url" >>"$new"
done < <(tail -n +2 <<<"$list")

list=$(qm list) || die "qm list fehlgeschlagen"
while read -r id vmname _; do
  ignored "$id" && continue
  cfg=$(qm config "$id") || continue
  grep -q '^template: 1' <<<"$cfg" && continue
  IFS='|' read -r _ _ _ oslug orepo _ ourl <<<"$(previous vm "$id")"
  osid=$(qm guest cmd "$id" get-osinfo 2>/dev/null </dev/null | jq -r '.id // empty' 2>/dev/null)
  slug=""
  # Ohne Gast-Agent (z. B. VM aus): früheres Ergebnis oder Name
  if [[ $osid == haos ]] || { [[ -z $osid ]] && [[ ${oslug:-} == haos || ${vmname,,} == *haos* ]]; }; then slug=haos; fi
  repo="" url=${HEALTH_URLS[$id]:-}
  if [[ $slug == haos ]]; then
    repo="home-assistant/core"
    url=${url:-"http://{IP}:8123/manifest.json"}
  fi
  if [[ $url == *"{IP}"* ]]; then
    ip=$(qm guest cmd "$id" network-get-interfaces 2>/dev/null </dev/null | jq -r '
      [.[] | select(.name | test("^(en|eth)")) | ."ip-addresses"[]?
       | select(."ip-address-type"=="ipv4") | ."ip-address"][0] // empty' 2>/dev/null)
    if [[ -n $ip ]]; then url=${url//\{IP\}/$ip}; else url=${ourl:--}; fi
  fi
  echo "$(clean "$vmname")-$id|vm|$id|$slug|${REPO_OVERRIDES[$id]:-$repo}||${url:--}" >>"$new"
done < <(tail -n +2 <<<"$list" | awk '{print $1, $2}')

mv "$new" "$INVENTORY"
