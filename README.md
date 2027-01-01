# Nginx Proxy Manager – Proxmox VE LXC-Installer

One-Click-Installer für **Nginx Proxy Manager (NPM)** als unprivilegierter LXC-Container auf Proxmox VE. Das Script erstellt den Container, installiert Docker CE + Compose, deployt NPM (`jc21/nginx-proxy-manager`, neueste stabile Version mit Fallback), erzeugt ein selbstsigniertes Wildcard-Zertifikat für `*.home.arpa` + `*.<IP>.sslip.io` und legt automatisch Proxy-Hosts für alle laufenden LichtValley-Dienste an.

> **Hinweis:** Es existiert ein Community-Script (`ct/nginxproxymanager.sh`), das NPM nativ per Node/OpenResty installiert (ohne Docker). Dieses Script hier nutzt den offiziellen Docker-Weg und richtet Wildcard-Cert + LichtValley-Proxy-Hosts automatisch ein.

---

## 🚀 One-Liner (GitHub, getestet auf ProxSmartHome PVE 9.1.1)

```bash
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/NginxProxyServer/main/install/nginx-proxy-manager.sh)"
```

### Nicht-interaktiv (Automation)

```bash
CTID=123 CPU=2 RAM=2048 DISK=8 \
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/NginxProxyServer/main/install/nginx-proxy-manager.sh)" -- --non-interactive
```

### Optionen

```bash
... nginx-proxy-manager.sh --update           # bestehende Installation aktualisieren (neues Image, fehlende Proxy-Hosts ergänzen)
... nginx-proxy-manager.sh --status           # Status: CT, IP, Container, Admin-UI, Proxy-Hosts, onboot
... nginx-proxy-manager.sh --uninstall --yes  # Container stoppen + löschen
... nginx-proxy-manager.sh --no-proxies       # nur NPM + Wildcard-Cert, keine Proxy-Hosts
... nginx-proxy-manager.sh --debug            # set -x
... nginx-proxy-manager.sh --help
```

> **Hinweis:** Die Optionen stehen **hinter** dem schließenden Anführungszeichen. Der Installer erkennt sie über das `$0`-Fallback auch im `bash -c`-Modus.

### Umgebungsvariablen

| Variable | Default | Beschreibung |
|----------|---------|--------------|
| `CTID` | nächste freie ab 100 | Container-ID |
| `CPU` / `RAM` / `DISK` | `2` / `2048` / `8` | Ressourcen |
| `UNPRIV` | `1` | unprivilegiert |
| `BRIDGE` | `vmbr0` | Netzwerk-Bridge |
| `STATIC_IP` / `GATEWAY` | leer (DHCP) | statische IP-Konfiguration |
| `STORAGE` | automatisch | Ziel-Storage (Thin-Pool nur mit 25 % / min. 5 GB Reserve, sonst `dir`/`lvm`) |
| `CT_PASSWORD` | automatisch | Root-Passwort des CT (wird in Zusammenfassung gezeigt) |
| `NPM_ADMIN_EMAIL` | `admin@lichtvalley.local` | NPM-Admin-Login |
| `NPM_ADMIN_PASSWORD` | **zufällig generiert** | NPM-Admin-Passwort (20 Zeichen) |
| `NPM_VERSION` | neueste stabile (Docker Hub → GitHub → `2.17.1`) | Image-Tag |
| `PROXY_SERVICES` | 12 LichtValley-Dienste | Zeilen: `Name IP Port Schema` |

---

## Was das Script tut

