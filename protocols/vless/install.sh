#!/bin/bash
set -euo pipefail
umask 077

PROTO_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT_DIR=$(cd "$PROTO_DIR/../.." && pwd)
# shellcheck source=../../lib/common.sh
source "$ROOT_DIR/lib/common.sh"

XRAY_VERSION="${XRAY_VERSION:-26.11.9}"
XRAY_SHA_OVERRIDE=""
XRAY_SHA_26_11_9_AMD64="b651f7e1d9966ee2c1b1ee1bf8b52c72771824d3065dce96bbc8bcc19ed95f82"
XRAY_SHA_26_11_9_ARM64="64ed6858982a7f5eb85d88b811089063bd4f17561f4c8f44e0f1dc8e6f6430be"

SERVER_HOST=""
PORT=443
DEST="www.debian.org:443"
SNI_CSV=""
NODE_NAME=""
FINGERPRINT="chrome"
CLIENT_UUID=""
PRIVATE_KEY=""
SHORT_ID=""
ROTATE_CREDS=0
IPV4_ONLY=0
ENABLE_TFO=1
ENABLE_XUDP=1
ENABLE_PQ=1
ENABLE_PRIORITY=1
ENABLE_SYSCTL=1
ENABLE_ACL=1
SKIP_DEST_CHECK=0

usage() {
    cat <<'USAGE'
Usage: sudo ./install.sh --protocol vless [options]
   or: sudo ./protocols/vless/install.sh [options]

General Options:
  --server <fqdn|ip>            Server address written to client snippets (default: auto-detect public IPv4)
  --port <port>                 TCP listen port (default: 443)
  --name <label>                Node label in generated client snippets (default: server address)
  --version <ver>               Xray-core release version (default: 26.11.9)
  --sha256 <hex>                Expected ZIP SHA-256 checksum (required when overriding --version)
  --ipv4-only                   Bind 0.0.0.0 and use IPv4 outbound only (default: dual-stack :: + UseIPv4v6)

REALITY & Credential Options:
  --dest <fqdn[:port]>          REALITY camouflage target (default: www.debian.org:443; TLS 1.3 + HTTP/2)
  --sni <csv>                   Comma-separated REALITY serverNames (default: host part of --dest)
  --fingerprint <fp>            Client uTLS fingerprint in generated snippets (default: chrome)
  --uuid <uuid>                 Explicit VLESS UUID (default: preserve existing or generate random)
  --private-key <key>           Explicit X25519 private key (default: preserve existing or generate random)
  --short-id <hex>              Explicit REALITY shortId (1-16 hex chars; default: preserve or generate)
  --rotate-credentials          Force generating fresh UUID, X25519 keypair, and shortId
  --skip-dest-check             Skip pre-flight TLS 1.3 + HTTP/2 reachability check against --dest

Performance & Hardening Options:
  --no-tfo                      Disable TCP Fast Open on server sockopt and client snippet (default: enabled)
  --no-xudp                     Omit packet-encoding: xudp in Mihomo snippet (default: enabled)
  --no-pq                       Omit support-x25519mlkem768: true in Mihomo snippet (default: enabled)
  --no-priority                 Skip systemd SCHED_RR/99 priority drop-in (for restricted containers)
  --no-sysctl                   Skip kernel sysctl tuning (for restricted containers)
  --no-acl                      Disable private-IP, cloud-metadata, and BitTorrent blackhole routing rules
  -h, --help                    Show this help
USAGE
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --server|--domain) require_arg "$@"; SERVER_HOST=$2; shift 2 ;;
        --port) require_arg "$@"; PORT=$2; shift 2 ;;
        --dest) require_arg "$@"; DEST=$2; shift 2 ;;
        --sni) require_arg "$@"; SNI_CSV=$2; shift 2 ;;
        --name) require_arg "$@"; NODE_NAME=$2; shift 2 ;;
        --fingerprint) require_arg "$@"; FINGERPRINT=$2; shift 2 ;;
        --uuid) require_arg "$@"; CLIENT_UUID=$2; shift 2 ;;
        --private-key) require_arg "$@"; PRIVATE_KEY=$2; shift 2 ;;
        --short-id) require_arg "$@"; SHORT_ID=$2; shift 2 ;;
        --rotate-credentials) ROTATE_CREDS=1; shift ;;
        --version) require_arg "$@"; XRAY_VERSION=$2; shift 2 ;;
        --sha256) require_arg "$@"; XRAY_SHA_OVERRIDE=$2; shift 2 ;;
        --ipv4-only) IPV4_ONLY=1; shift ;;
        --no-tfo) ENABLE_TFO=0; shift ;;
        --no-xudp) ENABLE_XUDP=0; shift ;;
        --no-pq) ENABLE_PQ=0; shift ;;
        --no-priority) ENABLE_PRIORITY=0; shift ;;
        --no-sysctl) ENABLE_SYSCTL=0; shift ;;
        --no-acl) ENABLE_ACL=0; shift ;;
        --skip-dest-check) SKIP_DEST_CHECK=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
    esac
