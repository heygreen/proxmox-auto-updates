# Halbautomatische Updates für Proxmox VE

Die Skripte suchen täglich nach neuen Versionen und melden sie per [ntfy](https://ntfy.sh) aufs Handy. Ein Update startet erst, wenn du den Button drückst.

> **Stand:** Getestet mit simulierten Proxmox-Befehlen, noch nicht auf einem echten Host. Beginne mit einem unkritischen Container.

## So funktioniert es

1. **Erkennen:** Alle LXCs und VMs des Nodes werden gesucht.
2. **Aufnehmen:** Jedes neue, updatefähige Ziel gibst du einmal frei.
3. **Melden:** Bei einer neuen Version erhältst du eine Nachricht mit Hinweisen aus den Release Notes.
4. **Freigeben:** Du drückst den Button.
5. **Sichern und aktualisieren:** Backup auf den PBS `wilhelm`, dann Update.
6. **Prüfen:** Du erhältst das Ergebnis des Health-Checks.

| Ziel | Verhalten |
|---|---|
| Community-Script-LXC mit GitHub-Version | Update-Button bei neuer Version |
| Community-Script-LXC ohne erkennbare Version | Update-Angebot alle 30 Tage |
| Home-Assistant-OS-VM | Bei neuer HA-Core-Version: **nur Backup**, Update in der HA-Oberfläche |
| Andere LXCs und VMs | Einmalige Info, keine Updates |

## Voraussetzungen

- Proxmox VE mit Root-Zugriff auf die Shell
- Ein in PVE aktiver Backup-Storage (hier: `wilhelm`)
- Die ntfy-App auf dem Handy
- Für die HA-Erkennung: QEMU Guest Agent in der VM

## 1. Installieren

Kopiere `proxmox-auto-updates-v2.zip` auf den PVE-Host und führe aus:

```bash
apt install -y unzip
unzip proxmox-auto-updates-v2.zip -d semi-updates
cd semi-updates
bash install.sh
```

Notiere die beiden angezeigten Topics:

- `TOPIC_ALERT`: Hier kommen die Meldungen an.
- `TOPIC_CMD`: Hierhin gehen die Befehle.

Behandle beide Namen wie Passwörter.

## 2. Konfigurieren

```bash
nano /opt/semi-auto-updates/config.sh
```

Für den Start reicht es, `BACKUP_STORAGE` zu prüfen.

| Einstellung | Bedeutung | Standard |
|---|---|---|
| `BACKUP_STORAGE` | Ziel der Backups | `wilhelm` |
| `IGNORE_IDS` | IDs, die ignoriert werden, z. B. `(105 900)` | leer |
| `HEALTH_URLS` | Adresse für den Health-Check je ID | nur „läuft“ |
| `REPO_OVERRIDES` | GitHub-Repo von Hand setzen | leer |
| `AUTO_ENROLL` | Neue Ziele ohne Rückfrage aufnehmen | `no` (empfohlen) |
| `REMIND_DAYS` | Abstand für Apps ohne Version | `30` |
| `CODE_TTL_HOURS` | Gültigkeit eines Buttons in Stunden | `48` |
| `HEALTH_TRIES`, `HEALTH_WAIT` | Anzahl und Pause der Prüfversuche | `40`, `15` s |

Beispiel für Health-Checks (`{IP}` wird automatisch ersetzt, die Klammern gehören zum vorhandenen Block):

```bash
declare -A HEALTH_URLS=(
  [101]="http://{IP}:2283/api/server/ping"
  [102]="http://{IP}:7575"
)
```

## 3. ntfy einrichten

1. Öffne die ntfy-App.
2. Abonniere das `TOPIC_ALERT`.
3. Erlaube Benachrichtigungen.

### Optional, aber sicherer: eigener ntfy-Server

Auf ntfy.sh kann jeder mitlesen, der den Topic-Namen kennt. Mit eigenem Server setzt du in der `server.yml` `auth-default-access: deny-all` und legst getrennte Benutzer an (Topic-Namen ersetzen):

```bash
ntfy user add pve
ntfy access pve TOPIC_ALERT write-only
ntfy access pve TOPIC_CMD read-only
ntfy user add button
ntfy access button TOPIC_CMD write-only
ntfy user add handy
ntfy access handy TOPIC_ALERT read-only
ntfy access handy TOPIC_CMD write-only
ntfy token add pve      # -> NTFY_TOKEN
ntfy token add button   # -> BUTTON_TOKEN
```

Trage `NTFY_URL` und beide Tokens in die `config.sh` ein. In der App meldest du dich als `handy` an.

## 4. Starten und erster Lauf

```bash
systemctl start semi-update-listener
/opt/semi-auto-updates/check-updates.sh
```

1. Du erhältst je neuem Ziel eine Meldung mit **Aufnehmen**.
2. Tippe bei den gewünschten Zielen auf den Button.
3. Danach wird sofort auf Updates geprüft.

Kontrolliere, ob alle Gäste richtig erkannt wurden:

```bash
cat /var/lib/semi-auto-updates/inventory
```

## 5. Zeitplan der Benachrichtigungen einstellen

`install.sh` richtet eine tägliche Prüfung um 9 Uhr ein.

```bash
nano /etc/cron.d/semi-auto-updates
```

Ändere nur die ersten fünf Felder der letzten Zeile:

| Zeitplan | Eintrag |
|---|---|
| Täglich 9:00 | `0 9 * * *` |
| Täglich 18:30 | `30 18 * * *` |
| Samstags 10:00 | `0 10 * * 6` |
| Am 1. des Monats 9:00 | `0 9 1 * *` |

Die Änderung gilt automatisch. **Hinweis:** Ein erneuter Lauf von `install.sh` setzt den Zeitplan auf 9 Uhr zurück.

Jede Version wird nur einmal gemeldet. Mit `retry <Name>` forderst du die Meldung erneut an.

## 6. Updates durchführen

1. Lies die Meldung und bei Warnungen die verlinkten Release Notes.
2. Tippe auf **Update**.
3. Warte auf das Ergebnis.

| Meldung | Bedeutung | Was tun |
|---|---|---|
| ✅ | Update und Check erfolgreich | nichts |
| ↩️ | Fehlgeschlagen, Backup zurückgespielt | Log prüfen |
| ⏭️ | Übersprungen | Log prüfen |
| ⚠️ / ❌ | Problem, Restore nicht bestätigt | Dienst und Log sofort prüfen |

Updates starten **nie** ohne deinen Tastendruck.

## Befehle

Sende diese Texte an `TOPIC_CMD`:

| Befehl | Wirkung |
|---|---|
| `status` | Läuft der Listener? |
| `list` | Erkannte Ziele (✅ = aufgenommen) |
| `check <Name>` | Health-Check ausführen |
| `retry <Name>` | Offenes Update erneut melden |

Über die ntfy-App oder per Shell (mit eigenem Server zusätzlich `-u handy` und die Server-Adresse):

```bash
curl -d "list" https://ntfy.sh/DEIN_TOPIC_CMD
```

## Backup prüfen

Teste vor dem ersten Update einen Restore auf eine freie ID:

```bash
pvesm list wilhelm
pct restore 999 <Backup-Volume-ID> --storage local-lvm
pct set 999 --delete net0   # vermeidet IP-Konflikte
pct start 999
pct stop 999 && pct destroy 999
```

Prüfe vor `destroy` die ID. Bind-Mounts und Mountpoints ohne `backup=1` sind **nicht** im Backup.

## Fehlersuche

| Was | Befehl |
|---|---|
| Listener | `journalctl -u semi-update-listener -n 50` |
| Laufendes oder letztes Update | `journalctl -u semi-update-job -n 50` |
| Tägliche Prüfung | `tail -n 50 /var/log/semi-auto-updates-check.log` |
| Update-Logs | `ls -lt /var/lib/semi-auto-updates/logs` |

- **Keine Meldung:** Topic abonniert? Führe `check-updates.sh` von Hand aus.
- **Button reagiert nicht:** `systemctl restart semi-update-listener`, dann `status` senden.
- **GitHub-Abfrage fehlgeschlagen:** Eventuell Rate-Limit, setze `GITHUB_TOKEN`.
- **LXC „kein Update möglich“:** Container starten und Prüfung wiederholen.

## Deinstallieren

```bash
systemctl disable --now semi-update-listener
rm /etc/systemd/system/semi-update-listener.service /etc/cron.d/semi-auto-updates
rm -r /opt/semi-auto-updates /var/lib/semi-auto-updates
systemctl daemon-reload
```

## Grenzen

- Nur Gäste des lokalen Nodes werden erkannt.
- Bei HAOS wird nur die Core-Version überwacht.
- Die Stichwortsuche in Release Notes ersetzt das Lesen nicht.
- Das Community-Update-Skript lädt Code aus dem Internet und führt ihn als root aus.
