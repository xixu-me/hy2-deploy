#!/bin/bash
set -euo pipefail

PROTO_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT_DIR=$(cd "$PROTO_DIR/../.." && pwd)
# shellcheck source=../../lib/common.sh
source "$ROOT_DIR/lib/common.sh"

PURGE=0
usage() {
    cat <<'USAGE'
Usage: sudo ./uninstall.sh --protocol vless [--purge]
   or: sudo ./protocols/vless/uninstall.sh [--purge]

Removes Xray VLESS + REALITY systemd service, binaries, vless-verify,
and sysctl tuning files.

Options:
  --purge    Also delete /usr/local/etc/xray, /usr/local/share/xray,
             /var/log/xray, and the xray system user.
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

echo "Stopping and disabling Xray VLESS + REALITY service..."
systemctl disable --now xray.service >/dev/null 2>&1 || true

rm -rf /etc/systemd/system/xray.service.d
rm -f /etc/systemd/system/xray.service \
      /etc/sysctl.d/99-vless-performance.conf \
      /etc/modules-load.d/vless-bbr.conf \
      /usr/local/bin/xray \
      /usr/local/bin/vless-verify

systemctl daemon-reload
sysctl --system >/dev/null 2>&1 || true

if (( PURGE )); then
    echo "Purging Xray configuration, geoip/geosite assets, logs, and system user..."
    rm -rf /usr/local/etc/xray /usr/local/share/xray /var/log/xray
    if id -u xray >/dev/null 2>&1; then
        userdel xray >/dev/null 2>&1 || true
    fi
fi

echo "VLESS + REALITY uninstall complete."