done

require_root
validate_port "$PORT" "--port"
if [[ "$DEST" != *:* ]]; then
    DEST="${DEST}:443"
fi
DEST_HOST="${DEST%:*}"
DEST_PORT="${DEST##*:}"
if [[ -z "$DEST_HOST" ]] || ! [[ "$DEST_PORT" =~ ^[0-9]+$ ]] || (( DEST_PORT < 1 || DEST_PORT > 65535 )); then
    echo "Invalid --dest: $DEST (expected host or host:port)" >&2
    exit 2
fi
if [[ -z "$SNI_CSV" ]]; then
    SNI_CSV="$DEST_HOST"
fi
if [[ -n "$SHORT_ID" ]] && ! [[ "$SHORT_ID" =~ ^[0-9a-fA-F]{1,16}$ ]]; then
    echo "Invalid --short-id: $SHORT_ID (must be 1-16 hex characters)" >&2
    exit 2
fi

XRAY_ARCH_TAG=$(detect_arch)
case "$XRAY_ARCH_TAG" in
    amd64) XRAY_ASSET="Xray-linux-64.zip" ;;
    arm64) XRAY_ASSET="Xray-linux-arm64-v8a.zip" ;;
esac

XRAY_SHA="$XRAY_SHA_OVERRIDE"
if [[ -z "$XRAY_SHA" && "$XRAY_VERSION" == "26.11.9" ]]; then
    case "$XRAY_ARCH_TAG" in
        amd64) XRAY_SHA="$XRAY_SHA_26_11_9_AMD64" ;;
        arm64) XRAY_SHA="$XRAY_SHA_26_11_9_ARM64" ;;
    esac
fi
if [[ -z "$XRAY_SHA" ]]; then
    echo "When overriding --version (${XRAY_VERSION}), also pass --sha256 <hex> to verify the downloaded archive." >&2
    exit 2
fi

WORK=$(mktemp -d)
BACKUP_CFG="$WORK/config.json.bak"
ROLLBACK_CONFIG=0

cleanup() {
    if (( ROLLBACK_CONFIG )) && [[ -f "$BACKUP_CFG" ]]; then
        echo "[ROLLBACK] Restoring previous /usr/local/etc/xray/config.json..." >&2
        cp -p "$BACKUP_CFG" /usr/local/etc/xray/config.json
        systemctl restart xray.service >/dev/null 2>&1 || true
    fi
    rm -rf "$WORK"
}
trap cleanup EXIT

echo "[1/7] Installing OS prerequisites..."
apt_install ca-certificates curl openssl python3 unzip util-linux

echo "[2/7] Applying kernel TCP tuning..."
HAS_BBR=0
if kernel_has_bbr; then
    HAS_BBR=1
