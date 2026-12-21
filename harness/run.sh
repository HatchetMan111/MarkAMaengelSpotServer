#!/usr/bin/env bash
# =============================================================================
#  🧪 MarkAMaengelSpotServer (Mark-a-Spot) – Mock-Harness
#  Testet install/markaspot.sh End-to-End gegen gemockte Proxmox-/Docker-Umgebung:
#   - `unshare -rm` mappt den Harness-User auf root (EUID-Prüfung des Scripts)
#   - pct/pveam/pvesm/curl/wget/uname/ip/hostname/getent/apt-get/systemctl/docker
#     als Mocks (Fakebin)
#   - Inner-Script läuft ECHT (Pfade auf Mock-Root umgeschrieben, Docker &
#     systemctl gemockt) – inkl. Bootstrap-Reihenfolge (nacktes Debian: kein
#     curl, kein docker → apt "installiert" curl, get.docker.com docker)
#  Usage: bash harness/run.sh [-v]   (Exit 0 = alle Cases grün)
# =============================================================================
set -u
SCRIPT="/home/phil/Proxmox-Scripts/MarkASpot-Proxmox/install/markaspot.sh"
[[ -f "$SCRIPT" ]] || { echo "✘ Installer nicht gefunden: $SCRIPT"; exit 1; }

MK=$(mktemp -d /tmp/markaspot-harness.XXXXXX)
KEEP="${HARNESS_KEEP:-0}"
trap 'if [[ "$KEEP" == "1" ]]; then echo "(Behalten: $MK)"; else rm -rf "$MK"; fi' EXIT
HS="$MK/state"                       # Mock-Status (ct_list, Calls, Hebel)
HOSTBIN="$MK/bin-host"               # Mocks für das HOST-Script
INNERBIN="$MK/bin-inner"             # Mocks für pct-exec (im CT)
CASES="$MK/cases"; mkdir -p "$HS" "$HOSTBIN" "$INNERBIN" "$CASES" \
    "$MK/etc" "$MK/opt" "$MK/root" "$MK/var/log" "$MK/tmp"
CT_IP="10.120.1.240"

echo "$CT_IP" > "$HS/ct_ip"
: > "$HS/ct_list"                    # Zeilen: "ID Status Name"
echo "x86_64" > "$HS/host_arch"       # Host-Architektur (uname -m-Mock)
echo "getent_mode=ok" > "$HS/getent_mode"

PASSED=0; FAILED=0; CUR_NAME=""; CUR_DIR=""

pass() { PASSED=$((PASSED+1)); echo "  ✔ $CUR_NAME – $1"; }
fail() { FAILED=$((FAILED+1)); echo "  ✘ $CUR_NAME – $1"; [[ -n "${2:-}" ]] && echo "      ↳ $2"; }

t()    { CUR_NAME="$1"; CUR_DIR=$(mktemp -d "$CASES/case.XXXXXX"); }
assert_exit() {
    local want="$1" got="$2"
    if [[ "$got" == "$want" ]]; then pass "exit=$got (erwartet $want)"
    else fail "exit=$got, erwartet $want"; fi
}
assert_out() {
    if /bin/grep -qF -- "$1" "$CUR_DIR/out.log" 2>/dev/null; then pass "Ausgabe enthält: $1"
    else fail "Ausgabe enthält NICHT: $1"; fi
}
assert_no_out() {
    if /bin/grep -qF -- "$1" "$CUR_DIR/out.log" 2>/dev/null; then fail "Ausgabe enthält (sollte nicht): $1"
    else pass "Ausgabe enthält nicht: $1"; fi
}
assert_file() {
    if [[ -f "$1" ]]; then pass "Datei: $1"
    else fail "Datei fehlt: $1"; fi
}
assert_fcontains() {
    if [[ -f "$1" ]] && /bin/grep -qF -- "$2" "$1"; then pass "$(basename "$1") enthält: $2"
    else fail "$(basename "$1") enthält NICHT: $2"; fi
}
assert_fregex() {
    if [[ -f "$1" ]] && /bin/grep -qE -- "$2" "$1"; then pass "$(basename "$1") matcht: $2"
    else fail "$(basename "$1") matcht NICHT: $2"; fi
}
assert_no_fcontains() {
    if [[ -f "$1" ]] && /bin/grep -qF -- "$2" "$1"; then fail "$(basename "$1") enthält (sollte nicht): $2"
    else pass "$(basename "$1") enthält nicht (korrekt): $2"; fi
}
assert_calls() { # COUNT needle in calls.log
    local want="$1" needle="$2" got
    got=$(/bin/grep -cF -- "$needle" "$HS/calls.log" 2>/dev/null || true)
    if [[ "$got" -ge "$want" ]]; then pass "Calls ≥$want: $needle (ist $got)"
    else fail "Calls <$want: $needle (ist $got)"; fi
}
assert_docker() { # COUNT needle in docker_calls.log
    local want="$1" needle="$2" got
    got=$(/bin/grep -cF -- "$needle" "$HS/docker_calls.log" 2>/dev/null || true)
    if [[ "$got" -ge "$want" ]]; then pass "Docker-Calls ≥$want: $needle (ist $got)"
    else fail "Docker-Calls <$want: $needle (ist $got)"; fi
}
assert_docker_eq() { # EXACT COUNT needle
    local want="$1" needle="$2" got
    got=$(/bin/grep -cF -- "$needle" "$HS/docker_calls.log" 2>/dev/null || true)
    if [[ "$got" == "$want" ]]; then pass "Docker-Calls =$want: $needle"
    else fail "Docker-Calls =$want erwartet: $needle (ist $got)"; fi
}

# ── Mock-Umgebung bauen (env -i: Profil-Funktionen wie grep→ugrep meiden) ──
realbin() { env -i /bin/sh -c "command -v $1" || { echo "✘ real binary fehlt: $1"; exit 1; }; }
link_real() {
    local dest="$1"; shift
    local b
    for b in "$@"; do ln -sf "$(realbin "$b")" "$dest/$b"; done
}
link_real "$HOSTBIN" bash sh env awk sed grep cut head tail tr od mktemp tee openssl \
    seq cat mv cp rm mkdir chmod dirname basename sort uniq readlink date printf ls touch \
    stat id hostname wc ln base64 cut
ln -sf "$MK/mock-curl"  "$HOSTBIN/curl"
ln -sf "$MK/mock-wget"  "$HOSTBIN/wget"
ln -sf "$MK/mock-pct"   "$HOSTBIN/pct"
ln -sf "$MK/mock-pveam" "$HOSTBIN/pveam"
ln -sf "$MK/mock-pvesm" "$HOSTBIN/pvesm"
ln -sf "$MK/mock-uname" "$HOSTBIN/uname"
ln -sf "$MK/mock-sleep" "$HOSTBIN/sleep"

