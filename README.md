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
  Für echten Mailversand SMTP/`MARKASPOT_MAIL_MODE=production` in der
  Drupal-Umgebung konfigurieren (siehe Upstream `docs/runtime-images.md`).
- **Reverse Proxy/TLS:** Für HTTPS davor `MARKASPOT_TRUSTED_PROXY_CIDRS` (CIDR
  des Proxys) und `DRUPAL_TRUSTED_HOST` (Domain) in `/opt/markaspot/.env`
  setzen; die UI-URLs in Drupal ggf. anpassen.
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
- Live-Test auf Proxmox VE: siehe unten (wird nach dem Lauf ergänzt).

_Live-Test-Nachweis folgt nach dem Lauf auf ProxSmartHome._