fi
if (( ENABLE_SYSCTL )); then
    cat > "$WORK/99-vless-performance.fallback.conf" <<'SYSCTL'
# VLESS + REALITY TCP buffer tuning
net.core.rmem_max = 33554432
net.core.wmem_max = 33554432
net.ipv4.tcp_rmem = 4096 131072 33554432
net.ipv4.tcp_wmem = 4096 131072 33554432
net.ipv4.tcp_slow_start_after_idle = 0
net.ipv4.tcp_mtu_probing = 1
net.ipv4.tcp_fastopen = 3
SYSCTL
    apply_sysctl_profile "$ROOT_DIR" \
        /etc/modules-load.d/vless-bbr.conf \
        "$PROTO_DIR/sysctl/99-vless-performance.conf" \
        /etc/sysctl.d/99-vless-performance.conf \
        "$WORK/99-vless-performance.fallback.conf"
else
    echo "  Skipped (--no-sysctl)."
fi

echo "[3/7] Installing Xray-core v${XRAY_VERSION} (${XRAY_ARCH_TAG})..."
ensure_system_user xray
install -d -o root -g xray -m 0750 /usr/local/etc/xray
install -d -o root -g root -m 0755 /usr/local/share/xray

NEED_DOWNLOAD=1
if [[ -x /usr/local/bin/xray ]]; then
    CUR_VER=$(/usr/local/bin/xray version 2>/dev/null | awk 'NR==1{print $2}' || true)
    if [[ "$CUR_VER" == "$XRAY_VERSION" && -f /usr/local/share/xray/geoip.dat && -f /usr/local/share/xray/geosite.dat ]]; then
        NEED_DOWNLOAD=0
    fi
fi
if (( NEED_DOWNLOAD )); then
    curl -fLsS --connect-timeout 15 --max-time 120 --retry 3 \
        -o "$WORK/${XRAY_ASSET}" \
        "https://github.com/XTLS/Xray-core/releases/download/v${XRAY_VERSION}/${XRAY_ASSET}"
    printf '%s  %s\n' "$XRAY_SHA" "$WORK/${XRAY_ASSET}" | sha256sum -c -
    mkdir -p "$WORK/xray-unpack"
    unzip -qo "$WORK/${XRAY_ASSET}" -d "$WORK/xray-unpack"
    install -m 0755 "$WORK/xray-unpack/xray" /usr/local/bin/xray.new
    mv -f /usr/local/bin/xray.new /usr/local/bin/xray
    install -m 0644 "$WORK/xray-unpack/geoip.dat" /usr/local/share/xray/geoip.dat
    install -m 0644 "$WORK/xray-unpack/geosite.dat" /usr/local/share/xray/geosite.dat
fi

echo "[4/7] Validating REALITY target and resolving server address..."
if (( ! SKIP_DEST_CHECK )); then
    DEST_PROBE=$(curl -sS --max-time 8 -o /dev/null --tlsv1.3 --http2 \
        -w "http=%{http_code} ver=%{http_version} ssl=%{ssl_verify_result} tls=%{time_appconnect}" \
        "https://${DEST_HOST}:${DEST_PORT}/" 2>&1) || {
        echo "[ERROR] REALITY target https://${DEST_HOST}:${DEST_PORT}/ failed TLS 1.3 + HTTP/2 probe: ${DEST_PROBE}" >&2
        exit 1
    }
    echo "  Target ${DEST} probe: ${DEST_PROBE}"
    if ! grep -q 'ver=2' <<< "$DEST_PROBE"; then
        echo "  [WARN] Target ${DEST} did not negotiate HTTP/2; consider choosing a TLS 1.3 + HTTP/2 target." >&2
    fi
fi

