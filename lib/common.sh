#!/bin/bash
# Shared helpers for proxy-deploy entrypoints and protocol installers/uninstallers.

require_root() {
    if [[ $EUID -ne 0 ]]; then
        echo "Run as root (use sudo)." >&2
        exit 1
    fi
}

require_arg() {
    if [[ $# -lt 2 || -z "${2:-}" ]]; then
        echo "Option $1 requires a value." >&2
        usage >&2
        exit 2
    fi
}

validate_port() {
    local port=$1
    local flag=${2:---port}
    if ! [[ "$port" =~ ^[0-9]+$ ]] || (( port < 1 || port > 65535 )); then
        echo "Invalid ${flag}: ${port}" >&2
        exit 2
    fi
}

normalize_protocol() {
    case "$1" in
        hysteria2|hy2) echo "hysteria2" ;;
        vless|vless-reality|reality) echo "vless" ;;
        *) return 1 ;;
    esac
}

detect_arch() {
    local arch
    arch=$(dpkg --print-architecture 2>/dev/null || uname -m)
    case "$arch" in
        amd64|x86_64) echo "amd64" ;;
        arm64|aarch64) echo "arm64" ;;
        *)
            echo "Unsupported architecture: ${arch}" >&2
            exit 1
            ;;
    esac
}

apt_install() {
    command -v apt-get >/dev/null 2>&1 || {
        echo "This installer supports Debian/Ubuntu (apt-get required)." >&2
        exit 1
    }
    export DEBIAN_FRONTEND=noninteractive
    apt-get -o Acquire::Retries=3 update -qq
    apt-get -o Acquire::Retries=3 install -y -qq "$@" >/dev/null
}

kernel_has_bbr() {
    modprobe tcp_bbr >/dev/null 2>&1 || true
    modprobe sch_fq >/dev/null 2>&1 || true
    local avail_cc
    avail_cc=$(sysctl -n net.ipv4.tcp_available_congestion_control 2>/dev/null || true)
    grep -qw bbr <<< "$avail_cc"
}

apply_sysctl_profile() {
    local root_dir=$1
    local modules_dest=$2
    local sysctl_src=$3
    local sysctl_dest=$4
    local fallback_file=$5

    if kernel_has_bbr; then
        install -m 0644 "$root_dir/lib/sysctl/bbr.conf" "$modules_dest"
        install -m 0644 "$sysctl_src" "$sysctl_dest"
    else
        echo "  [WARN] Kernel does not expose tcp_bbr; applying buffer tuning without BBR." >&2
        install -m 0644 "$fallback_file" "$sysctl_dest"
    fi
    if ! sysctl -p "$sysctl_dest" >/dev/null 2>&1; then
        echo "  [WARN] sysctl apply partially failed (restricted container?); continuing." >&2
    fi
}

ensure_system_user() {
    local user=$1
    if ! id -u "$user" >/dev/null 2>&1; then
        useradd --system --no-create-home --shell /usr/sbin/nologin "$user"
    fi
}

install_priority_dropin() {
    local enable=$1
    local src=$2
    local dropin_dir=$3
    install -d -m 0755 "$dropin_dir"
    if (( enable )); then
        install -m 0644 "$src" "$dropin_dir/priority.conf"
    else
        rm -f "$dropin_dir/priority.conf"
    fi
}

restart_with_priority_fallback() {
    local unit=$1
    local enable_priority=$2
    local dropin_file=$3
    if ! systemctl restart "$unit" 2>/dev/null && (( enable_priority )); then
        echo "  [WARN] Real-time SCHED_RR priority rejected by host kernel; retrying without priority.conf." >&2
        rm -f "$dropin_file"
        systemctl daemon-reload
        systemctl restart "$unit"
    fi
}
