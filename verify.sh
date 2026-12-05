#!/bin/bash
set -euo pipefail

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/common.sh
source "$ROOT_DIR/lib/common.sh"

PROTOCOL="auto"
PASS_ARGS=()

usage() {
    cat <<'USAGE'
Usage: sudo ./verify.sh [--protocol <auto|all|hysteria2|vless>] [protocol-options]

Options:
  -p, --protocol <mode>   Protocol to verify: auto (default), all, hysteria2 (hy2), or vless
  -h, --help              Show this help (use --protocol <name> --help for protocol flags)

When --protocol auto is used, verifies whichever protocol(s) are installed on this host.
USAGE
}

if [[ $# -eq 1 && ( "$1" == "-h" || "$1" == "--help" ) ]]; then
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

if [[ "$PROTOCOL" == "auto" || "$PROTOCOL" == "all" ]]; then
    for arg in "${PASS_ARGS[@]:-}"; do
        case "$arg" in
            -h|--help)
                usage
                exit 0
                ;;
            -*)
                echo "Unknown option: $arg (pass --protocol <hysteria2|vless> for protocol-specific flags)" >&2
                usage >&2
                exit 2
                ;;
        esac
    done

    RAN=0
    RC=0
    if [[ -d /etc/hysteria ]] && compgen -G '/etc/hysteria/[0-9]*.json' >/dev/null 2>&1; then
        RAN=1
        "$ROOT_DIR/protocols/hysteria2/verify.sh" "${PASS_ARGS[@]}" || RC=1
    elif [[ "$PROTOCOL" == "all" ]]; then
        echo "[INFO] Hysteria 2 not installed; skipping."
    fi

    if [[ -f /usr/local/etc/xray/config.json ]]; then
        RAN=1
        "$ROOT_DIR/protocols/vless/verify.sh" "${PASS_ARGS[@]}" || RC=1
    elif [[ "$PROTOCOL" == "all" ]]; then
        echo "[INFO] VLESS + REALITY not installed; skipping."
    fi

    if (( ! RAN )); then
        echo "Neither Hysteria 2 (/etc/hysteria/*.json) nor VLESS + REALITY (/usr/local/etc/xray/config.json) is installed." >&2
        exit 1
    fi
    exit "$RC"
fi

NORM_PROTO=$(normalize_protocol "$PROTOCOL") || {
    echo "Unsupported --protocol: $PROTOCOL (expected auto, all, hysteria2, or vless)" >&2
    usage >&2
    exit 2
}

exec "$ROOT_DIR/protocols/${NORM_PROTO}/verify.sh" "${PASS_ARGS[@]}"
