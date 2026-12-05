#!/bin/bash
set -euo pipefail
umask 077

PROTO_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT_DIR=$(cd "$PROTO_DIR/../.." && pwd)
# shellcheck source=../../lib/common.sh
source "$ROOT_DIR/lib/common.sh"

HY2_VERSION="${HY2_VERSION:-2.14.0}"
HY2_SHA_OVERRIDE=""
HY2_SHA_2_14_0_AMD64="fc25edff9948708cb00a4ff01f3bccde677660aca050133bb1ad46c6860362d2"
HY2_SHA_2_14_0_ARM64="e7c52241299fe85aba11e9d36e85d8d88ddbb5799ac0e33d272219d20e313bab"

DOMAIN=""
MODE="file"
PORTS_CSV="443"
CLIENT_PORT=""
NODE_NAME=""
SITE_TEMPLATE="static"
WEB_DIR=""
PASSWORD=""
ROTATE_PASSWORD=0
PRUNE_PORTS=0
PROXY_URL=""
REWRITE_HOST="false"
CERT_PATH=""
KEY_PATH=""
ACME_EMAIL=""
STAGING=0
IPV4_ONLY=0
SKIP_DNS_CHECK=0

BBR_PROFILE="standard"
STREAM_WINDOW=8388608
CONN_WINDOW=20971520
DISABLE_PMTUD="true"
ENABLE_PRIORITY=1
ENABLE_SYSCTL=1
ENABLE_ACL=1

usage() {
    cat <<'USAGE'
Usage: sudo ./install.sh --protocol hysteria2 --domain <fqdn> [options]
   or: sudo ./protocols/hysteria2/install.sh --domain <fqdn> [options]

Required:
  --domain <fqdn>               Domain pointing to this host (DNS Only / unproxied A/AAAA record)

General Options:
  --mode <file|proxy>           Masquerade mode (default: file)
  --ports <csv>                 Comma-separated UDP ports (default: 443, e.g. 443,8443)
  --client-port <port>          Preferred port in generated client snippets (default: first port)
  --prune-ports                 Stop, disable, and remove port configs not listed in --ports
  --name <label>                Node label in generated client snippets (default: domain)
  --password <secret>           Explicit HY2 password (default: keep existing or generate random)
  --rotate-password             Force generating a new random password
  --version <ver>               Hysteria 2 release version (default: 2.14.0)
  --sha256 <hex>                Expected SHA-256 checksum (required when overriding --version)
  --ipv4-only                   Bind 0.0.0.0:<port> instead of dual-stack :<port>
  --skip-dns-check              Skip pre-flight DNS resolution wait

Masquerade & TLS Options:
  --site <static|docs|status>   Built-in static page template for --mode file (default: static)
  --web-dir <path>              Custom static web root directory for --mode file
  --email <email>               Contact email for Let's Encrypt registration (optional)
  --staging                     Use Let's Encrypt staging CA (for testing)
  --proxy-url <url>             Upstream URL for --mode proxy (e.g. http://127.0.0.1:8080)
  --rewrite-host                Enable masquerade.proxy.rewriteHost in --mode proxy
  --cert <path>                 TLS fullchain path (required for --mode proxy)
  --key <path>                  TLS private key path (required for --mode proxy)

Performance & Hardening Options:
  --bbr-profile <profile>       BBR profile: standard | conservative | aggressive (default: standard)
  --stream-window <bytes>       QUIC stream receive window in bytes (default: 8388608)
  --conn-window <bytes>         QUIC connection receive window in bytes (default: 20971520)
  --enable-pmtud                Enable QUIC Path MTU Discovery (default: disabled for reliability)
  --no-priority                 Skip systemd SCHED_RR/99 priority drop-in (for restricted containers)
  --no-sysctl                   Skip kernel sysctl tuning (for restricted containers)
  --no-acl                      Disable private-IP & cloud-metadata outbound ACL blocklist
  -h, --help                    Show this help
USAGE
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --domain) require_arg "$@"; DOMAIN=$2; shift 2 ;;
        --mode) require_arg "$@"; MODE=$2; shift 2 ;;
        --ports) require_arg "$@"; PORTS_CSV=$2; shift 2 ;;
        --client-port) require_arg "$@"; CLIENT_PORT=$2; shift 2 ;;
        --prune-ports) PRUNE_PORTS=1; shift ;;
        --name) require_arg "$@"; NODE_NAME=$2; shift 2 ;;
        --site) require_arg "$@"; SITE_TEMPLATE=$2; shift 2 ;;
        --web-dir) require_arg "$@"; WEB_DIR=$2; shift 2 ;;
        --password) require_arg "$@"; PASSWORD=$2; shift 2 ;;
        --rotate-password) ROTATE_PASSWORD=1; shift ;;
        --version) require_arg "$@"; HY2_VERSION=$2; shift 2 ;;
        --sha256) require_arg "$@"; HY2_SHA_OVERRIDE=$2; shift 2 ;;
        --proxy-url) require_arg "$@"; PROXY_URL=$2; shift 2 ;;
        --rewrite-host) REWRITE_HOST="true"; shift ;;
        --cert) require_arg "$@"; CERT_PATH=$2; shift 2 ;;
        --key) require_arg "$@"; KEY_PATH=$2; shift 2 ;;
        --email) require_arg "$@"; ACME_EMAIL=$2; shift 2 ;;
        --staging) STAGING=1; shift ;;
        --ipv4-only) IPV4_ONLY=1; shift ;;
        --skip-dns-check) SKIP_DNS_CHECK=1; shift ;;
        --bbr-profile) require_arg "$@"; BBR_PROFILE=$2; shift 2 ;;
        --stream-window) require_arg "$@"; STREAM_WINDOW=$2; shift 2 ;;
        --conn-window) require_arg "$@"; CONN_WINDOW=$2; shift 2 ;;
        --enable-pmtud) DISABLE_PMTUD="false"; shift ;;
        --no-priority) ENABLE_PRIORITY=0; shift ;;
        --no-sysctl) ENABLE_SYSCTL=0; shift ;;
        --no-acl) ENABLE_ACL=0; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
    esac
