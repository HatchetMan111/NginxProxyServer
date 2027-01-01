#!/usr/bin/env bash
# =============================================================================
#  Nginx Proxy Manager – Proxmox VE One-Liner Installer
#  Repo:   https://github.com/NginxProxyManager/nginx-proxy-manager
#  Zweck:  Erstellt einen unprivilegierten LXC-Container, installiert Docker CE
#          + Compose, deployt NPM (jc21/nginx-proxy-manager, neueste stabile
#          Version mit Fallback), erzeugt selbstsigniertes Wildcard-Zertifikat
#          für *.home.arpa + *.<IP>.sslip.io und legt Proxy-Hosts für die
#          angegebenen Dienste an (Default: laufende LichtValley-Dienste).
#  Aufruf (auf dem Proxmox-Host, als root):
#      bash nginx-proxy-manager.sh [--update|--status|--uninstall] [Optionen]
#  Nicht-interaktiv (Automation):
#      CTID=104 CPU=2 RAM=2048 DISK=8 bash nginx-proxy-manager.sh --non-interactive
# =============================================================================
set -Eeuo pipefail

# ── Konstanten ────────────────────────────────────────────────────────────────
APP_NAME="Nginx Proxy Manager"
APP_SLUG="nginx-proxy-manager"
APP_PORT=81                  # Admin-UI Port
REPO_URL="https://github.com/NginxProxyManager/nginx-proxy-manager"
NPM_DIR="/opt/nginx-proxy-manager"
HEALTH_PATH="/"              # NPM Admin-UI liefert 200 auf /
NPM_IMAGE_REPO="jc21/nginx-proxy-manager"
NPM_VERSION_FALLBACK="2.17.1"
NPM_VERSION="${NPM_VERSION:-}"   # leer = neueste stabile Version ermitteln
NPM_IMAGE=""

# Default: zu proxende Dienste (Zeilen: Name Backend-IP Port Schema)
# Überschreibbar per Umgebungsvariable PROXY_SERVICES oder --no-proxies.
DEFAULT_PROXY_SERVICES="admidio 10.120.1.228 8080 http
proxvpn 10.120.1.192 8090 http
opentick 10.120.1.193 8080 http
lifeos 10.120.1.216 8080 http
bulletjournal 10.120.1.232 8000 http
daily-planner 10.120.1.132 8080 http
vereinsradar 10.120.1.26 8793 http
stromnetz-live 10.120.1.64 8796 http
hermes-life-os 10.120.1.163 8080 http
alideals 10.120.1.187 8796 http
sva-studio 10.120.1.169 443 https
doco-cd 10.120.1.241 8080 http"
PROXY_SERVICES="${PROXY_SERVICES-$DEFAULT_PROXY_SERVICES}"

# ── Defaults ──────────────────────────────────────────────────────────────────
DEFAULT_CPU=2
DEFAULT_RAM=2048
DEFAULT_DISK=8
DEFAULT_BRIDGE="vmbr0"
DEFAULT_OS="debian"
DEFAULT_OS_VERSION="13"
DEFAULT_NPM_ADMIN_EMAIL="admin@lichtvalley.local"

# ── Zustand ───────────────────────────────────────────────────────────────────
CTID="${CTID:-}"
CPU="${CPU:-$DEFAULT_CPU}"
RAM="${RAM:-$DEFAULT_RAM}"
DISK="${DISK:-$DEFAULT_DISK}"
UNPRIV="${UNPRIV:-1}"
BRIDGE="${BRIDGE:-$DEFAULT_BRIDGE}"
STATIC_IP="${STATIC_IP:-}"
GATEWAY="${GATEWAY:-}"
CT_PASSWORD="${CT_PASSWORD:-}"
STORAGE="${STORAGE:-}"
TEMPLATE_VOLID=""
CT_IP=""
NON_INTERACTIVE=0
ASSUME_YES=0
NO_PROXIES=0
ACTION="install"
CURRENT_STAGE="Initialisierung"

# ── Admin-Credentials (beim ersten Start in NPM gesetzt) ─────────────────────
# Passwort wird bei Bedarf zufällig generiert und in der Zusammenfassung
# sowie in $NPM_DIR/admin-credentials.txt (im CT) ausgegeben.
ADMIN_EMAIL="${NPM_ADMIN_EMAIL:-$DEFAULT_NPM_ADMIN_EMAIL}"
ADMIN_PASSWORD="${NPM_ADMIN_PASSWORD:-}"

# ── Ausgabe ───────────────────────────────────────────────────────────────────
if [[ -t 1 ]]; then
  GN=$'\033[1;32m'; YW=$'\033[1;33m'; RD=$'\033[1;31m'
  BL=$'\033[1;34m'; CL=$'\033[0m'
else
  GN=""; YW=""; RD=""; BL=""; CL=""
fi
msg_info() { printf '%s[INFO]%s %s\n' "$BL" "$CL" "$*"; }
msg_ok()   { printf '%s[ OK ]%s %s\n' "$GN" "$CL" "$*"; }
msg_warn() { printf '%s[WARN]%s %s\n' "$YW" "$CL" "$*"; }
msg_err()  { printf '%s[FAIL]%s %s\n' "$RD" "$CL" "$*" >&2; }

# Fehlerkette
on_error() {
  local exit_code=$1 line=$2 cmd=$3
  {
    printf '\n==================== FEHLER ====================\n'
    printf 'Exit-Code : %s\n' "$exit_code"
    printf 'Zeile     : %s\n' "$line"
    printf 'Befehl    : %s\n' "$cmd"
    printf 'Phase     : %s\n' "$CURRENT_STAGE"
    printf 'CTID      : %s\n' "${CTID:-<noch nicht gesetzt>}"
    printf '================================================\n'
    printf 'Komplette Ausgabe steht oben. Für den vollen Trace erneut mit --debug starten.\n'
  } >&2
}
trap 'on_error "$?" "$LINENO" "$BASH_COMMAND"' ERR