# Inner-Fakebin: nacktes Debian simulieren (KEIN curl, KEIN docker)
link_real "$INNERBIN" bash sh env awk sed grep cut head tail tr od seq cat mv cp rm \
    mkdir chmod dirname basename sort uniq printf ls touch readlink stat uname \
    tee openssl wc ln base64 mktemp
ln -sf "$MK/mock-aptget"    "$INNERBIN/apt-get"
ln -sf "$MK/mock-systemctl" "$INNERBIN/systemctl"
ln -sf "$MK/mock-ip"        "$INNERBIN/ip"
ln -sf "$MK/mock-hostname"  "$INNERBIN/hostname"
ln -sf "$MK/mock-getent"    "$INNERBIN/getent"
ln -sf "$MK/mock-sleep"     "$INNERBIN/sleep"

seed_inner_tools() {
    ln -sf "$MK/mock-curl"   "$INNERBIN/curl"
    ln -sf "$MK/mock-docker" "$INNERBIN/docker"
}
unseed_inner_tools() {
    rm -f "$INNERBIN/curl" "$INNERBIN/docker"
}

# ══════════════════════════ Mock-Binaries ══════════════════════════════════
cat > "$MK/mock-sleep" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

cat > "$MK/mock-uname" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
arch=$(/bin/cat "$HS/host_arch" 2>/dev/null || echo "x86_64")
echo "$arch"
exit 0
EOF

cat > "$MK/mock-pvesm" <<'EOF'
#!/usr/bin/env bash
# pvesm-Mock: Szenarien über $HS/pvesm_scenario
set -u
HS="${HARNESS_STATE:?}"
echo "pvesm $*" >> "$HS/calls.log"
case "${1:-}" in
    status)
        scenario=$(cat "$HS/pvesm_scenario" 2>/dev/null || echo "real")
        echo "Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %"
        case "$scenario" in
            thin_free)
                # Thin-Pool reichlich frei (124 GB von 157.5 GB) → Reserve 39.4 GB passt
                echo "local             dir     active        71126168        50000000        21126168   70.31%"
                echo "local-lvm     lvmthin     active       165195776        35000000       130195776   21.19%"
                ;;
            none)
                # Nichts passt für 12 GB
                echo "local             dir     active        71126168        66126168         5000000   92.97%"
                echo "local-lvm     lvmthin     active       165195776       160195776         5000000   96.97%"
                ;;
            *)
                # real (ProxSmartHome 2026-12-21): local-lvm 41.7 GB frei von 157.5 GB
                # → 25 %-Reserve (39.4 GB) verletzt → local (28.6 GB frei) gewinnt
                echo "local             dir     active        71126168        37474484        29992932   52.69%"
                echo "local-lvm     lvmthin     active       165195776       121518012        43677763   73.56%"
                ;;
        esac
        exit 0 ;;
esac
exit 0
EOF

cat > "$MK/mock-pct" <<'EOF'
#!/usr/bin/env bash
# pct-Mock: State in $HARNESS_STATE, Mock-Root = dirname davon
set -u
HS="${HARNESS_STATE:?HARNESS_STATE fehlt}"
MK="$(dirname "$HS")"
echo "pct $*" >> "$HS/calls.log"
cmd="${1:-}"; id="${2:-}"
if [[ $# -gt 0 ]]; then shift; fi
if [[ $# -gt 0 ]]; then shift; fi

case "$cmd" in
    list)
        printf 'VMID       Status     Lock Name\n'
        [[ -s "$HS/ct_list" ]] && cat "$HS/ct_list"
        exit 0 ;;
    status)
        f="$HS/ct_${id}.status"
        [[ -f "$f" ]] || exit 2
        echo "status: $(cat "$f")"; exit 0 ;;
    create)
        if [[ -f "$HS/create_fail" ]]; then echo "mock: create fehlgeschlagen" >&2; exit 255; fi
        tmpl="$1"; shift
        tmpl_base="${tmpl##*/}"
        if [[ ! -f "$HS/templates/$tmpl_base" ]]; then
            echo "mock: Template $tmpl nicht vorhanden" >&2; exit 2
        fi
        { echo "TEMPLATE=$tmpl"; echo "ARGS=$*"; } > "$HS/ct_${id}.create"
        hostname="ct-$id"
        prev=""
        for a in "$@"; do
            if [[ "$prev" == "--hostname" ]]; then hostname="$a"; fi
            prev="$a"
        done
        if [[ -f "$HS/create_spawn_fail" ]]; then
            echo "sync_wait: 34 An error occurred in another process (expected sequence number 7)" >&2
            echo '__lxc_start: 2127 Failed to spawn container "'"$id"'"' >&2
            echo "$id stopped $hostname" >> "$HS/ct_list"
            echo "stopped" > "$HS/ct_${id}.status"
            echo "$hostname" > "$HS/ct_${id}.hostname"
            exit 0
        fi
        echo "$id running $hostname" >> "$HS/ct_list"
        echo "running" > "$HS/ct_${id}.status"
        echo "$hostname" > "$HS/ct_${id}.hostname"
        exit 0 ;;
    start)
        [[ -f "$HS/ct_${id}.status" ]] || { echo "mock: CT $id unbekannt" >&2; exit 2; }
        if [[ -f "$HS/create_spawn_fail" ]]; then
            echo "sync_wait: 34 An error occurred in another process (expected sequence number 7)" >&2
            echo '__lxc_start: 2127 Failed to spawn container "'"$id"'"' >&2
            exit 1
        fi
        echo "running" > "$HS/ct_${id}.status"
        /bin/sed -i "s|^$id .*|$id running $(cat "$HS/ct_${id}.hostname" 2>/dev/null || echo ct-$id)|" "$HS/ct_list"
        exit 0 ;;
    stop)
        [[ -f "$HS/ct_${id}.status" ]] || { echo "mock: CT $id unbekannt" >&2; exit 2; }
        echo "stopped" > "$HS/ct_${id}.status"
        /bin/sed -i "s|^$id .*|$id stopped $(cat "$HS/ct_${id}.hostname" 2>/dev/null || echo ct-$id)|" "$HS/ct_list"
        exit 0 ;;
    destroy)
        /bin/sed -i "/^$id /d" "$HS/ct_list"
        rm -f "$HS/ct_${id}".status "$HS/ct_${id}".create "$HS/ct_${id}.hostname"
        exit 0 ;;
    config)
        if [[ -f "$HS/ct_${id}.create" ]]; then
            args=$(/bin/sed -n 's/^ARGS=//p' "$HS/ct_${id}.create")
            echo "hostname: $(/bin/echo "$args" | /bin/sed -n 's/.*--hostname \([^ ]*\).*/\1/p')"
            echo "onboot: $(/bin/echo "$args" | /bin/sed -n 's/.*--onboot \([^ ]*\).*/\1/p')"
            echo "unprivileged: $(/bin/echo "$args" | /bin/sed -n 's/.*--unprivileged \([^ ]*\).*/\1/p')"
            echo "rootfs: $(/bin/echo "$args" | /bin/sed -n 's/.*--rootfs \([^ ]*\).*/\1/p')"
            echo "features: $(/bin/echo "$args" | /bin/sed -n 's/.*--features \([^ ]*\).*/\1/p')"
        fi
        exit 0 ;;
    push)
        src="$1"; dst="$2"; shift 2
        mkdir -p "$MK$(dirname "$dst")"
        # Reihenfolge WICHTIG: /tmp zuerst (Mock-Root liegt unter /tmp)
        /bin/sed -e "s|/tmp/|$MK/tmp/|g" -e "s|/etc/|$MK/etc/|g" "$src" > "$MK$dst"
        exit 0 ;;
    exec)
        [[ "${1:-}" == "--" ]] && shift
        envs=()
        if [[ "${1:-}" == "env" ]]; then
            shift
            while [[ "${1:-}" == *=* && "${1:-}" != -* ]]; do envs+=("$1"); shift; done
        fi
        if [[ ! -f "$HS/ct_${id}.status" || "$(cat "$HS/ct_${id}.status" 2>/dev/null)" != "running" ]]; then
            echo "mock: CT $id läuft nicht" >&2
            echo "pct exec $id (ABGELEHNT – CT gestoppt)" >> "$HS/calls.log"
            exit 255
        fi
        if [[ -f "$HS/exec_fail" ]]; then
            echo "mock: exec erzwingt Fehler" >&2
            exit 255
        fi
        INNERBIN="$MK/bin-inner"
        rewrite_path() {
            local a="$1"
            a="${a//\/opt\/markaspot/$MK/opt/markaspot}"
            a="${a//\/root\//$MK/root/}"
            a="${a//\/var\/log/$MK/var/log}"
            a="${a//\/etc\//$MK/etc/}"
            printf '%s' "$a"
        }
        newargs=()
        for a in "$@"; do
            newargs+=("$(rewrite_path "$a")")
        done
        newenvs=()
        for a in ${envs[@]+"${envs[@]}"}; do
            newenvs+=("$(rewrite_path "$a")")
        done
        exec env -i PATH="$INNERBIN" \
            HARNESS_STATE="$HS" MKROOT="$MK" \
            HOME=/root TERM=dumb LANG=C.UTF-8 \
            ${newenvs[@]+"${newenvs[@]}"} \
            "${newargs[@]}"
        ;;
    enter|rollback|clone|resume|suspend|reboot|snapshot|delvolume|mount|resize|move|reindex|set|unmount)
        exit 0 ;;
    *)
        echo "mock-pct: unbekannter Befehl $cmd" >&2; exit 1 ;;