done

require_root
[[ -n "$DOMAIN" ]] || { echo "--domain is required." >&2; usage >&2; exit 2; }
[[ "$MODE" == "file" || "$MODE" == "proxy" ]] || { echo "--mode must be file or proxy." >&2; exit 2; }
[[ "$BBR_PROFILE" == "standard" || "$BBR_PROFILE" == "conservative" || "$BBR_PROFILE" == "aggressive" ]] || {
    echo "--bbr-profile must be standard, conservative, or aggressive." >&2; exit 2
}
if ! [[ "$STREAM_WINDOW" =~ ^[1-9][0-9]*$ && "$CONN_WINDOW" =~ ^[1-9][0-9]*$ ]]; then
    echo "--stream-window and --conn-window must be positive integers." >&2
    exit 2
fi
if (( CONN_WINDOW < STREAM_WINDOW )); then
    echo "--conn-window (${CONN_WINDOW}) must be >= --stream-window (${STREAM_WINDOW})." >&2
    exit 2
fi
if [[ "$MODE" == "proxy" ]]; then
    [[ -n "$PROXY_URL" ]] || { echo "--proxy-url is required in proxy mode." >&2; exit 2; }
    [[ -n "$CERT_PATH" && -n "$KEY_PATH" ]] || { echo "--cert and --key are required in proxy mode." >&2; exit 2; }
    [[ -r "$CERT_PATH" && -r "$KEY_PATH" ]] || { echo "--cert or --key file does not exist or is unreadable." >&2; exit 2; }
fi

IFS=',' read -r -a RAW_PORTS <<< "$PORTS_CSV"
PORTS=()
for p in "${RAW_PORTS[@]}"; do
    validate_port "$p" "--ports"
    DUPLICATE=0
    for existing in "${PORTS[@]:-}"; do
        if [[ "$existing" == "$p" ]]; then
            DUPLICATE=1
            break
        fi
    done
    if (( ! DUPLICATE )); then
        PORTS+=("$p")
    fi
