#!/usr/bin/env bash
# =============================================================================
#  📍 Mark-a-Spot – One-Click-Installer (Proxmox VE)
#  https://github.com/HatchetMan111/MarkAMaengelSpotServer
#
#  Erstellt einen unprivilegierten LXC-Container und installiert darin
#  Mark-a-Spot (https://github.com/civicpatches/mark-a-spot): die
#  Open-Source-Plattform für Bürger-Meldungen (Open311 GeoReport v2) –
#  Drupal 11 Backend (PHP-FPM, MariaDB 11) + entkoppeltes Nuxt-4-Frontend
#  (MapLibre, PWA). Nach dem Vorbild der Proxmox VE Community Scripts.
#
#  Architektur im Container: Docker CE + eigenes Compose auf das offizielle,
#  gepinnte Runtime-Image-Paar markaspot/markaspot + markaspot/markaspot-nginx
#  (identischer unveränderlicher sha-Tag, env-getriebene settings.php), dazu
#  MariaDB 11 und die Base-UI markaspot/markaspot-ui-base:v2.0.1.
#  Das mitgelieferte docker-compose.yml des Upstream-Repos ist der alte
#  Legacy-/Dev-Stack (bind-mountet das Repo, settings.php fehlt) und wird
#  bewusst NICHT verwendet.
#
#  Ports im LAN:
#    8080 = Drupal-Admin + Open311-API – Verwaltung/Backend (Runtime-nginx
#           lauscht intern auf 8080 und meldet genau diesen Port an Drupal)
#    8081 = Bürger-UI (Nuxt, PWA)      – der Link für Bürger
#
#  Installation (auf dem Proxmox-Host als root):
#    bash -c "$(wget --no-cache --no-cookies --header="Cache-Control: no-cache" -qLO - https://raw.githubusercontent.com/HatchetMan111/MarkAMaengelSpotServer/main/install/markaspot.sh)"
#
#  Mit Optionen (direkt hinter dem schließenden Anführungszeichen):
#    ... " --id 210 --memory 6144 --port 8081 --backend-port 8080
#    ... " --ip 192.168.1.50/24 --gateway 192.168.1.1
#    ... " --city "Köln" --country Germany --locale de_DE
#
#  Update / Deinstall / Status / Debug:
#    ... " --update | --uninstall | --status | --debug
# =============================================================================

# shellcheck disable=SC1111  # deutsche Anführungszeichen („…“) sind Absicht
set -Eeuo pipefail

# ── Defaults ────────────────────────────────────────────────────────────────
INSTALLER_VERSION="1.1.0"   # wird am Anfang ausgegeben – hilft bei Fehlersuche
# shellcheck disable=SC2034  # Anzeigename (Doku/Konsistenz mit anderen Installern)
APP_NAME="Mark-a-Spot"
APP_SLUG="markaspot"
UPSTREAM_OWNER="civicpatches"
UPSTREAM_REPO="mark-a-spot"
APP_DIR="/opt/markaspot"

# Gepinnte Images. Runtime-Paar = Drupal-Runtime + passendes nginx-Image mit
# IDENTISCHEM sha-Tag (Docs: runtime-images.md – Deployments pinnen das Paar).
# Datenstand: 11.9.x-dev Commit 5430485 vom 2026-11-22 (Drupal 11.4.13,
# PHP 8.4.28, nginx 1.30.7, Sicherheits-Updates SA-CORE-2026-017/018).
RUNTIME_COMMIT="5430485"
RUNTIME_DATE="2026-11-22"
RUNTIME_TAG="sha-5430485213d89aba19f905d5ede50617f3ecb3b9-run-45030123653-1"
UI_IMAGE_TAG="v2.0.1"          # markaspot/markaspot-ui-base (Base Edition)
MARIADB_IMAGE="mariadb:11"     # wie im Upstream-Compose

ID_SCAN_START=200              # automatische CT-ID-Suche beginnt hier
CT_HOSTNAME="markaspot"
CT_STORAGE=""                  # leer = automatische Wahl (Thin-Pool mit Reserve, sonst dir)
CT_ROOTFS=12                   # GB – 4 Images (~2 GB entpackt) + DB + Dateien
CT_CORES=2                     # vCPU – Drupal + MariaDB + Nuxt-UI
CT_MEMORY=4096                 # MB – PHP-FPM + DB + Node-UI + Docker; Pull-Spitzen
CT_SWAP=2048                   # MB Puffer
CT_BRIDGE="vmbr0"
CT_IP="dhcp"
CT_GATEWAY=""                  # nur bei statischer IP nötig, z. B. 192.168.1.1
CT_PASSWORD=""                 # leer = automatisch generieren
CT_SSHKEY=""                   # Pfad ODER URL zu einer Public-Key-Datei (optional)
SSH_KEY_FILE=""                # aufgelöste Key-Datei für pct create
BACKEND_PORT=8080              # Drupal-Admin + Open311-API im LAN (muss 8080
                               # sein: der Runtime-nginx lauscht auf 8080 und
                               # meldet X-Forwarded-Port 8080 an Drupal – mit
                               # einem anderen Host-Port zeigten Absolute-URLs
                               # und Login-Redirects auf den falschen Port)
UI_PORT=8081                   # Bürger-UI (Nuxt) im LAN
UI_PORT_SET=false
BACKEND_PORT_SET=false

# Erste Installation: Stadt für Karte/Geocoding/Profil (per --city etc. änderbar;
# auf --update ohne Flag werden gespeicherte Werte NICHT überschrieben).
CITY_DEFAULT="Koln"
COUNTRY_DEFAULT="Germany"
LOCALE_DEFAULT="de_DE"
CITY=""; CITY_SET=false
COUNTRY=""; COUNTRY_SET=false
LOCALE=""; LOCALE_SET=false

CT_ID=""
UNINSTALL=false
UPDATE=false
STATUS_CHECK=false
FORCE_RECREATE=false
ASSUME_YES=false

TMP_DIR=""
LOG_FILE="/tmp/${APP_SLUG}-installer-$(date +%Y%m%d-%H%M%S).log"
# shellcheck disable=SC2016  # Absicht: Literal, das zum Ausgeben gedacht ist
ONE_LINER='bash -c "$(wget --no-cache --no-cookies --header="Cache-Control: no-cache" -qLO - https://raw.githubusercontent.com/HatchetMan111/MarkAMaengelSpotServer/main/install/markaspot.sh)"'

# ── Farben & Logging ───────────────────────────────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
BLUE='\033[0;34m'; CYAN='\033[0;36m'; NC='\033[0m'; BOLD='\033[1m'

info()  { echo -e "${BLUE}ℹ${NC}  $1"; }
ok()    { echo -e "${GREEN}✔${NC}  $1"; }
warn()  { echo -e "${YELLOW}⚠${NC}  $1"; }
err()   { echo -e "${RED}✘${NC}  $1" >&2; }
die()   { err "$1"; exit 1; }
header(){ echo -e "\n${CYAN}${BOLD}━━━ $1 ━━━${NC}"; }

# ── Vollständiges Log mitschneiden ─────────────────────────────────────────
mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null || true
exec > >(tee "$LOG_FILE") 2>&1

# ── Cleanup & Fehlerkette ──────────────────────────────────────────────────
cleanup() {
    if [[ -n "${TMP_DIR:-}" && -d "$TMP_DIR" ]]; then
        rm -rf "$TMP_DIR"
    fi
}
trap cleanup EXIT

on_error() {
    local ec=$1 line=$2 cmd=$3
    err "Installationsfehler – Exit-Code ${ec} in Zeile ${line}"
    err "Fehlgeschlagener Befehl: ${cmd}"
    if [[ -f "$LOG_FILE" ]]; then
        info "Letzte Logzeilen (${LOG_FILE}):"
        tail -n 20 "$LOG_FILE" | sed 's/^/    /' || true
    fi
    if [[ -n "${CT_ID:-}" ]] && pct status "$CT_ID" &>/dev/null; then
        info "Container-Logs (Setup + Docker):"
        pct exec "$CT_ID" -- sh -c '
            tail -n 40 /var/log/markaspot-setup.log 2>/dev/null
            echo "--- docker compose ps -a ---"
            docker compose --project-directory /opt/markaspot ps -a 2>/dev/null || true
            echo "--- docker compose logs (letzte 25 Zeilen) ---"
            docker compose --project-directory /opt/markaspot logs --tail 25 2>/dev/null || true
            echo "--- journalctl -u markaspot -u docker ---"
            journalctl -u markaspot --no-pager 2>/dev/null | tail -n 10 || true
            journalctl -u docker --no-pager 2>/dev/null | tail -n 10 || true
        ' 2>/dev/null | sed 's/^/    /' || true
        info "Container $CT_ID wurde NICHT gelöscht – Inspektion: pct enter $CT_ID"
        info "Aufräumen: pct stop $CT_ID && pct destroy $CT_ID --purge"
    fi
    info "Vollständiges Log: $LOG_FILE"
    info "Neu ausführen mit vollem bash -x-Trace (exakter Befehl):"
    echo "    ${ONE_LINER} --debug"
    exit "$ec"
}
trap 'on_error $? $LINENO "$BASH_COMMAND"' ERR

# ── Debug-Modus (voller bash -x-Trace) ─────────────────────────────────────
if [[ "${1:-}" == "--debug" || "$0" == "--debug" ]]; then
    set -x
fi

# ── Hilfsfunktionen ────────────────────────────────────────────────────────
ct_exists() {
    if pct list 2>/dev/null | awk '{print $NF}' | grep -qx "${1:-}"; then
        return 0
    fi
    return 1
}

find_free_id() {
    local id="$ID_SCAN_START"
    while pct list 2>/dev/null | awk '{print $1}' | grep -qx "$id" \
        || (command -v qm >/dev/null 2>&1 && qm list 2>/dev/null | awk 'NR>1 {print $1}' | grep -qx "$id"); do
        id=$((id + 1))
    done
    echo "$id"
}

