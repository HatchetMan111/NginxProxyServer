#!/usr/bin/env bash
# =============================================================================
#  Nginx Proxy Manager – Mock-Harness
#  Testet install/nginx-proxy-manager.sh ohne echten Proxmox-Host:
#   - statische Checks: bash -n, shellcheck
#   - CLI: --help, unbekannte Option, Source-Guard
#   - Funktionen per Source + gemocktem PATH: Version, Storage, Template, CT-Suche
#   - eingebettetes npm-setup.sh gegen einen lokalen Mock-NPM-API-Server
#     (inkl. Idempotenz + leerer services.txt)
#  Usage: bash harness/run.sh
# =============================================================================
set -u

SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/install/nginx-proxy-manager.sh"
[[ -f "$SCRIPT" ]] || { echo "✘ Installer nicht gefunden: $SCRIPT"; exit 1; }

MK=$(mktemp -d /tmp/npm-harness.XXXXXX)
KEEP="${HARNESS_KEEP:-0}"
trap 'if [[ "$KEEP" == "1" ]]; then echo "(Behalten: $MK)"; else rm -rf "$MK"; fi' EXIT

BIN="$MK/bin"
mkdir -p "$BIN" "$MK/fixtures" "$MK/setup"

PASSED=0
FAILED=0
CUR=""

pass() { PASSED=$((PASSED + 1)); echo "  ✔ $CUR – $1"; }
fail() { FAILED=$((FAILED + 1)); echo "  ✘ $CUR – $1${2:+ ($2)}"; }

t() { CUR="$1"; echo "→ $CUR"; }

assert_eq() {
  if [[ "$2" == "$3" ]]; then pass "$1 = $2"; else fail "$1: erwartet '$3', erhalten '$2'"; fi
}
assert_contains() {
  if grep -qF -- "$2" <<< "$1"; then pass "Ausgabe enthält: $2"; else fail "Ausgabe enthält NICHT: $2"; fi
}
assert_rc() {
  if [[ "$2" == "$3" ]]; then pass "Exit-Code $2"; else fail "Exit-Code $2, erwartet $3"; fi
}

# ── Mocks im PATH ───────────────────────────────────────────────────────────
cat > "$BIN/pvesm" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "status" ]]; then
  [[ -n "${MOCK_PVESM_FILE:-}" && -f "$MOCK_PVESM_FILE" ]] && cat "$MOCK_PVESM_FILE" && exit 0
fi
exit 1
EOF

cat > "$BIN/pveam" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  update) exit 0 ;;
  available) [[ -f "${MOCK_PVEAM_AVAIL:-}" ]] && cat "$MOCK_PVEAM_AVAIL"; exit 0 ;;
  download) exit 0 ;;
  list) [[ -f "${MOCK_PVEAM_LIST:-}" ]] && cat "$MOCK_PVEAM_LIST"; exit 0 ;;
esac
exit 1
EOF

cat > "$BIN/dpkg" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "--print-architecture" ]]; then
  echo "${MOCK_ARCH:-amd64}"; exit 0
fi
exit 1
EOF

cat > "$BIN/pct" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  list)
    printf 'VMID       Status     Lock         Name\n'
    printf '104        running                 nginx-proxy-manager\n'
    printf '200        running                 other\n'
    ;;
  config)
    if [[ "${2:-}" == "104" ]]; then echo "hostname: nginx-proxy-manager"; else echo "hostname: other"; fi
    ;;
  *) exit 1 ;;
esac
EOF

# Mock-curl nur für die Versions-Auflösung (Hub/GitHub)
cat > "$BIN/curl-version" <<'EOF'
#!/usr/bin/env bash
for a in "$@"; do
  case "$a" in
    *hub.docker.com*)
      [[ -n "${MOCK_HUB_FILE:-}" && -f "$MOCK_HUB_FILE" ]] && cat "$MOCK_HUB_FILE" && exit 0
      exit 1 ;;
    *api.github.com*)
      [[ -n "${MOCK_GH_FILE:-}" && -f "$MOCK_GH_FILE" ]] && cat "$MOCK_GH_FILE" && exit 0
      exit 1 ;;
  esac
