#!/bin/bash
set -euo pipefail

CONFIG_PATH="/usr/local/etc/xray/config.json"
META_PATH="/usr/local/etc/xray/meta.json"

usage() {
    cat <<'USAGE'
Usage: sudo vless-verify [--config <path>]

Runs end-to-end kernel, systemd, Xray config, REALITY active-probe camouflage,
live VLESS + REALITY forwarding (IPv4 & IPv6), and ACL checks.
USAGE
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --config) [[ $# -ge 2 ]] || { usage >&2; exit 2; }; CONFIG_PATH=$2; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
    esac
done

[[ -r "$CONFIG_PATH" ]] || { echo "Xray config not found or unreadable: $CONFIG_PATH" >&2; exit 1; }

PASS=0
FAIL=0
check() {
    local label=$1; shift
    if "$@"; then
        echo "[PASS] $label"
        PASS=$((PASS + 1))
    else
        echo "[FAIL] $label" >&2
        FAIL=$((FAIL + 1))
    fi
}

XRAY_VER=$(/usr/local/bin/xray version 2>/dev/null | awk 'NR==1{print $2}' || echo "unknown")
read -r PORT DEST_HOST LISTEN_ADDR <<< "$(python3 - "$CONFIG_PATH" <<'PY'
import json, sys
c = json.load(open(sys.argv[1]))
ib = c["inbounds"][0]
rs = ib["streamSettings"]["realitySettings"]
sni = rs["serverNames"][0]
print(ib["port"], sni, ib.get("listen", "0.0.0.0"))
PY
)"
echo "=== Verifying Xray ${XRAY_VER} VLESS + REALITY (port: ${PORT}, target: ${DEST_HOST}, listen: ${LISTEN_ADDR}) ==="

# 1. Kernel TCP tuning (if applied)
check_vless_buffers() {
    [[ "$(sysctl -n net.core.rmem_max)" == "33554432" ]] &&
    [[ "$(sysctl -n net.core.wmem_max)" == "33554432" ]] &&
    [[ "$(sysctl -n net.ipv4.tcp_slow_start_after_idle)" == "0" ]] &&
    [[ "$(sysctl -n net.ipv4.tcp_mtu_probing)" == "1" ]] &&
    [[ "$(sysctl -n net.ipv4.tcp_fastopen)" == "3" ]]
}
check_tcp_bbr() {
    [[ "$(sysctl -n net.core.default_qdisc)" == "fq" ]] &&
    [[ "$(sysctl -n net.ipv4.tcp_congestion_control)" == "bbr" ]]
}
if [[ -f /etc/sysctl.d/99-vless-performance.conf ]]; then
    check "sysctl 32MB TCP buffers + TFO + MTU probing" check_vless_buffers
    if grep -q 'tcp_congestion_control = bbr' /etc/sysctl.d/99-vless-performance.conf; then
        check "sysctl fq + TCP BBR" check_tcp_bbr
    fi
fi

# 2. Systemd active (+ SCHED_RR/99 if priority drop-in is present)
if [[ -f /etc/systemd/system/xray.service.d/priority.conf ]]; then
    check "xray.service active + SCHED_RR/99" bash -c "
        systemctl is-active --quiet xray.service &&
        pid=\$(systemctl show -p MainPID --value xray.service) &&
        out=\$(chrt -p \"\$pid\") &&
        grep -q 'SCHED_RR' <<< \"\$out\" &&
        grep -q 'priority: 99' <<< \"\$out\"
    "
else
    check "xray.service active" systemctl is-active --quiet xray.service
fi

# 3. Xray config syntax & security baseline
check "Xray config test (xray run -test)" bash -c "/usr/local/bin/xray run -test -config '$CONFIG_PATH' >/dev/null 2>&1"

check "VLESS + REALITY config structure & security baseline" python3 - "$CONFIG_PATH" <<'PY'
import json, sys
c = json.load(open(sys.argv[1]))
ib = c["inbounds"][0]
assert ib["protocol"] == "vless"
assert ib["settings"]["decryption"] == "none"
assert ib["settings"]["clients"][0]["flow"] == "xtls-rprx-vision"
ss = ib["streamSettings"]
assert ss["network"] in ("raw", "tcp")
assert ss["security"] == "reality"
rs = ss["realitySettings"]
assert rs["target"] and rs["serverNames"] and rs["privateKey"] and rs["shortIds"]
assert ss.get("sockopt", {}).get("tcpNoDelay") is True
PY

# 4. REALITY active-probe camouflage check (IPv4 + IPv6 when dual-stack)
check "REALITY active-probe camouflage over IPv4 (${DEST_HOST})" bash -c "
    code=\$(curl -4 --noproxy '*' -sS --max-time 8 --http2 --resolve '${DEST_HOST}:${PORT}:127.0.0.1' -o /dev/null -w '%{http_code}' 'https://${DEST_HOST}:${PORT}/')
    [[ \"\$code\" =~ ^[234][0-9]{2}$ ]]
"

if [[ "$LISTEN_ADDR" == "::" ]] && grep -q 'inet6 ' < <(ip -6 addr show scope global 2>/dev/null || true); then
    check "REALITY active-probe camouflage over IPv6 (${DEST_HOST})" bash -c "
        code=\$(curl -6 --noproxy '*' -sS --max-time 8 --http2 --resolve '${DEST_HOST}:${PORT}:[::1]' -o /dev/null -w '%{http_code}' 'https://${DEST_HOST}:${PORT}/')
        [[ \"\$code\" =~ ^[234][0-9]{2}$ ]]
    "
fi

# 5. Live end-to-end VLESS + REALITY forwarding (+ ACL check)
check "VLESS + REALITY forwarding (204) + ACL check" python3 - "$CONFIG_PATH" "$META_PATH" <<'PY'
import json, re, subprocess, sys, tempfile, time
from pathlib import Path

cfg_path, meta_path = Path(sys.argv[1]), Path(sys.argv[2])
srv = json.loads(cfg_path.read_text())
ib = srv["inbounds"][0]
port = int(ib["port"])
uuid = ib["settings"]["clients"][0]["id"]
rs = ib["streamSettings"]["realitySettings"]
sni = rs["serverNames"][0]
sid = rs["shortIds"][0]
priv = rs["privateKey"]

pbk = ""
if meta_path.is_file():
    pbk = json.loads(meta_path.read_text()).get("public_key", "")
if not pbk:
    out = subprocess.check_output(["/usr/local/bin/xray", "x25519", "-i", priv], text=True)
    m = re.search(r'(?:Password\s*\(PublicKey\)|Public\s*key|Password)\s*:\s*(\S+)', out, re.I)
    if not m:
        raise SystemExit("Could not derive public key")
    pbk = m.group(1)

has_acl = bool(srv.get("routing", {}).get("rules"))
listen_port = 18980

cli = {
    "log": {"loglevel": "error"},
    "inbounds": [{"listen": "127.0.0.1", "port": listen_port, "protocol": "socks"}],
    "outbounds": [
        {
            "protocol": "vless",
            "settings": {
                "vnext": [
                    {
                        "address": "127.0.0.1",
                        "port": port,
                        "users": [{"id": uuid, "encryption": "none", "flow": "xtls-rprx-vision"}],
                    }
                ]
            },
            "streamSettings": {
                "network": "raw",
                "security": "reality",
                "realitySettings": {
                    "fingerprint": "chrome",
                    "serverName": sni,
                    "publicKey": pbk,
                    "shortId": sid,
                },
            },
        }
    ],
}

with tempfile.TemporaryDirectory() as d:
    c = Path(d) / "client.json"
    c.write_text(json.dumps(cli))
    proc = subprocess.Popen(["/usr/local/bin/xray", "run", "-config", str(c)],
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        ok = False
        rtt_ms = None
        for _ in range(15):
            time.sleep(0.35)
            t0 = time.monotonic()
            r = subprocess.run(
                ["curl", "-fsS", "--max-time", "8", "--socks5-hostname", f"127.0.0.1:{listen_port}",
                 "-o", "/dev/null", "-w", "%{http_code}", "https://cp.cloudflare.com/generate_204"],
                capture_output=True, text=True,
            )
            if r.returncode == 0 and r.stdout.strip() == "204":
                rtt_ms = round((time.monotonic() - t0) * 1000)
                ok = True
                break
        if not ok:
            raise SystemExit("VLESS + REALITY 204 probe failed")
        print(f"       -> TCP {port} tunnel HTTP 204 OK ({rtt_ms} ms)")

        if has_acl:
            for blocked in ("http://127.0.0.1/", "http://169.254.169.254/"):
                rb = subprocess.run(
                    ["curl", "-sS", "--max-time", "5", "--socks5-hostname", f"127.0.0.1:{listen_port}",
                     "-o", "/dev/null", "-w", "%{http_code}", blocked],
                    capture_output=True, text=True,
                )
                code = rb.stdout.strip()
                if rb.returncode == 0 and not code.startswith(("4", "5", "000")):
                    raise SystemExit(f"ACL did not block {blocked} (got HTTP {code})")
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=3)
        except Exception:
            proc.kill()
PY

echo ""
echo "=== Summary: ${PASS} passed, ${FAIL} failed ==="
[[ "$FAIL" -eq 0 ]]
