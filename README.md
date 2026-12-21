# 📍 Mark-a-Spot – Proxmox-Installer

Ein-Klick-Installer für [Mark-a-Spot](https://github.com/civicpatches/mark-a-spot)
(GPL-2.0-or-later, UI MIT) auf Proxmox VE – im Stil der
[Proxmox VE Community Scripts](https://community-scripts.org).

**Mark-a-Spot** ist eine Open-Source-Plattform für **Bürger-Meldungen**
(Open311 GeoReport v2): Bürger melden Mängel mit Foto und Position auf einer
Karte (Nuxt-4-PWA), die Stadt bearbeitet sie im Drupal-11-Backend (Gin-Admin),
dazu kommen Open311-API/JSON:API, Multi-Jurisdiktion, Übersetzungen und
optionale Module (Moderation, Eskalation, KI-Fotoanalyse).

Der Installer baut auf das **offizielle, gepinnte Runtime-Image-Paar**
`markaspot/markaspot` + `markaspot/markaspot-nginx` (identischer sha-Tag,
env-getriebene `settings.php`) – **nicht** auf das veraltete Legacy-Compose
des Upstream-Repos – plus `mariadb:11` und `markaspot/markaspot-ui-base:v2.0.1`.

## Installation (Einzeiler, auf dem Proxmox-Host als root)

```bash
bash -c "$(wget --no-cache --no-cookies --header="Cache-Control: no-cache" -qLO - https://raw.githubusercontent.com/HatchetMan111/MarkAMaengelSpotServer/main/install/markaspot.sh)"
```

Das Script:

- erstellt einen **unprivilegierten LXC** (Default: 2 vCPU, 4 GB RAM, 12 GB Disk,
  Debian 13 bevorzugt, `nesting=1 keyctl=1`, `onboot=1`, Hostname `markaspot`,
  CT-ID automatisch ab 200, Storage automatisch: Thin-Pool nur mit 25 %/5 GB
  Reserve, sonst `dir`/`lvm`)
- installiert Docker CE + eigenes Compose unter `/opt/markaspot` mit
  **4 Services**: `db` (MariaDB 11), `drupal` (Runtime-Image, PHP-FPM),
  `nginx` (Runtime-Image, Port 8080→8080), `ui` (Nuxt-UI, Port 8081→3000);
  DB/Ports bleiben intern, nur die beiden Web-Ports sind im LAN erreichbar
- generiert `.env` mit Secrets (`DB_PASSWORD`, `DB_ROOT_PASSWORD`,
  `DRUPAL_HASH_SALT` (64 Zeichen), `GEOREPORT_API_KEY`, `DRUPAL_ADMIN_PASSWORD`)
  idempotent – ein `--update` erhält alle Werte
- führt die **Erstinstallation** über das Upstream-`start.sh -y` im Drupal-
  Container aus (Drupal 11 + Mark-a-Spot-Profil, Seeding, Gruppen/Rechte,
  Smoke-Tests, Sprache/Karte für die Stadt) und pinnt die ermittelte
  `JURISDICTION_ID` in die UI
- richtet **systemd** ein (`markaspot.service`, `Restart=always`,
  `ExecStartPre` synchronisiert `TRUSTED_HOSTS` mit der aktuellen CT-IP)
  → reboot-sicher
- verifiziert: Service aktiv, alle 4 Compose-Services, Bürger-UI (HTTP),
  Backend/nginx-health, Open311 `services.json`, Admin-Login, API-Key-Abruf

**URLs nach der Installation:**

| Dienst | URL | Zweck |
|---|---|---|
| Verwaltung/API | `http://<CT-IP>:8080` | Drupal-Admin (`/user/login`), Open311-API (`/georeport/v2/…`) |
| Bürger-UI | `http://<CT-IP>:8081` | Karte, Meldungen, Meldung erfassen (PWA) |

Login: `admin` / generiertes Passwort (wird am Ende angezeigt und steht in
`/opt/markaspot/.env` – nach dem ersten Login ändern). API-Key: `GEOREPORT_API_KEY`
in derselben `.env`.

### Optionen (hinter dem schließenden Anführungszeichen anhängen)

```bash
... " --id 210 --memory 6144 --rootfs 16
... " --ip 192.168.1.50/24 --gateway 192.168.1.1     # statische IP (empfohlen)
... " --port 8081 --backend-port 8080
... " --city "Köln" --country Germany --locale de_DE
... " --runtime-tag sha-<commit>-run-<id>-1          # Runtime-Pin überschreiben
... " --force                                         # bestehenden CT neu aufsetzen
```

Vollständige Liste: `... " --help`

## Ressourcen

| Lastprofil | vCPU | RAM | Disk |
|---|---|---|---|
| Test / kleine Kommune (Default) | 2 | 4096 MB + 2 GB Swap | 12 GB |
| Mehr Traffic / Bilder / KI-Module | 4 | 6144–8192 MB | 16–20 GB |

Die 4 Images brauchen gepullt ca. 520 MB (entpackt ~2 GB), dazu MariaDB,
Drupal-Dateien und Logs. Der erste Install läuft Composer-frei aus dem Image,
aber `drush site:install` mit allen Contrib-Modulen dauert einige Minuten.

## Update / Status / Deinstall

```bash
bash -c "$(wget --no-cache --no-cookies --header="Cache-Control: no-cache" -qLO - https://raw.githubusercontent.com/HatchetMan111/MarkAMaengelSpotServer/main/install/markaspot.sh)" -- --update
... " --status
... " --uninstall          # fragt nach; nicht-interaktiv zusätzlich --yes
```

- `--update` zieht die im Installer gepinnten Images, schreibt Compose/Pins neu,
  synchronisiert `TRUSTED_HOSTS`, startet den Stack neu, führt `drush updb`/`cr`
  aus und verifiziert – **.env, Datenbank und Dateien bleiben erhalten**.
- `--status` zeigt Container-/Service-/Stack-Zustand und prüft die HTTP-Endpunkte.
- `--uninstall` stoppt und löscht den Container (alle Daten weg).

## Produktiv einrichten

Der Installer liefert einen im LAN per HTTP erreichbaren Stack. Für den
produktiven Betrieb kommen Domain + HTTPS, korrekte Trusted-Hosts/Proxy-
Erkennung, Mailversand, Absicherung und Backups dazu. Die Beispiele nutzen
`CT-ID 200` und `10.120.1.150` – bitte die Werte der eigenen Installation
einsetzen.

### 1. Reverse Proxy mit TLS (empfohlen: zwei Hostnamen)

| Hostname (Beispiel) | Ziel | Zweck |
|---|---|---|
| `meldungen.stadt.example` | `http://<CT-IP>:8081` | Bürger-UI (PWA) |
| `verwaltung.stadt.example` | `http://<CT-IP>:8080` | Drupal-Admin (`/user/login`), Open311-API |

DNS für beide Hostnamen auf den Reverse Proxy zeigen lassen. Caddy-Beispiel
(automatisches Let's-Encrypt-TLS, z. B. auf einem kleinen LXC/VM im LAN):

```caddyfile
meldungen.stadt.example {
    reverse_proxy 10.120.1.150:8081
}

verwaltung.stadt.example {
    reverse_proxy 10.120.1.150:8080
}
```

Mit nginx analog `proxy_pass http://10.120.1.150:8081;` bzw. `:8080` und
mindestens diesen Headern:

```nginx
proxy_set_header Host $host;
proxy_set_header X-Forwarded-Proto https;
proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
```

Die Ports 8080/8081 des CT sollten nur vom Reverse Proxy erreichbar sein
(Firewall/Proxmox-Firewall); MariaDB bleibt ohnehin im internen Docker-Netz.

### 2. `.env` im Container anpassen

Im CT (`pct enter <CT-ID>`, dann `nano /opt/markaspot/.env`) ergänzen:

```dotenv
# Produktiv-Domains (werden an TRUSTED_HOSTS angehängt)
EXTRA_TRUSTED_HOSTS=verwaltung.stadt.example,meldungen.stadt.example
# Öffentlicher Host der Bürger-UI (wird als X-Forwarded-Host an Drupal geschickt)
NUXT_CANONICAL_HOST=meldungen.stadt.example
# Reverse-Proxy-IP(s) UND Docker-Netz der UI (siehe unten)
MARKASPOT_TRUSTED_PROXY_CIDRS=192.168.178.10,172.18.0.0/16

# Echter Mailversand (sonst Mailpit-Fallback, das im Stack nicht läuft)
MARKASPOT_MAIL_MODE=production
SMTP_HOST=smtp.stadt.example
SMTP_PORT=587
SMTP_FROM=markaspot@stadt.example
SMTP_USER=markaspot@stadt.example
SMTP_PASSWORD=<smtp-passwort>
```

- `EXTRA_TRUSTED_HOSTS`: `sync-env-ip.sh` (systemd `ExecStartPre`) baut
  `TRUSTED_HOSTS` bei jedem Start aus CT-IP + Hostname + `localhost,127.0.0.1`
  + diesen Extras neu. **`TRUSTED_HOSTS` selbst nicht manuell ändern** – es
  wird beim nächsten Start überschrieben.
- `NUXT_CANONICAL_HOST`: öffentlicher UI-Host; die Nuxt-UI sendet ihn als
  `X-Forwarded-Host` an Drupal (sonst intern `nginx`).
- `MARKASPOT_TRUSTED_PROXY_CIDRS`: Komma-getrennte IPs/CIDRs aller
  TLS-Reverse-Proxys **plus** das Docker-Netz der UI-Container. Das Netz
  ermitteln:
  ```bash
  pct exec <CT-ID> -- docker network inspect markaspot_internal \
    --format '{{(index .IPAM.Config 0).Subnet}}'
  ```
  (typisch `172.18.0.0/16`). Nur dann akzeptiert der Runtime-nginx die
  `X-Forwarded-*`-Header von Reverse Proxy und UI; sonst bleiben Redirects
  und absolute URLs bei `http://` bzw. beim falschen Host.
- `MARKASPOT_MAIL_MODE=production` + `SMTP_*`: nur mit exakt diesem Modus
  nutzt der Container den angegebenen SMTP-Server (z. B. für Passwort-Reset
  und Benachrichtigungen). Ohne ihn gilt der Mailpit-Fallback auf
  `mailpit:1025`, das nicht Teil des Stacks ist → Mails kommen nicht an.

Änderungen anwenden (`ExecStartPre` synchronisiert `TRUSTED_HOSTS`, Compose
startet geänderte Container neu):

```bash
pct exec <CT-ID> -- systemctl restart markaspot
```

Prüfen:

```bash
pct exec <CT-ID> -- grep -E '^(TRUSTED_HOSTS|EXTRA_TRUSTED_HOSTS|MARKASPOT_TRUSTED_PROXY_CIDRS|NUXT_CANONICAL_HOST)=' /opt/markaspot/.env
```

Danach `https://verwaltung.stadt.example/user/login` und
`https://meldungen.stadt.example` öffnen: Login/Redirects müssen auf
`https://` bleiben, die UI muss Inhalte laden. Testweise eine Meldung anlegen
und eine Passwort-Reset-Mail auslösen (SMTP prüfen).

### 3. Absicherung

- Admin-Passwort nach dem ersten Login in Drupal ändern; Root-Passwort im CT
  per `passwd` ändern; `/opt/markaspot/.env` bleibt `chmod 600` (root).
- Firewall: nur 80/443 des Reverse Proxys öffentlich; 8080/8081 nur für die
  Proxy-IP. Wenn die Verwaltung nicht öffentlich sein soll, `verwaltung…`
  per VPN/IP-Allowlist schützen oder am Proxy nur `/georeport/` nach außen
  lassen und `/admin`/`/user` intern halten.
- Open311-API-Key (`GEOREPORT_API_KEY` in `.env`) bei Verdacht oder
  Personalwechsel rotieren, Stack neu starten und Clients aktualisieren.
- Drupal-Benutzer auf nötige Rollen beschränken; Moderation/KI-Module
  (`markaspot_vision`/`markaspot_ai`, opt-in) nur bei Bedarf aktivieren.
- Rechtliches/Datenschutz: Impressum und Datenschutzerklärung als
  Drupal-Seiten pflegen, Löschkonzept für Meldungen/Fotos festlegen,
  Auftragsverarbeitung mit dem Hosting-Anbieter klären.

### 4. Backups

- **Empfohlen:** Proxmox-Backup (vzdump/PBS) des CT, z. B.:
  ```bash
  vzdump <CT-ID> --mode snapshot --compress zstd --storage <backup-storage>
  ```
  Enthält `/opt/markaspot/.env` und die Docker-Volumes (`db_data`,
  `markaspot_files`, `markaspot_private`). Restore regelmäßig testen.
- Optional logischer DB-Dump (auf dem PVE-Host):
  ```bash
  pct exec <CT-ID> -- sh -c 'set -a; . /opt/markaspot/.env; docker exec -e MYSQL_PWD="$DB_ROOT_PASSWORD" markaspot-db-1 mariadb-dump -uroot --single-transaction drupal' > markaspot-db.sql
  ```
- Vor jedem `--update` Backup/Snapshot anlegen. `--update` erhält `.env`,
  Datenbank und Dateien; `pct destroy` löscht sie.

### 5. Updates und Monitoring

- **Update:** denselben Einzeiler mit `-- --update` ausführen (siehe oben);
  vorher Backup, danach Health-Checks/Status prüfen.
- **Status:** `... -- --status` über den Einzeiler.
- **Logs:** `pct exec <CT-ID> -- journalctl -u markaspot -f` oder
  `pct exec <CT-ID> -- docker compose --project-directory /opt/markaspot logs -f`.
- **Health/Monitoring:** `http://<CT-IP>:8080/nginx-health` (Backend),
  `http://<CT-IP>:8081/` (UI) von innen/Reverse Proxy überwachen; bei Bedarf
  Uptime-Check auf die öffentlichen URLs setzen.
- **Ressourcen:** Für produktiven Betrieb eher 4 vCPU / 6–8 GB RAM /
  16–20 GB Disk einplanen (`... " --cores 4 --memory 8192 --rootfs 20`).

### Go-Live-Checkliste

1. Statische IP oder DHCP-Reservierung für den CT setzen (sonst URL-/Trusted-Host-Wechsel).
2. Reverse Proxy, DNS und TLS für beide Hostnamen einrichten.
3. `.env` setzen (`EXTRA_TRUSTED_HOSTS`, `NUXT_CANONICAL_HOST`, `MARKASPOT_TRUSTED_PROXY_CIDRS`, SMTP) und `systemctl restart markaspot`.
4. Admin-/Root-Passwörter ändern, Firewall einschränken.
5. Backup einrichten und Restore testen.
6. Impressum/Datenschutz und ggf. Moderation in Drupal einrichten.
7. Testmeldung über UI/Open311 anlegen; Mailversand (Passwort-Reset) prüfen.

## Bekannte Stolpersteine

- **Docker-in-LXC:** braucht `nesting=1,keyctl=1` (setzt der Installer). Bei
  Last/Produktion lieber mehr RAM geben als RAM knapp halten (Pull-Spitzen).
- **Legacy-Compose nicht verwenden:** Das `docker-compose.yml` im Upstream-Repo
  bind-mountet das Repo über das Image; im Repo fehlt `settings.php` (gitignored)
  und `start.sh` überspringt im Docker-Prod-Pfad die Erzeugung → frischer Start
  scheitert. Außerdem liest die UI dort den API-Key nicht (start.sh schreibt
  nur `.ddev/.env`). Dieser Installer nutzt deshalb das Runtime-Image-Paar mit
  eigener Compose-Datei und selbst erzeugten Secrets.
- **Backend-Port muss 8080 bleiben:** Der Runtime-nginx lauscht intern auf
  8080 und meldet `X-Forwarded-Port: 8080` an Drupal; Drupal baut Absolute-
  URLs und Login-Redirects damit. Bei einem anderen Host-Port (z. B. 8081)
  zeigen Login-Weiterleitungen und JSON:API-Links auf den falschen Port.
  Deshalb ist das Backend fest auf 8080 und die Bürger-UI auf 8081.
- **Trusted Hosts / IP-Wechsel:** Drupal akzeptiert nur Hosts aus
  `TRUSTED_HOSTS` (= CT-IP, Hostname, localhost). Der Installer synchronisiert
  die IP beim Start; trotzdem eine **statische IP oder DHCP-Reservierung**
  empfehlen, sonst ändern sich URLs nach einem Lease-Wechsel.
- **Stadt/Karte:** `--city`, `--country`, `--locale` wirken bei der
  Erstinstallation (Geocoding via Nominatim → Kartenzentrum, Profilname,
  Sprache). Ohne Internet/DNS fällt `start.sh` auf Köln-Koordinaten zurück.
- **Erster Start:** `start.sh -y` installiert das Profil inkl. Seed-Daten und
  Smoke-Tests; das dauert je nach Host einige Minuten – nicht abbrechen.
- **Mail:** Der Runtime-Container nutzt standardmäßig den Mailpit-Fallback
  (`MARKASPOT_MAIL_MODE=mailpit` → Host `mailpit:1025`, nicht enthalten).
  Für echten Mailversand siehe „Produktiv einrichten“ (`MARKASPOT_MAIL_MODE=production`,
  `SMTP_HOST`, `SMTP_PORT`, `SMTP_FROM`, `SMTP_USER`, `SMTP_PASSWORD`).
- **Reverse Proxy/TLS:** Nicht `TRUSTED_HOSTS` direkt bearbeiten – Domains in
  `EXTRA_TRUSTED_HOSTS` eintragen; dazu `NUXT_CANONICAL_HOST` und
  `MARKASPOT_TRUSTED_PROXY_CIDRS` (inkl. UI-Docker-Netz) wie unter
  „Produktiv einrichten“ beschrieben setzen.
- **KI-/Zusatzmodule:** `markaspot_vision`/`markaspot_ai` usw. sind opt-in
  (OPENAI_API_KEY bzw. `MARKASPOT_EXTRA_MODULES`); nicht Teil des Basis-Installs.

## Sicherheitshinweis

- Vorher Backup/Snapshot der bestehenden CTs/VMs bzw. PVE-Konfiguration.
- Der Container ist **unprivileged**; nur die Ports 8080 (Backend/API) und
  8081 (UI) sind im LAN erreichbar, MariaDB bleibt im internen Docker-Netz.
- Generierte Passwörter stehen in `/opt/markaspot/.env` (chmod 600, root) –
  Admin-Passwort nach dem ersten Login ändern, Root-PW nur bei Bedarf nutzen.
- Keine pauschale Freigabe ins Internet; für öffentliche Bürger-Nutzung HTTPS,
  Datenschutz/Impressum und Moderation (opt-in Module) einplanen.

## Hinweise zur Erstinstallation (Live-Erfahrung)

- **Frische Installation hat 0 Meldungen:** Das Profil seedet Kategorien (11),
  Status, Seiten und Gruppen, aber keine `service_request`-Inhalte. Die
  `start.sh`-Smoke-Tests melden deshalb `GeoReport Requests: no requests
  accessible` und `Database: no service requests found` – das ist Upstream-
  Verhalten, kein Installationsfehler. Über die Bürger-UI (/report) oder die
  Open311-API lassen sich sofort Meldungen anlegen.
- **`Could not generate session cookie`:** Das Upstream-Hilfsskript
  `get-drupal-session.sh` ist DDEV-only (`drush` aus dem PATH); im Container
  wird es nur gewarnt und ist für den Betrieb nicht nötig.
- **JSON:API `node--page` & Profil-Hook:** Im Docker-Installpfad bricht der
  Upstream-`install`-Hook des Profils mit „Nuxt JSON:API allowlist is
  incomplete: node--page" ab (im `markaspot_install.log`), wodurch u. a. die
  JSON:API-Ressource `node--page` fehlt (UI-Startseite zeigte „Failed to load
  content") und das per `--account-pass` gesetzte Admin-Passwort nicht greift.
  Der Installer zieht fehlende Ressourcen aus `markaspot_nuxt/config/optional`
  nach und setzt das Admin-Passwort explizit auf den generierten Wert
  (beides idempotent, mit `pw-ok`-Prüfung).

## Tests / Verifikation

- Mock-Harness: `bash harness/run.sh` (Argumente, Storage-/Template-Wahl,
  Install/Update/Status/Uninstall-Pfade mit gemockter PVE-/Docker-Umgebung).
- Mobile-/UI-Check: `BASE_URL=http://<CT-IP>:8081 python3 harness/ui_check.py`
  (Playwright, 320–430 px, kein horizontales Scrollen, Inputs ≥ 16 px).
- Live-Test auf Proxmox VE: siehe Nachweis unten.

## Live-Test-Nachweis (2026-12-21)

Getestet auf **ProxSmartHome** (Proxmox VE `9.1.1`, Kernel `6.17.2-2-pve`,
Host `10.120.1.11`) mit dem **veröffentlichten Einzeiler**. Frischinstallation,
Admin-Login, Mobil-Check, Reboot und erster Update-/Status-Lauf: Stand `a7e98ad`
(v1.0.0, Raw-URL HTTP 200, Installer-sha256
`1bd82b0286cfbdbb611924fa900e7442ef5ecb6e5844457b469609dd0c23fe8a`).
Nach Ergänzung des Produktiv-Setups (`EXTRA_TRUSTED_HOSTS`, Proxy-/SMTP-Env-
Durchreichung) Update und Status erneut über die Raw-URL: Stand `bc5bc4e`
(v1.1.0, Installer-sha256
`2e64a637963ab985174ab1da2859218649afd69ab7cd9c71a65c7b81a9882091`):

| Schritt | Ergebnis |
|---|---|
| Frischinstallation (`--force`) über Raw-URL | Exit 0; CT `200` (`markaspot`), Template `debian-13-standard_13.6-1_amd64.tar.zst`, 2 vCPU / 4096 MB / 2048 MB Swap / 12 GB (`local`), IP `10.120.1.150`; Log: `✔ Admin-Passwort gesetzt und geprüft (pw-ok)`, `✔ JSON:API-Ressourcen nachgezogen: imported=1 node--page`, `✔ JURISDICTION_ID=1`, `✔ Service markaspot läuft`, `Compose-Services laufen (db, drupal, nginx, ui)`, UI `:8081` und Backend `:8080` HTTP 200, `services.json` liefert Kategorien, `/user/login` erreichbar |
| Admin-Login (Playwright/Chromium) | `http://10.120.1.150:8080/user/login` → eingeloggt, `/user/1?check_logged_in=1`, Titel `admin \| Drupal`, Admin-Toolbar sichtbar |
| Mobil-/UI-Check (`harness/ui_check.py`) | 0 Probleme gegen `http://10.120.1.150:8081`; Home + `/report` bei 320/360/375/390/414/430 px, Titel `Köln`, kein horizontales Scrollen, Inputs ≥ 16 px, keine Page-Errors |
| Reboot (`pct reboot 200`) | `onboot: 1`; `systemctl is-active markaspot` = `active`; alle 4 Compose-Services `Up`/`healthy`; IP unverändert `10.120.1.150`; `.env`-sha256 unverändert (`b05db608…2616`); Backend `/nginx-health` und UI HTTP 200 |
| Update über denselben Einzeiler (`-- --update`) | Exit 0; `✔ Drupal ist bereits installiert (bootstrap: Successful)` (kein Reinstall); `✔ Update abgeschlossen – Daten (MariaDB-Volume, Drupal-Dateien) blieben erhalten`; `.env`-sha256 unverändert; 4 `node--page`-Seiten weiter vorhanden; UI/Backend/API HTTP 200 |
| Status über denselben Einzeiler (`--status`) | Exit 0; Service aktiv, Stack `db/drupal/nginx/ui running`, UI/Backend/`services.json` HTTP 200 |
| Update/Env-Durchreichung (v1.1.0, `bc5bc4e`) | Exit 0; Drupal- und UI-Container mit neuer Compose-Datei neu erstellt, `.env`-sha256 unverändert (`b05db608…2616`), kein Reinstall; `MARKASPOT_TRUSTED_PROXY_CIDRS`/`MARKASPOT_MAIL_MODE`/`SMTP_*` kommen im Drupal-Container an, `NUXT_CANONICAL_HOST` in der UI; `sync-env-ip.sh` mit `EXTRA_TRUSTED_HOSTS` getestet (`TRUSTED_HOSTS=…,verwaltung.example.de,meldungen.example.de`); Endpunkte HTTP 200 |

Hinweis zur Testumgebung: Der Host lief während des Tests unter hoher Last
(Load ~20–25, viel I/O-Wait). Dadurch dauerten erste Kaltaufrufe von UI/API
teils 10–30 s; nach dem Warm-up antworteten die Endpunkte in ~0,1–2 s. Die
Wartezeiten von Installer und Tests sind darauf ausgelegt. Die Warnung
`GeoReport-API mit API-Key lieferte keine Meldungen` ist bei einer frischen
Installation erwartbar (0 Seed-Meldungen, siehe oben).