if [[ -z "$SERVER_HOST" ]]; then
    SERVER_HOST=$(curl -4 -fsS --max-time 8 https://api.ipify.org 2>/dev/null \
        || curl -fsS --max-time 8 https://api64.ipify.org 2>/dev/null || true)
    [[ -n "$SERVER_HOST" ]] || { echo "Could not auto-detect server IP; pass --server <fqdn|ip>." >&2; exit 1; }
    echo "  Auto-detected server address: ${SERVER_HOST}"
fi
NODE_NAME="${NODE_NAME:-$SERVER_HOST}"

echo "[5/7] Generating Xray VLESS + REALITY configuration..."
if (( ! ROTATE_CREDS )) && [[ -f /usr/local/etc/xray/config.json ]]; then
    read -r PREV_UUID PREV_PRIV PREV_SID <<< "$(python3 - /usr/local/etc/xray/config.json <<'PY'
import json, sys
try:
    c = json.load(open(sys.argv[1]))
    ib = c["inbounds"][0]
    u = ib["settings"]["clients"][0].get("id", "")
    rs = ib["streamSettings"]["realitySettings"]
    pk = rs.get("privateKey", "")
    sids = rs.get("shortIds", [""])
    sid = sids[0] if sids else ""
    print(u or "-", pk or "-", sid or "-")
except Exception:
    print("- - -")
PY
)"
    [[ -z "$CLIENT_UUID" && "$PREV_UUID" != "-" ]] && CLIENT_UUID="$PREV_UUID"
    [[ -z "$PRIVATE_KEY" && "$PREV_PRIV" != "-" ]] && PRIVATE_KEY="$PREV_PRIV"
    [[ -z "$SHORT_ID" && "$PREV_SID" != "-" ]] && SHORT_ID="$PREV_SID"
fi

if [[ -z "$CLIENT_UUID" ]]; then
    CLIENT_UUID=$(/usr/local/bin/xray uuid)
fi
if [[ -z "$PRIVATE_KEY" ]]; then
    KEY_OUT=$(/usr/local/bin/xray x25519)
    PRIVATE_KEY=$(awk '/PrivateKey:|Private key:/{print $NF; exit}' <<< "$KEY_OUT")
fi
PUB_OUT=$(/usr/local/bin/xray x25519 -i "$PRIVATE_KEY")
PUBLIC_KEY=$(python3 - "$PUB_OUT" <<'PY'
import re, sys
m = re.search(r'(?:Password\s*\(PublicKey\)|Public\s*key|Password)\s*:\s*(\S+)', sys.argv[1], re.I)
if not m:
    raise SystemExit("Failed to derive REALITY public key from xray x25519 output")
print(m.group(1))
PY
)
if [[ -z "$SHORT_ID" ]]; then
    SHORT_ID=$(openssl rand -hex 8)
fi

python3 - "$WORK/config.json" "$PORT" "$CLIENT_UUID" "$DEST" "$SNI_CSV" \
    "$PRIVATE_KEY" "$SHORT_ID" "$IPV4_ONLY" "$ENABLE_TFO" "$HAS_BBR" "$ENABLE_ACL" <<'PY'
import json, sys
from pathlib import Path

(
    out_path, port_s, uuid, dest, sni_csv, priv_key, short_id,
    ipv4_only_s, enable_tfo_s, has_bbr_s, enable_acl_s,
) = sys.argv[1:]

port = int(port_s)
ipv4_only = ipv4_only_s == "1"
enable_tfo = enable_tfo_s == "1"
has_bbr = has_bbr_s == "1"
enable_acl = enable_acl_s == "1"
server_names = [s.strip() for s in sni_csv.split(",") if s.strip()]

sockopt = {
    "tcpNoDelay": True,
    "tcpKeepAliveIdle": 300,
    "tcpKeepAliveInterval": 30,
    "tcpUserTimeout": 10000,
}
if enable_tfo:
    sockopt["tcpFastOpen"] = True
if has_bbr:
    sockopt["tcpCongestion"] = "bbr"