usage() {
  cat <<EOF
${APP_NAME}-Installer für Proxmox VE

  bash $0 [Optionen]

Optionen:
  --update           Vorhandene Installation aktualisieren (neues Image, fehlende
                     Proxy-Hosts ergänzen)
  --status           Status der Installation anzeigen
  --uninstall        Container stoppen und löschen (mit --yes ohne Rückfrage)
  --yes              Rückfragen automatisch mit Ja beantworten
  --no-proxies       Keine Proxy-Hosts anlegen (nur NPM + Wildcard-Cert)
  --debug            Bash-Trace (set -x) für vollständige Fehlersuche
  --non-interactive  Keine Rückfragen, Defaults + Umgebungsvariablen verwenden
  -h, --help         Diese Hilfe

Umgebungsvariablen: CTID CPU RAM DISK UNPRIV BRIDGE STATIC_IP GATEWAY
                    STORAGE CT_PASSWORD NPM_ADMIN_EMAIL NPM_ADMIN_PASSWORD
                    NPM_VERSION PROXY_SERVICES
EOF
}

# ── Argumente ───────────────────────────────────────────────────────────────
while (($#)); do
  case "$1" in
    --update)          ACTION="update" ;;
    --status)          ACTION="status" ;;
    --uninstall)       ACTION="uninstall" ;;
    --yes|-y)          ASSUME_YES=1 ;;
    --no-proxies)      NO_PROXIES=1 ;;
    --debug|-x)        set -x ;;
    --non-interactive) NON_INTERACTIVE=1 ;;
    -h|--help)         usage; exit 0 ;;
    *)                 msg_err "Unbekannte Option: $1"; usage; exit 1 ;;
  esac
  shift
done

require_root() {
  [[ ${EUID:-$(id -u)} -eq 0 ]] || {
    msg_err "Bitte als root ausführen (Proxmox-Shell oder sudo -i)."
    exit 1
  }
  command -v pct >/dev/null || {
    msg_err "pct nicht gefunden – läuft das auf einem Proxmox-VE-Host?"
    exit 1
  }
}

# ── Interaktion ─────────────────────────────────────────────────────────────
ask() {
  local prompt=$1 default=$2 __var=$3 answer=""
  if ((NON_INTERACTIVE)); then
    printf -v "$__var" '%s' "$default"
    return
  fi
  if [[ -n "$default" ]]; then
    read -erp "${prompt} [${default}]: " answer
  else
    read -erp "${prompt}: " answer
  fi
  printf -v "$__var" '%s' "${answer:-$default}"
}

ask_yes_no() {
  local prompt=$1 default=${2:-n} answer=""
  if ((ASSUME_YES)); then
    return 0
  fi
  if ((NON_INTERACTIVE)); then
    [[ "$default" == "y" ]]
    return
  fi
  read -r -p "${prompt} [j/N]: " answer
  answer=${answer:-$default}
  [[ "$answer" =~ ^[jJyY]$ ]]
}

# ── Validierung / Suche ─────────────────────────────────────────────────────
next_free_id() {
  local id
  id=$(pvesh get /cluster/nextid --output-format json 2>/dev/null | tr -d '"' || true)
  [[ "$id" =~ ^[0-9]+$ ]] || id=100
  while pct status "$id" &>/dev/null || qm status "$id" &>/dev/null; do
    ((id++))
  done
  printf '%s\n' "$id"
}

validate_ctid() {
  local id=$1
  [[ "$id" =~ ^[0-9]+$ ]] || { msg_err "CTID muss numerisch sein."; return 1; }
  ((id >= 100 && id <= 999999999)) || {
    msg_err "CTID muss zwischen 100 und 999999999 liegen."
    return 1
  }
  if pct status "$id" &>/dev/null || qm status "$id" &>/dev/null; then
    msg_err "ID $id ist bereits belegt (CT oder VM)."
    return 1
  fi
  return 0
}

find_ctid_by_hostname() {
  local id h
  for id in $(pct list 2>/dev/null | awk 'NR>1{print $1}'); do
    h=$(pct config "$id" 2>/dev/null | awk -F': ' '/^hostname:/{print $2; exit}' || true)
    if [[ "$h" == "$APP_SLUG" ]]; then
      printf '%s\n' "$id"
      return 0
    fi
  done
  return 1
}

# ── Storage: Thin-Pools zuerst, aber nur mit Reserve ────────────────────────
select_storage() {
  if [[ -n "$STORAGE" ]]; then
    pvesm status --content rootdir 2>/dev/null | awk 'NR>1 {print $1}' \
      | grep -qx "$STORAGE" || {
      msg_err "Storage '$STORAGE' existiert nicht oder unterstützt kein rootdir."
      exit 1
    }
    msg_warn "Storage '${STORAGE}' explizit vorgegeben – Platz/Reserve selbst geprüft?"
    return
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
        reserve_gb=$(LC_ALL=C awk -v t="$total_gb" 'BEGIN { r = t + 0; r = r * 0.25; if (r < 5) r = 5; printf "%.1f", r }')
        fits=$(LC_ALL=C awk -v a="$avail_gb" -v d="$DISK" -v r="$reserve_gb" \
          'BEGIN { a += 0; d += 0; r += 0; print (a - d >= r) ? "1" : "0" }')
        ((fits)) && [[ -z "$thin_pick" ]] && { thin_pick="$name"; thin_pick_avail="$avail_gb"; }
        ;;
      dir|lvm)
        fits=$(LC_ALL=C awk -v a="$avail_gb" -v d="$DISK" 'BEGIN { a += 0; d += 0; print (a >= d) ? "1" : "0" }')
        ((fits)) && [[ -z "$other_pick" ]] && { other_pick="$name"; other_pick_avail="$avail_gb"; }
        ;;
    esac
  done

  if [[ -n "$thin_pick" ]]; then
    STORAGE="$thin_pick"
    msg_info "Storage automatisch gewählt: ${STORAGE} (Thin-Pool, ${thin_pick_avail} GB frei)"
  elif [[ -n "$other_pick" ]]; then
    STORAGE="$other_pick"
    msg_info "Storage automatisch gewählt: ${STORAGE} (${other_pick_avail} GB frei)"
    msg_info "Hinweis: Thin-Pool hatte nicht genug Platz/Reserve – daher ${STORAGE}."
  else
    msg_err "Kein Storage hat genug freien Platz für ${DISK} GB (Thin-Pool zusätzlich mit 25 %/min. 5 GB Reserve)."
    msg_info "pvesm status prüfen, aufräumen, kleineres Disk wählen oder STORAGE explizit setzen."
    exit 1
  fi
}

