#!/usr/bin/env bash
set -uo pipefail
source "$(dirname "$(readlink -f "$0")")/lib.sh"

exec 8>"$STATE_DIR/check.lock"
flock -n 8 || die "Check läuft bereits"

gh_api() {
  local auth=()
  [[ -n $GITHUB_TOKEN ]] && auth=(-H @<(printf 'Authorization: Bearer %s\n' "$GITHUB_TOKEN"))
  curl -fsS --max-time 30 --retry 2 "${auth[@]}" "https://api.github.com/repos/$1"
}

# Version, die das Community Script installiert (falls fest gepinnt)
pinned_version() {
  local script
  script=$(curl -fsSL --max-time 30 \
    "https://raw.githubusercontent.com/community-scripts/ProxmoxVE/main/ct/$1.sh") || return 1
  sed -nE 's/^[[:space:]]*RELEASE="(v?[0-9][^"$]*)".*/\1/p' <<<"$script" | head -n1
}

installed_version() { # $1 = CTID, $2 = AppKey
  [[ $(pct status "$1" 2>/dev/null) == "status: running" ]] || return 0
  pct exec "$1" -- cat "/root/.$2" 2>/dev/null </dev/null | head -n1 || true
}

errors=0
check_one() { # $1 = Name
  find_target "$1" || return 1
  local target="" installed="" releases notes hits last msg note=""

  if [[ -z $T_REPO ]]; then remind; return; fi
  if [[ $T_KIND == lxc ]]; then
    target=$(pinned_version "$T_SLUG") || { echo "$T_NAME: ct/$T_SLUG.sh nicht ladbar"; return 1; }
    installed=$(installed_version "$T_ID" "$T_APP")
  fi
  releases=$(gh_api "$T_REPO/releases?per_page=50") || { echo "$T_NAME: GitHub-Abfrage fehlgeschlagen"; return 1; }
  if [[ -z $target ]]; then
    target=$(gh_api "$T_REPO/releases/latest" | jq -r '.tag_name // empty') || return 1
  fi
  [[ -n $target ]] || { echo "$T_NAME: keine Version ermittelt"; return 1; }

  [[ -n $installed && ${installed#v} == "${target#v}" ]] && return 0
  last=$(cat "$STATE_DIR/notified-$T_NAME" 2>/dev/null || true)
  [[ $last == "$target" ]] && return 0

  # Notes aller Versionen zwischen installiert und Ziel, sonst nur die der Zielversion
  notes=""
  while IFS= read -r tag; do
    local v=${tag#v} lo=${installed#v} hi=${target#v}
    if [[ -n $lo ]]; then
      [[ $v != "$lo" && $(printf '%s\n' "$lo" "$v" "$hi" | sort -V | sed -n 2p) == "$v" ]] || continue
    else
      [[ $v == "$hi" ]] || continue
    fi
    notes+=$(jq -r --arg t "$tag" '.[] | select(.tag_name==$t) | .body // ""' <<<"$releases")$'\n'
  done < <(jq -r '.[] | select(.prerelease|not) | .tag_name' <<<"$releases")

  if [[ -n $installed ]] && ! jq -e --arg v "${installed#v}" \
      'any(.[]; (.tag_name|ltrimstr("v")) == $v)' <<<"$releases" >/dev/null; then
    note="⚠️ Installierte Version nicht in den letzten 50 Releases, Prüfung unvollständig."$'\n'
  fi

  hits=$(grep -iE "$BREAKING_KEYWORDS" <<<"$notes" | head -n 8 | cut -c1-160 || true)
  if [[ -z ${notes//[[:space:]]/} ]]; then
    note+="⚠️ Keine Release Notes lesbar. Bitte selbst prüfen."
  elif [[ -n $hits ]]; then
    note+="⚠️ Mögliche Breaking Changes:"$'\n'"$hits"
  else
    note+="Keine Stichwort-Treffer (ersetzt das Lesen nicht)."
  fi

  msg="📦 $T_NAME ($T_KIND $T_ID): ${installed:-?} → $target"$'\n'
  msg+="https://github.com/$T_REPO/releases/tag/$target"$'\n\n'"$note"
  local label="Update"
  [[ $T_KIND == vm ]] && label="Backup erstellen"
  offer codes approve "$label" "$msg" "$target" || return 1
  echo "$target" >"$STATE_DIR/notified-$T_NAME"   # erst nach erfolgreichem Versand
  echo "$(date -Is) $T_NAME: gemeldet $target"
}

# offer <Ordner> <Befehl> <Button> <Text> <Ziel>: Meldung mit Einmalcode-Button
offer() {
  local code expires actions
  code=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
  expires=$(($(date +%s) + CODE_TTL_HOURS * 3600))
  printf '%s %s %s\n' "$code" "$expires" "$5" >"$STATE_DIR/$1/$T_NAME"
  actions=$(jq -n --arg l "$3" --arg u "${NTFY_URL%/}/$TOPIC_CMD" \
    --arg b "$2 $T_NAME $code" --arg tok "$BUTTON_TOKEN" \
    '[{action:"http", label:$l, url:$u, method:"POST", body:$b, clear:true}
      + (if $tok == "" then {} else {headers:{Authorization:("Bearer "+$tok)}} end)]')
  send "$4" 4 "$actions"
}

# Apps ohne erkennbare GitHub-Version: regelmäßig ein Update anbieten
remind() {
  local f="$STATE_DIR/notified-$T_NAME"
  [[ -n $(find "$f" -mtime "-$REMIND_DAYS" 2>/dev/null) ]] && return 0
  offer codes approve "Update" "🔁 $T_NAME (LXC $T_ID, $T_SLUG): keine Version prüfbar. Update starten?" - || return 1
  echo reminder >"$f"
}

"$DIR/discover.sh" || { send "⚠️ Erkennung der LXCs/VMs fehlgeschlagen." 4; exit 1; }

while IFS='|' read -r name _; do
  find_target "$name" || continue
  updatable=1
  [[ $T_KIND == lxc && -z $T_SLUG ]] && updatable=0
  [[ $T_KIND == vm && $T_SLUG != haos ]] && updatable=0

  if ((!updatable)); then
    # nur einmal melden
    if [[ ! -e $STATE_DIR/seen-$T_NAME ]]; then
      send "ℹ️ Erkannt: $T_NAME ($T_KIND $T_ID). Kein automatisches Update möglich (kein Community-Script bzw. keine HAOS-VM, oder Container gestoppt)." \
        && : >"$STATE_DIR/seen-$T_NAME"
    fi
    continue
  fi

  if ! is_enrolled; then
    if [[ $AUTO_ENROLL == yes ]]; then
      enroll
    else
      [[ -n $(find "$STATE_DIR/enroll/$T_NAME" -mmin "-$((CODE_TTL_HOURS * 60))" 2>/dev/null) ]] && continue
      offer enroll enroll "Aufnehmen" "🆕 Neu erkannt: $T_NAME ($T_KIND $T_ID, $T_SLUG, Repo: ${T_REPO:-keins}). In Updates aufnehmen?" - \
        || { rm -f "$STATE_DIR/enroll/$T_NAME"; errors=$((errors + 1)); }
      continue
    fi
  fi
  check_one "$name" </dev/null || errors=$((errors + 1))
done <"$INVENTORY"

find "$STATE_DIR/logs" -type f -mtime +90 -delete
if ((errors)); then
  send "⚠️ Update-Check: $errors Ziel(e) konnten nicht geprüft werden. Log auf dem PVE-Host ansehen." 4
  exit 1
fi
echo "$(date -Is) Check fertig"