| Schritt | Beschreibung |
|---------|--------------|
| 1 | Prüft Root-Rechte & `pct` (Proxmox-Host) |
| 2 | Ermittelt nächste freie CT-ID (ab 100, kollisionsfrei gegen CTs & VMs) |
| 3 | Wählt Storage automatisch: Thin-Pool (`lvmthin`/`zfspool`/`btrfs`) nur mit 25 % / min. 5 GB Reserve; sonst `dir`/`lvm` |
| 4 | Lädt Debian 13 Standard-Template via `pveam` (Architektur-aware: `amd64`/`arm64`) |
| 5 | Erstellt unprivilegierten LXC (`nesting=1,keyctl=1`, `onboot=1`, DHCP) |
| 6 | Wartet auf Container-Start & IPv4-Adresse |
| 7 | Installiert Docker CE + Compose Plugin + `jq` im Container (offizielles Docker-Apt-Repo) |
| 8 | Ermittelt neueste stabile NPM-Version (Docker-Hub-Tags → GitHub-Release → Fallback) |
| 9 | Erstellt `/opt/nginx-proxy-manager` mit `docker-compose.yml`, `.env`, `admin-credentials.txt` (chmod 600), selbstsigniertem Wildcard-Cert (`*.home.arpa`, `*.<CT-IP>.sslip.io`, IP) |
| 10 | Startet NPM (`restart: unless-stopped`), wartet auf Backend, loggt sich per API ein, lädt Wildcard-Cert hoch (Cert-ID 1) |
| 11 | Legt **12 Proxy-Hosts** an (jeweils `<service>.home.arpa` + `<service>.<CT-IP>.sslip.io`) – idempotent, Wiederholung ergänzt nur fehlende |
| 12 | Verifiziert: NPM Container läuft, Admin-UI (Port 81) HTTP 200, Proxy-Hosts per Host-Header, HTTPS mit SNI |
| 13 | Zeigt Zusammenfassung mit URL, **generiertem Login**, CT-ID, Ressourcen, Router-DNS-Anleitung + Update-/Status-One-Liner |

---

## 📋 Ressourcen

| Profil | vCPU | RAM | Disk |
|--------|------|-----|------|
| NPM (leicht, Docker + Proxy) | 2 | 2048 MB | 8 GB |

*Anpassbar via `CPU=`, `RAM=`, `DISK=` (Umgebungsvariablen oder interaktiv).*

---

## 🔐 Zugangsdaten

| Feld | Wert |
|------|------|
| **Admin-UI** | `http://<CT-IP>:81` / `http://nginx-proxy-manager.home.arpa:81` |
| **E-Mail** | `admin@lichtvalley.local` (oder `NPM_ADMIN_EMAIL`) |
| **Passwort** | **Beim Erstinstall zufällig generiert** – steht in der Installer-Zusammenfassung und in `/opt/nginx-proxy-manager/admin-credentials.txt` (chmod 600) im Container |
| **Root-PW (CT)** | Wird automatisch generiert und in der Zusammenfassung angezeigt – **nachträglich ändern!** |

> Die Credentials werden nur beim **ersten Start** via `INITIAL_ADMIN_*` in NPM gesetzt. Beim Update bleiben die existierenden Daten in `/data` erhalten. Eigenes Passwort vorab setzen: `NPM_ADMIN_PASSWORD=...` (mind. 8 Zeichen).

---

## 🌐 Angelegte Proxy-Hosts (12)

| Dienst | Backend | Schema | Proxy-Domain |
|--------|---------|--------|--------------|
| admidio | 10.120.1.228:8080 | HTTP | `admidio.home.arpa` |
| proxvpn | 10.120.1.192:8090 | HTTP | `proxvpn.home.arpa` |
| opentick | 10.120.1.193:8080 | HTTP | `opentick.home.arpa` |
| lifeos | 10.120.1.216:8080 | HTTP | `lifeos.home.arpa` |
| bulletjournal | 10.120.1.232:8000 | HTTP | `bulletjournal.home.arpa` |
| daily-planner | 10.120.1.132:8080 | HTTP | `daily-planner.home.arpa` |
| vereinsradar | 10.120.1.26:8793 | HTTP | `vereinsradar.home.arpa` |
| stromnetz-live | 10.120.1.64:8796 | HTTP | `stromnetz-live.home.arpa` |
| hermes-life-os | 10.120.1.163:8080 | HTTP | `hermes-life-os.home.arpa` |
| alideals | 10.120.1.187:8796 | HTTP | `alideals.home.arpa` |
| sva-studio | 10.120.1.169:443 | HTTPS | `sva-studio.home.arpa` |
| doco-cd | 10.120.1.241:8080 | HTTP | `doco-cd.home.arpa` |

