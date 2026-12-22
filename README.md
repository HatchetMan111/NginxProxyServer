# Nginx Proxy Manager – Proxmox VE LXC-Installer

One-Click-Installer für **Nginx Proxy Manager (NPM)** als unprivilegierter LXC-Container auf Proxmox VE. Das Script erstellt den Container, installiert Docker CE + Compose, deployt NPM (`jc21/nginx-proxy-manager:2.17.1`), erzeugt ein selbstsigniertes Wildcard-Zertifikat für `*.home.arpa` + `*.<IP>.sslip.io` und legt automatisch Proxy-Hosts für alle laufenden LichtValley-Dienste an.

---

## 🚀 One-Liner (GitHub, getestet auf ProxSmartHome PVE 9.1.1)

```bash
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/NginxProxyServer/main/install/nginx-proxy-manager.sh)"
```

### Nicht-interaktiv (Automation)

```bash
CTID=104 CPU=2 RAM=2048 DISK=8 \
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/NginxProxyServer/main/install/nginx-proxy-manager.sh)" -- --non-interactive
```

### Update

```bash
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/NginxProxyServer/main/install/nginx-proxy-manager.sh)" -- --update
```

> **Hinweis:** Die Optionen stehen **hinter** dem schließenden Anführungszeichen. Der Installer erkennt sie über das `$0`-Fallback auch im `bash -c`-Modus.

---

## Was das Script tut

| Schritt | Beschreibung |
|---------|--------------|
| 1 | Prüft Root-Rechte & `pct` (Proxmox-Host) |
| 2 | Ermittelt nächste freie CT-ID (ab 100, kollisionsfrei gegen CTs & VMs) |
| 3 | Wählt Storage automatisch: Thin-Pool (`lvmthin`/`zfspool`/`btrfs`) nur mit 25 % / min. 5 GB Reserve; sonst `dir`/`lvm` |
| 4 | Lädt Debian 13 Standard-Template via `pveam` (Architektur-aware) |
| 5 | Erstellt unprivilegierten LXC (`nesting=1,keyctl=1`, `onboot=1`, DHCP) |
| 6 | Wartet auf Container-Start & IPv4-Adresse |
| 7 | Installiert Docker CE + Compose Plugin im Container (offizielles Docker-Apt-Repo) |
| 8 | Erstellt `/opt/nginx-proxy-manager` mit `docker-compose.yml`, `.env` (Admin-Credentials), selbstsigniertes Wildcard-Cert (`*.home.arpa`, `*.<CT-IP>.sslip.io`, IP) |
| 9 | Startet NPM Container (`restart: unless-stopped`) und wartet auf Backend |
| 10 | Loggt sich per NPM-API ein, lädt Wildcard-Cert hoch (Cert-ID 1) |
| 11 | Legt **12 Proxy-Hosts** an (jeweils `<service>.home.arpa` + `<service>.<CT-IP>.sslip.io`) für laufende LichtValley-Dienste |
| 12 | Verifiziert: NPM Container läuft, Admin-UI (Port 81) HTTP 200, Proxy-Hosts per Host-Header testbar |
| 13 | Zeigt Zusammenfassung mit URL, Login, CT-ID, Ressourcen und **Router-DNS-Anleitung** |

---

## 📋 Ressourcen

| Profil | vCPU | RAM | Disk |
|--------|------|-----|------|
| NPM (leicht, Docker + Proxy) | 2 | 2048 MB | 8 GB |

*Anpassbar via `CPU=`, `RAM=`, `DISK=` (Umgebungsvariablen oder interaktiv).*

---

## 🔐 Standard-Zugangsdaten

| Feld | Wert |
|------|------|
| **Admin-UI** | `http://<CT-IP>:81` / `http://nginx-proxy-manager.home.arpa:81` |
| **E-Mail** | `admin@lichtvalley.local` |
| **Passwort** | `xgHyLQYeCsUXabw1BjeI` |
| **Root-PW (CT)** | Wird generiert und in der Zusammenfassung angezeigt – **nachträglich ändern!** |

> Die Credentials werden nur beim **ersten Start** via `INITIAL_ADMIN_*` in NPM gesetzt. Beim Update bleiben die existierenden Daten in `/data` erhalten.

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

**Zusatz-Empfehlung:** DHCP-Reservierung für die NPM-CT-MAC (z. B. `BC:24:11:6D:A8:46`) auf die gleiche IP, damit die IP stabil bleibt.

### FritzBox (Beispiel)

1. Heimnetz → Netzwerk → Netzwerkeinstellungen → **DNS-Einträge** (oder lokale DNS-Übernahme)
2. Oder: Heimnetz → Netzwerk → **Geräte** → NPM-CT auswählen → **Bearbeiten** → „Immer dieselbe IPv4-Adresse zuweisen“ + **Hostname** `nginx-proxy-manager` (für DHCP-DNS)
3. Für die Proxy-Namen: **Erweiterte Einstellungen** → **DNS-Rebind-Schutz** → Ausnahmen für `home.arpa` hinzufügen **ODER** lokale Hosts/Adressen via `dnsmasq`-Zusatz (falls FritzBox das zulässt; sonst per Pi-hole / AdGuard Home / eigener DNS-Forwarder).