cfg = {
    "log": {"loglevel": "warning"},
    "inbounds": [
        {
            "tag": "vless-reality-in",
            "listen": "0.0.0.0" if ipv4_only else "::",
            "port": port,
            "protocol": "vless",
            "settings": {
                "clients": [{"id": uuid, "flow": "xtls-rprx-vision"}],
                "decryption": "none",
            },
            "streamSettings": {
                "network": "raw",
                "security": "reality",
                "realitySettings": {
                    "show": False,
                    "target": dest,
                    "xver": 0,
                    "serverNames": server_names,
                    "privateKey": priv_key,
                    "shortIds": [short_id],
                },
                "sockopt": sockopt,
            },
            "sniffing": {
                "enabled": True,
                "destOverride": ["http", "tls", "quic"],
                "routeOnly": True,
            },
        }
    ],
    "outbounds": [
        {
            "tag": "direct",
            "protocol": "freedom",
            "streamSettings": {
                "sockopt": {
                    "domainStrategy": "UseIPv4" if ipv4_only else "UseIPv4v6",
                }
            },
        },
        {"tag": "blocked", "protocol": "blackhole"},
    ],
}

if enable_acl:
    cfg["routing"] = {
        "domainStrategy": "IPIfNonMatch",
        "rules": [
            {
                "type": "field",
                "ip": [
                    "127.0.0.0/8",
                    "10.0.0.0/8",
                    "100.64.0.0/10",
                    "169.254.0.0/16",
                    "172.16.0.0/12",
                    "192.168.0.0/16",
                    "198.18.0.0/15",
                    "224.0.0.0/4",
                    "240.0.0.0/4",
                    "::1/128",
                    "fc00::/7",
                    "fe80::/10",
                    "ff00::/8",
                ],
                "outboundTag": "blocked",
            },
            {
                "type": "field",
                "domain": [
                    "metadata.google.internal",
                    "metadata.goog",
                    "localhost",
                ],
                "outboundTag": "blocked",
            },
            {
                "type": "field",
                "protocol": ["bittorrent"],
                "outboundTag": "blocked",
            },
        ],
    }

Path(out_path).write_text(json.dumps(cfg, indent=2) + "\n")
PY

if [[ -f /usr/local/etc/xray/config.json ]]; then
    cp -p /usr/local/etc/xray/config.json "$BACKUP_CFG"
fi

/usr/local/bin/xray run -test -config "$WORK/config.json"

ROLLBACK_CONFIG=1
install -o root -g xray -m 0640 "$WORK/config.json" /usr/local/etc/xray/config.json.next
mv -f /usr/local/etc/xray/config.json.next /usr/local/etc/xray/config.json

echo "[6/7] Installing hardened systemd unit..."
install -m 0644 "$PROTO_DIR/systemd/xray.service" /etc/systemd/system/xray.service
install_priority_dropin "$ENABLE_PRIORITY" "$PROTO_DIR/systemd/priority.conf" /etc/systemd/system/xray.service.d

systemctl daemon-reload
systemctl enable xray.service >/dev/null
restart_with_priority_fallback xray.service "$ENABLE_PRIORITY" /etc/systemd/system/xray.service.d/priority.conf
sleep 1.2
if ! systemctl is-active --quiet xray.service; then
    echo "[ERROR] xray.service failed to stay active:" >&2
    journalctl -u xray.service -n 20 --no-pager >&2 || true
    exit 1
fi
ROLLBACK_CONFIG=0

install -m 0755 "$PROTO_DIR/verify.sh" /usr/local/bin/vless-verify

echo "[7/7] Writing client configuration snippets..."
PRIMARY_SNI="${SNI_CSV%%,*}"

python3 - "$SERVER_HOST" "$PORT" "$DEST" "$PRIMARY_SNI" "$NODE_NAME" "$FINGERPRINT" \
    "$ENABLE_TFO" "$ENABLE_XUDP" "$ENABLE_PQ" "$IPV4_ONLY" "$PUBLIC_KEY" <<'PY' > /usr/local/etc/xray/meta.json