Zusätzlich jeweils `<name>.<CT-IP>.sslip.io` (funktioniert im LAN **nicht**, da DNS-Rebinding-Schutz → `0.0.0.17`; nur für Tests via `--resolve` nutzbar).

Eigene Liste: `PROXY_SERVICES=$'mein-dienst 10.120.1.50 8080 http\nanderer 10.120.1.60 443 https'` oder `--no-proxies` für eine leere `services.txt` (kann später mit `PROXY_SERVICES=... --update` ergänzt werden).

---

## ⚙️ Router-Konfiguration (FritzBox / 10.120.1.1)

**WICHTIG:** Damit die `.home.arpa`-Namen im LAN ohne Port & Host-Header-Tricks funktionieren, müssen im Router (Gateway `10.120.1.1`) lokale A-Records auf die **NPM-CT-IP** gesetzt werden:

```
admidio.home.arpa          -> <NPM-CT-IP>
proxvpn.home.arpa          -> <NPM-CT-IP>
opentick.home.arpa         -> <NPM-CT-IP>
lifeos.home.arpa           -> <NPM-CT-IP>
bulletjournal.home.arpa    -> <NPM-CT-IP>
daily-planner.home.arpa    -> <NPM-CT-IP>
vereinsradar.home.arpa     -> <NPM-CT-IP>
stromnetz-live.home.arpa   -> <NPM-CT-IP>
hermes-life-os.home.arpa   -> <NPM-CT-IP>
alideals.home.arpa         -> <NPM-CT-IP>
sva-studio.home.arpa       -> <NPM-CT-IP>
doco-cd.home.arpa          -> <NPM-CT-IP>
```

`nginx-proxy-manager.home.arpa` wird per DHCP vom Proxmox-Host bereits automatisch registriert.

**Zusatz-Empfehlung:** DHCP-Reservierung für die NPM-CT-MAC auf die gleiche IP, damit die IP stabil bleibt.

### FritzBox (Beispiel)

1. Heimnetz → Netzwerk → Netzwerkeinstellungen → **DNS-Einträge** (oder lokale DNS-Übernahme)
2. Oder: Heimnetz → Netzwerk → **Geräte** → NPM-CT auswählen → **Bearbeiten** → „Immer dieselbe IPv4-Adresse zuweisen“ + **Hostname** `nginx-proxy-manager` (für DHCP-DNS)
3. Für die Proxy-Namen: **Erweiterte Einstellungen** → **DNS-Rebind-Schutz** → Ausnahmen für `home.arpa` hinzufügen **ODER** lokale Hosts/Adressen via `dnsmasq`-Zusatz (falls FritzBox das zulässt; sonst per Pi-hole / AdGuard Home / eigener DNS-Forwarder).

> **Hinweis:** `.sslip.io` / `.nip.io` mit privaten IPs (`10.x`, `192.168.x`) werden von vielen DNS-Resolvern (auch FritzBox) per DNS-Rebinding-Schutz auf `0.0.0.17` / `0.0.17.0` umgeschrieben. Daher im LAN **nur `.home.arpa`** nutzen.

---

## 🔄 Update

```bash
# Über GitHub-Raw (empfohlen – identisch mit Installer-One-Liner)
CTID=123 bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/NginxProxyServer/main/install/nginx-proxy-manager.sh)" -- --update

# Oder lokal, wenn das Script bereits auf dem Host liegt:
CTID=121 bash /pfad/zu/nginx-proxy-manager.sh --update
```

- Ermittelt die neueste stabile NPM-Version (bzw. nutzt `NPM_VERSION=…`) und schreibt die Compose-Datei neu
- Zieht neues Image (`docker compose pull`) und deployt neu (`docker compose up -d`)
- **Daten bleiben erhalten** (`/data`, `/letsencrypt` sind Bind-Mounts)
- Certs & Proxy-Hosts müssen **nicht** neu angelegt werden; fehlende Hosts werden idempotent ergänzt
- **Nicht-interaktiv (`--non-interactive`) benötigt `CTID=…`** – interaktiv wird die Container-ID abgefragt (bzw. per Hostname gesucht)

