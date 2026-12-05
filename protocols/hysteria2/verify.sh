#!/bin/bash
set -euo pipefail

DOMAIN=""
PORTS_CSV=""
STAGING="${VERIFY_STAGING:-0}"

usage() {
    cat <<'USAGE'
Usage: sudo hy2-verify [domain] [ports_csv]
   or: sudo hy2-verify [--domain <fqdn>] [--ports <csv>] [--staging]

Runs end-to-end health, TLS, masquerade, anti-probing, forwarding, and ACL checks.
When omitted, domain and ports are auto-detected from /etc/hysteria/.
USAGE
}

POSITIONAL=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --domain) [[ $# -ge 2 ]] || { usage >&2; exit 2; }; DOMAIN=$2; shift 2 ;;
        --ports) [[ $# -ge 2 ]] || { usage >&2; exit 2; }; PORTS_CSV=$2; shift 2 ;;
        --staging) STAGING=1; shift ;;
        -h|--help) usage; exit 0 ;;
        -*) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
        *) POSITIONAL+=("$1"); shift ;;
    esac
done

if [[ -z "$DOMAIN" && ${#POSITIONAL[@]} -ge 1 ]]; then
    DOMAIN="${POSITIONAL[0]}"
fi
if [[ -z "$PORTS_CSV" && ${#POSITIONAL[@]} -ge 2 ]]; then
    PORTS_CSV="${POSITIONAL[1]}"
fi
if [[ -z "$DOMAIN" ]]; then
    DOMAIN=$(cat /etc/hysteria/domain 2>/dev/null || true)
fi
if [[ -z "$PORTS_CSV" ]]; then
    PORTS_CSV=$(find /etc/hysteria -maxdepth 1 -type f -name '[0-9]*.json' -printf '%f\n' 2>/dev/null \
        | sed 's/\.json$//' | sort -n | paste -sd, - || true)
    PORTS_CSV="${PORTS_CSV:-443}"
fi

[[ -n "$DOMAIN" ]] || { echo "Domain not specified and /etc/hysteria/domain not found." >&2; usage >&2; exit 2; }
IFS=',' read -r -a PORTS <<< "$PORTS_CSV"
PRIMARY_PORT="${PORTS[0]}"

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

HY2_VER=$(/usr/local/bin/hysteria version 2>/dev/null | awk '/^Version:/{print $2; exit}' || echo "unknown")
echo "=== Verifying Hysteria ${HY2_VER} for ${DOMAIN} (ports: ${PORTS_CSV}) ==="

# 1. Kernel tuning (if applied)
check_udp_buffers() {
    [[ "$(sysctl -n net.core.rmem_max)" == "16777216" ]] &&
    [[ "$(sysctl -n net.core.wmem_max)" == "16777216" ]]
}
check_tcp_bbr() {
    [[ "$(sysctl -n net.core.default_qdisc)" == "fq" ]] &&
    [[ "$(sysctl -n net.ipv4.tcp_congestion_control)" == "bbr" ]]
}
if [[ -f /etc/sysctl.d/99-hysteria-performance.conf ]]; then
    check "sysctl UDP 16MB buffers" check_udp_buffers
    if grep -q 'tcp_congestion_control = bbr' /etc/sysctl.d/99-hysteria-performance.conf; then
        check "sysctl fq + TCP BBR" check_tcp_bbr
    fi
fi

# 2. Systemd active (+ SCHED_RR 99 if priority drop-in is present)
for p in "${PORTS[@]}"; do
    if [[ -f /etc/systemd/system/hysteria@.service.d/priority.conf ]]; then
        check "hysteria@${p}.service active + SCHED_RR/99" bash -c "
            systemctl is-active --quiet hysteria@${p}.service &&
            pid=\$(systemctl show -p MainPID --value hysteria@${p}.service) &&
            out=\$(chrt -p \"\$pid\") &&
            grep -q 'SCHED_RR' <<< \"\$out\" &&
            grep -q 'priority: 99' <<< \"\$out\"
        "
    else
        check "hysteria@${p}.service active" systemctl is-active --quiet "hysteria@${p}.service"
    fi
done

# 3. Config parameters audit
check "HY2 config structure & security baseline" python3 - "$PORTS_CSV" <<'PY'
import json, sys
from pathlib import Path
for p in sys.argv[1].split(","):
    d = json.loads(Path(f"/etc/hysteria/{p}.json").read_text())
    assert "obfs" not in d
    assert d["tls"]["sniGuard"] == "strict"
    assert d["congestion"]["type"] == "bbr"
    assert d["congestion"]["bbrProfile"] in ("standard", "conservative", "aggressive")
    assert d["ignoreClientBandwidth"] is True
    q = d["quic"]
    assert q["initStreamReceiveWindow"] == q["maxStreamReceiveWindow"] > 0
    assert q["initConnReceiveWindow"] == q["maxConnReceiveWindow"] >= q["initStreamReceiveWindow"]
    assert isinstance(q["disablePathMTUDiscovery"], bool)
PY

# 4. TLS certificate validity & renewal timer
CERT_FILE=$(python3 -c "import json; print(json.load(open('/etc/hysteria/${PRIMARY_PORT}.json'))['tls']['cert'])")
CERT_EXPIRY=$(openssl x509 -in "$CERT_FILE" -noout -enddate 2>/dev/null | cut -d= -f2 || echo "unknown")
check "TLS certificate matches ${DOMAIN} (expires ${CERT_EXPIRY})" bash -c "
    openssl x509 -in '$CERT_FILE' -checkhost '$DOMAIN' -noout >/dev/null &&
    openssl x509 -in '$CERT_FILE' -checkend 86400 -noout >/dev/null
"

if systemctl list-unit-files hy2-cert-renew.timer >/dev/null 2>&1 && systemctl is-enabled --quiet hy2-cert-renew.timer 2>/dev/null; then
    check "hy2-cert-renew.timer active" systemctl is-active --quiet hy2-cert-renew.timer
    check "certbot renew --dry-run" bash -c '/opt/hy2-certbot/bin/certbot renew --cert-name hy2-domain --dry-run --non-interactive --no-random-sleep-on-renew >/dev/null 2>&1'
fi

# 5. Masquerade HTTP / HTTPS / HTTP3 & bare-IP TLS rejection
CURL_VER=$(curl -V 2>/dev/null || true)
HAS_HTTP3=0
if grep -q 'HTTP3' <<< "$CURL_VER"; then
    HAS_HTTP3=1
fi

read -r IP_FLAG PUB_IP <<< "$(python3 - "$DOMAIN" <<'PY'
import socket, sys
domain = sys.argv[1]
for fam, flag in ((socket.AF_INET, "--ipv4"), (socket.AF_INET6, "--ipv6")):
    try:
        infos = socket.getaddrinfo(domain, 443, fam, socket.SOCK_STREAM)
        if infos:
            print(flag, infos[0][4][0])
            sys.exit(0)
    except OSError:
        pass
raise SystemExit(f"Could not resolve {domain}")
PY
)"
if [[ "$IP_FLAG" == "--ipv6" ]]; then
    BARE_URL="https://[${PUB_IP}]/"
else
    BARE_URL="https://${PUB_IP}/"
fi

CURL_TLS_FLAGS=()
if [[ "$STAGING" == "1" ]]; then
    CURL_TLS_FLAGS=(-k)
fi
MASQ_TYPE=$(python3 -c "import json; print(json.load(open('/etc/hysteria/${PRIMARY_PORT}.json'))['masquerade']['type'])")

check "HTTP(80) & HTTPS/2(443) masquerade reachable" bash -c "
    set -euo pipefail
    tmp=\$(mktemp -d); trap 'rm -rf \"\$tmp\"' EXIT
    curl ${IP_FLAG} --noproxy '*' --max-time 10 -L ${CURL_TLS_FLAGS[*]:-} -fsS -o \"\$tmp/h1\" 'http://${DOMAIN}/'
    curl ${IP_FLAG} --noproxy '*' --max-time 10 ${CURL_TLS_FLAGS[*]:-} --http2 -fsS -D \"\$tmp/hdr\" -o \"\$tmp/h2\" 'https://${DOMAIN}/'
    test -s \"\$tmp/h2\"
    if [[ '${MASQ_TYPE}' == 'file' ]]; then
        grep -qi '^alt-svc:.*h3=\":443\"' \"\$tmp/hdr\"
        cmp -s \"\$tmp/h1\" \"\$tmp/h2\"
    fi
"

if (( HAS_HTTP3 )); then
    for p in "${PORTS[@]}"; do
        URL="https://${DOMAIN}/"
        [[ "$p" != "443" ]] && URL="https://${DOMAIN}:${p}/"
        check "HTTP/3 masquerade on UDP ${p}" bash -c "
            set -euo pipefail
            tmp=\$(mktemp -d); trap 'rm -rf \"\$tmp\"' EXIT
            curl ${IP_FLAG} --noproxy '*' --max-time 10 ${CURL_TLS_FLAGS[*]:-} --http2 -fsS -o \"\$tmp/h2\" 'https://${DOMAIN}/'
            curl ${IP_FLAG} --noproxy '*' --max-time 10 ${CURL_TLS_FLAGS[*]:-} --http3-only -fsS -o \"\$tmp/h3\" '${URL}'
            test -s \"\$tmp/h3\"
            if [[ '${MASQ_TYPE}' == 'file' ]]; then
                cmp -s \"\$tmp/h2\" \"\$tmp/h3\"
            fi
        "
    done
fi

if [[ "$MASQ_TYPE" == "file" ]]; then
    check "Bare-IP TCP 443 TLS rejected (sniGuard=strict)" bash -c "
        ! curl ${IP_FLAG} --noproxy '*' --max-time 6 -skI '${BARE_URL}' >/dev/null 2>&1
    "
fi
if (( HAS_HTTP3 )); then
    check "Bare-IP UDP/HTTP3 443 rejected (sniGuard=strict)" bash -c "
        ! curl ${IP_FLAG} --noproxy '*' --max-time 6 -sk --http3-only -I '${BARE_URL}' >/dev/null 2>&1
    "
fi

# 6. End-to-end HY2 client forwarding (+ ACL blocking if configured) on every port
for idx in "${!PORTS[@]}"; do
    p="${PORTS[$idx]}"
    check "HY2 forwarding (204) + ACL check on UDP ${p}" python3 - "$DOMAIN" "$p" "$idx" "$STAGING" <<'PY'
import json, subprocess, sys, tempfile, time
from pathlib import Path

domain, port, idx, staging = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4] == "1"
srv = json.loads(Path(f"/etc/hysteria/{port}.json").read_text())
pw = srv["auth"]["password"]
q = srv["quic"]
has_acl = bool(srv.get("acl", {}).get("inline"))
listen = 18950 + idx

cfg = {
    "server": f"{domain}:{port}",
    "auth": pw,
    "tls": {"sni": domain, "insecure": staging},
    "quic": {
        "initStreamReceiveWindow": q["initStreamReceiveWindow"],
        "maxStreamReceiveWindow": q["maxStreamReceiveWindow"],
        "initConnReceiveWindow": q["initConnReceiveWindow"],
        "maxConnReceiveWindow": q["maxConnReceiveWindow"],
        "disablePathMTUDiscovery": q["disablePathMTUDiscovery"],
    },
    "http": {"listen": f"127.0.0.1:{listen}"},
}
with tempfile.TemporaryDirectory() as d:
    c = Path(d) / "client.json"
    c.write_text(json.dumps(cfg))
    proc = subprocess.Popen(["/usr/local/bin/hysteria", "client", "-c", str(c)],
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        ok = False
        rtt_ms = None
        for _ in range(15):
            time.sleep(0.4)
            t0 = time.monotonic()
            r = subprocess.run(["curl", "-fsS", "--max-time", "6", "-x", f"http://127.0.0.1:{listen}",
                                "-o", "/dev/null", "-w", "%{http_code}", "https://cp.cloudflare.com/generate_204"],
                               capture_output=True, text=True)
            if r.returncode == 0 and r.stdout.strip() == "204":
                rtt_ms = round((time.monotonic() - t0) * 1000)
                ok = True
                break
        if not ok:
            raise SystemExit("HY2 204 probe failed")
        print(f"       -> UDP {port} tunnel HTTP 204 OK ({rtt_ms} ms)")

        if has_acl:
            for blocked in ("http://127.0.0.1/", "http://169.254.169.254/"):
                rb = subprocess.run(["curl", "-sS", "--max-time", "5", "-x", f"http://127.0.0.1:{listen}",
                                     "-o", "/dev/null", "-w", "%{http_code}", blocked],
                                    capture_output=True, text=True)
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
done

echo ""
echo "=== Summary: ${PASS} passed, ${FAIL} failed ==="
[[ "$FAIL" -eq 0 ]]