esac
EOF

cat > "$MK/mock-pveam" <<'EOF'
#!/usr/bin/env bash
# pveam-Mock: amd64-Host sieht ein passendes amd64-Template UND ein FREMDES,
# NEUERES arm64-Template – der Installer MUSS das arm64 ignorieren.
set -u
HS="${HARNESS_STATE:?}"
echo "pveam $*" >> "$HS/calls.log"
ARCH=$(/bin/cat "$HS/host_arch" 2>/dev/null || echo "amd64")
case "${1:-}" in
    list)
        if [[ -f "$HS/template_downloaded" ]]; then
            if [[ "$ARCH" == "arm64" ]]; then
                echo "debian-13-standard_13.9-1_arm64.tar.zst  123456789"
            else
                echo "local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst  123456789"
                echo "local:vztmpl/debian-13-standard_13.9-1_arm64.tar.zst  123456789"
            fi
        fi
        exit 0 ;;
    available)
        if [[ "$ARCH" == "arm64" ]]; then
            echo "system          debian-13-standard_13.9-1_arm64.tar.zst  123456789"
        else
            echo "system          debian-13-standard_13.6-1_amd64.tar.zst  123456789"
            echo "system          debian-13-standard_13.9-1_arm64.tar.zst  123456789"
        fi
        exit 0 ;;
    update)   exit 0 ;;
    download)
        mkdir -p "$HS/templates"
        if [[ "$ARCH" == "arm64" ]]; then
            touch "$HS/templates/debian-13-standard_13.9-1_arm64.tar.zst"
        else
            touch "$HS/templates/debian-13-standard_13.6-1_amd64.tar.zst"
        fi
        touch "$HS/template_downloaded"
        exit 0 ;;
esac
exit 0
EOF

cat > "$MK/mock-wget" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
url=""; outfile=""; prev=""
for a in "$@"; do
    case "$a" in http://*|https://*) url="$a" ;; esac
    if [[ "$prev" == "-O" ]]; then outfile="$a"; prev=""; fi
    [[ "$a" == "-O" ]] && prev="-O"
done
echo "wget $*" >> "$HS/calls.log" 2>/dev/null || true
if [[ -n "$outfile" ]]; then
    echo "mock-wget-content" > "$outfile"
else
    if [[ "$url" == http://* || "$url" == https://* ]]; then echo "mock-wget-content"; fi
fi
exit 0
EOF

cat > "$MK/mock-curl" <<'EOF'
#!/usr/bin/env bash
# curl-Mock: Health-/HTTP-Checks → 200/302/000; Bodies (services.json etc.);
# get.docker.com wird zum Stub, der docker in die Inner-Fakebin linkt.
set -u
HS="${HARNESS_STATE:?}"
url=""; outfile=""; code_mode=0; write_w=0
prev=""
for a in "$@"; do
    if [[ "$prev" == "-o" ]]; then outfile="$a"; prev=""; fi
    case "$a" in
        http://*|https://*) url="$a" ;;
        -o) prev="-o" ;;
        -w|-w'%{http_code}') write_w=1 ;;
        *'%{http_code}'*) write_w=1 ;;
    esac
done
[[ "$prev" == "-o" ]] && prev=""
echo "curl $*" >> "$HS/calls.log" 2>/dev/null || true

