#!/usr/bin/env bash
# Als root auf dem PVE-Host im Ordner mit den Dateien ausführen
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "Bitte als root ausführen"; exit 1; }
src=$(cd "$(dirname "$0")" && pwd); dst=/opt/semi-auto-updates

apt-get install -y curl jq

systemctl stop semi-update-listener 2>/dev/null || true
if [[ -d $dst ]]; then cp -a "$dst" "$dst.bak-$(date +%Y%m%d-%H%M%S)"; fi
install -d -m 700 "$dst" /var/lib/semi-auto-updates
install -m 700 "$src"/{lib.sh,discover.sh,check-updates.sh,update.sh,listener.sh} "$dst/"

# Alte config (anderes Format) wird ersetzt, vorhandene Topics bleiben erhalten
if ! grep -q '^CONFIG_VERSION=2' "$dst/config.sh" 2>/dev/null; then
  old=$(grep -E '^(TOPIC_ALERT|TOPIC_CMD|NTFY_URL|NTFY_TOKEN|BUTTON_TOKEN|GITHUB_TOKEN)=' "$dst/config.sh" 2>/dev/null || true)
  install -m 600 "$src/config.sh" "$dst/config.sh"
  while IFS= read -r line; do
    [[ -n $line && $line != *homeupdate-* && $line != *CHANGE_ME* ]] || continue
    key=${line%%=*}
    KEY="$key" LINE="$line" awk 'index($0, ENVIRON["KEY"]"=")==1 {print ENVIRON["LINE"]; next} {print}' \
      "$dst/config.sh" >"$dst/config.tmp" && cat "$dst/config.tmp" >"$dst/config.sh" && rm "$dst/config.tmp"
  done <<<"$old"
  for v in TOPIC_ALERT TOPIC_CMD; do
    sed -i "s/^$v=\"CHANGE_ME\"/$v=\"pve-$(od -An -N12 -tx1 /dev/urandom | tr -d ' \n')\"/" "$dst/config.sh"
  done
fi
chown -R root:root "$dst"

cat >/etc/cron.d/semi-auto-updates <<CRON
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
0 9 * * * root $dst/check-updates.sh >>/var/log/semi-auto-updates-check.log 2>&1
CRON

cat >/etc/systemd/system/semi-update-listener.service <<UNIT
[Unit]
Description=Update-Freigaben per ntfy
Wants=network-online.target
After=network-online.target

[Service]
ExecStart=$dst/listener.sh
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable semi-update-listener

echo
echo "1) $dst/config.sh prüfen (optional: Health-URLs, Ausnahmen)"
grep -E '^TOPIC_(ALERT|CMD)=' "$dst/config.sh"
echo "2) Alert-Topic in der ntfy-App abonnieren"
echo "3) systemctl start semi-update-listener"
echo "4) $dst/check-updates.sh"