# ── Template ────────────────────────────────────────────────────────────────
select_template() {
  CURRENT_STAGE="Template"
  msg_info "Aktualisiere Template-Liste (pveam update)"
  pveam update >/dev/null 2>&1 || msg_warn "pveam update fehlgeschlagen – nutze vorhandene Template-Liste."

  local arch
  arch=$(dpkg --print-architecture 2>/dev/null || uname -m)
  # dpkg: amd64/arm64; uname: x86_64/aarch64
  case "$arch" in
    amd64|x86_64) arch="amd64" ;;
    arm64|aarch64) arch="arm64" ;;
  esac

  local tpl
  tpl=$(pveam available --section system 2>/dev/null \
    | awk -v p="^${DEFAULT_OS}-${DEFAULT_OS_VERSION}-standard_.*_${arch}\.tar" '$2 ~ p {print $2}' \
    | sort -V | tail -n1)
  [[ -n "$tpl" ]] || {
    msg_err "Kein Template ${DEFAULT_OS}-${DEFAULT_OS_VERSION}-standard für ${arch} verfügbar."
    exit 1
  }

  msg_info "Lade Template ${tpl}"
  pveam download local "$tpl" >/dev/null 2>&1 || true

  TEMPLATE_VOLID=$(pveam list local 2>/dev/null | awk '{print $1}' \
    | grep -F "$tpl" | head -n1 || true)
  [[ -n "$TEMPLATE_VOLID" ]] || {
    msg_err "Template ${tpl} wurde nicht in 'local' gefunden."
    exit 1
  }
  msg_ok "Template: ${TEMPLATE_VOLID}"
}

# ── NPM-Version ermitteln ───────────────────────────────────────────────────
resolve_npm_version() {
  if [[ -n "$NPM_VERSION" ]]; then
    NPM_IMAGE="${NPM_IMAGE_REPO}:${NPM_VERSION}"
    msg_info "NPM-Version (vorgegeben): ${NPM_VERSION}"
    return 0
  fi

  local ver=""
  if command -v jq >/dev/null 2>&1; then
    # 1) Docker-Hub-Tags (neueste stabile numerische Version)
    ver=$(curl -fsSL --max-time 15 \
      "https://hub.docker.com/v2/repositories/${NPM_IMAGE_REPO}/tags?page_size=50&ordering=last_updated" 2>/dev/null \
      | jq -r '.results[].name' 2>/dev/null \
      | grep -E '^[0-9]+(\.[0-9]+)+$' | sort -V | tail -n1 || true)
    # 2) Fallback: GitHub-Release
    if [[ -z "$ver" ]]; then
      ver=$(curl -fsSL --max-time 15 \
        "https://api.github.com/repos/NginxProxyManager/nginx-proxy-manager/releases/latest" 2>/dev/null \
        | jq -r '.tag_name // empty' 2>/dev/null | sed 's/^v//' || true)
    fi
  fi

  if [[ "$ver" =~ ^[0-9]+(\.[0-9]+)+$ ]]; then
    NPM_VERSION="$ver"
  else
    NPM_VERSION="$NPM_VERSION_FALLBACK"
    msg_warn "NPM-Version nicht ermittelbar – Fallback ${NPM_VERSION}"
  fi
  NPM_IMAGE="${NPM_IMAGE_REPO}:${NPM_VERSION}"
  msg_info "NPM-Version: ${NPM_VERSION}"
}

# ── Container ───────────────────────────────────────────────────────────────
create_container() {
  CURRENT_STAGE="Container-Erstellung"
  local net="name=eth0,bridge=${BRIDGE}"
  if [[ -n "$STATIC_IP" ]]; then
    net+=",ip=${STATIC_IP}"
    [[ -n "$GATEWAY" ]] && net+=",gw=${GATEWAY}"
  else
    net+=",ip=dhcp"
  fi

  local -a args=(
    "$CTID" "$TEMPLATE_VOLID"
    --hostname "$APP_SLUG"
    --cores "$CPU"
    --memory "$RAM"
    --swap "$RAM"
    --rootfs "${STORAGE}:${DISK}"
    --net0 "$net"
    --unprivileged "$UNPRIV"
    --features "nesting=1,keyctl=1"
    --onboot 1
    --start 1
    --description "${APP_NAME} – ${REPO_URL}"
  )
  [[ -n "$CT_PASSWORD" ]] && args+=(--password "$CT_PASSWORD")

  msg_info "Erstelle Container ${CTID}: ${CPU} vCPU, ${RAM} MB RAM, ${DISK} GB Disk, ${STORAGE}"
  pct create "${args[@]}"
  msg_ok "Container ${CTID} erstellt und gestartet"
}