if [[ "$url" == "https://get.docker.com" ]]; then
    [[ -n "$outfile" ]] || { echo "curl mock: get.docker.com ohne -o" >&2; exit 1; }
    cat > "$outfile" <<'STUB'
#!/usr/bin/env bash
INNERBIN_DIR="${MKROOT:?MKROOT fehlt}/bin-inner"
ln -sf "$MKROOT/mock-docker" "$INNERBIN_DIR/docker" 2>/dev/null
exit 0
STUB
    chmod +x "$outfile"
    exit 0
fi

if [[ -n "$outfile" || "$write_w" == "1" ]]; then
    code="200"
    if [[ -n "${MKROOT:-}" ]]; then
        if [[ "$url" == *"/georeport/"* || "$url" == *"/user/login"* || "$url" == *"/nginx-health"* ]]; then
            [[ -f "$HS/fail_backend" ]] && code="000"
        else
            [[ -f "$HS/fail_web" ]] && code="000"
            [[ -f "$HS/web_302" ]] && code="302"
        fi
    else
        [[ -f "$HS/host_fail_ui" && "$url" != *":8081/"* ]] && code="000"
    fi
    if [[ "$write_w" == "1" || -z "$outfile" ]]; then
        echo "$code"
    fi
    [[ "$code" == "000" ]] && exit 7 || exit 0
fi

case "$url" in
    *services.json*) echo '[{"service_code":"streetlight","service_name":"Streetlight"}]' ;;
    *requests.json*) echo '[{"service_request_id":"42","status":"open"}]' ;;
    *nginx-health)   echo "ok" ;;
    *user/login)     echo '<form>login</form>' ;;
    *)               echo "ok" ;;
esac
exit 0
EOF

cat > "$MK/mock-docker" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "docker $*" >> "$HS/docker_calls.log"
sub="${1:-}"
case "$sub" in
    --version|-v) echo "Docker version 27.5.1, build mock"; exit 0 ;;
    info) exit 0 ;;
    compose)
        shift
        while [[ "${1:-}" == --* ]]; do
            case "$1" in
                --project-directory|--file|-f) shift 2 ;;
                *) shift ;;
            esac
        done
        c="${1:-}"; shift || true
        case "$c" in
            version) echo "Docker Compose version v2.39.2"; exit 0 ;;
            config)
                [[ -f "$HS/docker_config_fail" ]] && exit 1
                exit 0 ;;
            pull)
                [[ -f "$HS/fail_pull" ]] && exit 1
                exit 0 ;;
            up)
                touch "$HS/stack_up"
                [[ -f "$HS/up_fail" ]] && exit 1
                exit 0 ;;
            stop) rm -f "$HS/stack_up"; exit 0 ;;
            ps)
                if [[ -f "$HS/stack_up" ]]; then
                    ui_state="running"
                    [[ -f "$HS/ps_ui_down" ]] && ui_state="exited"
                    printf 'db running\ndrupal running\nnginx running\nui %s\n' "$ui_state"
                fi
                exit 0 ;;
            logs) echo "mock-compose-log-line"; exit 0 ;;
            exec)
                while [[ "${1:-}" == -* ]]; do
                    case "$1" in
                        -e|--env|-u|--user) shift 2 ;;
                        *) shift ;;
                    esac
                done
                svc="${1:-}"; shift || true
                cmd="$*"
                case "$cmd" in
                    *"status --field=bootstrap"*)
                        if [[ -f "$HS/installed" ]]; then
                            echo "Successful"
                            exit 0
                        fi
                        echo "Drupal is not installed" >&2
                        exit 1 ;;
                    *"start.sh"*)
                        if [[ -f "$HS/start_fail" ]]; then
                            echo "mock start.sh fail" >&2
                            exit 1
                        fi
                        touch "$HS/installed"
                        echo "mock start.sh ok"
                        exit 0 ;;
                    *"jsonapi_extras.jsonapi_resource_config"*)
                        echo "imported=1 node--page"
                        exit 0 ;;
                    *"setPassword"*)
                        echo "pw-ok"
                        exit 0 ;;
                    *"php:eval"*)
                        echo "1"
                        exit 0 ;;
                    *)
                        exit 0 ;;
                esac ;;
            *) exit 0 ;;
        esac ;;
    *) echo "mock-docker: $sub (ignored)"; exit 0 ;;
esac
EOF

cat > "$MK/mock-systemctl" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
MK="$(dirname "$HS")"
echo "systemctl $*" >> "$HS/calls.log"
unitdir="$MK/etc/systemd/system"
sub="${1:-}"
case "$sub" in
    daemon-reload) exit 0 ;;
    enable)
        mkdir -p "$unitdir"; echo "${2:-}" >> "$HS/enabled_units"; exit 0 ;;
    start)
        if [[ "${2:-}" == "markaspot" ]]; then
            [[ -f "$unitdir/markaspot.service" ]] || { echo "mock: markaspot.service fehlt" >&2; exit 1; }
            touch "$HS/markaspot_active"
            [[ -f "$HS/stack_up" ]] || echo "mock: systemd startet compose (stack war aus)" >> "$HS/calls.log"
        elif [[ "${2:-}" == "docker" ]]; then
            touch "$HS/docker_active"
        fi
        exit 0 ;;
    stop)
        rm -f "$HS/markaspot_active"
        [[ "${2:-}" == "docker" ]] && rm -f "$HS/docker_active"
        exit 0 ;;
    is-active)
        svc="${3:-${2:-}}"
        if [[ "$svc" == "markaspot" && -f "$HS/markaspot_active" ]]; then exit 0; fi
        if [[ "$svc" == "docker" && -f "$HS/docker_active" ]]; then exit 0; fi
        exit 3 ;;
    status) echo "mock: ${2:-} active-ish"; exit 0 ;;
    *) exit 0 ;;
esac
EOF

cat > "$MK/mock-ip" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
[[ -f "$HS/no_ip" ]] && exit 0
IP=$(cat "$HS/ct_ip" 2>/dev/null || echo "10.120.1.240")
printf '2: eth0: <BROADCAST,MULTICAST,UP,LOWER_UP> mtu 1500 qdisc fq state UP group default qlen 1000\n'
printf '    inet %s/24 scope global eth0\n       valid_lft forever preferred_lft forever\n' "$IP"
exit 0
EOF

cat > "$MK/mock-hostname" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
if [[ -f "$HS/no_hostname_ip" ]]; then exit 0; fi
IP=$(cat "$HS/ct_ip" 2>/dev/null || echo "10.120.1.240")
if [[ "${1:-}" == "-I" ]]; then printf '%s 2601:db8::1 \n' "$IP"; exit 0; fi
echo "markaspot"; exit 0
EOF