done
exit 1
EOF
chmod +x "$BIN"/*

# ── 1. Statische Checks ─────────────────────────────────────────────────────
t "bash -n"
bash -n "$SCRIPT"; assert_rc "" "$?" "0"

t "shellcheck"
if command -v shellcheck >/dev/null 2>&1; then
  sc_out=$(shellcheck -S warning "$SCRIPT" 2>&1); sc_rc=$?
  assert_rc "" "$sc_rc" "0"
  [[ -n "$sc_out" ]] && echo "$sc_out"
else
  echo "  (shellcheck nicht installiert – übersprungen)"
fi

t "--help"
out=$(bash "$SCRIPT" --help 2>&1); rc=$?
assert_rc "" "$rc" "0"
assert_contains "$out" "--update"
assert_contains "$out" "--status"
assert_contains "$out" "--uninstall"
assert_contains "$out" "--no-proxies"

t "--help im bash -c One-Liner-Modus (BASH_SOURCE kann fehlen)"
out=$(bash -c "$(cat "$SCRIPT")" -- --help 2>&1); rc=$?
assert_rc "" "$rc" "0"
assert_contains "$out" "--non-interactive"

t "unbekannte Option"
out=$(bash "$SCRIPT" --gibt-es-nicht 2>&1); rc=$?
assert_rc "" "$rc" "1"
assert_contains "$out" "Unbekannte Option"

t "Source-Guard (main läuft beim Sourcen nicht)"
out=$(bash -c 'S="$1"; set --; source "$S"; echo sourced-ok' _ "$SCRIPT" 2>&1); rc=$?
assert_rc "" "$rc" "0"
assert_contains "$out" "sourced-ok"

# ── 2. Version-Auflösung ────────────────────────────────────────────────────
# Mock-curl als "curl" in eigenem Verzeichnis bereitstellen
mkdir -p "$MK/binx"
cp "$BIN/curl-version" "$MK/binx/curl"
chmod +x "$MK/binx/curl"

t "resolve_npm_version: Docker-Hub-Tags"
cat > "$MK/fixtures/hub.json" <<'EOF'
{"results":[{"name":"3-nightly"},{"name":"latest"},{"name":"2"},{"name":"2.17.1"},{"name":"2.18.0"},{"name":"2.17.0"}]}
EOF
res=$(MOCK_HUB_FILE="$MK/fixtures/hub.json" bash -c '
  set +e
  S="$2"; PATH="$1:$PATH"; export PATH
  set --
  source "$S"
  resolve_npm_version >/dev/null 2>&1
  printf "%s|%s" "$NPM_VERSION" "$NPM_IMAGE"
' _ "$MK/binx" "$SCRIPT" 2>/dev/null)
assert_eq "Version" "$res" "2.18.0|jc21/nginx-proxy-manager:2.18.0"

t "resolve_npm_version: GitHub-Fallback"
cat > "$MK/fixtures/gh.json" <<'EOF'
{"tag_name":"v2.19.0"}
EOF
res=$(MOCK_HUB_FILE="" MOCK_GH_FILE="$MK/fixtures/gh.json" bash -c '
  set +e
  S="$2"; PATH="$1:$PATH"; export PATH
  set --
  source "$S"
  resolve_npm_version >/dev/null 2>&1
  printf "%s" "$NPM_VERSION"
' _ "$MK/binx" "$SCRIPT" 2>/dev/null)
assert_eq "Version" "$res" "2.19.0"

t "resolve_npm_version: Fallback"
res=$(MOCK_HUB_FILE="" MOCK_GH_FILE="" bash -c '
  set +e
  S="$2"; PATH="$1:$PATH"; export PATH
  set --
  source "$S"
  resolve_npm_version >/dev/null 2>&1
  printf "%s" "$NPM_VERSION"
' _ "$MK/binx" "$SCRIPT" 2>/dev/null)
assert_eq "Version" "$res" "2.17.1"

# ── 3. Storage-Auswahl ─────────────────────────────────────────────────────
# 7 Spalten wie echtes `pvesm status`: Name Type Status Total Used Avail %
write_pvesm() { # $1 local_total_kib $2 local_avail_kib $3 thin_total_kib $4 thin_avail_kib
  cat > "$MK/fixtures/pvesm.txt" <<EOF
Name                    Type     Status           Total (KiB)            Used (KiB)       Available (KiB)        %
local                   dir      active          $1        1000        $2        50.00%
local-lvm               lvmthin  active          $3        $(( $3 - $4 ))        $4        20.00%
EOF
}

# 100 GB = 104857600 KiB, 50 GB = 52428800, 10 GB = 10485760, 1 GB = 1048576
t "select_storage: Thin-Pool mit Reserve wird bevorzugt"
write_pvesm 104857600 52428800 104857600 52428800
res=$(MOCK_PVESM_FILE="$MK/fixtures/pvesm.txt" bash -c '
  set +e
  S="$2"; PATH="$1:$PATH"; export PATH
  set --
  source "$S"
  DISK=8
  select_storage >/dev/null 2>&1
  printf "%s" "$STORAGE"
' _ "$MK/bin" "$SCRIPT" 2>/dev/null)
assert_eq "Storage" "$res" "local-lvm"

t "select_storage: Thin-Pool zu voll → dir"
write_pvesm 104857600 52428800 104857600 10485760
res=$(MOCK_PVESM_FILE="$MK/fixtures/pvesm.txt" bash -c '
  set +e
  S="$2"; PATH="$1:$PATH"; export PATH
  set --
  source "$S"
  DISK=8
  select_storage >/dev/null 2>&1
  printf "%s" "$STORAGE"
' _ "$MK/bin" "$SCRIPT" 2>/dev/null)
assert_eq "Storage" "$res" "local"

t "select_storage: nichts passt → exit 1"
write_pvesm 1048576 1048576 1048576 1048576
out=$(MOCK_PVESM_FILE="$MK/fixtures/pvesm.txt" bash -c '
  set +e
  S="$2"; PATH="$1:$PATH"; export PATH
  set --
  source "$S"
  DISK=8
  select_storage
  echo "rc=$?"
' _ "$MK/bin" "$SCRIPT" 2>&1)
assert_contains "$out" "Kein Storage hat genug freien Platz"

# ── 4. Template-Auswahl ────────────────────────────────────────────────────
cat > "$MK/fixtures/pveam-avail.txt" <<'EOF'
system          debian-12-standard_12.12-1_amd64.tar.zst
system          debian-13-standard_13.6-1_amd64.tar.zst
system          debian-13-standard_13.6-1_arm64.tar.zst
EOF
cat > "$MK/fixtures/pveam-list-amd64.txt" <<'EOF'
local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst    118.00MB
EOF
cat > "$MK/fixtures/pveam-list-arm64.txt" <<'EOF'
local:vztmpl/debian-13-standard_13.6-1_arm64.tar.zst    124.00MB
EOF

t "select_template: amd64"
res=$(MOCK_ARCH=amd64 MOCK_PVEAM_AVAIL="$MK/fixtures/pveam-avail.txt" \
  MOCK_PVEAM_LIST="$MK/fixtures/pveam-list-amd64.txt" bash -c '
  set +e
  S="$2"; PATH="$1:$PATH"; export PATH
  set --
  source "$S"
  select_template >/dev/null 2>&1
  printf "%s" "$TEMPLATE_VOLID"
' _ "$MK/bin" "$SCRIPT" 2>/dev/null)
assert_eq "Template" "$res" "local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst"

t "select_template: arm64"
res=$(MOCK_ARCH=arm64 MOCK_PVEAM_AVAIL="$MK/fixtures/pveam-avail.txt" \
  MOCK_PVEAM_LIST="$MK/fixtures/pveam-list-arm64.txt" bash -c '
  set +e
  S="$2"; PATH="$1:$PATH"; export PATH
  set --
  source "$S"
  select_template >/dev/null 2>&1
  printf "%s" "$TEMPLATE_VOLID"
' _ "$MK/bin" "$SCRIPT" 2>/dev/null)
assert_eq "Template" "$res" "local:vztmpl/debian-13-standard_13.6-1_arm64.tar.zst"

# ── 5. CT-Suche + Default-Services ──────────────────────────────────────────
t "find_ctid_by_hostname"
res=$(bash -c '
  set +e
  S="$2"; PATH="$1:$PATH"; export PATH
  set --
  source "$S"
  find_ctid_by_hostname
' _ "$MK/bin" "$SCRIPT" 2>/dev/null)
assert_eq "CTID" "$res" "104"

t "Default-Services (12) + Format"
res=$(bash -c '
  set +e
  S="$1"; set --; source "$S"
  printf "%s" "$(printf "%s\n" "$PROXY_SERVICES" | grep -cE "^[a-z0-9-]+ [0-9.]+ [0-9]+ (http|https)$")"
' _ "$SCRIPT" 2>/dev/null)
assert_eq "Service-Zeilen" "$res" "12"

# ── 6. Eingebettetes npm-setup.sh gegen Mock-API ────────────────────────────
SETUP_SH="$MK/setup/npm-setup.sh"
awk '
  /cat <<.NPM_SETUP_EOF. \| pct exec/ { capture=1; next }
  capture && /^NPM_SETUP_EOF$/ { exit }
  capture { print }
' "$SCRIPT" > "$SETUP_SH"

t "npm-setup.sh extrahierbar + bash -n"
[[ -s "$SETUP_SH" ]] && pass "extrahiert ($(wc -l < "$SETUP_SH") Zeilen)" || fail "nicht extrahiert"
bash -n "$SETUP_SH"; assert_rc "" "$?" "0"

# Mock-NPM-API (Python, Port dynamisch)
cat > "$MK/mock_npm.py" <<'PYEOF'
import json, os, sys
from http.server import BaseHTTPRequestHandler, HTTPServer

certfile = os.environ["MOCK_CERTSTATE"]

def load():
    try:
        with open(certfile) as f:
            return json.load(f)
    except Exception:
        return {"certs": [], "hosts": [], "uploads": [], "tokens": 0}

def save(s):
    with open(certfile, "w") as f:
        json.dump(s, f)

class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass
    def _json(self, code, obj):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def _body(self):
        n = int(self.headers.get("Content-Length", 0) or 0)
        return self.rfile.read(n) if n else b""
    def _auth(self):
        return self.headers.get("Authorization", "") == "Bearer mock-token"
    def do_POST(self):
        s = load()
        path = self.path
        if path == "/api/tokens":
            data = json.loads(self._body() or b"{}")
            if data.get("identity") == "admin@test.local" and data.get("secret") == "secret123":
                s["tokens"] += 1; save(s)
                return self._json(200, {"token": "mock-token"})
            return self._json(400, {"error": {"message": "Invalid email or password"}})
        if not self._auth():
            return self._json(403, {"error": {"message": "Permission Denied"}})
        if path == "/api/nginx/certificates":
            data = json.loads(self._body() or b"{}")
            cid = len(s["certs"]) + 1
            dn = data.get("domain_names", [])
            rec = {"id": cid, "provider": data.get("provider"), "nice_name": data.get("nice_name"),
                   "domain_names": ([dn[0] + ","] if dn else []), "requested_domain_names": dn}
            s["certs"].append(rec); save(s)
            return self._json(201, rec)
        if path.startswith("/api/nginx/certificates/") and path.endswith("/upload"):
            cid = path.split("/")[4]
            s["uploads"].append({"id": cid, "ctype": self.headers.get("Content-Type", "")})
            save(s)
            return self._json(200, {"ok": True})
        if path == "/api/nginx/proxy-hosts":
            data = json.loads(self._body() or b"{}")
            hid = len(s["hosts"]) + 1
            rec = {"id": hid, "domain_names": data.get("domain_names", []),
                   "forward_scheme": data.get("forward_scheme"), "forward_host": data.get("forward_host"),
                   "forward_port": data.get("forward_port"), "certificate_id": data.get("certificate_id"),
                   "advanced_config": data.get("advanced_config", "")}
            s["hosts"].append(rec); save(s)
            return self._json(201, rec)
        return self._json(404, {"error": {"message": "not found"}})
    def do_GET(self):
        if not self._auth():
            return self._json(403, {"error": {"message": "Permission Denied"}})
        s = load()
        if self.path == "/api/nginx/certificates":
            return self._json(200, s["certs"])
        if self.path == "/api/nginx/proxy-hosts":
            return self._json(200, s["hosts"])
        return self._json(404, {"error": {"message": "not found"}})

port = int(sys.argv[1])
HTTPServer(("127.0.0.1", port), H).serve_forever()
PYEOF

CERTSTATE="$MK/mock-state.json"
echo '{"certs":[],"hosts":[],"uploads":[],"tokens":0}' > "$CERTSTATE"

# freien Port finden
PORT=$(python3 - <<'PY'
import socket
s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()
PY
)
MOCK_CERTSTATE="$CERTSTATE" python3 "$MK/mock_npm.py" "$PORT" &
MOCK_PID=$!
trap 'kill "$MOCK_PID" 2>/dev/null; rm -rf "$MK"' EXIT
for _ in $(seq 1 30); do
  curl -s -o /dev/null "http://127.0.0.1:$PORT/" && break
  sleep 0.2
done

# Setup-Verzeichnis + Fixtures
SD="$MK/setup"
printf 'DUMMY CERT\n' > "$SD/wildcard.crt"
printf 'DUMMY KEY\n' > "$SD/wildcard.key"
printf '{"identity":"admin@test.local","secret":"secret123"}\n' > "$SD/login.json"
cat > "$SD/services.txt" <<'EOF'
svc-one 10.0.0.11 8080 http
svc-https 10.0.0.12 443 https
doco-cd 10.0.0.13 8080 http
EOF

t "npm-setup.sh: Erstlauf legt Cert + 3 Proxy-Hosts an"
out=$(NPM_API_BASE="http://127.0.0.1:$PORT" NPM_SETUP_DIR="$SD" CT_IP="10.9.9.9" \
  bash "$SETUP_SH" 2>&1); rc=$?
assert_rc "" "$rc" "0"
assert_contains "$out" "NPM-Login OK"
assert_contains "$out" "CREATED svc-one.home.arpa"
assert_contains "$out" "CREATED svc-https.home.arpa"
assert_contains "$out" "CREATED doco-cd.home.arpa"

state=$(cat "$CERTSTATE")
assert_contains "$state" '"provider": "other"'
assert_contains "$state" '*.home.arpa'
assert_contains "$state" '*.10.9.9.9.sslip.io'
assert_contains "$state" '"forward_scheme": "https"'
assert_contains "$state" 'proxy_redirect'
assert_contains "$state" '"certificate_id": 1'

t "npm-setup.sh: Zweitlauf ist idempotent"
out=$(NPM_API_BASE="http://127.0.0.1:$PORT" NPM_SETUP_DIR="$SD" CT_IP="10.9.9.9" \
  bash "$SETUP_SH" 2>&1); rc=$?
assert_rc "" "$rc" "0"
assert_contains "$out" "EXISTS svc-one.home.arpa"
hosts_count=$(jq '.hosts | length' "$CERTSTATE")
assert_eq "Hosts nach Zweitlauf" "$hosts_count" "3"
certs_count=$(jq '.certs | length' "$CERTSTATE")
assert_eq "Certs nach Zweitlauf (keine Duplikate)" "$certs_count" "1"

t "npm-setup.sh: leere services.txt legt keine Hosts an"
: > "$SD/services.txt"
out=$(NPM_API_BASE="http://127.0.0.1:$PORT" NPM_SETUP_DIR="$SD" CT_IP="10.9.9.9" \
  bash "$SETUP_SH" 2>&1); rc=$?
assert_rc "" "$rc" "0"
hosts_count=$(jq '.hosts | length' "$CERTSTATE")
assert_eq "Hosts nach leerer Liste" "$hosts_count" "3"

# ── Ergebnis ────────────────────────────────────────────────────────────────
echo
echo "════════════════════════════════════════" 
echo "  Ergebnis: ${PASSED} bestanden, ${FAILED} fehlgeschlagen"
echo "════════════════════════════════════════"
[[ "$FAILED" -eq 0 ]]