wait_for_container() {
  CURRENT_STAGE="Container-Start"
  local i
  for ((i = 1; i <= 60; i++)); do
    pct status "$CTID" 2>/dev/null | grep -q running && break
    sleep 1
  done
  pct status "$CTID" 2>/dev/null | grep -q running || {
    msg_err "Container ${CTID} läuft nach 60 s nicht."
    exit 1
  }

  for ((i = 1; i <= 90; i++)); do
    CT_IP=$(pct exec "$CTID" -- ip -4 -o addr show dev eth0 2>/dev/null \
      | awk '{print $4}' | cut -d/ -f1 | head -n1 || true)
    [[ -n "$CT_IP" ]] && break
    sleep 1
  done
  [[ -n "$CT_IP" ]] || {
    msg_err "Container ${CTID} hat keine IPv4-Adresse erhalten."
    pct exec "$CTID" -- ip addr || true
    exit 1
  }
  msg_ok "Container-IP: ${CT_IP}"
}

# ── Compose-Datei schreiben ─────────────────────────────────────────────────
write_compose_file() {
  pct exec "$CTID" -- mkdir -p "$NPM_DIR"
  cat <<COMPOSE_EOF | pct exec "$CTID" -- tee "$NPM_DIR/docker-compose.yml" >/dev/null
services:
  app:
    image: ${NPM_IMAGE}
    container_name: nginx-proxy-manager
    restart: unless-stopped
    environment:
      TZ: Europe/Berlin
      INITIAL_ADMIN_EMAIL: \${INITIAL_ADMIN_EMAIL}
      INITIAL_ADMIN_PASSWORD: \${INITIAL_ADMIN_PASSWORD}
    ports:
      - "80:80"
      - "443:443"
      - "81:81"
    volumes:
      - ./data:/data
      - ./letsencrypt:/etc/letsencrypt
COMPOSE_EOF
}

# ── Docker + NPM Installation ───────────────────────────────────────────────
write_npm_setup_script() {
  CURRENT_STAGE="Setup-Skript"
  cat <<'NPM_SETUP_EOF' | pct exec "$CTID" -- tee "$NPM_DIR/npm-setup.sh" >/dev/null
#!/usr/bin/env bash
set -Eeuo pipefail
BASE="${NPM_API_BASE:-http://127.0.0.1:81}"
DIR="${NPM_SETUP_DIR:-/opt/nginx-proxy-manager}"
CT_IP="${CT_IP:?CT_IP fehlt}"
CERT_FILE="$DIR/wildcard.crt"
KEY_FILE="$DIR/wildcard.key"
SERVICES_FILE="$DIR/services.txt"
LOGIN_FILE="$DIR/login.json"

# 1) Warten bis Backend-API antwortet + Login
TOKEN=""
for i in $(seq 1 90); do
  TOKEN=$(curl -sS --max-time 5 -X POST "$BASE/api/tokens" \
    -H 'Content-Type: application/json' -d @"$LOGIN_FILE" 2>/dev/null \
    | jq -r '.token // empty' 2>/dev/null || true)
  [ -n "$TOKEN" ] && break
  sleep 2
done
if [ -z "$TOKEN" ]; then
  echo "NPM-Login fehlgeschlagen (Backend nicht bereit?)" >&2
  exit 1
fi
echo "NPM-Login OK"

# 2) Wildcard-Zertifikat anlegen (falls nicht vorhanden)
CERT_ID=$(curl -sS --max-time 20 -H "Authorization: Bearer $TOKEN" \
  "$BASE/api/nginx/certificates" 2>/dev/null \
  | jq -r '.[] | select(.provider=="other") | select((.domain_names | tostring) | contains("*.home.arpa")) | .id' \
  | head -n1 || true)
if [ -z "$CERT_ID" ] || [ "$CERT_ID" = "null" ]; then
  PAYLOAD=$(jq -n \
    --rawfile cert "$CERT_FILE" \
    --rawfile key "$KEY_FILE" \
    --arg ct "$CT_IP" \
    '{provider:"other", nice_name:"Wildcard *.home.arpa (self-signed)",
      domain_names:["*.home.arpa", ("*."+$ct+".sslip.io"), ($ct+".sslip.io")],
      meta:{certificate:$cert, certificate_key:$key}}')
  CERT_ID=$(curl -sS --max-time 20 -X POST "$BASE/api/nginx/certificates" \
    -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
    -d "$PAYLOAD" | jq -r '.id // empty')
fi
[ -n "$CERT_ID" ] && [ "$CERT_ID" != "null" ] || { echo "Zertifikat-Anlage fehlgeschlagen" >&2; exit 1; }
echo "Zertifikat-ID: $CERT_ID"

# 3) Zertifikat-Dateien hochladen (schreibt /data/custom_ssl/npm-$CERT_ID)
curl -sS --max-time 30 -X POST "$BASE/api/nginx/certificates/$CERT_ID/upload" \
  -H "Authorization: Bearer $TOKEN" \
  -F "certificate=@$CERT_FILE" \
  -F "certificate_key=@$KEY_FILE" >/dev/null
echo "Zertifikat hochgeladen"

# 4) Proxy-Hosts anlegen (idempotent, leere Datei = keine)
while read -r name ip port scheme; do
  [ -n "$name" ] || continue
  [ -n "${scheme:-}" ] || scheme="http"
  DOM1="$name.home.arpa"
  DOM2="$name.$CT_IP.sslip.io"
  EXISTS=$(curl -sS --max-time 20 -H "Authorization: Bearer $TOKEN" \
    "$BASE/api/nginx/proxy-hosts" | jq --arg d "$DOM1" '[.[] | select(.domain_names | index($d))] | length')
  if [ "$EXISTS" != "0" ]; then
    echo "EXISTS $DOM1"
    continue
  fi
  ADV=""
  if [ "$name" = "doco-cd" ]; then
    ADV='proxy_redirect ~^http://([^:/]+):8080/(.*)$ $scheme://$1/$2;'
  fi
  PAYLOAD=$(jq -n \
    --arg d1 "$DOM1" --arg d2 "$DOM2" --arg scheme "$scheme" \
    --arg ip "$ip" --argjson port "$port" --argjson cert_id "$CERT_ID" \
    --arg adv "$ADV" \
    '{domain_names:[$d1,$d2], forward_scheme:$scheme, forward_host:$ip, forward_port:$port,
      certificate_id:$cert_id, ssl_forced:false, hsts_enabled:false, hsts_subdomains:false,
      trust_forwarded_proto:true, http2_support:true, block_exploits:true,
      caching_enabled:false, allow_websocket_upgrade:true, access_list_id:0,
      advanced_config:$adv, enabled:true, meta:{}, locations:[]}')
  CODE=$(curl -sS --max-time 20 -o /tmp/proxy-host.json -w '%{http_code}' \
    -X POST "$BASE/api/nginx/proxy-hosts" \
    -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
    -d "$PAYLOAD")
  if [ "$CODE" = "201" ] || [ "$CODE" = "200" ]; then
    echo "CREATED $DOM1 -> $scheme://$ip:$port"
  else
    echo "FEHLER $DOM1 (HTTP $CODE): $(head -c 200 /tmp/proxy-host.json)" >&2
  fi
done < "$SERVICES_FILE"
NPM_SETUP_EOF
  pct exec "$CTID" -- chmod 700 "$NPM_DIR/npm-setup.sh"
}

