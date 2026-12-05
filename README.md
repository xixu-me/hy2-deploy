<div align="center">

# proxy-deploy

*Idempotent, production-hardened Hysteria 2 and VLESS + REALITY deployment and verification kit for Debian and Ubuntu*

[![CI](https://img.shields.io/github/actions/workflow/status/xixu-me/proxy-deploy/ci.yml?branch=main&style=flat-square)](https://github.com/xixu-me/proxy-deploy/actions)
[![Hysteria 2](https://img.shields.io/badge/Hysteria-v2.14.0-2563eb?style=flat-square)](https://v2.hysteria.network/)
[![Xray-core](https://img.shields.io/badge/Xray--core-v26.11.9-7c3aed?style=flat-square)](https://xtls.github.io/)
[![Platform](https://img.shields.io/badge/OS-Debian%20%7C%20Ubuntu-4b5563?style=flat-square)](#prerequisites)
[![Architecture](https://img.shields.io/badge/Arch-amd64%20%7C%20arm64-4b5563?style=flat-square)](#features)
[![License](https://img.shields.io/badge/License-MIT-16a34a?style=flat-square)](LICENSE)

[Features](#features) • [Protocol Defaults](#protocol-defaults) • [Prerequisites](#prerequisites) • [Quick Start](#quick-start) • [Verification](#verification) • [CLI Reference](#cli-reference) • [Uninstall](#uninstall)

</div>

`proxy-deploy` provisions, tunes, and verifies hardened **Hysteria 2** (UDP/QUIC) and **VLESS + REALITY** (Xray-core TCP + XTLS Vision) nodes on Debian and Ubuntu (`amd64` / `arm64`) through a single unified CLI. Every release binary is verified against pinned SHA-256 checksums, configurations are idempotent with automatic rollback on failure, and each protocol installs a persistent end-to-end self-verifier.

## Features

- **Two production protocols, one CLI**: Deploy `--protocol hysteria2` (UDP/QUIC with HTTP/HTTPS/H3 masquerade) or `--protocol vless` (VLESS + REALITY with `xtls-rprx-vision`, dual-stack IPv4/IPv6, and post-quantum `X25519MLKEM768` compatibility).
- **Pinned binary integrity**: Verifies official SHA-256 digests for both `amd64` and `arm64` before installing Hysteria `v2.14.0` or Xray-core `v26.11.9` (and requires `--sha256` whenever overriding `--version`).
- **Empirically tuned kernel and runtime defaults**:
  - **Hysteria 2**: `fq` + `TCP BBR`, 16 MB UDP buffers, `SCHED_RR / 99`, `bbr (standard)`, `8M / 20M` QUIC windows, `disablePathMTUDiscovery: true`.
  - **VLESS + REALITY**: `fq` + `TCP BBR`, 32 MB TCP buffers, `tcp_slow_start_after_idle=0`, `tcp_mtu_probing=1`, dual-end TCP Fast Open (`tcp_fastopen=3` + `tfo: true`), `tcpNoDelay`, `SCHED_RR / 99`, `GOMEMLIMIT=1500MiB`, and `www.debian.org:443` (TLS 1.3 + HTTP/2) as the default REALITY target.
- **Defense in depth**: Dedicated unprivileged users (`hysteria` / `xray`), `ProtectSystem=strict`, `NoNewPrivileges=yes`, strict SNI anti-probing / REALITY camouflage, and outbound ACL / blackhole rules blocking loopback, RFC1918/CGNAT, IPv6 private ranges, and cloud metadata endpoints (`169.254.169.254`, `metadata.google.internal`).
- **Safe re-runs and automatic rollback**: Preserves existing credentials and valid certificates on re-run, supports explicit credential rotation and port pruning, and restores previous server configs with `journalctl` diagnostics if a restart fails.
- **Ready-to-import client output**: Generates `0600` Mihomo / Clash Meta snippets and standard `hysteria2://` or `vless://` share URIs.
- **Built-in self-verification**: Installs `/usr/local/bin/hy2-verify` and `/usr/local/bin/vless-verify`, plus `./verify.sh` auto-detection across both protocols.

## Protocol Defaults

### Hysteria 2 (`--protocol hysteria2`)

| Layer | Default Setting | Persisted Location |
|---|---|---|
| Binary | Hysteria `v2.14.0` (SHA-256 verified) | `/usr/local/bin/hysteria` |
| Kernel | `rmem_max=16777216`, `wmem_max=16777216`, `fq`, `bbr` | `/etc/sysctl.d/99-hysteria-performance.conf` |
| Systemd unit | `hysteria@.service` (`User=hysteria`, `LimitNOFILE=524288`) | `/etc/systemd/system/hysteria@.service` |
| Priority | `CPUSchedulingPolicy=rr`, `CPUSchedulingPriority=99` | `/etc/systemd/system/hysteria@.service.d/priority.conf` |
| Congestion & QUIC | `bbr (standard)`, `8M / 20M` windows, `disablePathMTUDiscovery: true` | `/etc/hysteria/<port>.json` |
| Security | `sniGuard: strict`, 15-rule private-IP & metadata ACL | `/etc/hysteria/<port>.json` |
| Certificates (`file`) | 90-day Let's Encrypt via webroot + atomic symlink hook | `/etc/hysteria/tls-live/current/` |

### VLESS + REALITY (`--protocol vless`)

| Layer | Default Setting | Persisted Location |
|---|---|---|
| Binary | Xray-core `v26.11.9` (SHA-256 verified) + `geoip.dat` / `geosite.dat` | `/usr/local/bin/xray`, `/usr/local/share/xray/` |
| Kernel | `fq`, `bbr`, 32 MB TCP buffers, `slow_start_after_idle=0`, `mtu_probing=1`, `tcp_fastopen=3` | `/etc/sysctl.d/99-vless-performance.conf` |
| Systemd unit | `xray.service` (`User=xray`, `LimitNOFILE=524288`, `ProtectSystem=strict`) | `/etc/systemd/system/xray.service` |
| Priority | `CPUSchedulingPolicy=rr`, `CPUSchedulingPriority=99`, `GOMEMLIMIT=1500MiB` | `/etc/systemd/system/xray.service.d/priority.conf` |
| Transport & Flow | `raw (TCP)` + `xtls-rprx-vision`, dual-stack `::` + `UseIPv4v6` | `/usr/local/etc/xray/config.json` |
| Socket options | `tcpNoDelay`, `tcpFastOpen`, KeepAlive (`300s`/`30s`), `tcpUserTimeout: 10000`, `bbr` | `/usr/local/etc/xray/config.json` |
| REALITY & Security | `www.debian.org:443` (TLS 1.3 + H2), 13-CIDR + metadata + BitTorrent blackhole | `/usr/local/etc/xray/config.json` |
| Mihomo client | `tfo: true`, `packet-encoding: xudp`, `chrome`, `support-x25519mlkem768: true` | `/usr/local/etc/xray/mihomo-proxy.yaml` |

## Prerequisites

- **OS**: Debian 12/13 or Ubuntu 22.04/24.04 (`amd64` or `arm64`) with root or `sudo` access.
- **Firewall**:
  - **Hysteria 2**: Allow inbound `UDP 443` (plus any extra `--ports`), and `TCP 80` + `TCP 443` in `--mode file`.
  - **VLESS + REALITY**: Allow inbound `TCP 443` (or your chosen `--port`) for IPv4 and/or IPv6.
- **DNS**:
  - Required for Hysteria 2 (`A`/`AAAA` record pointing directly to the server IP).
  - Optional for VLESS + REALITY (you may pass a domain via `--server` or omit it to auto-detect the public IP).

> [!IMPORTANT]
> If your DNS is hosted on Cloudflare, set records to **DNS Only** (grey cloud / proxy disabled). Cloudflare's CDN proxy cannot forward Hysteria 2 UDP/QUIC or VLESS + REALITY TLS handshakes.

## Quick Start

Clone the repository onto the target server:

```bash
git clone https://github.com/xixu-me/proxy-deploy.git
cd proxy-deploy
```

### Deploy VLESS + REALITY

Dual-stack IPv4/IPv6 with domain binding and default `www.debian.org:443` REALITY target:

```bash
sudo ./install.sh --protocol vless \
  --server cdn.example.com \
  --name "US-VLESS"
```

Custom REALITY target (must support TLS 1.3 + HTTP/2) and IPv4-only bind:

```bash
sudo ./install.sh --protocol vless \
  --server cdn.example.com \
  --dest www.icloud.com:443 \
  --ipv4-only \
  --name "US-VLESS-v4"
```

> [!NOTE]
> Xray-core `v26.11.9` paired with Mihomo `v1.19+` (`client-fingerprint: chrome`) requires `support-x25519mlkem768: true` under `reality-opts`. `vless-install.sh` enables this by default in the generated Mihomo snippet.

### Deploy Hysteria 2

Standalone static masquerade (`--mode file`) on single port `443`:

```bash
sudo ./install.sh --protocol hysteria2 \
  --domain node.example.com \
  --name "US-HY2-1" \
  --site static
```

Dual ports (`443` and `8443`, preferring `8443` in generated client snippets):

```bash
sudo ./install.sh --protocol hysteria2 \
  --domain docs.example.com \
  --ports 443,8443 \
  --client-port 8443 \
  --name "US-HY2-2" \
  --site docs
```

Reverse-proxy masquerade (`--mode proxy`) behind an existing Nginx/Caddy service:

```bash
sudo ./install.sh --protocol hysteria2 \
  --domain app.example.com \
  --mode proxy \
  --proxy-url http://127.0.0.1:8080 \
  --cert /etc/letsencrypt/live/app.example.com/fullchain.pem \
  --key /etc/letsencrypt/live/app.example.com/privkey.pem \
  --name "App-HY2"
```

> [!TIP]
> In Hysteria 2 `--mode proxy`, ensure the `hysteria` user can read `--cert` and `--key`, and for Nginx on TCP 443 install `protocols/hysteria2/nginx/00-reject-default-ssl.conf` plus `add_header Alt-Svc 'h3=":443"; ma=2592000' always;`.

### Restricted Containers (LXC / OpenVZ)

Both installers degrade gracefully or accept explicit opt-outs when kernel tuning or real-time scheduling is restricted:

```bash
sudo ./install.sh --protocol vless --server cdn.example.com --no-sysctl --no-priority
sudo ./install.sh --protocol hysteria2 --domain node.example.com --no-sysctl --no-priority
```

## Verification

Auto-detect and verify all installed protocols on the host:

```bash
sudo ./verify.sh
```

Or run the installed persistent verifiers directly from anywhere:

```bash
sudo vless-verify
sudo hy2-verify
```

- **`vless-verify`** checks kernel 32 MB TCP buffers / BBR / TFO / MTU probing, `xray.service` + `SCHED_RR / 99`, `xray run -test`, REALITY active-probe camouflage over IPv4 and IPv6, live VLESS + REALITY tunnel `HTTP 204` forwarding, and ACL blocking of `127.0.0.1` and `169.254.169.254`.
- **`hy2-verify`** checks kernel 16 MB UDP buffers / BBR, `hysteria@<port>.service` + `SCHED_RR / 99`, config baseline, TLS expiry + Certbot `--dry-run`, HTTP/H2/H3 masquerade, bare-IP TLS rejection, live HY2 `HTTP 204` forwarding, and ACL blocking.

## Client Configuration

All client artifacts are written with `0600` permissions:

| Protocol | Mihomo / Clash Meta Snippet | Standard Share URI |
|---|---|---|
| **VLESS + REALITY** | `/usr/local/etc/xray/mihomo-proxy.yaml` | `/usr/local/etc/xray/client-uri.txt` (`vless://`) |
| **Hysteria 2** | `/etc/hysteria/mihomo-proxy.yaml` | `/etc/hysteria/client-uri.txt` (`hysteria2://`) |

## CLI Reference

### Unified Entrypoints

```text
sudo ./install.sh   --protocol <hysteria2|vless> [protocol-options]
sudo ./verify.sh    [--protocol <auto|all|hysteria2|vless>] [protocol-options]
sudo ./uninstall.sh [--protocol <all|hysteria2|vless>] [--purge]
```

### VLESS + REALITY Options (`--protocol vless`)

| Flag | Default | Description |
|---|---|---|
| `--server <fqdn\|ip>` | auto-detected IPv4 | Server host written to generated client snippets |
| `--port <port>` | `443` | TCP listen port |
| `--dest <fqdn[:port]>` | `www.debian.org:443` | REALITY camouflage target (TLS 1.3 + HTTP/2) |
| `--sni <csv>` | host of `--dest` | Comma-separated REALITY `serverNames` |
| `--name <label>` | `--server` value | Display name in generated client snippets |
| `--fingerprint <fp>` | `chrome` | Client uTLS fingerprint in generated snippets |
| `--uuid` / `--private-key` / `--short-id` | preserved / random | Explicit credentials (preserved across re-runs) |
| `--rotate-credentials` | off | Force generating fresh UUID, X25519 keypair, and shortId |
| `--version <ver>` / `--sha256 <hex>` | `26.11.9` (pinned) | Xray-core version (`--sha256` required when overriding) |
| `--ipv4-only` | off | Bind `0.0.0.0` + `UseIPv4` instead of dual-stack `::` + `UseIPv4v6` |
| `--no-tfo` / `--no-xudp` / `--no-pq` | enabled | Opt out of TFO, `xudp`, or `support-x25519mlkem768` |
| `--skip-dest-check` | off | Skip pre-flight TLS 1.3 + HTTP/2 probe against `--dest` |
| `--no-priority` / `--no-sysctl` / `--no-acl` | enabled | Skip `SCHED_RR / 99`, kernel sysctl, or outbound ACL |

### Hysteria 2 Options (`--protocol hysteria2`)

| Flag | Default | Description |
|---|---|---|
| `--domain <fqdn>` | *(required)* | Domain name for TLS certificate and SNI |
| `--mode <file\|proxy>` | `file` | Standalone static web server or local reverse proxy |
| `--ports <csv>` / `--client-port <port>` | `443` / first port | UDP listen ports and preferred client snippet port |
| `--prune-ports` | off | Stop, disable, and remove stale port configs not in `--ports` |
| `--name <label>` | domain | Display name in generated client snippets |
| `--password <secret>` / `--rotate-password` | preserved / random | Explicit password or forced rotation |
| `--version <ver>` / `--sha256 <hex>` | `2.14.0` (pinned) | Hysteria 2 version (`--sha256` required when overriding) |
| `--site <static\|docs\|status>` / `--web-dir <path>` | `static` | Built-in static page template or custom web root (`--mode file`) |
| `--email <email>` / `--staging` | none / off | Let's Encrypt contact email and staging CA flag |
| `--proxy-url` / `--rewrite-host` / `--cert` / `--key` | none | Upstream URL and TLS cert/key paths (`--mode proxy`) |
| `--bbr-profile` / `--stream-window` / `--conn-window` | `standard` / `8M` / `20M` | Congestion profile and QUIC receive windows |
| `--enable-pmtud` / `--ipv4-only` / `--skip-dns-check` | off | Optional QUIC PMTUD, IPv4-only bind, and DNS wait bypass |
| `--no-priority` / `--no-sysctl` / `--no-acl` | enabled | Skip `SCHED_RR / 99`, kernel sysctl, or outbound ACL |

## Repository Layout

```text
.
├── install.sh                                  # Unified protocol installer entrypoint
├── verify.sh                                   # Unified protocol verifier (auto-detects installed protocols)
├── uninstall.sh                                # Unified protocol uninstaller
├── lib/
│   ├── common.sh                               # Shared root/arg/arch/apt/sysctl/priority helpers
│   └── sysctl/bbr.conf                         # Shared kernel modules (tcp_bbr, sch_fq)
├── protocols/
│   ├── hysteria2/
│   │   ├── {install,verify,uninstall}.sh       # Hysteria 2 lifecycle scripts
│   │   ├── hooks/50-hy2-copy-domain-cert       # Atomic Certbot deploy hook
│   │   ├── nginx/00-reject-default-ssl.conf    # Optional Nginx bare-IP TLS rejection snippet
│   │   ├── sysctl/99-hysteria-performance.conf # 16 MB UDP buffers + fq + TCP BBR
│   │   ├── systemd/{hysteria@.service,priority.conf,hy2-cert-renew.{service,timer}}
│   │   └── web/{static,docs,status}.html       # Neutral static masquerade pages
│   └── vless/
│       ├── {install,verify,uninstall}.sh       # VLESS + REALITY lifecycle scripts
│       ├── sysctl/99-vless-performance.conf    # 32 MB TCP buffers + fq + BBR + TFO + MTU probing
│       └── systemd/{xray.service,priority.conf}
└── .github/workflows/ci.yml                    # ShellCheck (-S info -x), syntax, and CLI validation CI
```

## Uninstall

Remove one protocol or both while keeping configs and certificates:

```bash
sudo ./uninstall.sh --protocol vless
sudo ./uninstall.sh --protocol hysteria2
sudo ./uninstall.sh                  # removes both
```

> [!WARNING]
> Adding `--purge` permanently deletes protocol configs, certificates/assets, web roots, and system users (`hysteria` and/or `xray`):
> ```bash
> sudo ./uninstall.sh --protocol vless --purge
> sudo ./uninstall.sh --protocol hysteria2 --purge
> ```