find_ct_id_by_hostname() {
    pct list 2>/dev/null | awk -v h="$CT_HOSTNAME" '$NF==h {print $1; exit}'
}

get_ct_ip() {
    # Grube (pipefail): bei pct-exec-Fehlschlag stirbt die Substitution –
    # deshalb || true INNERHALB von $(). Bei statischer IP direkt nutzen.
    local ct_id="$1"
    if [[ "$CT_IP" != "dhcp" ]]; then
        echo "${CT_IP%%/*}"
        return 0
    fi
    pct exec "$ct_id" -- hostname -I 2>/dev/null | awk '{print $1}' || true
    return 0
}

wait_for_ct_network() {
    local id="$1" tries=0 ip=""
    info "Warte auf Netzwerk im Container (DHCP) ..."
    while true; do
        ip=$(pct exec "$id" -- hostname -I 2>/dev/null | awk '{print $1}' || true)
        if [[ -n "$ip" ]]; then
            ok "Container-IP: $ip"
            return 0
        fi
        tries=$((tries + 1))
        if [[ $tries -ge 60 ]]; then
            err "Container hat nach 60 s keine IP bekommen."
            info "Prüfe: pct exec $id -- ip a   und DHCP am Bridge-Interface ($CT_BRIDGE)"
            return 1
        fi
        sleep 1
    done
}

verify_ct_dns() {
    # 3 Erfolge in Folge verlangen (DHCP-DNS ist im Zielnetz unzuverlässig),
    # sonst Fallback-Nameserver + dhclient-Hook (chattr +i geht im
    # unprivilegierten LXC nicht).
    local id="$1" ok_count=0 tries=0
    info "Prüfe DNS im Container (3x hintereinander) ..."
    while true; do
        if pct exec "$id" -- getent hosts get.docker.com >/dev/null 2>&1; then
            ok_count=$((ok_count + 1))
            if [[ $ok_count -ge 3 ]]; then
                ok "DNS im Container funktioniert (3x bestätigt)"
                return 0
            fi
        else
            ok_count=0
        fi
        tries=$((tries + 1))
        if [[ $tries -ge 10 ]]; then
            break
        fi
        sleep 2
    done
    local host_ns ns_list
    host_ns=$(grep -h '^nameserver' /etc/resolv.conf 2>/dev/null | awk '{print $2}' | grep -v '^127\.' | head -1 || true)
    ns_list="1.1.1.1 8.8.8.8 9.9.9.9"
    if [[ -n "$host_ns" ]]; then
        ns_list="$host_ns $ns_list"
    fi
    warn "DNS im Container defekt – schreibe Fallback-Nameserver ($ns_list) nach /etc/resolv.conf"
    pct exec "$id" -- sh -c "printf 'nameserver %s\n' $ns_list > /etc/resolv.conf"
    pct exec "$id" -- bash -c 'mkdir -p /etc/dhcp/dhclient-enter-hooks.d && printf "make_resolv_conf() { :; }\n" > /etc/dhcp/dhclient-enter-hooks.d/no-dns'
    if pct exec "$id" -- getent hosts get.docker.com >/dev/null 2>&1; then
        ok "DNS-Fallback aktiv und gegen DHCP-Überschreiben geschützt – Auflösung funktioniert"
        return 0
    fi
    die "DNS im Container weiterhin ohne Funktion (auch mit Fallback).\n  Prüfe: pct exec $id -- cat /etc/resolv.conf && pct exec $id -- ping -c2 1.1.1.1\n  Firewall/Router: ausgehende DNS-Anfragen (Port 53) am Bridge-Netz erlauben."
}

ensure_ct_running() {
    local ct_id="$1"
    local state
    state=$(pct status "$ct_id" 2>/dev/null || echo "unknown")
    state="${state#status: }"
    if [[ "$state" == *"running"* ]]; then
        return 0
    fi
    warn "Container $ct_id läuft nicht (Status: ${state}) – starte ihn ..."
    if ! pct start "$ct_id" 2>&1 | tail -2; then
        die "Container $ct_id konnte nicht gestartet werden.\n  Manuell prüfen: pct start $ct_id && pct status $ct_id"
    fi
    info "Warte auf Netzwerk des Containers ..."
    local i ip=""
    for i in $(seq 1 60); do
        ip=$(pct exec "$ct_id" -- hostname -I 2>/dev/null | tr -d ' \n' || true)
        if [[ -n "$ip" ]]; then
            ok "Container läuft (IP: ${ip%% *})"
            return 0
        fi
        sleep 1
    done
    die "Container $ct_id hat nach 60 s keine IP (Bridge/Netz prüfen: pct exec $ct_id -- ip a)"
}

host_arch() {
    # Host-Arch auf Template-Suffixe mappen – auf x86_64 darf NIE ein arm64-
    # Template gewählt werden (auch wenn es die neuere Version trägt).
    case "$(uname -m 2>/dev/null || echo "unbekannt")" in
        x86_64)         echo "amd64" ;;
        aarch64|arm64)  echo "arm64" ;;
        *)              echo "" ;;
    esac
}

verify_ct_started() {
    # `pct create --start 1` kann Exit 0 liefern, obwohl der Start scheitert
    # (z. B. Architektur-Mismatch des Templates) – Status explizit prüfen.
    local id="$1" state out=""
    state=$(pct status "$id" 2>/dev/null | awk '{print $2}' || true)
    if [[ "$state" == "running" ]]; then
        ok "Container $id läuft (Status: running)"
        return 0
    fi
    warn "Container $id läuft NICHT (Status: ${state:-unbekannt}) – 'pct create --start 1' hat es nicht gestartet."
    info "Start-Versuch mit vollständiger Fehlerausgabe:"
    out=$(pct start "$id" 2>&1 || true)
    while IFS= read -r line; do
        echo "    $line"
    done <<< "$out"
    if pct status "$id" 2>/dev/null | grep -q 'status: running'; then
        warn "Container $id läuft nach manuellem pct start – fahre fort."
        return 0
    fi
    die "Container $id startet nicht.\n  pct start sagte: ${out:-<keine Ausgabe>}\n  Häufigste Ursache: Template-Architektur ≠ Host-Architektur ($(uname -m) → $(host_arch || echo unbekannt)) – bitte melden.\n  Manuell prüfen: pct start $id && pct status $id && journalctl -u pveproxy -n 50"
}

# ── Storage: Thin-Pools zuerst, aber nur mit Reserve ───────────────────────
select_storage() {
    if [[ -n "$CT_STORAGE" ]]; then
        pvesm status --content rootdir 2>/dev/null | awk 'NR>1 {print $1}' \
            | grep -qx "$CT_STORAGE" || {
                die "Storage '$CT_STORAGE' existiert nicht oder unterstützt kein rootdir."
            }
        warn "Storage '${CT_STORAGE}' explizit vorgegeben – Platz/Reserve selbst geprüft?"
        return 0
    fi

    local -a rows=()
    mapfile -t rows < <(pvesm status --content rootdir 2>/dev/null | LC_ALL=C awk '
        NR==1 { kib = ($0 ~ /KiB/) ? 1 : 0; next }
        $3 != "active" { next }
        {
            total = $4
            avail = $(NF-1)
            div = kib ? 1048576 : 1073741824
            printf "%s %s %.1f %.1f\n", $1, $2, total / div, avail / div
        }')

    local thin_pick="" thin_pick_avail="" other_pick="" other_pick_avail=""
    local row name type total_gb avail_gb reserve_gb fits
    for row in "${rows[@]}"; do
        read -r name type total_gb avail_gb <<< "$row"
        case "$type" in
            lvmthin|zfspool|btrfs)
                # Thin-Pool nur wählen, wenn nach der Disk mind. 25 % (min. 5 GB) frei bleiben.
                reserve_gb=$(LC_ALL=C awk -v t="$total_gb" 'BEGIN { r = t + 0; r = r * 0.25; if (r < 5) r = 5; printf "%.1f", r }')
                fits=$(LC_ALL=C awk -v a="$avail_gb" -v d="$CT_ROOTFS" -v r="$reserve_gb" \
                    'BEGIN { a += 0; d += 0; r += 0; print (a - d >= r) ? "1" : "0" }')
                ((fits)) && [[ -z "$thin_pick" ]] && { thin_pick="$name"; thin_pick_avail="$avail_gb"; }
                ;;
            dir|lvm)
                fits=$(LC_ALL=C awk -v a="$avail_gb" -v d="$CT_ROOTFS" 'BEGIN { a += 0; d += 0; print (a >= d) ? "1" : "0" }')
                ((fits)) && [[ -z "$other_pick" ]] && { other_pick="$name"; other_pick_avail="$avail_gb"; }
                ;;
        esac
    done

    if [[ -n "$thin_pick" ]]; then
        CT_STORAGE="$thin_pick"
        info "Storage automatisch gewählt: ${CT_STORAGE} (Thin-Pool, ${thin_pick_avail} GB frei)"
    elif [[ -n "$other_pick" ]]; then
        CT_STORAGE="$other_pick"
        info "Storage automatisch gewählt: ${CT_STORAGE} (${other_pick_avail} GB frei)"
        info "Hinweis: Thin-Pool hatte nicht genug Platz/Reserve – daher ${CT_STORAGE}."
    else
        die "Kein Storage hat genug freien Platz für ${CT_ROOTFS} GB (Thin-Pool zusätzlich mit 25 %/min. 5 GB Reserve).\n  pvesm status prüfen, aufräumen, kleineres Disk wählen oder STORAGE explizit setzen."
    fi
}

