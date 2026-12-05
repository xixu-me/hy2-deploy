#!/bin/bash
set -euo pipefail

PROTO_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT_DIR=$(cd "$PROTO_DIR/../.." && pwd)
# shellcheck source=../../lib/common.sh
source "$ROOT_DIR/lib/common.sh"

PURGE=0
usage() {
    cat <<'USAGE'
Usage: sudo ./uninstall.sh --protocol hysteria2 [--purge]
   or: sudo ./protocols/hysteria2/uninstall.sh [--purge]

Removes Hysteria 2 systemd services, renewal timers, binary, hy2-verify,
and sysctl tuning files.

Options:
  --purge    Also delete /etc/hysteria, /srv/hysteria, /opt/hy2-certbot,
             Certbot lineage hy2-domain, and the hysteria system user.
  -h, --help Show this help
USAGE
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --purge) PURGE=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
    esac
done

require_root

echo "Stopping and disabling Hysteria 2 units..."
while IFS= read -r unit; do
    [[ -n "$unit" ]] || continue
    systemctl disable --now "$unit" >/dev/null 2>&1 || true
done < <(systemctl list-unit-files --no-legend 'hysteria@*.service' 2>/dev/null | awk '{print $1}')

for f in /etc/hysteria/[0-9]*.json; do
    [[ -f "$f" ]] || continue
    port=$(basename "$f" .json)
    systemctl disable --now "hysteria@${port}.service" >/dev/null 2>&1 || true
done
systemctl disable --now hy2-cert-renew.timer >/dev/null 2>&1 || true
systemctl stop hy2-acme-bootstrap >/dev/null 2>&1 || true
systemctl reset-failed hy2-acme-bootstrap >/dev/null 2>&1 || true

rm -rf /etc/systemd/system/hysteria@.service.d
rm -f /etc/systemd/system/hysteria@.service \
      /etc/systemd/system/hy2-cert-renew.service \
      /etc/systemd/system/hy2-cert-renew.timer \
      /etc/sysctl.d/99-hysteria-performance.conf \
      /etc/modules-load.d/hysteria-bbr.conf \
      /etc/letsencrypt/renewal-hooks/deploy/50-hy2-copy-domain-cert \
      /usr/local/bin/hysteria \
      /usr/local/bin/hy2-verify

systemctl daemon-reload
sysctl --system >/dev/null 2>&1 || true

if (( PURGE )); then
    echo "Purging certificates, configuration, web root, and system user..."
    if [[ -x /opt/hy2-certbot/bin/certbot && -f /etc/letsencrypt/renewal/hy2-domain.conf ]]; then
        /opt/hy2-certbot/bin/certbot delete --cert-name hy2-domain --non-interactive || true
    fi
    rm -rf /etc/hysteria /srv/hysteria /opt/hy2-certbot
    if id -u hysteria >/dev/null 2>&1; then
        userdel hysteria >/dev/null 2>&1 || true
    fi
fi

echo "Uninstall complete."
