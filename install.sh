#!/bin/bash
set -euo pipefail

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/common.sh
source "$ROOT_DIR/lib/common.sh"

PROTOCOL=""
PASS_ARGS=()

usage() {
    cat <<'USAGE'
Usage: sudo ./install.sh --protocol <hysteria2|vless> [protocol-options]

Protocols:
  hysteria2, hy2          Deploy hardened Hysteria 2 (UDP/QUIC + HTTP/HTTPS/H3 masquerade)
  vless, vless-reality    Deploy hardened VLESS + REALITY (Xray-core + XTLS Vision + dual-end TFO)

Examples:
  sudo ./install.sh --protocol hysteria2 --domain node.example.com --name "US-HY2"
  sudo ./install.sh --protocol vless --server cdn.example.com --dest www.debian.org --name "US-VLESS"

Protocol-specific help:
  ./install.sh --protocol hysteria2 --help
  ./install.sh --protocol vless --help

Backward compatibility:
  Omitting --protocol defaults to hysteria2 when --domain is used, or vless when
  VLESS-specific flags (--dest, --server, --uuid, --private-key, --short-id) are passed.
USAGE
}

if [[ $# -eq 0 ]]; then
    usage
    exit 2
fi

if [[ "$1" == "-h" || "$1" == "--help" ]]; then
    usage
    exit 0
fi

while [[ $# -gt 0 ]]; do
    case "$1" in
        -p|--protocol)
            require_arg "$@"
            PROTOCOL=$2
            shift 2
            ;;
        *)
            PASS_ARGS+=("$1")
            shift
            ;;
    esac
done

if [[ -z "$PROTOCOL" ]]; then
    PROTOCOL="hysteria2"
    for arg in "${PASS_ARGS[@]}"; do
        case "$arg" in
            --dest|--server|--uuid|--private-key|--short-id|--fingerprint|--no-tfo|--no-xudp|--no-pq|--rotate-credentials|--skip-dest-check)
                PROTOCOL="vless"
                break
                ;;
        esac
    done
fi

NORM_PROTO=$(normalize_protocol "$PROTOCOL") || {
    echo "Unsupported --protocol: $PROTOCOL (expected hysteria2 or vless)" >&2
    usage >&2
    exit 2
}

exec "$ROOT_DIR/protocols/${NORM_PROTO}/install.sh" "${PASS_ARGS[@]}"