# ── Argumente parsen ───────────────────────────────────────────────────────
parse_args() {
    # Grube (bash -c): `bash -c "$(wget -qLO - URL)" --id 5` belegt das ERSTE
    # Argument nach dem Script-String mit $0, nicht $1 – die Option würde
    # still geschluckt. Fallback: startet $0 mit "-", ist es eine Option.
    local args=("$@")
    if [[ "$0" == "--" ]]; then
        # `bash -c "$(wget ...)" -- --force`: bash setzt $0 auf "--" und die
        # eigentlichen Optionen stehen in $1.. – "--" darf keine Option sein.
        :
    elif [[ "$0" == -* ]]; then
        args=("$0" "$@")
    fi
    local i=0
    while [[ $i -lt ${#args[@]} ]]; do
        case "${args[$i]}" in
            --)             i=$((i+1)) ;;
            --id)           CT_ID="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --hostname)     CT_HOSTNAME="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --storage)      CT_STORAGE="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --rootfs)       CT_ROOTFS="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --cores)        CT_CORES="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --memory)       CT_MEMORY="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --swap)         CT_SWAP="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --bridge)       CT_BRIDGE="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --ip)           CT_IP="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --gateway)      CT_GATEWAY="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --password)     CT_PASSWORD="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --sshkey)       CT_SSHKEY="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --port)         UI_PORT="${args[$((i+1))]:-}"; UI_PORT_SET=true; i=$((i+2)) ;;
            --backend-port) BACKEND_PORT="${args[$((i+1))]:-}"; BACKEND_PORT_SET=true; i=$((i+2)) ;;
            --city)         CITY="${args[$((i+1))]:-}"; CITY_SET=true; i=$((i+2)) ;;
            --country)      COUNTRY="${args[$((i+1))]:-}"; COUNTRY_SET=true; i=$((i+2)) ;;
            --locale)       LOCALE="${args[$((i+1))]:-}"; LOCALE_SET=true; i=$((i+2)) ;;
            --runtime-tag)  RUNTIME_TAG="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --force)        FORCE_RECREATE=true; i=$((i+1)) ;;
            --yes|-y)       ASSUME_YES=true; i=$((i+1)) ;;
            --update)       UPDATE=true; i=$((i+1)) ;;
            --uninstall)    UNINSTALL=true; i=$((i+1)) ;;
            --status)       STATUS_CHECK=true; i=$((i+1)) ;;
            --debug)        set -x; i=$((i+1)) ;;
            --help|-h)      print_help; exit 0 ;;
            *) die "Unbekannte Option: ${args[$i]}  (--help zeigt alle Optionen)" ;;
        esac
    done

    # ── Validierung (Werte landen teils in .env / Compose-Config) ──────────
    if ! [[ "$UI_PORT" =~ ^[0-9]+$ ]] || [[ "$UI_PORT" -lt 1 || "$UI_PORT" -gt 65535 ]]; then
        die "Ungültiger Port: '$UI_PORT' (1–65535 erwartet, z. B. --port 8081)"
    fi
    if ! [[ "$BACKEND_PORT" =~ ^[0-9]+$ ]] || [[ "$BACKEND_PORT" -lt 1 || "$BACKEND_PORT" -gt 65535 ]]; then
        die "Ungültiger Backend-Port: '$BACKEND_PORT' (1–65535 erwartet, z. B. --backend-port 8080)"
    fi
    if [[ "$UI_PORT" == "$BACKEND_PORT" ]]; then
        die "UI-Port und Backend-Port dürfen nicht gleich sein (beide $UI_PORT)."
    fi
    if ! [[ "$RUNTIME_TAG" =~ ^[A-Za-z0-9._-]+$ ]]; then
        die "Ungültiger Runtime-Tag: '$RUNTIME_TAG' (erlaubt: A-Z a-z 0-9 . _ -)"
    fi
    if [[ -n "$CT_ID" ]] && { ! [[ "$CT_ID" =~ ^[0-9]+$ ]] || [[ "$CT_ID" -lt 100 || "$CT_ID" -gt 999999999 ]]; }; then
        die "Ungültige CT-ID: '$CT_ID' (numerisch, 100–999999999)"
    fi
    if ! [[ "$CT_HOSTNAME" =~ ^[a-z0-9][a-z0-9-]{0,62}$ ]]; then
        die "Ungültiger Hostname: '$CT_HOSTNAME' (lowercase, a-z0-9-, max. 63 Zeichen)"
    fi
    local num name
    for name in CT_CORES CT_MEMORY CT_SWAP CT_ROOTFS; do
        num="${!name}"
        if ! [[ "$num" =~ ^[0-9]+$ ]] || [[ "$num" -lt 1 ]]; then
            die "Ungültiger Wert für ${name}: '$num' (positive Zahl erwartet)"
        fi
    done
    local val opt lower
    for opt in CITY COUNTRY LOCALE; do
        val="${!opt}"
        lower="${opt,,}"
        if [[ -n "$val" ]]; then
            case "$val" in
                *$'\n'*|*$'\r'*|*"'"*|*'"'*|*'\'*|*'$'*|*'`'*)
                    die "Ungültiger Wert für --${lower}: Anführungszeichen, Backslash, \$ und Zeilenumbrüche sind nicht erlaubt." ;;
            esac
            if [[ ${#val} -gt 80 ]]; then
                die "Wert für --${lower} ist zu lang (max. 80 Zeichen)."
            fi
        fi
    done
}

print_help() {
    cat <<'EOF'
📍 Mark-a-Spot – Proxmox-Installer (Open311-Bürger-Meldeplattform, Drupal 11 + Nuxt)

Installation:   bash -c "$(wget --no-cache --no-cookies --header="Cache-Control: no-cache" -qLO - https://raw.githubusercontent.com/HatchetMan111/MarkAMaengelSpotServer/main/install/markaspot.sh)"

Optionen (hinter dem schließenden Anführungszeichen anhängen, z. B. ... " --id 210):
  --id ID            Container-ID (Default: nächste freie ab 200)
  --hostname NAME    Container-Hostname (Default: markaspot)
  --storage NAME     Storage für rootfs (Default: automatisch – Thin-Pool nur
                     mit Reserve, sonst dir/lvm)
  --rootfs GB        Disk-Größe (Default: 12 – 4 Docker-Images + DB + Dateien)
  --cores N          vCPUs (Default: 2)
  --memory MB        RAM (Default: 4096 – PHP-FPM + MariaDB + Nuxt-UI + Docker)
  --swap MB          Swap (Default: 2048)
  --bridge BR        Netzwerk-Bridge (Default: vmbr0)
  --ip CIDR          Statt DHCP, z. B. 192.168.1.50/24 (+ --gateway 192.168.1.1)
                     Empfohlen: feste IP / DHCP-Reservierung, weil die CT-IP in
                     Drupals Trusted-Hosts steht (wird beim Start synchronisiert).
  --gateway GW       Gateway für statische IP
  --password PW      Root-Passwort des Containers (Default: automatisch generiert)
  --sshkey PFAD      Public-Key-Datei oder URL – ssh-key-Login als root im CT
  --port PORT        Bürger-UI-Port im LAN (Default: 8081)
  --backend-port P   Drupal-Admin/API-Port im LAN (Default: 8080 – muss 8080
                     bleiben, sonst zeigen Drupals Absolute-URLs/Login-Redirects
                     auf den falschen Port; der Runtime-nginx lauscht auf 8080)
  --city NAME        Stadt für Karte/Geocoding/Profil (Default: Köln)
  --country NAME     Land für Geocoding (Default: Germany)
  --locale CODE      Locale für Profil/Sprache (Default: de_DE)
  --runtime-tag TAG  Mark-a-Spot-Runtime-Image-Tag überschreiben (Paar Drupal+nginx,
                     Default: sha-5430485…-run-45030123653-1)
  --force            Vorhandenen Container mit gleichem Hostname löschen und neu anlegen
  --yes / -y         Rückfragen überspringen (z. B. bei --uninstall)
  --update           Bestehende Installation aktualisieren (Daten/.env bleiben erhalten)
  --uninstall        Container stoppen und löschen (ALLE Daten gehen verloren!)
  --status           Status anzeigen
  --debug            Vollständiges bash -x-Trace

  Modus:  Install (Default) / --update / --uninstall / --status / --debug
EOF
}

# ── In-Container-Setup-Script (idempotent) ─────────────────────────────────
# ACHTUNG: QUOTETER Heredoc ('INNEREOF') – nichts wird vom HOST-Script expandiert.
# Alle Werte (Ports, Pins, Secrets) kommen als Umgebungsvariablen via
# `pct exec -- env …` in den Container.
write_inner_script() {
    cat > "$TMP_DIR/setup-inner.sh" <<'INNEREOF'
#!/usr/bin/env bash
# =============================================================================
# Mark-a-Spot In-Container-Setup (idempotent – safe für Update & Re-Run)
# Variablen via env: APP_DIR, UI_PORT, BACKEND_PORT, RUNTIME_TAG, RUNTIME_COMMIT,
#   RUNTIME_DATE, RUNTIME_REPO, UI_IMAGE_TAG, MARIADB_IMAGE, INSTALLER_VERSION,
#   INSTALL_MODE (install|update), HOST_DNS,
#   CITY_IN, COUNTRY_IN, LOCALE_IN, APPLY_CITY, APPLY_COUNTRY, APPLY_LOCALE,
#   APPLY_PORTS (0|1)
# =============================================================================
set -Eeuo pipefail
trap 'echo "✘ Setup-Fehler: exit $? in Zeile $LINENO: $BASH_COMMAND" >&2' ERR
export DEBIAN_FRONTEND=noninteractive
export LC_ALL=C

err(){ echo "✘ $1" >&2; }
ok(){ echo "✔ $1"; }
warn(){ echo "⚠ $1"; }
step(){ echo "→ $1"; }
die(){ err "$1"; exit 1; }

: "${APP_DIR:?APP_DIR fehlt (env)}"
: "${UI_PORT:?UI_PORT fehlt (env)}"
: "${BACKEND_PORT:?BACKEND_PORT fehlt (env)}"
: "${RUNTIME_TAG:?RUNTIME_TAG fehlt (env)}"
: "${RUNTIME_COMMIT:?RUNTIME_COMMIT fehlt (env)}"
: "${RUNTIME_DATE:?RUNTIME_DATE fehlt (env)}"
: "${RUNTIME_REPO:?RUNTIME_REPO fehlt (env)}"
: "${UI_IMAGE_TAG:?UI_IMAGE_TAG fehlt (env)}"
: "${MARIADB_IMAGE:?MARIADB_IMAGE fehlt (env)}"
: "${INSTALLER_VERSION:?INSTALLER_VERSION fehlt (env)}"
: "${INSTALL_MODE:?INSTALL_MODE fehlt (env)}"

gen_hex() {
    local bytes="${1:-24}"
    if command -v openssl >/dev/null 2>&1; then
        openssl rand -hex "$bytes"
    else
        od -An -N"$bytes" -tx1 /dev/urandom | tr -d ' \n'
    fi
}

# Stadt/Land/Locale kommen base64-kodiert an (pct exec ersetzt sonst
# Nicht-ASCII-Zeichen durch U+FFFD – Live-Grube Köln → K<FFFD><FFFD>ln).
CITY_IN="$(printf '%s' "${CITY_IN_B64:-}" | base64 -d 2>/dev/null || true)"
COUNTRY_IN="$(printf '%s' "${COUNTRY_IN_B64:-}" | base64 -d 2>/dev/null || true)"
LOCALE_IN="$(printf '%s' "${LOCALE_IN_B64:-}" | base64 -d 2>/dev/null || true)"

step "curl sicherstellen (nacktes Debian-Template hat KEIN curl)"
if ! command -v curl >/dev/null 2>&1; then
    apt-get update -qq
    apt-get install -y -qq curl ca-certificates >/dev/null
fi

step "DNS festschreiben (DHCP-DNS des Netzes ist unzuverlässig)"
mkdir -p /etc/dhcp/dhclient-enter-hooks.d
printf '# Mark-a-Spot: resolv.conf nicht von DHCP überschreiben lassen\nmake_resolv_conf() { :; }\n' > /etc/dhcp/dhclient-enter-hooks.d/no-dns
{
    printf 'domain home.arpa\nsearch home.arpa\n'
    printf 'nameserver %s\n' "${HOST_DNS:-1.1.1.1}"
    printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\nnameserver 9.9.9.9\n'
} > /etc/resolv.conf

step "Docker installieren / prüfen"
if ! command -v docker >/dev/null 2>&1; then
    curl -fsSL --retry 3 "https://get.docker.com" -o /tmp/get-docker.sh
    sh /tmp/get-docker.sh >/dev/null 2>&1 || sh /tmp/get-docker.sh
else
    echo "    Docker bereits vorhanden: $(docker --version 2>/dev/null || echo 'unbekannt')"
fi
if ! docker compose version >/dev/null 2>&1; then
    die "docker compose (v2-Plugin) fehlt – get.docker.com hätte es installieren müssen.\n  Debug: docker --version; ls /usr/libexec/docker/cli-plugins/"
fi
systemctl enable docker >/dev/null 2>&1 || true
if ! docker info >/dev/null 2>&1; then
    systemctl start docker
    for _ in $(seq 1 30); do
        if docker info >/dev/null 2>&1; then break; fi
        sleep 1
    done
    docker info >/dev/null 2>&1 || die "Docker-Daemon startet nicht.\n  Debug: journalctl -u docker -e"
fi

mkdir -p "$APP_DIR"
step "Compose-Datei schreiben (Runtime-Image-Paar + MariaDB + Nuxt-UI)"
cat > "$APP_DIR/docker-compose.yaml" <<'COMPEOF'
name: markaspot

services:
  db:
    image: ${MARIADB_IMAGE}
    restart: unless-stopped
    environment:
      MARIADB_DATABASE: ${DB_NAME}
      MARIADB_USER: ${DB_USER}
      MARIADB_PASSWORD: ${DB_PASSWORD}
      MARIADB_ROOT_PASSWORD: ${DB_ROOT_PASSWORD}
    volumes:
      - db_data:/var/lib/mysql
    healthcheck:
      test: ["CMD", "healthcheck.sh", "--connect", "--innodb_initialized"]
      interval: 5s
      timeout: 5s
      retries: 30
      start_period: 30s
    networks:
      - internal

  drupal:
    image: ${DRUPAL_IMAGE}
    restart: unless-stopped
    depends_on:
      db:
        condition: service_healthy
    environment:
      DB_HOST: db
      DB_PORT: "3306"
      DB_NAME: ${DB_NAME}
      DB_USER: ${DB_USER}
      DB_PASSWORD: ${DB_PASSWORD}
      DRUPAL_HASH_SALT: ${DRUPAL_HASH_SALT}
      DRUPAL_TRUSTED_HOST: ${TRUSTED_HOSTS}
      FRONTEND_HOSTS: ${TRUSTED_HOSTS}
      GEOREPORT_API_KEY: ${GEOREPORT_API_KEY}
      MARKASPOT_TRUSTED_PROXY_CIDRS: ${MARKASPOT_TRUSTED_PROXY_CIDRS:-}
      MARKASPOT_MAIL_MODE: ${MARKASPOT_MAIL_MODE:-}
      SMTP_HOST: ${SMTP_HOST:-}
      SMTP_PORT: ${SMTP_PORT:-}
      SMTP_FROM: ${SMTP_FROM:-}
      SMTP_USER: ${SMTP_USER:-}
      SMTP_PASSWORD: ${SMTP_PASSWORD:-}
      MARKASPOT_CRON_ENABLED: "true"
      MARKASPOT_CRON_INTERVAL: "900"
    volumes:
      - markaspot_files:/app/data/web/sites/default/files
      - markaspot_private:/app/data/private
    networks:
      - internal

  nginx:
    image: ${NGINX_IMAGE}
    restart: unless-stopped
    depends_on:
      - drupal
    ports:
      - "${BACKEND_PORT}:8080"
    volumes:
      - markaspot_files:/app/data/web/sites/default/files:ro
    networks:
      - internal

  ui:
    image: ${UI_IMAGE}
    restart: unless-stopped
    depends_on:
      - nginx
    ports:
      - "${UI_PORT}:3000"
    environment:
      NUXT_API_BASE: "http://nginx:8080"
      NUXT_GEOREPORT_API_BASE: "http://nginx:8080"
      GEOREPORT_API_KEY: ${GEOREPORT_API_KEY}
      NUXT_CANONICAL_HOST: ${NUXT_CANONICAL_HOST:-}
      NUXT_PUBLIC_JURISDICTION_ID: "${JURISDICTION_ID}"
      NUXT_JURISDICTION_ID: "${JURISDICTION_ID}"
    networks:
      - internal

networks:
  internal:
    driver: bridge

volumes:
  db_data:
  markaspot_files:
  markaspot_private:
COMPEOF
cd "$APP_DIR"

dotenv_get() {
    local key=$1 line
    [[ -f .env ]] || { return 0; }
    while IFS= read -r line || [[ -n "$line" ]]; do
        case "$line" in
            "$key"=*) printf '%s' "${line#*=}"; return 0 ;;
        esac
    done < .env
    return 0
}
dotenv_set() {
    local key=$1 value=$2 tmp=".env.tmp.$$" line updated=false
    if [[ -f .env ]]; then
        while IFS= read -r line || [[ -n "$line" ]]; do
            case "$line" in
                "$key"=*) printf '%s=%s\n' "$key" "$value"; updated=true ;;
                *) printf '%s\n' "$line" ;;
            esac
        done < .env > "$tmp"
        if [[ "$updated" != "true" ]]; then
            printf '%s=%s\n' "$key" "$value" >> "$tmp"
        fi
    else
        printf '%s=%s\n' "$key" "$value" > "$tmp"
    fi
    mv -f "$tmp" .env
    chmod 600 .env
}

step ".env erzeugen/prüfen (Secrets bleiben bei Update erhalten)"
touch .env
chmod 600 .env
# Installer-verwaltete Werte (Pins/Ports werden bei --update aktualisiert)
dotenv_set MARIADB_IMAGE "$MARIADB_IMAGE"
dotenv_set DRUPAL_IMAGE "markaspot/markaspot:${RUNTIME_TAG}"
dotenv_set NGINX_IMAGE "markaspot/markaspot-nginx:${RUNTIME_TAG}"
dotenv_set UI_IMAGE "markaspot/markaspot-ui-base:${UI_IMAGE_TAG}"
if [[ -z "$(dotenv_get UI_PORT)" || "${APPLY_PORTS:-0}" == "1" ]]; then
    dotenv_set UI_PORT "$UI_PORT"
fi
if [[ -z "$(dotenv_get BACKEND_PORT)" || "${APPLY_PORTS:-0}" == "1" ]]; then
    dotenv_set BACKEND_PORT "$BACKEND_PORT"
fi
dotenv_set DB_NAME "drupal"
dotenv_set DB_USER "drupal"
if [[ -z "$(dotenv_get DB_PASSWORD)" ]]; then
    dotenv_set DB_PASSWORD "$(gen_hex 24)"
    echo "    DB_PASSWORD erzeugt"
fi
if [[ -z "$(dotenv_get DB_ROOT_PASSWORD)" ]]; then
    dotenv_set DB_ROOT_PASSWORD "$(gen_hex 24)"
    echo "    DB_ROOT_PASSWORD erzeugt"
fi
if [[ -z "$(dotenv_get DRUPAL_HASH_SALT)" ]]; then
    dotenv_set DRUPAL_HASH_SALT "$(gen_hex 32)"
    echo "    DRUPAL_HASH_SALT erzeugt (64 Zeichen)"
fi
if [[ -z "$(dotenv_get GEOREPORT_API_KEY)" ]]; then
    dotenv_set GEOREPORT_API_KEY "$(gen_hex 16)"
    echo "    GEOREPORT_API_KEY erzeugt"
fi
if [[ -z "$(dotenv_get DRUPAL_ADMIN_PASSWORD)" ]]; then
    dotenv_set DRUPAL_ADMIN_PASSWORD "$(gen_hex 12)"
    echo "    DRUPAL_ADMIN_PASSWORD erzeugt"
fi
if [[ -z "$(dotenv_get CITY)" || "${APPLY_CITY:-0}" == "1" ]]; then
    dotenv_set CITY "${CITY_IN:-Köln}"
fi
if [[ -z "$(dotenv_get COUNTRY)" || "${APPLY_COUNTRY:-0}" == "1" ]]; then
    dotenv_set COUNTRY "${COUNTRY_IN:-Germany}"
fi
if [[ -z "$(dotenv_get LOCALE)" || "${APPLY_LOCALE:-0}" == "1" ]]; then
    dotenv_set LOCALE "${LOCALE_IN:-de_DE}"
fi
if [[ -z "$(dotenv_get JURISDICTION_ID)" ]]; then
    dotenv_set JURISDICTION_ID ""
fi
chmod 600 .env

step "IP-Sync-Script schreiben (TRUSTED_HOSTS = CT-IP + Hostname + localhost)"
cat > "${APP_DIR}/sync-env-ip.sh" <<'SYNCEOF'
#!/usr/bin/env bash
# Hält TRUSTED_HOSTS in .env mit der aktuellen CT-IP synchron (Drupal-
# Trusted-Host-Liste). Läuft vor jedem Stack-Start (systemd ExecStartPre)
# und beim Erst-Install.
set -euo pipefail
SELF_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
cd "$SELF_DIR"
IP=$(ip -4 addr show eth0 scope global 2>/dev/null | awk '/inet /{print $2; exit}' | cut -d/ -f1 || true)
[[ -n "$IP" ]] || { echo "markaspot-sync: keine globale IPv4 an eth0 – TRUSTED_HOSTS unverändert"; exit 0; }
HOST=$(hostname 2>/dev/null || echo markaspot)
EXTRA=$(sed -n 's/^EXTRA_TRUSTED_HOSTS=//p' .env 2>/dev/null | head -1 || true)
WANT="${IP},${HOST},localhost,127.0.0.1${EXTRA:+,$EXTRA}"
CUR=$(sed -n 's/^TRUSTED_HOSTS=//p' .env 2>/dev/null | head -1 || true)
if [[ "$CUR" == "$WANT" ]]; then
    echo "markaspot-sync: TRUSTED_HOSTS unverändert ($WANT)"
    exit 0
fi
echo "markaspot-sync: TRUSTED_HOSTS=${CUR:-<leer>} → $WANT"
tmp=$(mktemp .env.tmp.XXXXXX)
grep -v '^TRUSTED_HOSTS=' .env > "$tmp" || true
printf 'TRUSTED_HOSTS=%s\n' "$WANT" >> "$tmp"
mv -f "$tmp" .env
chmod 600 .env
SYNCEOF
chmod +x "${APP_DIR}/sync-env-ip.sh"

step "systemd-Unit 'markaspot' schreiben (Restart=always)"
cat > /etc/systemd/system/markaspot.service <<'UNITEOF'
[Unit]
Description=Mark-a-Spot (Drupal 11 + Nuxt-UI, docker compose)
Wants=network-online.target
After=network-online.target docker.service
Requires=docker.service

[Service]
Type=simple
WorkingDirectory=/opt/markaspot
ExecStartPre=/opt/markaspot/sync-env-ip.sh
ExecStart=/usr/bin/docker compose --project-directory /opt/markaspot up --pull=missing
ExecStop=/usr/bin/docker compose --project-directory /opt/markaspot stop
Restart=always
RestartSec=15
TimeoutStopSec=120

[Install]
WantedBy=multi-user.target
UNITEOF
systemctl daemon-reload
systemctl enable markaspot >/dev/null 2>&1 || true

step "IP-abhängige .env-Einträge synchronisieren"
"${APP_DIR}/sync-env-ip.sh"

step "Compose-Konfiguration validieren"
docker compose config -q || die "docker compose config meldet Fehler (Compose-Datei/.env prüfen).\n  Debug: cd $APP_DIR && docker compose config"

systemctl stop markaspot >/dev/null 2>&1 || true

step "Docker-Images ziehen (Drupal-Runtime, nginx-Runtime, UI, MariaDB)"
pull_ok=0
for attempt in 1 2 3; do
    if docker compose pull; then
        pull_ok=1
        break
    fi
    echo "    Pull-Versuch ${attempt}/3 fehlgeschlagen – warte 10 s und retry ..."
    sleep 10
done
if [[ "$pull_ok" -ne 1 ]]; then
    die "docker compose pull nach 3 Versuchen fehlgeschlagen.\n  Debug: cd $APP_DIR && docker compose pull\n  (Exit 137 = OOM/externer Kill: CT-RAM erhöhen, z. B. --memory 6144)"
fi
ok "Images gepullt"

step "Stack starten (docker compose up -d)"
docker compose up -d

step "systemd-Service starten (übernimmt den laufenden Stack)"
systemctl start markaspot

UI_PORT_EFF="$(dotenv_get UI_PORT)"
BACKEND_PORT_EFF="$(dotenv_get BACKEND_PORT)"

step "Warte auf Drupal-Container (DB healthy, depends_on) ..."
DRUPAL_READY=""
for _ in $(seq 1 90); do
    if docker compose exec -T drupal true >/dev/null 2>&1; then
        DRUPAL_READY=1
        break
    fi
    sleep 2
done
[[ -n "$DRUPAL_READY" ]] || die "Drupal-Container wird nicht ausführbar.\n  Debug: cd $APP_DIR && docker compose ps -a && docker compose logs --tail 50 db drupal"

step "Installationsstatus prüfen (drush status --field=bootstrap) ..."
bootstrap=$(docker compose exec -T drupal php -d memory_limit=-1 ./vendor/bin/drush.php status --field=bootstrap 2>/dev/null | tr -d '\r' || true)
INSTALLED=false
if [[ "$bootstrap" == *[Ss]uccessful* ]]; then
    INSTALLED=true
fi

if [[ "$INSTALLED" == "true" ]]; then
    ok "Drupal ist bereits installiert (bootstrap: Successful)"
    if [[ "$INSTALL_MODE" == "update" ]]; then
        step "Datenbank-Updates prüfen (drush updb) ..."
        docker compose exec -T drupal php -d memory_limit=-1 ./vendor/bin/drush.php updb -y 2>&1 | tail -n 20 || warn "drush updb meldete Warnungen"
        docker compose exec -T drupal php -d memory_limit=-1 ./vendor/bin/drush.php cr >/dev/null 2>&1 || true
    fi
else
    if [[ "$INSTALL_MODE" != "install" ]]; then
        die "Drupal ist nicht installiert (bootstrap: ${bootstrap:-leer}) – --update installiert absichtlich nicht neu.\n  Vollständig neu aufsetzen: pct destroy <ID> --purge und Einzeiler ohne --update."
    fi

    step "Erstinstallation: curl im Drupal-Container nachrüsten (Geocoding/Smoke-Tests)"
    if ! docker compose exec -T drupal sh -c 'command -v curl >/dev/null 2>&1 || apk add --no-cache curl >/dev/null 2>&1'; then
        warn "curl-Nachrüstung fehlgeschlagen – start.sh nutzt Fallback-Koordinaten."
    fi

    step "Drupal 11 + Mark-a-Spot-Profil installieren (start.sh -y – kann einige Minuten dauern)"
    if ! docker compose exec -T \
            -e CITY="$(dotenv_get CITY)" \
            -e COUNTRY="$(dotenv_get COUNTRY)" \
            -e LOCALE="$(dotenv_get LOCALE)" \
            -e DRUPAL_ADMIN_PASSWORD="$(dotenv_get DRUPAL_ADMIN_PASSWORD)" \
            -e SMOKE_BASE_URL="http://nginx:8080" \
            drupal bash ./scripts/start.sh -y; then
        err "start.sh -y ist fehlgeschlagen – markaspot_install.log (letzte 80 Zeilen):"
        docker compose exec -T drupal sh -c 'tail -n 80 markaspot_install.log 2>/dev/null || true' 2>&1 || true
        die "Erstinstallation fehlgeschlagen (siehe Ausgabe/Log oben)."
    fi
    ok "start.sh -y abgeschlossen"

    step "Admin-Passwort auf den Installer-Wert setzen (Upstream-Hook bricht vorher ab) ..."
    ADMIN_PW="$(dotenv_get DRUPAL_ADMIN_PASSWORD)"
    PW_OUT=$(docker compose exec -T -e ADMIN_PW="$ADMIN_PW" drupal php -d memory_limit=-1 ./vendor/bin/drush.php php:eval '
$u = \Drupal\user\Entity\User::load(1);
if ($u) {
  $u->setPassword(getenv("ADMIN_PW"));
  $u->save();
  $u = \Drupal\user\Entity\User::load(1);
  echo \Drupal::service("password")->check(getenv("ADMIN_PW"), $u->get("pass")->value) ? "pw-ok" : "pw-fail";
} else {
  echo "pw-fail";
}
' 2>/dev/null | tr -d '\r' || true)
    if [[ "$PW_OUT" == "pw-ok" ]]; then
        ok "Admin-Passwort gesetzt und geprüft (pw-ok)"
    else
        warn "Admin-Passwort-Prüfung meldete: ${PW_OUT:-keine Ausgabe}"
    fi

    step "JSON:API-Ressourcen nachziehen (UI-Startseite braucht node--page) ..."
    JSONAPI_OUT=$(docker compose exec -T drupal php -d memory_limit=-1 ./vendor/bin/drush.php php:eval '
$module_path = \Drupal::service("extension.list.module")->getPath("markaspot_nuxt");
$source = new \Drupal\Core\Config\FileStorage(DRUPAL_ROOT . "/" . $module_path . "/config/optional");
$prefix = "jsonapi_extras.jsonapi_resource_config.";
$active = \Drupal::service("config.storage");
$module_handler = \Drupal::moduleHandler();
$storage = \Drupal::entityTypeManager()->getStorage("jsonapi_resource_config");
$imported = [];
foreach ($source->listAll($prefix) as $name) {
  if ($active->read($name) !== FALSE) { continue; }
  $data = $source->read($name);
  if ($data === FALSE) { continue; }
  $ok = TRUE;
  foreach (($data["dependencies"]["module"] ?? []) as $m) { if (!$module_handler->moduleExists($m)) { $ok = FALSE; break; } }
  if ($ok) { foreach (($data["dependencies"]["config"] ?? []) as $c) { if ($active->read($c) === FALSE) { $ok = FALSE; break; } } }
  if (!$ok) { continue; }
  $id = substr($name, strlen($prefix));
  try { $storage->create($data)->save(); $imported[] = $id; } catch (\Exception $e) {}
}
echo "imported=" . count($imported) . " " . implode(",", $imported);
' 2>/dev/null | tr -d '\r' || true)
    if [[ "$JSONAPI_OUT" == imported=0* ]]; then
        ok "JSON:API-Ressourcen vollständig (${JSONAPI_OUT})"
    elif [[ "$JSONAPI_OUT" == imported=* ]]; then
        ok "JSON:API-Ressourcen nachgezogen: ${JSONAPI_OUT}"
    else
        warn "JSON:API-Ressourcen-Backfill unklar (${JSONAPI_OUT:-keine Ausgabe})"
    fi
    docker compose exec -T drupal php -d memory_limit=-1 ./vendor/bin/drush.php cr >/dev/null 2>&1 || true

    step "Jurisdiktion ermitteln (JURISDICTION_ID für die UI)"
    JUR_ID=$(docker compose exec -T drupal php -d memory_limit=-1 ./vendor/bin/drush.php php:eval '$s=\Drupal::entityTypeManager()->getStorage("group"); $ids=$s->getQuery()->accessCheck(FALSE)->condition("type","jur")->range(0,1)->execute(); echo $ids ? reset($ids) : "";' 2>/dev/null | tr -d '\r\n ' | tr -cd '0-9' || true)
    if [[ -n "$JUR_ID" ]]; then
        dotenv_set JURISDICTION_ID "$JUR_ID"
        ok "JURISDICTION_ID=$JUR_ID"
    else
        warn "Keine Jurisdiktions-Gruppe gefunden – UI startet ohne JURISDICTION_ID."
    fi

    step "Dateirechte der Drupal-Volumes korrigieren (app:app)"
    docker compose exec -T drupal chown -R app:app /app/data/web/sites/default/files /app/data/private 2>/dev/null || true

    step "UI mit JURISDICTION_ID neu ausrollen (falls geändert)"
    docker compose up -d
fi

step "Warte auf Web-Endpunkte (UI :${UI_PORT_EFF}, Backend/API :${BACKEND_PORT_EFF}) ..."
BACKEND_OK=""
code_be="000"
code_ui="000"
for _ in $(seq 1 60); do
    code_be=$(curl -s -o /dev/null --max-time 3 -w '%{http_code}' "http://127.0.0.1:${BACKEND_PORT_EFF}/nginx-health" || true)
    code_ui=$(curl -s -o /dev/null --max-time 3 -w '%{http_code}' "http://127.0.0.1:${UI_PORT_EFF}/" || true)
    if [[ "$code_be" == "200" && "$code_ui" =~ ^[23][0-9][0-9]$ ]]; then
        BACKEND_OK=1
        break
    fi
    sleep 3
done
if [[ -z "$BACKEND_OK" ]]; then
    die "Web-Endpunkte antworten nicht (Backend HTTP ${code_be:-000} auf :${BACKEND_PORT_EFF}, UI HTTP ${code_ui:-000} auf :${UI_PORT_EFF}).\n  Debug: cd $APP_DIR && docker compose ps -a && docker compose logs --tail 50 nginx drupal ui"
fi
ok "Backend antwortet (HTTP ${code_be}) und Bürger-UI antwortet (HTTP ${code_ui})"

step "GeoReport-API + Admin-Login prüfen ..."
if curl -fsS --max-time 5 "http://127.0.0.1:${BACKEND_PORT_EFF}/georeport/v2/services.json" | grep -q 'service_code'; then
    ok "Open311-API: services.json liefert Kategorien"
else
    warn "Open311-API: services.json lieferte keine Kategorien (start.sh-Smoke-Tests prüfen)"
fi
code_admin=$(curl -s -o /dev/null --max-time 5 -w '%{http_code}' "http://127.0.0.1:${BACKEND_PORT_EFF}/user/login" || true)
if [[ "$code_admin" == "200" ]]; then
    ok "Drupal-Admin-Login erreichbar (/user/login)"
else
    warn "Drupal-Admin-Login HTTP ${code_admin:-000}"
fi

ps_out=$(docker compose ps --format '{{.Service}} {{.State}}' 2>/dev/null || true)
for svc in db drupal nginx ui; do
    if ! grep -q "^${svc} running" <<<"$ps_out" 2>/dev/null; then
        warn "Compose-Service '${svc}' nicht als 'running' gemeldet (Status prüfen: docker compose ps -a)"
    fi
done

step "Aufräumen ..."
rm -f /tmp/get-docker.sh

ok "Setup abgeschlossen (Installer v${INSTALLER_VERSION}, Runtime ${RUNTIME_REPO} ${RUNTIME_COMMIT} vom ${RUNTIME_DATE})."
INNEREOF
}

run_inner_setup() {
    local ct_id="$1" install_mode="$2"
    header "⚙️  Installiere Mark-a-Spot im Container $ct_id"
    local host_dns
    host_dns=$(grep -h '^nameserver' /etc/resolv.conf 2>/dev/null \
               | awk '{print $2}' | grep -v '^127\.' | head -1 || true)
    write_inner_script
    pct push "$ct_id" "$TMP_DIR/setup-inner.sh" /root/setup-inner.sh

    local apply_ports=0
    if $UI_PORT_SET || $BACKEND_PORT_SET || [[ "$install_mode" == "install" ]]; then
        apply_ports=1
    fi
    local apply_city=0 apply_country=0 apply_locale=0
    $CITY_SET && apply_city=1
    $COUNTRY_SET && apply_country=1
    $LOCALE_SET && apply_locale=1

    # WICHTIG (Live-Grube 2026-12-21): `pct exec ... env NAME=<wert>` ersetzt
    # Nicht-ASCII-Zeichen (z. B. Köln) durch U+FFFD – deshalb Stadt/Land/Locale
    # base64-kodiert (reines ASCII) übergeben und im Container dekodieren.
    local city_b64 country_b64 locale_b64
    city_b64=$(printf '%s' "${CITY:-$CITY_DEFAULT}" | base64 | tr -d '\n')
    country_b64=$(printf '%s' "${COUNTRY:-$COUNTRY_DEFAULT}" | base64 | tr -d '\n')
    locale_b64=$(printf '%s' "${LOCALE:-$LOCALE_DEFAULT}" | base64 | tr -d '\n')

    pct exec "$ct_id" -- env \
        APP_DIR="$APP_DIR" UI_PORT="$UI_PORT" BACKEND_PORT="$BACKEND_PORT" \
        RUNTIME_TAG="$RUNTIME_TAG" RUNTIME_COMMIT="$RUNTIME_COMMIT" RUNTIME_DATE="$RUNTIME_DATE" \
        RUNTIME_REPO="${UPSTREAM_OWNER}/${UPSTREAM_REPO}" UI_IMAGE_TAG="$UI_IMAGE_TAG" \
        MARIADB_IMAGE="$MARIADB_IMAGE" INSTALLER_VERSION="$INSTALLER_VERSION" \
        INSTALL_MODE="$install_mode" HOST_DNS="${host_dns:-1.1.1.1}" \
        CITY_IN_B64="$city_b64" COUNTRY_IN_B64="$country_b64" LOCALE_IN_B64="$locale_b64" \
        APPLY_CITY="$apply_city" APPLY_COUNTRY="$apply_country" APPLY_LOCALE="$apply_locale" \
        APPLY_PORTS="$apply_ports" \
        bash -c 'set -o pipefail; bash /root/setup-inner.sh 2>&1 | tee /var/log/markaspot-setup.log'
}

# ── .env aus dem Container lesen (für Verifikation/Summary) ────────────────
read_env() { # KEY
    pct exec "$CT_ID" -- sed -n "s/^$1=//p" "$APP_DIR/.env" 2>/dev/null | head -1 | tr -d '\r' || true
}

# ── Verifikation ───────────────────────────────────────────────────────────
verify_installation() {
    local ct_id="$1" tries=0 code="" ip=""
    local uiport bport geokey

    header "✅ Verifikation"

    while true; do
        if pct exec "$ct_id" -- systemctl is-active --quiet markaspot 2>/dev/null; then
            ok "Service markaspot läuft (systemctl is-active)"
            break
        fi
        tries=$((tries + 1))
        if [[ $tries -ge 30 ]]; then
            die "Service markaspot läuft nicht.\n  Debug: pct exec $ct_id -- journalctl -u markaspot -e && pct exec $ct_id -- systemctl status markaspot"
        fi
        sleep 1
    done

    local ps_out="" missing=""
    ps_out=$(pct exec "$ct_id" -- docker compose --project-directory "$APP_DIR" ps --format '{{.Service}} {{.State}}' 2>/dev/null || true)
    for svc in db drupal nginx ui; do
        if ! grep -q "^${svc} running" <<<"$ps_out"; then
            missing+="${svc} "
        fi
    done
    if [[ -n "$missing" ]]; then
        die "Compose-Services fehlen oder sind nicht hochgekommen: ${missing}\n  Debug: pct exec $ct_id -- docker compose --project-directory $APP_DIR ps -a\n  Logs:  pct exec $ct_id -- docker compose --project-directory $APP_DIR logs --tail 50"
    fi
    ok "Compose-Services laufen (db, drupal, nginx, ui)"

    uiport=$(read_env UI_PORT);   [[ -n "$uiport" ]] || uiport="$UI_PORT"
    bport=$(read_env BACKEND_PORT); [[ -n "$bport" ]] || bport="$BACKEND_PORT"
    geokey=$(read_env GEOREPORT_API_KEY)

    ip=$(get_ct_ip "$ct_id")
    [[ -n "$ip" ]] || die "Container hat keine IP-Adresse (läuft er?)."

    # Erreichbarkeit vom Proxmox-Host aus (die Nutzer-URL läuft über die CT-IP)
    tries=0
    code="000"
    while true; do
        code=$(curl -s -o /dev/null --max-time 5 -w '%{http_code}' "http://${ip}:${uiport}/" || true)
        if [[ "$code" =~ ^[23][0-9][0-9]$ ]]; then
            ok "Bürger-UI erreichbar: http://${ip}:${uiport} (HTTP ${code})"
            break
        fi
        tries=$((tries + 1))
        if [[ $tries -ge 20 ]]; then
            die "Bürger-UI antwortet nicht vom Host (HTTP ${code:-000} auf http://${ip}:${uiport}).\n  Debug: pct exec $ct_id -- docker compose --project-directory $APP_DIR logs --tail 50 ui"
        fi
        sleep 3
    done

    code=$(curl -s -o /dev/null --max-time 5 -w '%{http_code}' "http://${ip}:${bport}/nginx-health" || true)
    if [[ "$code" == "200" ]]; then
        ok "Drupal-Backend erreichbar: http://${ip}:${bport} (nginx-health HTTP 200)"
    else
        die "Drupal-Backend antwortet nicht (HTTP ${code:-000} auf http://${ip}:${bport}/nginx-health).\n  Debug: pct exec $ct_id -- docker compose --project-directory $APP_DIR logs --tail 50 nginx drupal"
    fi

    if curl -fsS --max-time 10 "http://${ip}:${bport}/georeport/v2/services.json" 2>/dev/null | grep -q 'service_code'; then
        ok "Open311-API: services.json liefert Kategorien"
    else
        die "Open311-API: services.json liefert keine Kategorien (http://${ip}:${bport}/georeport/v2/services.json).\n  Debug: pct exec $ct_id -- docker compose --project-directory $APP_DIR logs --tail 50 drupal"
    fi

    code=$(curl -s -o /dev/null --max-time 5 -w '%{http_code}' "http://${ip}:${bport}/user/login" || true)
    if [[ "$code" == "200" ]]; then
        ok "Drupal-Admin-Login erreichbar: http://${ip}:${bport}/user/login"
    else
        warn "Drupal-Admin-Login antwortet mit HTTP ${code:-000} (http://${ip}:${bport}/user/login)"
    fi

    if [[ -n "$geokey" ]] && curl -fsS --max-time 10 "http://${ip}:${bport}/georeport/v2/requests.json?api_key=${geokey}&limit=1" 2>/dev/null | grep -q 'service_request_id'; then
        ok "GeoReport-API mit API-Key: Meldungen abrufbar"
    else
        warn "GeoReport-API mit API-Key lieferte keine Meldungen (permissions/Seed prüfen)"
    fi

    local jur
    jur=$(read_env JURISDICTION_ID)
    if [[ -n "$jur" ]]; then
        ok "Jurisdiktion: JURISDICTION_ID=${jur}"
    else
        warn "JURISDICTION_ID ist leer – UI ggf. ohne Mandantenkonfiguration"
    fi
}

# ── Zusammenfassung ────────────────────────────────────────────────────────
print_summary() {
    header "📍  Mark-a-Spot ist bereit!"

    local ip=""
    ip=$(get_ct_ip "$CT_ID")
    [[ -n "$ip" ]] || ip="<IP-ADRESSE>"

    local uiport bport admin_pw geokey jur storage_info
    uiport=$(read_env UI_PORT);          [[ -n "$uiport" ]] || uiport="$UI_PORT"
    bport=$(read_env BACKEND_PORT);      [[ -n "$bport" ]] || bport="$BACKEND_PORT"
    admin_pw=$(read_env DRUPAL_ADMIN_PASSWORD)
    geokey=$(read_env GEOREPORT_API_KEY)
    jur=$(read_env JURISDICTION_ID)
    storage_info=$(pct config "$CT_ID" 2>/dev/null \
        | awk -F': ' '/^rootfs/ {split($2, a, ":"); print a[1]; exit}' || true)

    echo ""
    echo -e "  ${GREEN}${BOLD}════════════════════════════════════════════════════════════${NC}"
    echo -e "  ${GREEN}  🌐 Bürger-UI:       http://${ip}:${uiport}${NC}"
    echo -e "  ${GREEN}  🛠️  Verwaltung/API:  http://${ip}:${bport}${NC}"
    echo -e "  ${GREEN}  🔑 Admin-Login:     admin / ${admin_pw:-<siehe .env>}  (http://${ip}:${bport}/user/login)${NC}"
    echo -e "  ${GREEN}  🔑 GeoReport-Key:   ${geokey:-<siehe .env>}${NC}"
    echo -e "  ${GREEN}  📌 Jurisdiktion:    ${jur:-<keine>}${NC}"
    echo -e "  ${GREEN}  🐚 Terminal:        pct enter ${CT_ID}${NC}"
    if [[ -n "$CT_PASSWORD" ]]; then
        echo -e "  ${GREEN}  🔑 Root-PW:         ${CT_PASSWORD}${NC}"
    fi
    echo -e "  ${GREEN}  🔧 Installer:       v${INSTALLER_VERSION} | Runtime ${RUNTIME_COMMIT} (${RUNTIME_DATE}) + UI ${UI_IMAGE_TAG}${NC}"
    echo -e "  ${GREEN}  💾 Ressourcen:      ${CT_CORES} vCPU, ${CT_MEMORY} MB RAM, ${CT_ROOTFS} GB Disk${storage_info:+ (${storage_info})}${NC}"
    echo -e "  ${GREEN}${BOLD}════════════════════════════════════════════════════════════${NC}"
    echo ""
    echo -e "  ${CYAN}Erste Schritte:${NC}"
    echo "  1. Bürger-UI öffnen:  http://${ip}:${uiport}   (Karte, Meldungen, Meldung erfassen)"
    echo "  2. Verwaltung:        http://${ip}:${bport}/user/login  → Login admin / ${admin_pw:-<.env>}"
    echo "     Admin-Passwort nach dem ersten Login ändern!"
    echo "  3. Open311-API:       http://${ip}:${bport}/georeport/v2/services.json"
    echo "     API-Key: ${geokey:-<.env>}  (Parameter ?api_key=… oder Header)"
    echo ""
    echo -e "  ${CYAN}Nützliche Befehle (exakt kopierbar):${NC}"
    echo "  Status:    ${ONE_LINER} --status"
    echo "  Update:    ${ONE_LINER} --update"
    echo "  Deinstall: ${ONE_LINER} --uninstall"
    echo "  Logs:      pct exec ${CT_ID} -- docker compose --project-directory ${APP_DIR} logs -f"
    echo ""
    warn "Daten (MariaDB-Volume + Drupal-Dateien) liegen in Docker-Volumes im CT –"
    warn "ein --update erhält sie, pct destroy löscht sie. Backup: pct backup / vzdump."
    warn "CT-IP via DHCP: Es wird empfohlen, im Router eine DHCP-Reservierung oder"
    warn "eine statische IP (--ip) zu setzen – die IP steht in Drupals Trusted-Hosts"
    warn "(wird beim Start synchronisiert, aber laufende Sitzungen/URLs ändern sich)."
    warn "Generierte Passwörter stehen in ${APP_DIR}/.env (chmod 600) – nach dem"
    warn "ersten Login ändern (Admin-Passwort in Drupal, Root-PW per passwd)."
}

# ── Install ────────────────────────────────────────────────────────────────
do_install() {
    header "📍 Installiere Mark-a-Spot (LXC)"
    info "Installer-Version: v${INSTALLER_VERSION}"
    info "Runtime-Images: markaspot/markaspot + markaspot-nginx :${RUNTIME_TAG}"

    if [[ $EUID -ne 0 ]]; then
        die "Bitte als root ausführen (auf dem Proxmox-Host)."
    fi
    if ! command -v pct >/dev/null 2>&1; then
        die "pct nicht gefunden – das Script muss auf einem Proxmox-VE-Host laufen."
    fi

    local existing
    existing=$(find_ct_id_by_hostname || true)
    if [[ -n "$existing" ]]; then
        if $FORCE_RECREATE; then
            warn "Container $existing ($CT_HOSTNAME) existiert – --force: lösche und lege neu an."
            pct stop "$existing" || true
            pct destroy "$existing" --purge
        else
            die "Container $existing mit Hostname '$CT_HOSTNAME' existiert bereits.\n  Update:  ${ONE_LINER} --update\n  Neu aufsetzen:  ${ONE_LINER} --force"
        fi
    fi

    # Debian Template sicherstellen (13 bevorzugt, Arch-gefiltert!)
    header "🧱 Container-Template"
    local arch template="" t_arch
    arch=$(host_arch)
    if [[ -z "$arch" ]]; then
        die "Host-Architektur $(uname -m) wird nicht unterstützt (amd64/arm64 erwartet)."
    fi
    info "Host-Architektur: $(uname -m) → Template-Suffix '${arch}'"

    template=$(pveam list local 2>/dev/null | awk '{print $1}' \
        | grep -o "debian-1[23]-standard[^ ]*_${arch}\\.tar[^ ]*" | sort -rV | head -1 || true)
    if [[ -z "$template" ]]; then
        info "Kein passendes Debian-12/13-Template (${arch}) vorhanden – lade es herunter ..."
        pveam update
        template=$(pveam available --section system 2>/dev/null \
            | grep -o "debian-1[23]-standard[^ ]*_${arch}\\.tar[^ ]*" | sort -rV | head -1 || true)
        if [[ -z "$template" ]]; then
            die "Kein debian-12/13-standard-Template für ${arch} gefunden (pveam available leer?)."
        fi
        pveam download local "$template"
    fi
    ok "Template: $template"

    t_arch="${template%.tar*}"
    t_arch="${t_arch##*_}"
    if [[ "$t_arch" != "$arch" ]]; then
        die "Template '${template}' passt nicht zur Host-Architektur ($(uname -m) → ${arch}).\n  Bitte ein ${arch}-Template bereitstellen: pveam available --section system | grep ${arch}"
    fi

    if [[ -z "$CT_ID" ]]; then
        CT_ID=$(find_free_id)
        info "Nächste freie CT-ID: $CT_ID"
    fi
    if [[ -z "$CT_PASSWORD" ]]; then
        CT_PASSWORD=$(openssl rand -base64 12 2>/dev/null | tr -d '/+=' | cut -c1-14 || true)
        if [[ -z "$CT_PASSWORD" ]]; then
            CT_PASSWORD="markaspot-$(date +%s)"
        fi
    fi

    select_storage

    header "🚀 Erzeuge Container $CT_ID ($CT_HOSTNAME)"
    local net0="name=eth0,bridge=${CT_BRIDGE},ip=${CT_IP}"
    if [[ -n "$CT_GATEWAY" ]]; then
        net0+=",gateway=${CT_GATEWAY}"
    fi
    net0+=",firewall=0"
    local ssh_keys_args=()
    if [[ -n "$CT_SSHKEY" ]]; then
        if [[ "$CT_SSHKEY" == http://* || "$CT_SSHKEY" == https://* ]]; then
            info "Lade SSH-Public-Key herunter ..."
            wget -q --tries=3 -O "$TMP_DIR/sshkey.pub" "$CT_SSHKEY" || die "SSH-Key-URL nicht ladbar: $CT_SSHKEY"
        elif [[ -f "$CT_SSHKEY" ]]; then
            cp "$CT_SSHKEY" "$TMP_DIR/sshkey.pub"
        else
            die "SSH-Key-Datei nicht gefunden: $CT_SSHKEY"
        fi
        if [[ ! -s "$TMP_DIR/sshkey.pub" ]]; then
            die "SSH-Key-Datei ist leer: $CT_SSHKEY"
        fi
        SSH_KEY_FILE="$TMP_DIR/sshkey.pub"
        ok "SSH-Public-Key wird in den Container installiert (ssh-key-Login als root)"
        ssh_keys_args=(--ssh-public-keys "$SSH_KEY_FILE")
    fi
    pct create "$CT_ID" "local:vztmpl/${template}" \
        --hostname "$CT_HOSTNAME" \
        --cores "$CT_CORES" \
        --memory "$CT_MEMORY" \
        --swap "$CT_SWAP" \
        --rootfs "${CT_STORAGE}:${CT_ROOTFS}" \
        --net0 "$net0" \
        --unprivileged 1 \
        --features nesting=1,keyctl=1 \
        --onboot 1 \
        --start 1 \
        --password "$CT_PASSWORD" \
        "${ssh_keys_args[@]}"
    verify_ct_started "$CT_ID"

    wait_for_ct_network "$CT_ID"
    verify_ct_dns "$CT_ID"

    run_inner_setup "$CT_ID" "install"
    verify_installation "$CT_ID"
    print_summary
}

# ── Update ─────────────────────────────────────────────────────────────────
do_update() {
    header "🔄 Update Mark-a-Spot (gepinnte Images ziehen, .env + Daten bleiben erhalten)"

    local ct_id
    ct_id=$(find_ct_id_by_hostname || true)
    if [[ -z "$ct_id" ]]; then
        die "Kein Container mit Hostname '$CT_HOSTNAME' gefunden.\n  Erst installieren:  ${ONE_LINER}"
    fi
    CT_ID="$ct_id"

    ensure_ct_running "$ct_id"
    verify_ct_dns "$ct_id"

    run_inner_setup "$ct_id" "update"
    verify_installation "$ct_id"

    ok "Update abgeschlossen – Daten (MariaDB-Volume, Drupal-Dateien) blieben erhalten."
    print_summary
}

# ── Uninstall ──────────────────────────────────────────────────────────────
do_uninstall() {
    header "🗑️  Deinstalliere Mark-a-Spot"

    local ct_id
    ct_id=$(find_ct_id_by_hostname || true)
    if [[ -z "$ct_id" ]]; then
        warn "Kein Container mit Hostname '$CT_HOSTNAME' gefunden – nichts zu tun."
        return 0
    fi
    CT_ID="$ct_id"

    warn "Container $ct_id ($CT_HOSTNAME) wird GESTOPPT und GELÖSCHT."
    warn "ALLE Daten gehen verloren: Meldungen, Kategorien, Benutzer, Konfiguration (MariaDB + Dateien)."
    if ! $ASSUME_YES; then
        local answer=""
        if ! read -r -t 60 -p "Wirklich löschen? (ja/NEIN): " answer; then
            die "Keine Bestätigung erhalten (nicht-interaktiv?) – nichts gelöscht.\n  Erzwingen:  ${ONE_LINER} --uninstall --yes"
        fi
        if [[ "$answer" != "ja" ]]; then
            info "Abgebrochen – nichts gelöscht."
            return 0
        fi
    fi
    pct stop "$ct_id" || true
    pct destroy "$ct_id" --purge
    ok "Container $ct_id entfernt."
}

# ── Status ─────────────────────────────────────────────────────────────────
do_status() {
    header "📊 Status Mark-a-Spot"
    info "Installer-Version: v${INSTALLER_VERSION} | Runtime ${RUNTIME_COMMIT} (${RUNTIME_DATE}) | UI ${UI_IMAGE_TAG}"

    local ct_id
    ct_id=$(find_ct_id_by_hostname || true)
    if [[ -z "$ct_id" ]]; then
        warn "Kein Container mit Hostname '$CT_HOSTNAME' gefunden."
        info "Installieren:  ${ONE_LINER}"
        return 0
    fi
    CT_ID="$ct_id"

    pct list 2>/dev/null | awk -v id="$ct_id" '$1==id {print "Container:  " $1 " (" $2 ") – " $NF}'

    local state
    state=$(pct status "$ct_id" 2>/dev/null | awk '{print $2}' || true)
    if [[ "$state" != "running" ]]; then
        warn "Container $ct_id ist nicht gestartet (${state:-unbekannt}) – Service/Stack/Web-UI ohne Start nicht prüfbar."
        info "Starten:    pct start $ct_id"
        return 0
    fi

    if pct exec "$ct_id" -- systemctl is-active --quiet markaspot 2>/dev/null; then
        ok "Service:   markaspot läuft (systemctl is-active)"
    else
        err "Service:   markaspot läuft NICHT"
        info "Logs:      pct exec $ct_id -- journalctl -u markaspot -e"
    fi

    local ps_out=""
    ps_out=$(pct exec "$ct_id" -- docker compose --project-directory "$APP_DIR" ps --format '{{.Service}} {{.State}}' 2>/dev/null || true)
    if [[ -n "$ps_out" ]]; then
        info "Stack:     $(echo "$ps_out" | tr '\n' ' ' | sed 's/ $//')"
    else
        warn "Stack:     docker compose ps lieferte nichts (Stack noch nie gestartet?)"
    fi

    local ip uiport bport jur
    ip=$(get_ct_ip "$ct_id")
    uiport=$(read_env UI_PORT); [[ -n "$uiport" ]] || uiport="$UI_PORT"
    bport=$(read_env BACKEND_PORT); [[ -n "$bport" ]] || bport="$BACKEND_PORT"
    jur=$(read_env JURISDICTION_ID)
    info "Bürger-UI: http://${ip:-<keine-IP>}:${uiport}"
    info "Backend:   http://${ip:-<keine-IP>}:${bport}  (Admin: admin / Passwort in ${APP_DIR}/.env)"
    [[ -n "$jur" ]] && info "Jurisdiktion: JURISDICTION_ID=${jur}"

    if [[ -n "$ip" ]]; then
        local code=""
        code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "http://${ip}:${uiport}/" || true)
        if [[ "$code" =~ ^[23][0-9][0-9]$ ]]; then
            ok "Bürger-UI: http://${ip}:${uiport}  (HTTP ${code})"
        else
            warn "Bürger-UI: HTTP-Code ${code:-unbekannt} von http://${ip}:${uiport}"
        fi
        code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "http://${ip}:${bport}/nginx-health" || true)
        if [[ "$code" == "200" ]]; then
            ok "Backend:   http://${ip}:${bport}  (HTTP ${code})"
        else
            warn "Backend:   HTTP-Code ${code:-unbekannt} von http://${ip}:${bport}"
        fi
        if curl -fsS --max-time 10 "http://${ip}:${bport}/georeport/v2/services.json" 2>/dev/null | grep -q 'service_code'; then
            ok "Open311:   services.json liefert Kategorien"
        else
            warn "Open311:   services.json ohne Kategorien / nicht erreichbar"
        fi
    else
        warn "Container hat keine IP (läuft er?)."
    fi
}

# ── Main ───────────────────────────────────────────────────────────────────
parse_args "$@"

TMP_DIR=$(mktemp -d)

if $UNINSTALL; then
    do_uninstall
elif $UPDATE; then
    do_update
elif $STATUS_CHECK; then
    do_status
else
    do_install
fi