import json, sys
server, port, dest, sni, name, fp, tfo, xudp, pq, v4only, pbk = sys.argv[1:]
print(json.dumps({
    "server": server,
    "port": int(port),
    "dest": dest,
    "sni": sni,
    "name": name,
    "fingerprint": fp,
    "tfo": tfo == "1",
    "xudp": xudp == "1",
    "support_x25519mlkem768": pq == "1",
    "ipv4_only": v4only == "1",
    "public_key": pbk,
}, indent=2))
PY
chmod 0600 /usr/local/etc/xray/meta.json

python3 - "$NODE_NAME" "$SERVER_HOST" "$PORT" "$CLIENT_UUID" "$PRIMARY_SNI" "$FINGERPRINT" \
    "$PUBLIC_KEY" "$SHORT_ID" "$ENABLE_TFO" "$ENABLE_XUDP" "$ENABLE_PQ" <<'PY' > /usr/local/etc/xray/mihomo-proxy.yaml
import json, sys
name, server, port, uuid, sni, fp, pbk, sid, tfo, xudp, pq = sys.argv[1:]
lines = [
    f"  - name: {json.dumps(name, ensure_ascii=False)}",
    "    type: vless",
    f"    server: {json.dumps(server, ensure_ascii=False)}",
    f"    port: {int(port)}",
    f"    uuid: {json.dumps(uuid, ensure_ascii=False)}",
    "    network: tcp",
    "    tls: true",
    "    udp: true",
]
if tfo == "1":
    lines.append("    tfo: true")
if xudp == "1":
    lines.append("    packet-encoding: xudp")
lines.extend([
    "    flow: xtls-rprx-vision",
    f"    servername: {json.dumps(sni, ensure_ascii=False)}",
    f"    client-fingerprint: {json.dumps(fp, ensure_ascii=False)}",
    "    reality-opts:",
    f"      public-key: {json.dumps(pbk, ensure_ascii=False)}",
    f"      short-id: {json.dumps(sid, ensure_ascii=False)}",
])
if pq == "1":
    lines.append("      support-x25519mlkem768: true")
print("\n".join(lines))
PY
chmod 0600 /usr/local/etc/xray/mihomo-proxy.yaml

SHARE_URI=$(python3 - "$CLIENT_UUID" "$SERVER_HOST" "$PORT" "$PRIMARY_SNI" "$FINGERPRINT" "$PUBLIC_KEY" "$SHORT_ID" "$NODE_NAME" <<'PY'
import sys, urllib.parse
uuid, server, port, sni, fp, pbk, sid, name = sys.argv[1:]
host_fmt = f"[{server}]" if ":" in server and not server.startswith("[") else server
q = urllib.parse.urlencode({
    "encryption": "none",
    "flow": "xtls-rprx-vision",
    "security": "reality",
    "sni": sni,
    "fp": fp,
    "pbk": pbk,
    "sid": sid,
    "type": "tcp",
})
print(f"vless://{uuid}@{host_fmt}:{int(port)}?{q}#{urllib.parse.quote(name, safe='')}")
PY
)
printf '%s\n' "$SHARE_URI" > /usr/local/etc/xray/client-uri.txt
chmod 0600 /usr/local/etc/xray/client-uri.txt

echo ""
echo "=== VLESS + REALITY Deployment Complete ==="
echo "Server:  ${SERVER_HOST}:${PORT}"
echo "Target:  ${DEST} (SNI: ${PRIMARY_SNI})"
echo "Verify:  sudo vless-verify"
echo ""
echo "Mihomo / Clash Meta snippet (/usr/local/etc/xray/mihomo-proxy.yaml):"
cat /usr/local/etc/xray/mihomo-proxy.yaml
echo ""
echo "Standard VLESS URI (/usr/local/etc/xray/client-uri.txt):"
echo "${SHARE_URI}"