cat > "$MK/mock-getent" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
mode="ok"
[[ -f "$HS/getent_mode" ]] && mode=$(/bin/sed -n 's/^getent_mode=//p' "$HS/getent_mode")
case "$mode" in
    ok) exit 0 ;;
    fail) exit 2 ;;
    fail_then_ok)
        n=$(cat "$HS/getent_count" 2>/dev/null || echo 0)
        n=$((n+1)); echo "$n" > "$HS/getent_count"
        [[ "$n" -le 9 ]] && exit 2
        exit 0 ;;
esac
exit 0
EOF

cat > "$MK/mock-aptget" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
MK="$(dirname "$HS")"
INNERBIN_DIR="$MK/bin-inner"
echo "apt-get $*" >> "$HS/calls.log"
if [[ "${1:-}" == "install" ]]; then
    for a in "$@"; do
        if [[ "$a" == "curl" && ! -e "$INNERBIN_DIR/curl" ]]; then
            ln -sf "$MK/mock-curl" "$INNERBIN_DIR/curl"
        fi
    done
fi
exit 0
EOF

chmod +x "$MK"/mock-* "$MK"/bin-host/* "$MK"/bin-inner/* 2>/dev/null

# ── Runner ─────────────────────────────────────────────────────────────────
reset_state() {
    rm -rf "$HS" "$MK/opt/markaspot" "$MK/etc/systemd/system/markaspot.service" \
        "$MK/etc/dhcp/dhclient-enter-hooks.d"
    mkdir -p "$HS" "$HS/templates" "$MK/etc/systemd/system" "$MK/etc/dhcp" \
        "$MK/opt/markaspot" "$MK/root" "$MK/var/log" "$MK/tmp"
    echo "$CT_IP" > "$HS/ct_ip"
    : > "$HS/ct_list"
    echo "getent_mode=ok" > "$HS/getent_mode"
    echo "x86_64" > "$HS/host_arch"
    echo "real" > "$HS/pvesm_scenario"
    unseed_inner_tools
}
run_installer() {
    ( unshare -rm env -i PATH="$HOSTBIN:/usr/sbin:/usr/bin:/sbin:/bin" \
        HARNESS_STATE="$HS" HOME=/root TERM=dumb LANG=C.UTF-8 \
        bash "$SCRIPT" "$@" > "$CUR_DIR/out.log" 2>&1 )
    echo $?
}
run_installer_devnull() {
    ( unshare -rm env -i PATH="$HOSTBIN:/usr/sbin:/usr/bin:/sbin:/bin" \
        HARNESS_STATE="$HS" HOME=/root TERM=dumb LANG=C.UTF-8 \
        bash "$SCRIPT" "$@" < /dev/null > "$CUR_DIR/out.log" 2>&1 )
    echo $?
}
run_installer_bash_c() {
    ( unshare -rm env -i PATH="$HOSTBIN:/usr/sbin:/usr/bin:/sbin:/bin" \
        HARNESS_STATE="$HS" HOME=/root TERM=dumb LANG=C.UTF-8 \
        bash -c "$(cat "$SCRIPT")" "--status" > "$CUR_DIR/out.log" 2>&1 )
    echo $?
}
run_installer_bash_c_dashdash() {
    # `bash -c "$(wget ...)" -- --status`: bash vergibt $0="--" und $1="--status"
    ( unshare -rm env -i PATH="$HOSTBIN:/usr/sbin:/usr/bin:/sbin:/bin" \
        HARNESS_STATE="$HS" HOME=/root TERM=dumb LANG=C.UTF-8 \
        bash -c "$(cat "$SCRIPT")" "--" "--status" > "$CUR_DIR/out.log" 2>&1 )
    echo $?
}
seed_ct() {
    reset_state
    echo "200 running markaspot" > "$HS/ct_list"
    echo "running" > "$HS/ct_200.status"
    echo "markaspot" > "$HS/ct_200.hostname"
    printf 'TEMPLATE=local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst\nARGS=--hostname markaspot --cores 2 --memory 4096 --swap 2048 --rootfs local:12 --net0 name=eth0,bridge=vmbr0,ip=dhcp,firewall=0 --unprivileged 1 --features nesting=1,keyctl=1 --onboot 1\n' > "$HS/ct_200.create"
    mkdir -p "$MK/opt/markaspot" "$MK/etc/systemd/system" "$MK/etc" "$MK/var/log"
    seed_inner_tools
    touch "$HS/stack_up" "$HS/markaspot_active" "$HS/template_downloaded" "$HS/installed"
    touch "$HS/templates/debian-13-standard_13.6-1_amd64.tar.zst"
    touch "$MK/etc/systemd/system/markaspot.service"
    cat > "$MK/opt/markaspot/.env" <<ENVSEED
MARIADB_IMAGE=mariadb:11
DRUPAL_IMAGE=markaspot/markaspot:sha-5430485213d89aba19f905d5ede50617f3ecb3b9-run-45030123653-1
NGINX_IMAGE=markaspot/markaspot-nginx:sha-5430485213d89aba19f905d5ede50617f3ecb3b9-run-45030123653-1
UI_IMAGE=markaspot/markaspot-ui-base:v2.0.1
UI_PORT=8081
BACKEND_PORT=8080
DB_NAME=drupal
DB_USER=drupal
DB_PASSWORD=fixeddbpass
DB_ROOT_PASSWORD=fixedrootpass
DRUPAL_HASH_SALT=fixedhashsalt0123456789abcdef0123456789abcdef0123456789abcdef
GEOREPORT_API_KEY=fixedgeokey
DRUPAL_ADMIN_PASSWORD=fixedadminpw
CITY=Berlin
COUNTRY=Germany
LOCALE=de_DE
JURISDICTION_ID=7
TRUSTED_HOSTS=10.120.1.240,markaspot,localhost,127.0.0.1
ENVSEED
    chmod 600 "$MK/opt/markaspot/.env"
}

ENV_PATH="$MK/opt/markaspot/.env"
COMPOSE_PATH="$MK/opt/markaspot/docker-compose.yaml"
UNIT_PATH="$MK/etc/systemd/system/markaspot.service"
SYNC_PATH="$MK/opt/markaspot/sync-env-ip.sh"

echo "════════════════════════════════════════════════════════════"
echo " 🧪 MarkAMaengelSpotServer (Mark-a-Spot) Harness – $(date +%H:%M:%S)"
echo "════════════════════════════════════════════════════════════"

# ── 0. Innere Syntax-Checks ────────────────────────────────────────────────
t "Inner-Script extrahierbar & syntaktisch gültig"
sed -n "/^    cat > \"\$TMP_DIR\/setup-inner.sh\" <<'INNEREOF'\$/,/^INNEREOF\$/p" "$SCRIPT" | sed '1d;$d' > "$CUR_DIR/inner.sh"
assert_file "$CUR_DIR/inner.sh"
if grep -q 'drush.php status --field=bootstrap' "$CUR_DIR/inner.sh"; then pass "Inner-Script enthält Installationslogik"; else fail "Inner-Script unvollständig"; fi
if bash -n "$CUR_DIR/inner.sh" 2>"$CUR_DIR/inner-bn.err"; then pass "bash -n inner OK"; else fail "bash -n inner fehlgeschlagen" "$(cat "$CUR_DIR/inner-bn.err")"; fi
if command -v shellcheck >/dev/null 2>&1; then
    if shellcheck -S warning "$CUR_DIR/inner.sh" >"$CUR_DIR/inner-sc.out" 2>&1; then pass "shellcheck inner sauber"; else fail "shellcheck inner" "$(head -5 "$CUR_DIR/inner-sc.out")"; fi
fi

# ════════════════ A. Argumente & Grundlagen ════════════════
t "--help"
ec=$(run_installer --help); assert_exit 0 "$ec"
assert_out "Mark-a-Spot – Proxmox-Installer"
assert_out "--update"
assert_out "--backend-port"

t "unbekannte Option"
ec=$(run_installer --schnulli); assert_exit 1 "$ec"
assert_out "Unbekannte Option: --schnulli"

t "--port ungültig"
ec=$(run_installer --port abc); assert_exit 1 "$ec"
assert_out "Ungültiger Port: 'abc'"

t "--backend-port ungültig"
ec=$(run_installer --backend-port 99999); assert_exit 1 "$ec"
assert_out "Ungültiger Backend-Port"

t "gleicher UI-/Backend-Port"
ec=$(run_installer --port 8080 --backend-port 8080); assert_exit 1 "$ec"
assert_out "dürfen nicht gleich sein"

t "--runtime-tag ungültig (Sonderzeichen)"
ec=$(run_installer --runtime-tag "x;rm -rf /"); assert_exit 1 "$ec"
assert_out "Ungültiger Runtime-Tag"

t "--city mit Anführungszeichen abgelehnt"
ec=$(run_installer --city 'Köln"; rm -rf /'); assert_exit 1 "$ec"
assert_out "Ungültiger Wert für --city"

t "--hostname ungültig"
ec=$(run_installer --hostname "Bad_Name"); assert_exit 1 "$ec"
assert_out "Ungültiger Hostname"

t "--id ungültig (nicht numerisch)"
ec=$(run_installer --id "abc"); assert_exit 1 "$ec"
assert_out "Ungültige CT-ID"

t "\$0-Fallback (bash -c-Muster: Option als \$0)"
seed_ct
ec=$(run_installer_bash_c); assert_exit 0 "$ec"
assert_out "Status Mark-a-Spot"
assert_out "Bürger-UI: http://${CT_IP}:8081"

t "bash -c mit -- -Trenner (\$0=--, Option in \$1)"
seed_ct
ec=$(run_installer_bash_c_dashdash); assert_exit 0 "$ec"
assert_out "Status Mark-a-Spot"
assert_out "Bürger-UI: http://${CT_IP}:8081"

# ════════════════ B. Template / Storage / CT-ID ════════════════
t "CT-ID-Scan: 200-202 belegt → 203"
reset_state
printf '200 running foo\n201 running bar\n202 running baz\n' > "$HS/ct_list"
seed_inner_tools
touch "$HS/template_downloaded"
touch "$HS/templates/debian-13-standard_13.6-1_amd64.tar.zst"
ec=$(run_installer); assert_exit 0 "$ec"
assert_out "Nächste freie CT-ID: 203"
assert_fcontains "$HS/ct_203.create" "hostname markaspot"

t "Arch-Filter: neueres arm64-Template wird ignoriert"
reset_state
ec=$(run_installer); assert_exit 0 "$ec"
assert_out "Host-Architektur: x86_64 → Template-Suffix 'amd64'"
assert_out "Template: debian-13-standard_13.6-1_amd64.tar.zst"
assert_fcontains "$HS/ct_200.create" "debian-13-standard_13.6-1_amd64"

t "Storage-Wahl: Thin-Pool mit Reserve-Verletzung → local (dir)"
reset_state
echo "real" > "$HS/pvesm_scenario"
ec=$(run_installer); assert_exit 0 "$ec"
assert_out "Storage automatisch gewählt: local ("
assert_out "Thin-Pool hatte nicht genug Platz/Reserve"
assert_fcontains "$HS/ct_200.create" "--rootfs local:12"

t "Storage-Wahl: Thin-Pool reichlich frei → local-lvm"
reset_state
echo "thin_free" > "$HS/pvesm_scenario"
ec=$(run_installer); assert_exit 0 "$ec"
assert_out "Storage automatisch gewählt: local-lvm (Thin-Pool"
assert_fcontains "$HS/ct_200.create" "--rootfs local-lvm:12"

t "Storage-Wahl: nirgends genug Platz → Abbruch"
reset_state
echo "none" > "$HS/pvesm_scenario"
ec=$(run_installer); assert_exit 1 "$ec"
assert_out "Kein Storage hat genug freien Platz für 12 GB"

t "--storage explizit ungültig → Abbruch"
reset_state
ec=$(run_installer --storage gibtsnicht); assert_exit 1 "$ec"
assert_out "existiert nicht oder unterstützt kein rootdir"

t "--storage explizit gültig → Warnung + Verwendung"
reset_state
ec=$(run_installer --storage local); assert_exit 0 "$ec"
assert_out "explizit vorgegeben"
assert_fcontains "$HS/ct_200.create" "--rootfs local:12"

# ════════════════ C. Install End-to-End ════════════════
t "Install End-to-End (nacktes Debian: curl + Docker bootstrappen)"
reset_state
ec=$(run_installer); assert_exit 0 "$ec"
assert_out "Installer-Version: v1.1.0"
assert_out "Container-IP: $CT_IP"
assert_out "DNS im Container funktioniert (3x bestätigt)"
assert_out "Template: debian-13-standard_13.6-1_amd64.tar.zst"
assert_out "Bürger-UI:       http://${CT_IP}:8081"
assert_out "Verwaltung/API:  http://${CT_IP}:8080"
assert_out "Compose-Services laufen (db, drupal, nginx, ui)"
assert_out "Service markaspot läuft (systemctl is-active)"
assert_out "Bürger-UI erreichbar: http://${CT_IP}:8081 (HTTP 200)"
assert_out "Drupal-Backend erreichbar: http://${CT_IP}:8080 (nginx-health HTTP 200)"
assert_out "Open311-API: services.json liefert Kategorien"
assert_out "Drupal-Admin-Login erreichbar: http://${CT_IP}:8080/user/login"
assert_out "GeoReport-API mit API-Key: Meldungen abrufbar"
assert_out "Admin-Passwort gesetzt und geprüft (pw-ok)"
assert_out "JSON:API-Ressourcen nachgezogen: imported=1 node--page"
assert_out "Setup abgeschlossen (Installer v1.1.0"

# pct create-Argumente
assert_fcontains "$HS/ct_200.create" "--hostname markaspot"
assert_fcontains "$HS/ct_200.create" "--memory 4096"
assert_fcontains "$HS/ct_200.create" "--swap 2048"
assert_fcontains "$HS/ct_200.create" "--cores 2"
assert_fcontains "$HS/ct_200.create" "--unprivileged 1"
assert_fcontains "$HS/ct_200.create" "--features nesting=1,keyctl=1"
assert_fcontains "$HS/ct_200.create" "--onboot 1"
assert_fcontains "$HS/ct_200.create" "ip=dhcp"
assert_fcontains "$HS/ct_200.create" "firewall=0"

# Bootstrap-Reihenfolge
assert_calls 1 "apt-get install"
assert_calls 1 "https://get.docker.com"
assert_calls 1 "systemctl start markaspot"
assert_docker 1 "pull"
assert_docker 1 "compose up -d"
assert_docker 1 "start.sh"

# Dateien im Mock-CT
assert_file "$COMPOSE_PATH"
assert_fcontains "$COMPOSE_PATH" "\${DRUPAL_IMAGE}"
assert_fcontains "$COMPOSE_PATH" "\${NGINX_IMAGE}"
assert_fcontains "$COMPOSE_PATH" "name: markaspot"
assert_no_fcontains "$COMPOSE_PATH" "3306:3306"
assert_no_fcontains "$COMPOSE_PATH" "phpmyadmin"
for k in MARKASPOT_TRUSTED_PROXY_CIDRS MARKASPOT_MAIL_MODE SMTP_HOST SMTP_PORT SMTP_FROM SMTP_USER SMTP_PASSWORD NUXT_CANONICAL_HOST; do
    if /bin/grep -q "$k" "$COMPOSE_PATH"; then pass "Compose reicht $k durch"; else fail "Compose fehlt $k"; fi
done
assert_file "$ENV_PATH"
for k in DB_PASSWORD DB_ROOT_PASSWORD DRUPAL_HASH_SALT GEOREPORT_API_KEY DRUPAL_ADMIN_PASSWORD UI_PORT BACKEND_PORT TRUSTED_HOSTS JURISDICTION_ID; do
    if /bin/grep -q "^$k=" "$ENV_PATH"; then pass ".env enthält $k"; else fail ".env fehlt $k"; fi
done
assert_fcontains "$ENV_PATH" "JURISDICTION_ID=1"
assert_fcontains "$ENV_PATH" "TRUSTED_HOSTS=${CT_IP},markaspot,localhost,127.0.0.1"
assert_fcontains "$ENV_PATH" "DRUPAL_IMAGE=markaspot/markaspot:sha-5430485"
assert_fcontains "$ENV_PATH" "UI_IMAGE=markaspot/markaspot-ui-base:v2.0.1"
assert_fcontains "$ENV_PATH" "CITY=Koln"
assert_fcontains "$ENV_PATH" "UI_PORT=8081"
assert_fcontains "$ENV_PATH" "BACKEND_PORT=8080"
if [[ $(stat -c '%a' "$ENV_PATH") == "600" ]]; then pass ".env chmod 600"; else fail ".env Rechte: $(stat -c '%a' "$ENV_PATH")"; fi
assert_file "$SYNC_PATH"
if /bin/grep -q 'EXTRA_TRUSTED_HOSTS' "$SYNC_PATH"; then pass "sync-env-ip.sh liest EXTRA_TRUSTED_HOSTS"; else fail "sync-env-ip.sh fehlt EXTRA_TRUSTED_HOSTS"; fi
assert_file "$UNIT_PATH"
assert_fcontains "$UNIT_PATH" "Restart=always"
assert_fcontains "$UNIT_PATH" "ExecStartPre=/opt/markaspot/sync-env-ip.sh"
assert_fcontains "$UNIT_PATH" "Wants=network-online.target"
assert_fcontains "$HS/enabled_units" "markaspot"
[[ -f "$HS/installed" ]] && pass "Installations-Marker gesetzt" || fail "Installations-Marker fehlt"

t "sync-env-ip.sh übernimmt EXTRA_TRUSTED_HOSTS (Produktiv-Domains)"
printf 'EXTRA_TRUSTED_HOSTS=verwaltung.example.de,meldungen.example.de\n' >> "$ENV_PATH"
( unshare -rm env -i PATH="$HOSTBIN:/usr/sbin:/usr/bin:/sbin:/bin" \
    HARNESS_STATE="$HS" MKROOT="$MK" HOME=/root TERM=dumb LANG=C.UTF-8 \
    pct exec 200 -- /opt/markaspot/sync-env-ip.sh > "$CUR_DIR/out.log" 2>&1 )
ec=$?
assert_exit 0 "$ec"
assert_fcontains "$ENV_PATH" "TRUSTED_HOSTS=${CT_IP},markaspot,localhost,127.0.0.1,verwaltung.example.de,meldungen.example.de"
ec=$(run_installer --update); assert_exit 0 "$ec"
assert_fcontains "$ENV_PATH" "EXTRA_TRUSTED_HOSTS=verwaltung.example.de,meldungen.example.de"
assert_fcontains "$ENV_PATH" "TRUSTED_HOSTS=${CT_IP},markaspot,localhost,127.0.0.1,verwaltung.example.de,meldungen.example.de"

t "Install mit Optionen (--id, --memory, --port, --backend-port, --city)"
reset_state
ec=$(run_installer --id 222 --memory 6144 --rootfs 16 --port 9080 --backend-port 9081 --city "München" --country Germany --locale de_DE)
assert_exit 0 "$ec"
assert_fcontains "$HS/ct_222.create" "--memory 6144"
assert_fcontains "$HS/ct_222.create" "--rootfs local:16"
assert_out "Bürger-UI:       http://${CT_IP}:9080"
assert_out "Verwaltung/API:  http://${CT_IP}:9081"
assert_fcontains "$ENV_PATH" "UI_PORT=9080"
assert_fcontains "$ENV_PATH" "BACKEND_PORT=9081"
assert_fcontains "$ENV_PATH" "CITY=München"

t "DNS-Fallback (flaky) + dhclient-Hook"
reset_state
echo "getent_mode=fail_then_ok" > "$HS/getent_mode"
ec=$(run_installer); assert_exit 0 "$ec"
assert_out "DNS-Fallback aktiv"
assert_file "$MK/etc/dhcp/dhclient-enter-hooks.d/no-dns"

# ════════════════ D. Fehlerpfade ════════════════
t "pct create Exit-0-Täuschung (Spawn-Fehler) → klare Fehlerkette"
reset_state
touch "$HS/create_spawn_fail"
ec=$(run_installer); assert_exit 1 "$ec"
assert_out "läuft NICHT (Status: stopped)"
assert_out "pct start sagte:"
assert_out "startet nicht"

t "Docker-Pull scheitert 3× → Abbruch mit Hinweis"
reset_state
touch "$HS/fail_pull"
ec=$(run_installer); assert_exit 1 "$ec"
assert_out "nach 3 Versuchen fehlgeschlagen"
assert_out "Exit 137 = OOM/externer Kill"
if [[ $(grep -c 'compose pull' "$HS/docker_calls.log") -ge 3 ]]; then pass "3 Pull-Versuche gezählt"; else fail "Pull-Versuche <3"; fi

t "start.sh scheitert → Fehler + Log-Auszug"
reset_state
touch "$HS/start_fail"
ec=$(run_installer); assert_exit 1 "$ec"
assert_out "start.sh -y ist fehlgeschlagen"
assert_out "Erstinstallation fehlgeschlagen"

t "Compose-Services unvollständig → Verifikation bricht ab"
reset_state
touch "$HS/ps_ui_down"
ec=$(run_installer); assert_exit 1 "$ec"
assert_out "Compose-Services fehlen oder sind nicht hochgekommen: ui"

# ════════════════ E. Update / Status / Uninstall ════════════════
t "Update (bestehender CT): Secrets & Daten bleiben, kein Re-Install"
seed_ct
ec=$(run_installer --update); assert_exit 0 "$ec"
assert_out "Update Mark-a-Spot"
assert_out "Drupal ist bereits installiert (bootstrap: Successful)"
assert_out "Datenbank-Updates prüfen (drush updb)"
assert_out "Update abgeschlossen"
assert_fcontains "$ENV_PATH" "DB_PASSWORD=fixeddbpass"
assert_fcontains "$ENV_PATH" "DB_ROOT_PASSWORD=fixedrootpass"
assert_fcontains "$ENV_PATH" "GEOREPORT_API_KEY=fixedgeokey"
assert_fcontains "$ENV_PATH" "DRUPAL_ADMIN_PASSWORD=fixedadminpw"
assert_fcontains "$ENV_PATH" "CITY=Berlin"
assert_fcontains "$ENV_PATH" "JURISDICTION_ID=7"
assert_docker_eq 0 "start.sh"
assert_docker 1 "compose pull"
assert_docker 1 "compose up -d"

t "Update: gestoppter CT wird gestartet"
seed_ct
echo "stopped" > "$HS/ct_200.status"
sed -i 's/^200 running/200 stopped/' "$HS/ct_list"
rm -f "$HS/markaspot_active"
ec=$(run_installer --update); assert_exit 0 "$ec"
assert_out "starte ihn"
assert_out "Update abgeschlossen"

t "Update: Drupal nicht installiert → kein destruktiver Re-Install"
seed_ct
rm -f "$HS/installed"
ec=$(run_installer --update); assert_exit 1 "$ec"
assert_out "ist nicht installiert"
assert_out "--update installiert absichtlich nicht neu"

t "Update: kein Container vorhanden → Abbruch mit Hinweis"
reset_state
ec=$(run_installer --update); assert_exit 1 "$ec"
assert_out "Kein Container mit Hostname 'markaspot' gefunden"

t "Status (laufender CT)"
seed_ct
ec=$(run_installer --status); assert_exit 0 "$ec"
assert_out "Status Mark-a-Spot"
assert_out "Service:   markaspot läuft"
assert_out "Stack:     db running drupal running nginx running ui running"
assert_out "Bürger-UI: http://${CT_IP}:8081  (HTTP 200)"
assert_out "Open311:   services.json liefert Kategorien"

t "Status (gestoppter CT)"
seed_ct
echo "stopped" > "$HS/ct_200.status"
sed -i 's/^200 running/200 stopped/' "$HS/ct_list"
ec=$(run_installer --status); assert_exit 0 "$ec"
assert_out "ist nicht gestartet"
assert_out "Starten:    pct start 200"

t "Uninstall ohne --yes (nicht-interaktiv) → nichts gelöscht"
seed_ct
ec=$(run_installer_devnull --uninstall); assert_exit 1 "$ec"
assert_out "Keine Bestätigung erhalten"
[[ -f "$HS/ct_200.status" ]] && pass "CT 200 noch vorhanden" || fail "CT 200 gelöscht!"

t "Uninstall mit --uninstall --yes"
seed_ct
ec=$(run_installer --uninstall --yes); assert_exit 0 "$ec"
assert_out "Container 200 entfernt"
[[ ! -f "$HS/ct_200.status" ]] && pass "CT 200 entfernt" || fail "CT 200 noch da"

t "Bestehender Hostname ohne --force → Abbruch mit Hinweis"
seed_ct
ec=$(run_installer); assert_exit 1 "$ec"
assert_out "existiert bereits"
assert_out "--update"
assert_out "--force"

t "--force: bestehender CT wird gelöscht und neu angelegt"
seed_ct
ec=$(run_installer --force); assert_exit 0 "$ec"
assert_out "--force: lösche und lege neu an"
assert_out "Setup abgeschlossen"
assert_fcontains "$ENV_PATH" "DB_PASSWORD=fixeddbpass"
[[ -f "$HS/installed" ]] && pass "Neuinstallation abgeschlossen" || fail "Installations-Marker fehlt"

t "Neu-Installation legt frisches .env an"
reset_state
ec=$(run_installer); assert_exit 0 "$ec"
assert_file "$ENV_PATH"

echo ""
echo "════════════════════════════════════════════════════════════"
if [[ $FAILED -eq 0 ]]; then
    echo "✅ Harness: $PASSED Assertions grün, 0 rot"
else
    echo "❌ Harness: $PASSED grün, $FAILED rot"
fi
echo "════════════════════════════════════════════════════════════"
[[ $FAILED -eq 0 ]]