---

## 🧪 Verifikation

### Harness (Mock-Tests, ohne Proxmox)

```bash
bash harness/run.sh
```

Mockt `pct`, `pvesm`, `pveam`, `dpkg` und die NPM-API (Python-Server). Prüft u. a.:

- `bash -n` + `shellcheck -S warning`
- CLI: `--help`, `--help` im `bash -c`-Modus, unbekannte Option, Source-Guard
- Versionsermittlung: Docker Hub → GitHub → Fallback
- Storage-Wahl: Thin-Pool mit Reserve / zu voll → `dir` / Fehler
- Template-Auswahl `amd64` & `arm64`, `find_ctid_by_hostname`
- Default-Services (12) + Format
- `npm-setup.sh`: Erstlauf (Cert + 3 Hosts inkl. HTTPS/`proxy_redirect`), Zweitlauf idempotent (`EXISTS`, **Cert-Anzahl bleibt 1** – inkl. Simulation des NPM-`domain_names`-Formats `*.home.arpa,`), leere `services.txt`
- **42 Tests, 0 fehlgeschlagen**

### Live-Test auf ProxSmartHome

Getestet am **01.01.2027** auf **ProxSmartHome** (`10.120.1.11`, PVE 9.1.1) über den **veröffentlichten GitHub-One-Liner** (Raw-URL `main`, Commit `e5284fb`):

| Test | Ergebnis |
|------|----------|
| Installation (One-Liner, `CTID=123 STORAGE=local DISK=6 --non-interactive`) | ✅ Exit 0 |
| CT angelegt (`nginx-proxy-manager`, ID 123, Debian 13 amd64) | ✅ |
| `onboot=1`, `unprivileged=1`, `nesting=1,keyctl=1`, 2 vCPU / 2048 MB / 6 GB | ✅ |
| Storage-Auto-Wahl | ✅ korrekt abgelehnt: `local` 6,7 GB frei (< 8 GB), `local-lvm` 25 %-Reserve nicht gedeckt; daher explizit `STORAGE=local DISK=6` |
| Template-Auswahl arch-spezifisch (`amd64`) | ✅ |
| Docker CE + Compose im CT | ✅ (`Docker 29.10.2`, `Compose 5.8.1`; Docker-Hub-502 im ersten Lauf → 3× Pull/Start-Retry eingebaut) |
| NPM-Version automatisch ermittelt | ✅ `2.17.1` (Docker Hub + GitHub-Release aktuell) |
| NPM Container `Up` (`jc21/nginx-proxy-manager:2.17.1`) | ✅ |
| Admin-UI `http://10.120.1.252:81` | ✅ HTTP 200 |
| Zufälliges Admin-Passwort generiert + angezeigt + `admin-credentials.txt` (chmod 600) | ✅ (20 Zeichen, nicht mehr fest im Repo) |
| Wildcard-Cert angelegt + hochgeladen (Cert-ID 1) | ✅ SAN: `*.home.arpa`, `*.10.120.1.252.sslip.io`, `10.120.1.252.sslip.io`, IP |
| 12 Proxy-Hosts angelegt | ✅ 12/12 `CREATED` |
| Proxies per HTTP + Host-Header | ⚠️ 502 – **alle 12 Backend-CTs sind am Testtag nicht erreichbar** (`000`); NPM leitet korrekt weiter |
| HTTPS mit SNI (`--resolve`) | ✅ TLS terminiert mit Wildcard-Cert; 502 wegen Backend-Down |
| `--status` One-Liner | ✅ CT running, IP, Container Up, UI 200, `proxy_hosts=12 certificates=1`, `onboot=1` |
| **Reboot-Test** (`pct reboot 123`) | ✅ IP gleich (`10.120.1.252`), UI 200, Container Up |
| **Update-Test** (`--update --non-interactive`, `CTID=123`) | ✅ Exit 0, 12/12 `EXISTS`, **Cert-ID 1 wiederverwendet (keine Duplikate)**, `npm-setup.sh` wird beim Update erneuert |
| LAN-DNS `nginx-proxy-manager.home.arpa` | ✅ löst auf `10.120.1.252` auf |