> **Hinweis:** `.sslip.io` / `.nip.io` mit privaten IPs (`10.x`, `192.168.x`) werden von vielen DNS-Resolvern (auch FritzBox) per DNS-Rebinding-Schutz auf `0.0.0.17` / `0.0.17.0` umgeschrieben. Daher im LAN **nur `.home.arpa`** nutzen.

---

## 🔄 Update

```bash
# Über GitHub-Raw (empfohlen – identisch mit Installer-One-Liner)
CTID=104 bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/NginxProxyServer/main/install/nginx-proxy-manager.sh)" -- --update

# Oder lokal, wenn das Script bereits auf dem Host liegt:
CTID=104 bash /pfad/zu/nginx-proxy-manager.sh --update
```

- Zieht neues `jc21/nginx-proxy-manager:2.17.1` Image (`docker compose pull`)
- Deployt neu (`docker compose up -d`)
- **Daten bleiben erhalten** (`/data`, `/letsencrypt` sind Bind-Mounts)
- Certs & Proxy-Hosts müssen **nicht** neu angelegt werden
- **Nicht-interaktiv (`--non-interactive`) benötigt `CTID=…`** – interaktiv wird die Container-ID abgefragt.

---

## 🧪 Verifikation (Live-Test auf ProxSmartHome)

Getestet am **22.12.2026** auf **ProxSmartHome** (`10.120.1.11`, PVE 9.1.1, Kernel 6.17.2-2-pve) über den **veröffentlichten GitHub-One-Liner** (Raw-URL, Commit `1b21147`):

| Test | Ergebnis |
|------|----------|
| Installation (One-Liner, `--non-interactive`) | ✅ Exit 0 |
| CT angelegt (`nginx-proxy-manager`, ID 104, Debian 13 amd64) | ✅ |
| `onboot=1`, `unprivileged=1`, `nesting=1,keyctl=1` | ✅ |
| Storage-Wahl (Thin-Pool-Reserve unterschritten → `local`) | ✅ |
| Template-Auswahl arch-spezifisch (`amd64`/`arm64`) | ✅ |
| Docker CE + Compose im CT | ✅ (`Docker 29.10.2`, `Compose v5.8.1`) |
| NPM Container `Up` (`jc21/nginx-proxy-manager:2.17.1`) | ✅ |
| Admin-UI `http://<CT-IP>:81` | ✅ HTTP 200 |
| NPM-Login per API (`INITIAL_ADMIN_*` aus `.env`) | ✅ |
| Wildcard-Cert angelegt + hochgeladen (Cert-ID 1) | ✅ (`/data/custom_ssl/npm-1/{fullchain,privkey}.pem`) |
| 12 Proxy-Hosts angelegt | ✅ 12/12 `CREATED` |
| Proxy per HTTP + Host-Header testbar | ✅ (`admidio` 303, `lifeos` 302, `daily-planner` 200) |
| HTTPS mit SNI (`--resolve`) + Wildcard-Cert | ✅ (`* .home.arpa`, `*.10.120.1.51.sslip.io`, IP) |
| **Reboot-Test** (`pct reboot 104`) | ✅ IP gleich (`10.120.1.51`), UI 200, Proxies 302/200/303 |
| **Update-Test** (`--update --non-interactive`, `CTID=104`) | ✅ Exit 0, Daten + Proxies erhalten, UI grün |

**Letzter Test:** 22.12.2026, CT 104 @ `10.120.1.51` (DHCP – IP kann sich bei Neuinstallation ändern; `nginx-proxy-manager.home.arpa` folgt per DHCP-DNS automatisch).

---

## 🧰 Debugging & Konsole

```bash
# In den Container
pct enter 104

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
| PWA / „Zum Home-Bildschirm“ fehlt | `http://<CT-IP>:81` ist kein Secure Context | Über HTTPS-Reverse-Proxy (Caddy/nginx + interne CA) oder SSH-Tunnel `ssh -L 8181:<CT-IP>:81 root@10.120.1.11` auf `localhost:8181` testen |
| Router unterstützt keine lokalen A-Records für `home.arpa` | FritzBox Standard-DNS | Pi-hole / AdGuard Home / dnsmasq auf separatem Gerät als LAN-DNS nutzen |

---

## 🗑️ Deinstallation

```bash
pct stop 104 && pct destroy 104 --purge
# Optional: Storage prüfen (pvesm status)
```

---

## 📄 Lizenz

MIT – basiert auf Nginx Proxy Manager (MIT) und Community-Scripts-Konventionen.

---

## 🔗 Referenzen

- NPM Repo: https://github.com/NginxProxyManager/nginx-proxy-manager
- Docker Hub Image: https://hub.docker.com/r/jc21/nginx-proxy-manager
- Community-Scripts: https://community-scripts.org
- Proxmox VE Doku: https://pve.proxmox.com/pve-docs/