done
[[ ${#PORTS[@]} -ge 1 ]] || { echo "At least one port is required." >&2; exit 2; }
PORTS_CSV=$(IFS=','; echo "${PORTS[*]}")
PRIMARY_PORT="${PORTS[0]}"
CLIENT_PORT="${CLIENT_PORT:-$PRIMARY_PORT}"

CLIENT_PORT_VALID=0
for p in "${PORTS[@]}"; do
    if [[ "$p" == "$CLIENT_PORT" ]]; then
        CLIENT_PORT_VALID=1
        break
    fi
done
if (( ! CLIENT_PORT_VALID )); then
    echo "--client-port (${CLIENT_PORT}) must be one of --ports (${PORTS_CSV})." >&2
    exit 2
fi
NODE_NAME="${NODE_NAME:-$DOMAIN}"

HY2_ARCH=$(detect_arch)

HY2_SHA="$HY2_SHA_OVERRIDE"
if [[ -z "$HY2_SHA" && "$HY2_VERSION" == "2.14.0" ]]; then
    case "$HY2_ARCH" in
        amd64) HY2_SHA="$HY2_SHA_2_14_0_AMD64" ;;
        arm64) HY2_SHA="$HY2_SHA_2_14_0_ARM64" ;;
    esac
fi
if [[ -z "$HY2_SHA" ]]; then
    echo "When overriding --version (${HY2_VERSION}), also pass --sha256 <hex> to verify the downloaded binary." >&2
    exit 2
fi

WORK=$(mktemp -d)
BACKUP_DIR="$WORK/backup"
mkdir -p "$BACKUP_DIR"
BOOTSTRAP_ACTIVE=0
ROLLBACK_CONFIGS=0

cleanup() {
    if (( BOOTSTRAP_ACTIVE )); then
        systemctl stop hy2-acme-bootstrap >/dev/null 2>&1 || true
    fi
    if (( ROLLBACK_CONFIGS )); then
        echo "[ROLLBACK] Restoring previous /etc/hysteria/*.json configs..." >&2
        for bf in "$BACKUP_DIR"/*.json; do
            [[ -f "$bf" ]] || continue
            cp -p "$bf" "/etc/hysteria/$(basename "$bf")"
        done
        for p in "${PORTS[@]}"; do
            if [[ -f "/etc/hysteria/${p}.json" ]]; then
                systemctl restart "hysteria@${p}.service" >/dev/null 2>&1 || true
            fi
        done
    fi
    rm -rf "$WORK"
}
trap cleanup EXIT

echo "[1/7] Installing OS prerequisites..."
apt_install ca-certificates curl openssl python3 python3-venv util-linux

echo "[2/7] Applying kernel tuning..."
if (( ENABLE_SYSCTL )); then
    cat > "$WORK/99-hysteria-performance.fallback.conf" <<'SYSCTL'
# Hysteria 2 UDP buffer tuning
net.core.rmem_max = 16777216
net.core.wmem_max = 16777216
SYSCTL
    apply_sysctl_profile "$ROOT_DIR" \
        /etc/modules-load.d/hysteria-bbr.conf \
        "$PROTO_DIR/sysctl/99-hysteria-performance.conf" \
        /etc/sysctl.d/99-hysteria-performance.conf \
        "$WORK/99-hysteria-performance.fallback.conf"
else
    echo "  Skipped (--no-sysctl)."
fi

echo "[3/7] Installing Hysteria v${HY2_VERSION} (${HY2_ARCH})..."
ensure_system_user hysteria
install -d -o root -g hysteria -m 0750 /etc/hysteria

NEED_DOWNLOAD=1
if [[ -x /usr/local/bin/hysteria ]]; then
    CURRENT_SHA=$(sha256sum /usr/local/bin/hysteria | awk '{print $1}')
    if [[ "$CURRENT_SHA" == "$HY2_SHA" ]]; then
        NEED_DOWNLOAD=0
    fi
fi
if (( NEED_DOWNLOAD )); then
    curl -fLsS --connect-timeout 15 --max-time 90 --retry 3 \
        -o "$WORK/hysteria" \
        "https://github.com/HyNetworks/hysteria/releases/download/app/v${HY2_VERSION}/hysteria-linux-${HY2_ARCH}"
    printf '%s  %s\n' "$HY2_SHA" "$WORK/hysteria" | sha256sum -c -
    install -m 0755 "$WORK/hysteria" /usr/local/bin/hysteria.new
    mv -f /usr/local/bin/hysteria.new /usr/local/bin/hysteria
fi

echo "[4/7] Configuring TLS certificates and masquerade assets..."
printf '%s\n' "$DOMAIN" > /etc/hysteria/domain
chmod 0640 /etc/hysteria/domain
chown root:hysteria /etc/hysteria/domain

SERVE_DIR="/srv/hysteria/web"
if [[ "$MODE" == "file" ]]; then
    if [[ -n "$WEB_DIR" ]]; then
        [[ -d "$WEB_DIR" ]] || { echo "--web-dir does not exist: $WEB_DIR" >&2; exit 2; }
        SERVE_DIR=$(cd "$WEB_DIR" && pwd)
        install -d -m 0755 "$SERVE_DIR/.well-known" "$SERVE_DIR/.well-known/acme-challenge"
    else
        install -d -m 0755 /srv/hysteria "$SERVE_DIR" "$SERVE_DIR/.well-known" "$SERVE_DIR/.well-known/acme-challenge"
        TEMPLATE_FILE="$PROTO_DIR/web/${SITE_TEMPLATE}.html"
        [[ -f "$TEMPLATE_FILE" ]] || { echo "Unknown --site template: $SITE_TEMPLATE" >&2; exit 2; }
        python3 - "$TEMPLATE_FILE" "$SERVE_DIR/index.html.new" "$DOMAIN" <<'PY'
from pathlib import Path
import html, sys
src, dst, domain = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3]
dst.write_text(src.read_text().replace("__DOMAIN__", html.escape(domain)))
PY
        chmod 0644 "$SERVE_DIR/index.html.new"
        mv -f "$SERVE_DIR/index.html.new" "$SERVE_DIR/index.html"
    fi

    if (( ! SKIP_DNS_CHECK )); then
        python3 - "$DOMAIN" <<'PY'
import socket, sys, time
domain = sys.argv[1]
deadline = time.time() + 45
last_err = None
while time.time() < deadline:
    try:
        addrs = sorted({info[4][0] for info in socket.getaddrinfo(domain, 80, socket.AF_UNSPEC)})
        if addrs:
            print(f"  DNS resolved: {domain} -> {addrs}")
            sys.exit(0)
    except Exception as e:
        last_err = str(e)
    time.sleep(2)
raise SystemExit(f"DNS lookup for {domain} failed after 45s: {last_err}")
PY
    fi

    if [[ ! -x /opt/hy2-certbot/bin/certbot ]]; then
        python3 -m venv /opt/hy2-certbot
        /opt/hy2-certbot/bin/pip --disable-pip-version-check install -q 'certbot>=5,<6'
    fi

    install -d -m 0755 /etc/letsencrypt/renewal-hooks/deploy
    install -m 0750 "$PROTO_DIR/hooks/50-hy2-copy-domain-cert" \
        /etc/letsencrypt/renewal-hooks/deploy/50-hy2-copy-domain-cert

    CERT_READY=0
    if [[ -s /etc/letsencrypt/live/hy2-domain/fullchain.pem ]]; then
        if openssl x509 -in /etc/letsencrypt/live/hy2-domain/fullchain.pem -checkhost "$DOMAIN" -noout >/dev/null 2>&1; then
            CERT_READY=1
        fi
    fi

    if (( ! CERT_READY )); then
        if ! curl -fs --max-time 3 http://127.0.0.1/ >/dev/null 2>&1; then
            systemctl stop hy2-acme-bootstrap >/dev/null 2>&1 || true
            systemctl reset-failed hy2-acme-bootstrap >/dev/null 2>&1 || true
            systemd-run --unit=hy2-acme-bootstrap --collect --property=RuntimeMaxSec=10min \
                /usr/bin/python3 -u -m http.server 80 --bind 0.0.0.0 --directory "$SERVE_DIR" >/dev/null 2>&1
            BOOTSTRAP_ACTIVE=1
            READY_80=0
            for _ in $(seq 1 20); do
                if curl -fs --max-time 2 http://127.0.0.1/ >/dev/null 2>&1; then
                    READY_80=1
                    break
                fi
                sleep 0.5
            done
            (( READY_80 )) || { echo "Bootstrap HTTP server failed to start on port 80." >&2; exit 1; }
        fi

        CERTBOT_ARGS=(
            certonly --non-interactive --agree-tos
            --webroot -w "$SERVE_DIR"
            -d "$DOMAIN"
            --cert-name hy2-domain
            --keep-until-expiring
        )
        if [[ -n "$ACME_EMAIL" ]]; then
            CERTBOT_ARGS+=(--email "$ACME_EMAIL")
        else
            CERTBOT_ARGS+=(--register-unsafely-without-email)
        fi
        if (( STAGING )); then
            CERTBOT_ARGS+=(--staging)
        fi
        /opt/hy2-certbot/bin/certbot "${CERTBOT_ARGS[@]}"

        if (( BOOTSTRAP_ACTIVE )); then
            systemctl stop hy2-acme-bootstrap >/dev/null 2>&1 || true
            BOOTSTRAP_ACTIVE=0
        fi
    fi

    RENEWED_LINEAGE=/etc/letsencrypt/live/hy2-domain \
        /etc/letsencrypt/renewal-hooks/deploy/50-hy2-copy-domain-cert

    CERT_PATH="/etc/hysteria/tls-live/current/fullchain.pem"
    KEY_PATH="/etc/hysteria/tls-live/current/privkey.pem"

    install -m 0644 "$PROTO_DIR/systemd/hy2-cert-renew.service" /etc/systemd/system/hy2-cert-renew.service
    install -m 0644 "$PROTO_DIR/systemd/hy2-cert-renew.timer" /etc/systemd/system/hy2-cert-renew.timer
else
    # Pre-flight readability check for unprivileged hysteria user in proxy mode
    if ! su -s /bin/sh hysteria -c "test -r '$CERT_PATH' && test -r '$KEY_PATH'" >/dev/null 2>&1; then
        cat >&2 <<ERR
[ERROR] User 'hysteria' cannot read --cert (${CERT_PATH}) or --key (${KEY_PATH}).
Grant read access to group 'hysteria' (e.g. via a Certbot deploy hook copying to /etc/hysteria/tls-live/current/ or setfacl) and re-run install.sh.
ERR
        exit 1
    fi
fi

echo "[5/7] Generating Hysteria 2 server config(s)..."
if [[ -z "$PASSWORD" && "$ROTATE_PASSWORD" -eq 0 && -f "/etc/hysteria/${PRIMARY_PORT}.json" ]]; then
    PASSWORD=$(python3 - "/etc/hysteria/${PRIMARY_PORT}.json" <<'PY'
import json, sys
try:
    print(json.loads(open(sys.argv[1]).read())["auth"]["password"])
except Exception:
    pass
PY
)
fi
if [[ -z "$PASSWORD" ]]; then
    PASSWORD=$(python3 -c 'import secrets; print(secrets.token_urlsafe(32))')
fi

python3 - "$WORK" "$MODE" "$PORTS_CSV" "$PRIMARY_PORT" "$CERT_PATH" "$KEY_PATH" "$PASSWORD" \
    "$PROXY_URL" "$REWRITE_HOST" "$IPV4_ONLY" "$SERVE_DIR" \
    "$BBR_PROFILE" "$STREAM_WINDOW" "$CONN_WINDOW" "$DISABLE_PMTUD" "$ENABLE_ACL" <<'PY'
import json, sys
from pathlib import Path

(
    work_s, mode, ports_csv, primary_port_s, cert_path, key_path, password,
    proxy_url, rewrite_host_s, ipv4_only_s, serve_dir,
    bbr_profile, stream_win_s, conn_win_s, disable_pmtud_s, enable_acl_s,
) = sys.argv[1:]

work = Path(work_s)
ports = [int(p) for p in ports_csv.split(",")]
primary_port = int(primary_port_s)
rewrite_host = rewrite_host_s == "true"
ipv4_only = ipv4_only_s == "1"
stream_win = int(stream_win_s)
conn_win = int(conn_win_s)
disable_pmtud = disable_pmtud_s == "true"
enable_acl = enable_acl_s == "1"
bind_prefix = "0.0.0.0" if ipv4_only else ""

acl_rules = [
    "reject(0.0.0.0/8)",
    "reject(10.0.0.0/8)",
    "reject(100.64.0.0/10)",
    "reject(127.0.0.0/8)",
    "reject(169.254.0.0/16)",
    "reject(172.16.0.0/12)",
    "reject(192.168.0.0/16)",
    "reject(224.0.0.0/4)",
    "reject(240.0.0.0/4)",
    "reject(::/128)",
    "reject(::1/128)",
    "reject(fc00::/7)",
    "reject(fe80::/10)",
    "reject(ff00::/8)",
    "reject(metadata.google.internal)",
]

for port in ports:
    cfg = {
        "listen": f"{bind_prefix}:{port}",
        "tls": {
            "cert": cert_path,
            "key": key_path,
            "sniGuard": "strict",
        },
        "auth": {
            "type": "password",
            "password": password,
        },
        "congestion": {
            "type": "bbr",
            "bbrProfile": bbr_profile,
        },
        "ignoreClientBandwidth": True,
        "quic": {
            "initStreamReceiveWindow": stream_win,
            "maxStreamReceiveWindow": stream_win,
            "initConnReceiveWindow": conn_win,
            "maxConnReceiveWindow": conn_win,
            "disablePathMTUDiscovery": disable_pmtud,
        },
    }
    if enable_acl:
        cfg["acl"] = {"inline": acl_rules}
    if mode == "file":
        masq = {"type": "file", "file": {"dir": serve_dir}}
        if port == primary_port:
            masq.update(
                listenHTTP=f"{bind_prefix}:80",
                listenHTTPS=f"{bind_prefix}:443",
                forceHTTPS=False,
            )
        cfg["masquerade"] = masq
    else:
        cfg["masquerade"] = {
            "type": "proxy",
            "proxy": {
                "url": proxy_url,
                "rewriteHost": rewrite_host,
                "insecure": False,
                "xForwarded": True,
            },
        }
    (work / f"{port}.json").write_text(json.dumps(cfg, indent=2) + "\n")
PY

for existing in /etc/hysteria/[0-9]*.json; do
    [[ -f "$existing" ]] || continue
    cp -p "$existing" "$BACKUP_DIR/$(basename "$existing")"
done

ROLLBACK_CONFIGS=1
for p in "${PORTS[@]}"; do
    install -o root -g hysteria -m 0640 "$WORK/${p}.json" "/etc/hysteria/${p}.json.next"
    mv -f "/etc/hysteria/${p}.json.next" "/etc/hysteria/${p}.json"
done

echo "[6/7] Installing hardened systemd units..."
install -m 0644 "$PROTO_DIR/systemd/hysteria@.service" /etc/systemd/system/hysteria@.service
install_priority_dropin "$ENABLE_PRIORITY" "$PROTO_DIR/systemd/priority.conf" /etc/systemd/system/hysteria@.service.d

systemctl daemon-reload
for p in "${PORTS[@]}"; do
    systemctl enable "hysteria@${p}.service" >/dev/null
    restart_with_priority_fallback "hysteria@${p}.service" "$ENABLE_PRIORITY" /etc/systemd/system/hysteria@.service.d/priority.conf
done
if [[ "$MODE" == "file" ]]; then
    systemctl enable --now hy2-cert-renew.timer >/dev/null
fi
sleep 1.5
for p in "${PORTS[@]}"; do
    if ! systemctl is-active --quiet "hysteria@${p}.service"; then
        echo "[ERROR] hysteria@${p}.service failed to stay active:" >&2
        journalctl -u "hysteria@${p}.service" -n 20 --no-pager >&2 || true
        exit 1
    fi
done
ROLLBACK_CONFIGS=0

# Handle stale ports from earlier deployments
for existing in /etc/hysteria/[0-9]*.json; do
    [[ -f "$existing" ]] || continue
    ep=$(basename "$existing" .json)
    KEEP=0
    for p in "${PORTS[@]}"; do
        if [[ "$ep" == "$p" ]]; then
            KEEP=1
            break
        fi
    done
    if (( ! KEEP )); then
        if (( PRUNE_PORTS )); then
            echo "  Pruning stale port ${ep}..."
            systemctl disable --now "hysteria@${ep}.service" >/dev/null 2>&1 || true
            rm -f "$existing"
        else
            echo "  [NOTE] Existing port config /etc/hysteria/${ep}.json was kept (pass --prune-ports to remove)." >&2
        fi
    fi
done

install -m 0755 "$PROTO_DIR/verify.sh" /usr/local/bin/hy2-verify

echo "[7/7] Writing client configuration snippets..."
python3 - "$NODE_NAME" "$DOMAIN" "$CLIENT_PORT" "$PASSWORD" "$BBR_PROFILE" "$DISABLE_PMTUD" "$STREAM_WINDOW" "$CONN_WINDOW" <<'PY' > /etc/hysteria/mihomo-proxy.yaml
import json, sys
name, domain, port, pw, bbr, no_pmtud, swin, cwin = sys.argv[1:]
lines = [
    f"  - name: {json.dumps(name, ensure_ascii=False)}",
    "    type: hysteria2",
    f"    server: {json.dumps(domain, ensure_ascii=False)}",
    f"    port: {int(port)}",
    f"    password: {json.dumps(pw, ensure_ascii=False)}",
    "    skip-cert-verify: false",
    "    alpn: [h3]",
    f"    bbr-profile: {bbr}",
    f"    disable-mtu-discovery: {no_pmtud}",
    f"    initial-stream-receive-window: {int(swin)}",
    f"    max-stream-receive-window: {int(swin)}",
    f"    initial-connection-receive-window: {int(cwin)}",
    f"    max-connection-receive-window: {int(cwin)}",
]
print("\n".join(lines))
PY
chmod 0600 /etc/hysteria/mihomo-proxy.yaml

SHARE_URI=$(python3 - "$DOMAIN" "$CLIENT_PORT" "$PASSWORD" "$NODE_NAME" <<'PY'
import sys, urllib.parse
domain, port, pw, name = sys.argv[1:]
print(f"hysteria2://{urllib.parse.quote(pw, safe='')}@{domain}:{port}/?sni={urllib.parse.quote(domain, safe='')}#{urllib.parse.quote(name, safe='')}")
PY
)
printf '%s\n' "$SHARE_URI" > /etc/hysteria/client-uri.txt
chmod 0600 /etc/hysteria/client-uri.txt

echo ""
echo "=== Deployment Complete ==="
echo "Domain:  ${DOMAIN}"
echo "Mode:    ${MODE}"
echo "Ports:   ${PORTS_CSV}"
echo "Verify:  sudo hy2-verify"
echo ""
echo "Mihomo / Clash Meta snippet (/etc/hysteria/mihomo-proxy.yaml):"
cat /etc/hysteria/mihomo-proxy.yaml
echo ""
echo "Standard Hysteria 2 URI (/etc/hysteria/client-uri.txt):"
echo "${SHARE_URI}"
