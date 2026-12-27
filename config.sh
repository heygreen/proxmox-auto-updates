#!/usr/bin/env bash
# Zentrale Konfiguration. Muss root gehören und Modus 600 haben (enthält Tokens).

NTFY_URL="https://ntfy.sh"          # besser: eigener ntfy-Server mit ACLs
TOPIC_ALERT="CHANGE_ME"             # install.sh setzt zufällige Namen ein
TOPIC_CMD="CHANGE_ME"

# Nur für ntfy mit Zugriffsschutz, sonst leer lassen
NTFY_TOKEN=""        # Token des PVE-Hosts: Alert schreiben, Cmd lesen
BUTTON_TOKEN=""      # eigener Token, der NUR auf TOPIC_CMD schreiben darf
GITHUB_TOKEN=""      # optional, gegen das GitHub-Rate-Limit

BACKUP_STORAGE="wilhelm"
CODE_TTL_HOURS=48    # so lange ist ein Update-Button gültig

CONFIG_VERSION=2

# LXCs und VMs dieses Nodes werden automatisch erkannt. Alles Folgende ist optional.
IGNORE_IDS=()              # z. B. (105 900)
AUTO_ENROLL="no"           # "yes" = neue Ziele ohne Freigabe aufnehmen (nicht empfohlen)
REMIND_DAYS=30             # Apps ohne GitHub-Version: Update-Angebot alle X Tage

# Health-URL je ID. {IP} wird durch die erkannte IP ersetzt. Ohne Eintrag: nur "läuft".
declare -A HEALTH_URLS=(
  # [101]="http://{IP}:2283/api/server/ping"
  # [102]="http://{IP}:7575"
)
# Nur falls die Erkennung des GitHub-Repos nicht passt: [103]="owner/repo"
declare -A REPO_OVERRIDES=()

HEALTH_TRIES=40      # 40 x 15 s = ca. 10 Minuten oder mehr
HEALTH_WAIT=15

BREAKING_KEYWORDS="breaking|migration|migrate|deprecat|action required|manual|incompatible"
