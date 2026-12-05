#!/bin/bash
set -euo pipefail

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/common.sh
source "$ROOT_DIR/lib/common.sh"

PROTOCOL="all"
PASS_ARGS=()

usage() {
    cat <<'USAGE'
Usage: sudo ./uninstall.sh [--protocol <all|hysteria2|vless>] [--purge]

Options:
  -p, --protocol <mode>   Protocol to remove: all (default), hysteria2 (hy2), or vless
  --purge                 Also remove configs, certificates, web roots, assets, and system users
  -h, --help              Show this help
USAGE
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -p|--protocol)
            require_arg "$@"
            PROTOCOL=$2
            shift 2
            ;;
        --purge)
            PASS_ARGS+=(--purge)
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown argument: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

if [[ "$PROTOCOL" == "all" ]]; then
    require_root
    "$ROOT_DIR/protocols/hysteria2/uninstall.sh" "${PASS_ARGS[@]}"
    "$ROOT_DIR/protocols/vless/uninstall.sh" "${PASS_ARGS[@]}"
    exit 0
fi

NORM_PROTO=$(normalize_protocol "$PROTOCOL") || {
    echo "Unsupported --protocol: $PROTOCOL (expected all, hysteria2, or vless)" >&2
    usage >&2
    exit 2
}

exec "$ROOT_DIR/protocols/${NORM_PROTO}/uninstall.sh" "${PASS_ARGS[@]}"