install_app() {
  CURRENT_STAGE="Docker + NPM Installation"

  msg_info "Installiere Docker CE + Compose im Container"
  pct exec "$CTID" -- bash -c '
    set -Eeuo pipefail
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y -qq curl ca-certificates gnupg lsb-release jq
    curl -fsSL https://download.docker.com/linux/debian/gpg | gpg --dearmor -o /usr/share/keyrings/docker-archive-keyring.gpg
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/docker-archive-keyring.gpg] https://download.docker.com/linux/debian $(lsb_release -cs) stable" > /etc/apt/sources.list.d/docker.list
    apt-get update -qq
    apt-get install -y -qq docker-ce docker-ce-cli containerd.io docker-compose-plugin
    systemctl enable --now docker
  '

  resolve_npm_version

  # NPM Verzeichnis und Config - Dateien per pct push vom Host schreiben
  msg_info "Erstelle NPM Docker-Compose und Selbstsigniertes Zertifikat"

  # 1. Verzeichnisse anlegen
  pct exec "$CTID" -- mkdir -p "$NPM_DIR/data" "$NPM_DIR/letsencrypt"

  # 2. .env schreiben (INITIAL_ADMIN_* nur für den ersten Start)
  cat <<ENV_EOF | pct exec "$CTID" -- tee "$NPM_DIR/.env" >/dev/null
INITIAL_ADMIN_EMAIL=$ADMIN_EMAIL
INITIAL_ADMIN_PASSWORD=$ADMIN_PASSWORD
ENV_EOF
  pct exec "$CTID" -- chmod 600 "$NPM_DIR/.env"

  # 3. Zugangsdaten-Notiz im CT (lesbar für root)
  cat <<CREDS_EOF | pct exec "$CTID" -- tee "$NPM_DIR/admin-credentials.txt" >/dev/null
NPM_ADMIN_EMAIL=$ADMIN_EMAIL
NPM_ADMIN_PASSWORD=$ADMIN_PASSWORD
CREDS_EOF
  pct exec "$CTID" -- chmod 600 "$NPM_DIR/admin-credentials.txt"

  # 4. openssl.cnf schreiben
  cat <<SSL_EOF | pct exec "$CTID" -- tee "$NPM_DIR/openssl.cnf" >/dev/null