**Durch den Live-Test gefundene und gefixte Bugs:**
1. `BASH_SOURCE[0]: unbound variable` im `bash -c`-One-Liner (`set -u`) → Fallback `${BASH_SOURCE[0]:-$0}` + Harness-Test.
2. Docker-Hub `502 Bad Gateway` beim Pull → 3× Retry für `docker compose pull && up` + klarer Abbruch bei UI-Timeout.
3. NPM speichert Custom-Cert-`domain_names` als `["*.home.arpa,"]` (mit Komma) → Cert-Erkennung per `contains("*.home.arpa")`; Update schreibt `npm-setup.sh` jetzt neu, damit Fixes im CT ankommen.

**Letzter Test:** 01.01.2027, **CT 123 @ `10.120.1.252`** (DHCP, 6 GB auf `local`; `nginx-proxy-manager.home.arpa` folgt per DHCP-DNS). Backends waren am Testtag offline – Proxy-Hosts sind konfiguriert und werden grün, sobald die Dienste laufen.

---

## 🧰 Debugging & Konsole

```bash
# Status (CT, IP, Container, Admin-UI, NPM-API, onboot)
bash nginx-proxy-manager.sh --status

# In den Container
pct enter <CTID>

# NPM Logs
docker logs nginx-proxy-manager -f

# NPM neu starten
cd /opt/nginx-proxy-manager && docker compose restart

# Setup-Skript erneut laufen lassen (Cert + Proxy-Hosts idempotent)
CT_IP=$(hostname -I | awk '{print $1}') /opt/nginx-proxy-manager/npm-setup.sh
```

---

## 📝 Bekannte Stolpersteine

| Problem | Ursache | Lösung |
|---------|---------|--------|
| `.sslip.io` löst auf `0.0.0.17` | DNS-Rebinding-Schutz im Router (FritzBox) | Nur `.home.arpa` nutzen + lokale A-Records im Router |
| NPM-UI nicht per `https://<IP>` erreichbar | Selbstsigniertes Cert → Browser-Warnung | `http://<IP>:81` nutzen oder Cert im Browser vertrauen |
| Admidio-Login-Redirect geht an `10.120.1.228` vorbei | `$g_root_path` in Admidio config auf alte IP | `$g_root_path = 'http://admidio.home.arpa';` setzen (Installer macht das **nicht** automatisch – manuell in CT 100) |
| Passwort unbekannt | Beim Erstinstall generiert | In der Installer-Zusammenfassung oder `/opt/nginx-proxy-manager/admin-credentials.txt` im CT |
| PWA / „Zum Home-Bildschirm“ fehlt | `http://<CT-IP>:81` ist kein Secure Context | Über HTTPS-Reverse-Proxy (Caddy/nginx + interne CA) oder SSH-Tunnel `ssh -L 8181:<CT-IP>:81 root@10.120.1.11` auf `localhost:8181` testen |
| Router unterstützt keine lokalen A-Records für `home.arpa` | FritzBox Standard-DNS | Pi-hole / AdGuard Home / dnsmasq auf separatem Gerät als LAN-DNS nutzen |

---

## 🗑️ Deinstallation

```bash
bash nginx-proxy-manager.sh --uninstall --yes
# Oder manuell:
pct stop <CTID> && pct destroy <CTID> --purge
```

---

## 📄 Lizenz

MIT – siehe [LICENSE](LICENSE). Basiert auf Nginx Proxy Manager (MIT) und Community-Scripts-Konventionen.

---

## 🔗 Referenzen

- NPM Repo: https://github.com/NginxProxyManager/nginx-proxy-manager
- Docker Hub Image: https://hub.docker.com/r/jc21/nginx-proxy-manager
- Community-Scripts: https://community-scripts.org (dort `ct/nginxproxymanager.sh` – native Node/OpenResty-Variante ohne LichtValley-Vorkonfiguration)
- Proxmox VE Doku: https://pve.proxmox.com/pve-docs/