[req]
distinguished_name = req_distinguished_name
x509_extensions = v3_req
prompt = no
[req_distinguished_name]
CN = *.home.arpa
O = LichtValley LAN
[v3_req]
subjectAltName = DNS:*.home.arpa, DNS:*.$CT_IP.sslip.io, DNS:$CT_IP.sslip.io, IP:$CT_IP
basicConstraints = CA:FALSE
keyUsage = digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
SSL_EOF

  # 5. Wildcard-Cert erzeugen
  pct exec "$CTID" -- bash -c "
    cd '$NPM_DIR'
    openssl req -x509 -newkey rsa:2048 -nodes -days 365 \
      -keyout wildcard.key -out wildcard.crt -config openssl.cnf >/dev/null 2>&1
    chmod 600 wildcard.key
  "

  # 6. docker-compose.yml schreiben
  write_compose_file

  # 7. Login-Daten für die NPM-API (JSON, chmod 600)
  cat <<LOGIN_EOF | pct exec "$CTID" -- tee "$NPM_DIR/login.json" >/dev/null
{"identity":"$ADMIN_EMAIL","secret":"$ADMIN_PASSWORD"}
LOGIN_EOF
  pct exec "$CTID" -- chmod 600 "$NPM_DIR/login.json"

  # 8. Liste der zu proxenden Dienste (Name IP Port Schema)
  if ((NO_PROXIES)); then
    pct exec "$CTID" -- bash -c ": > '$NPM_DIR/services.txt'"
  else
    printf '%s\n' "$PROXY_SERVICES" | pct exec "$CTID" -- tee "$NPM_DIR/services.txt" >/dev/null
  fi

  # 9. Container-seitiges Setup-Skript (wartet auf API, Login, Cert, Proxy-Hosts)
  write_npm_setup_script

  # Start NPM und warte auf Backend (Pull/Start mit Retry gegen transiente Registry-Fehler)
  msg_info "Starte NPM Container und warte auf Backend"
  pct exec "$CTID" -- bash -c "
    cd '${NPM_DIR}'
    ok=0
    for attempt in 1 2 3; do
      if docker compose pull && docker compose up -d; then ok=1; break; fi
      echo \"Docker Pull/Start fehlgeschlagen (Versuch \$attempt/3) – Retry in 5s\"
      sleep 5
    done
    if [ \"\$ok\" != \"1\" ]; then
      echo 'FEHLER: NPM-Image konnte nicht geladen/gestartet werden'
      exit 1
    fi
    ready=0
    for i in {1..60}; do
      if curl -fsS --max-time 3 http://127.0.0.1:81/ >/dev/null 2>&1; then
        echo 'NPM UI erreichbar'
        ready=1
        break
      fi
      sleep 2
    done
    if [ \"\$ready\" != \"1\" ]; then
      echo 'FEHLER: NPM UI nach 120s nicht erreichbar'
      docker logs nginx-proxy-manager --tail 20 || true
      exit 1
    fi
  "

  # Wildcard-Cert in NPM hochladen und Proxy-Hosts anlegen
  msg_info "Konfiguriere NPM: Wildcard-Cert + Proxy-Hosts"
  pct exec "$CTID" -- env "CT_IP=${CT_IP}" bash "$NPM_DIR/npm-setup.sh"
}

setup_service() {
  # NPM läuft als Docker-Container, kein systemd-Service nötig (Docker restart policy)
  msg_info "NPM läuft per Docker restart:unless-stopped – systemd-Unit nicht nötig"
}

# ── Verifikation ────────────────────────────────────────────────────────────
verify() {
  CURRENT_STAGE="Verifikation"
  local ok=1

  # NPM Container läuft?
  if pct exec "$CTID" -- docker ps --format '{{.Names}}' | grep -q nginx-proxy-manager; then
    msg_ok "NPM Docker-Container läuft"
  else
    msg_err "NPM Docker-Container läuft NICHT"
    ok=0
  fi

  # Admin-UI erreichbar?
  if curl -fsS --max-time 10 "http://${CT_IP}:${APP_PORT}${HEALTH_PATH}" >/dev/null; then
    msg_ok "NPM Admin-UI erreichbar unter http://${CT_IP}:${APP_PORT}${HEALTH_PATH}"
  else
    msg_err "NPM Admin-UI nicht erreichbar auf Port ${APP_PORT}"
    ok=0
  fi

  # Konfigurierte Proxy-Hosts testen (aus services.txt im CT)
  local svc_names first_name=""
  svc_names=$(pct exec "$CTID" -- awk 'NF{print $1}' "$NPM_DIR/services.txt" 2>/dev/null | head -n 3 || true)
  for host in $svc_names; do
    if curl -fsS --max-time 8 -H "Host: ${host}.home.arpa" "http://${CT_IP}/" >/dev/null 2>&1; then
      msg_ok "Proxy ${host}.home.arpa -> OK"
    else
      msg_warn "Proxy ${host}.home.arpa -> noch nicht erreichbar (DNS-Eintrag im Router nötig)"
    fi
    [[ -z "$first_name" ]] && first_name="$host"
  done

  # HTTPS mit SNI (--resolve) für den ersten Proxy-Host
  if [[ -n "$first_name" ]]; then
    local https_code
    https_code=$(curl -skS --max-time 8 \
      --resolve "${first_name}.home.arpa:443:${CT_IP}" \
      -o /dev/null -w '%{http_code}' "https://${first_name}.home.arpa/" 2>/dev/null || true)
    if [[ "$https_code" =~ ^[234][0-9][0-9]$ ]]; then
      msg_ok "HTTPS ${first_name}.home.arpa -> ${https_code}"
    else
      msg_warn "HTTPS ${first_name}.home.arpa -> ${https_code:-000} (Cert/Proxy prüfen)"
    fi
  fi

  if ((!ok)); then
    msg_info "---- Diagnose ----"
    pct exec "$CTID" -- docker logs nginx-proxy-manager --tail 30 2>&1 || true
    msg_err "Installation unvollständig – siehe Ausgabe oben."
    exit 1
  fi
}

summary() {
  # Zugangsdaten ggf. aus dem CT nachlesen (Update-Pfad)
  if [[ -z "$ADMIN_PASSWORD" ]] && pct exec "$CTID" -- test -f "$NPM_DIR/admin-credentials.txt" 2>/dev/null; then
    local creds
    creds=$(pct exec "$CTID" -- cat "$NPM_DIR/admin-credentials.txt" 2>/dev/null || true)
    ADMIN_EMAIL=$(printf '%s\n' "$creds" | sed -n 's/^NPM_ADMIN_EMAIL=//p' | head -n1)
    ADMIN_PASSWORD=$(printf '%s\n' "$creds" | sed -n 's/^NPM_ADMIN_PASSWORD=//p' | head -n1)
  fi
  ADMIN_EMAIL=${ADMIN_EMAIL:-$DEFAULT_NPM_ADMIN_EMAIL}

  printf '\n'
  msg_ok "${APP_NAME} wurde erfolgreich installiert."
  printf '  Version   : %s\n' "${NPM_VERSION:-unbekannt}"
  printf '  Admin-UI  : %shttp://%s:%s%s\n' "$GN" "$CT_IP" "$APP_PORT" "$CL"
  printf '  DNS-Name  : %shttp://nginx-proxy-manager.home.arpa:%s%s\n' "$GN" "$APP_PORT" "$CL"
  if [[ -n "$ADMIN_PASSWORD" ]]; then
    printf '  Login     : %s / %s\n' "$ADMIN_EMAIL" "$ADMIN_PASSWORD"
  else
    printf '  Login     : siehe %s/admin-credentials.txt im CT\n' "$NPM_DIR"
  fi
  printf '  Hostname  : %s\n' "$APP_SLUG"
  printf '  CTID      : %s\n' "$CTID"
  local storage_info="${STORAGE:-}"
  if [[ -z "$storage_info" ]]; then
    storage_info=$(pct config "$CTID" 2>/dev/null \
      | awk -F': ' '/^rootfs/ {split($2, a, ":"); print a[1]; exit}' || true)
  fi
  printf '  Ressourcen: %s vCPU, %s MB RAM, %s GB Disk' "$CPU" "$RAM" "$DISK"
  [[ -n "$storage_info" ]] && printf ' (%s)' "$storage_info"
  printf '\n'
  if [[ -n "$CT_PASSWORD" ]]; then
    printf '  Root-PW   : %s (wird im Klartext angezeigt – danach ändern!)\n' "$CT_PASSWORD"
  fi
  printf '\n'

  # Konfigurierte Proxy-Hosts aus dem CT (Fallback: PROXY_SERVICES)
  local svc_list=""
  svc_list=$(pct exec "$CTID" -- cat "$NPM_DIR/services.txt" 2>/dev/null || true)
  [[ -n "$svc_list" ]] || svc_list="$PROXY_SERVICES"
  if [[ -n "${svc_list//[[:space:]]/}" ]]; then
    printf '%sWICHTIG:%s Im Router (10.120.1.1) lokale A-Records anlegen:\n' "$YW" "$CL"
    while read -r name _ip _port _scheme; do
      [[ -n "$name" ]] && printf '  %-27s -> %s\n' "${name}.home.arpa" "$CT_IP"
    done <<< "$svc_list"
    printf '  (nginx-proxy-manager.home.arpa zeigt per DHCP automatisch auf %s)\n' "$CT_IP"
    printf '\n'
  fi
  printf '  Update    : CTID=%s bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/NginxProxyServer/main/install/nginx-proxy-manager.sh)" -- --update\n' "$CTID"
  printf '  Status    : bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/NginxProxyServer/main/install/nginx-proxy-manager.sh)" -- --status\n'
  printf '  Konsole   : pct enter %s\n' "$CTID"
}

# ── Status ──────────────────────────────────────────────────────────────────
status_script() {
  CURRENT_STAGE="Status"
  if [[ -z "$CTID" ]]; then
    CTID=$(find_ctid_by_hostname || true)
  fi
  if [[ -z "$CTID" ]] || ! pct status "$CTID" &>/dev/null; then
    msg_err "Keine ${APP_NAME}-Installation gefunden (kein CT mit Hostname ${APP_SLUG})."
    exit 1
  fi
  local status
  status=$(pct status "$CTID" 2>/dev/null | awk '{print $2}')
  msg_info "CT ${CTID} (${APP_SLUG}): ${status}"

  if [[ "$status" == "running" ]]; then
    CT_IP=$(pct exec "$CTID" -- ip -4 -o addr show dev eth0 2>/dev/null \
      | awk '{print $4}' | cut -d/ -f1 | head -n1 || true)
    [[ -n "$CT_IP" ]] && printf '  IP        : %s\n' "$CT_IP"

    local img cont
    img=$(pct exec "$CTID" -- docker inspect nginx-proxy-manager --format '{{.Config.Image}}' 2>/dev/null || true)
    cont=$(pct exec "$CTID" -- docker ps --filter name=nginx-proxy-manager --format '{{.Status}}' 2>/dev/null || true)
    printf '  Container : %s (%s)\n' "${cont:-nicht gefunden}" "${img:-unbekannt}"

    if [[ -n "$CT_IP" ]]; then
      local code
      code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "http://${CT_IP}:${APP_PORT}${HEALTH_PATH}" 2>/dev/null || true)
      printf '  Admin-UI  : http://%s:%s -> HTTP %s\n' "$CT_IP" "$APP_PORT" "${code:-000}"
    fi

    local api_info
    api_info=$(pct exec "$CTID" -- bash -c '
      TOKEN=$(curl -sS --max-time 10 -X POST http://127.0.0.1:81/api/tokens \
        -H "Content-Type: application/json" -d @/opt/nginx-proxy-manager/login.json 2>/dev/null \
        | jq -r ".token // empty" 2>/dev/null || true)
      if [ -n "$TOKEN" ]; then
        PH=$(curl -sS --max-time 10 -H "Authorization: Bearer $TOKEN" \
          http://127.0.0.1:81/api/nginx/proxy-hosts 2>/dev/null | jq length 2>/dev/null || echo "?")
        CE=$(curl -sS --max-time 10 -H "Authorization: Bearer $TOKEN" \
          http://127.0.0.1:81/api/nginx/certificates 2>/dev/null | jq length 2>/dev/null || echo "?")
        echo "proxy_hosts=$PH certificates=$CE"
      else
        echo "api_login=failed"
      fi
    ' 2>/dev/null || true)
    [[ -n "$api_info" ]] && printf '  NPM-API   : %s\n' "$api_info"

    local onboot
    onboot=$(pct config "$CTID" 2>/dev/null | awk -F': ' '/^onboot:/{print $2; exit}' || true)
    printf '  onboot    : %s\n' "${onboot:-?}"
  fi
}

# ── Update ──────────────────────────────────────────────────────────────────
update_script() {
  CURRENT_STAGE="Update"
  pct status "$CTID" &>/dev/null || {
    msg_err "Container ${CTID} existiert nicht."
    exit 1
  }
  pct status "$CTID" | grep -q running || pct start "$CTID"
  wait_for_container

  resolve_npm_version
  write_compose_file
  write_npm_setup_script

  msg_info "Ziehe Image ${NPM_IMAGE} und deploye neu"
  pct exec "$CTID" -- bash -c "
    cd '${NPM_DIR}'
    ok=0
    for attempt in 1 2 3; do
      if docker compose pull && docker compose up -d; then ok=1; break; fi
      echo \"Docker Pull/Update fehlgeschlagen (Versuch \$attempt/3) – Retry in 5s\"
      sleep 5
    done
    if [ \"\$ok\" != \"1\" ]; then
      echo 'FEHLER: NPM-Update fehlgeschlagen'
      exit 1
    fi
    # Cert und Proxy-Hosts bleiben in /data erhalten
  "

  # Warte auf Admin-UI
  local i code=""
  for ((i = 1; i <= 60; i++)); do
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 "http://${CT_IP}:${APP_PORT}${HEALTH_PATH}" 2>/dev/null || true)
    [[ "$code" == "200" ]] && break
    sleep 2
  done

  # Fehlende Proxy-Hosts/Cert ergänzen (idempotent; Login-Fehler nur Warnung)
  if pct exec "$CTID" -- test -x "$NPM_DIR/npm-setup.sh" 2>/dev/null; then
    pct exec "$CTID" -- env "CT_IP=${CT_IP}" bash "$NPM_DIR/npm-setup.sh" \
      || msg_warn "npm-setup.sh fehlgeschlagen (Admin-Passwort geändert?)"
  fi

  verify
  msg_ok "Update abgeschlossen."
}

# ── Uninstall ───────────────────────────────────────────────────────────────
uninstall_script() {
  CURRENT_STAGE="Deinstallation"
  if [[ -z "$CTID" ]]; then
    CTID=$(find_ctid_by_hostname || true)
  fi
  if [[ -z "$CTID" ]] || ! pct status "$CTID" &>/dev/null; then
    msg_err "Keine ${APP_NAME}-Installation gefunden."
    exit 1
  fi
  if ((!ASSUME_YES)); then
    if ((NON_INTERACTIVE)); then
      msg_err "Für --uninstall im nicht-interaktiven Modus bitte --yes angeben."
      exit 1
    fi
    if ! ask_yes_no "Container ${CTID} (${APP_SLUG}) wirklich stoppen und löschen?" n; then
      msg_info "Abgebrochen."
      exit 0
    fi
  fi
  pct stop "$CTID" 2>/dev/null || true
  pct destroy "$CTID" --purge
  msg_ok "Container ${CTID} gestoppt und gelöscht."
}

# ── Hauptablauf ─────────────────────────────────────────────────────────────
main() {
  require_root

  if [[ "$ACTION" == "status" ]]; then
    status_script
    exit 0
  fi

  if [[ "$ACTION" == "uninstall" ]]; then
    uninstall_script
    exit 0
  fi

  if [[ "$ACTION" == "update" ]]; then
    if [[ -z "$CTID" ]]; then
      CTID=$(find_ctid_by_hostname || true)
    fi
    if [[ -z "$CTID" ]]; then
      if ((NON_INTERACTIVE)); then
        msg_err "Für --update muss CTID gesetzt sein."
        exit 1
      fi
      ask "Container-ID der bestehenden Installation" "" CTID
    fi
    update_script
    summary
    exit 0
  fi

  if [[ -z "$CTID" ]]; then
    CTID=$(next_free_id)
  fi

  # Idempotenz
  if pct status "$CTID" &>/dev/null; then
    msg_warn "Container ${CTID} existiert bereits."
    if ask_yes_no "Update von ${APP_NAME} in ${CTID} durchführen?" y; then
      update_script
      summary
      exit 0
    fi
    msg_info "Kein Update gewünscht – beende."
    exit 0
  fi

  # Interaktive Abfragen
  if ((!NON_INTERACTIVE)); then
    local input
    ask "Container-ID" "$CTID" input
    while ! validate_ctid "$input"; do
      ask "Container-ID" "$CTID" input
    done
    CTID="$input"

    ask "CPU-Kerne" "$CPU" CPU
    ask "RAM in MB" "$RAM" RAM
    ask "Disk in GB" "$DISK" DISK

    if ask_yes_no "Unprivileged Container (empfohlen)?" y; then
      UNPRIV=1
    else
      UNPRIV=0
      msg_warn "Privileged Container: mehr Rechte im Host-Kernel. Nur wenn die App es zwingend braucht."
    fi

    ask "Statische IP (CIDR, leer = DHCP)" "$STATIC_IP" STATIC_IP
    if [[ -n "$STATIC_IP" ]]; then
      ask "Gateway" "$GATEWAY" GATEWAY
    fi
    ask "Root-Passwort für den Container (leer = generieren)" "$CT_PASSWORD" CT_PASSWORD
    [[ -n "$CT_PASSWORD" ]] || CT_PASSWORD=$(openssl rand -base64 12)
  fi

  # Zufälliges NPM-Admin-Passwort, falls nicht per Env vorgegeben
  if [[ -z "$ADMIN_PASSWORD" ]]; then
    ADMIN_PASSWORD=$(openssl rand -base64 24 | tr -dc 'A-Za-z0-9' | head -c 20)
  fi

  if ((NO_PROXIES)); then
    PROXY_SERVICES=""
    msg_info "--no-proxies: Es werden keine Proxy-Hosts angelegt."
  fi

  select_storage
  select_template
  validate_ctid "$CTID" || exit 1
  create_container
  wait_for_container
  install_app
  setup_service
  verify
  summary
}

if [[ "${BASH_SOURCE[0]:-$0}" == "$0" ]]; then
  main "$@"
fi
