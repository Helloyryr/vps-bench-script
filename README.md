# VPS Bench Script Suite

**English** | [简体中文](README_zh.md)

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Platform: Linux](https://img.shields.io/badge/Platform-Linux-lightgrey.svg)](#platform-support)
[![Shell: Bash](https://img.shields.io/badge/Shell-Bash-green.svg)](#quick-start)

A modernized, zero-bloat Linux server benchmarking and storage auditing suite designed for **KVM, LXC, OpenVZ, Docker, ARM64, and bare-metal servers**.

Both scripts eliminate outdated Python 2 and `jq` dependencies, enforce strict HTTPS verification, bypass `noexec` / `tmpfs` traps, and leave zero leftover files behind.

---

## Script Overview

| Script | Purpose | Best For | Highlights |
| :--- | :--- | :--- | :--- |
| **`superbench.sh`** | General VPS Benchmark | Cloud VMs & All-round VPS | Hardware specs, `noexec`/`tmpfs`-safe `dd` I/O, dynamic Ookla Speedtest CLI 1.2.0 + Cloudflare fallback, dual-stack IP/ASN, cloud paste sharing |
| **`storage-audit.sh`** | Deep Storage VPS Audit | Storage VPS / HDD / RAID / Cache-Cliff Testing | Memory/cgroup overselling hints, stepped 1 GiB sustained write (`O_DIRECT`), live IOwait & CPU Steal %, 4K metadata test, FIO matrix, adaptive dual-stack CF throughput |

---

## Quick Start

### 1. General Benchmark (`superbench.sh`)

```bash
# Standard full benchmark (curl)
curl -fsSL https://raw.githubusercontent.com/Helloyryr/vps-bench-script/main/superbench.sh | bash

# Standard full benchmark (wget)
wget -qO- https://raw.githubusercontent.com/Helloyryr/vps-bench-script/main/superbench.sh | bash

# Fast mode (128MB I/O + streamlined nodes)
curl -fsSL https://raw.githubusercontent.com/Helloyryr/vps-bench-script/main/superbench.sh | bash -s -- fast

# System info only / Disk I/O only / Speedtest only / IP check only
curl -fsSL https://raw.githubusercontent.com/Helloyryr/vps-bench-script/main/superbench.sh | bash -s -- info
curl -fsSL https://raw.githubusercontent.com/Helloyryr/vps-bench-script/main/superbench.sh | bash -s -- io
curl -fsSL https://raw.githubusercontent.com/Helloyryr/vps-bench-script/main/superbench.sh | bash -s -- speed
curl -fsSL https://raw.githubusercontent.com/Helloyryr/vps-bench-script/main/superbench.sh | bash -s -- ip
```

### 2. Deep Storage Audit (`storage-audit.sh`)

```bash
# Standard storage audit (10 GiB sustained write, English output)
curl -fsSL https://raw.githubusercontent.com/Helloyryr/vps-bench-script/main/storage-audit.sh | bash

# Using wget
wget -qO- https://raw.githubusercontent.com/Helloyryr/vps-bench-script/main/storage-audit.sh | bash

# Fast mode (4 GiB) + upload clean report share link
curl -fsSL https://raw.githubusercontent.com/Helloyryr/vps-bench-script/main/storage-audit.sh | bash -s -- -f -s

# Audit a specific data disk / mount point (e.g. /mnt/data)
curl -fsSL https://raw.githubusercontent.com/Helloyryr/vps-bench-script/main/storage-audit.sh | bash -s -- -d /mnt/data

# Deep mode (20 GiB for large host caches) or Simplified Chinese output (--zh)
curl -fsSL https://raw.githubusercontent.com/Helloyryr/vps-bench-script/main/storage-audit.sh | bash -s -- --deep
curl -fsSL https://raw.githubusercontent.com/Helloyryr/vps-bench-script/main/storage-audit.sh | bash -s -- --zh -f -s
```

### 3. Run Locally

```bash
curl -fsSLO https://raw.githubusercontent.com/Helloyryr/vps-bench-script/main/superbench.sh
curl -fsSLO https://raw.githubusercontent.com/Helloyryr/vps-bench-script/main/storage-audit.sh
chmod +x superbench.sh storage-audit.sh

./superbench.sh
./storage-audit.sh -f
```

---

## Key Features

### `superbench.sh` (Modernized Edition v2.0)
- **Adaptive Directory & Permission Safety**:
  - **Bypass `noexec`**: Probes `/tmp`, `/var/tmp`, `~/.cache`, and `$PWD` with a micro executable test to pick a truly executable working directory.
  - **Anti-`tmpfs` Interference**: Verifies mount filesystem types before `dd` tests, excluding `tmpfs`, `ramfs`, `devtmpfs`, `overlay`, `squashfs`, and read-only directories.
  - **Non-Root Friendly**: Works gracefully as a standard user without forcing `root`.
- **Dynamic Speedtest & Full Fallback**:
  - Integrates official Ookla Speedtest CLI (1.2.0) with dynamic nearby node selection and 45s timeout guard.
  - Automatically falls back to pure-`curl` Cloudflare CDN latency/download/upload tests when Ookla binaries or nodes are unavailable.
- **Pure Bash & Zero Residue**: Native Bash + POSIX `awk`/`sed` JSON/hardware parsing; isolated `mktemp -d` workspace cleaned on exit or `Ctrl+C` (`pkill -P $$`).

### `storage-audit.sh` (Deep Storage Audit v2.1)
- **Host Overselling & Resource Cap Inspection**: Checks `virtio_balloon`, Kernel Samepage Merging (`KSM`), Cgroup v2 `io.max` / `memory.max`, inode availability, and block device queue scheduler (`rotational` + active scheduler on the target mount's actual block device).
- **Anti-Cache-Cliff Sustained Test**: Writes 1 GiB chunks sequentially (`O_DIRECT`, falling back to `fdatasync` / `fsync`) while sampling per-chunk **IOwait %** and **CPU Steal %** to expose writeback cache exhaustion (`[Cache Cliff]` vs `[Steady]`), followed by uncached reads.
- **4K Metadata & FIO Matrix**: Measures 2,000 × 4KB small-file `create+sync` and `delete` latency, plus runtime-probed FIO benchmarks (`1M Seq QD1`, `256K 70R/30W Mix QD4`, and `4K RandRW QD1`).
- **Adaptive Dual-Stack Cloudflare Throughput**: Auto-detects IPv4/IPv6 connectivity, gauges link tier via a 5MB probe (preventing slow-link timeouts and 10Gbps under-measurement while staying under CF's 100MB payload limit), tests 1T/4T download and 1T upload, with HTTPS CacheFly fallback.
- **Bilingual & Multi-Paste Ready**: English by default (`--zh` for Simplified Chinese), plain-text file export (`-o`), and resilient paste sharing (`paste.rs` -> `dpaste.com` -> `dpaste.org` -> `paste.c-net.org`).

---

## CLI Arguments

### `superbench.sh`

| Argument | Short | Mode | Description |
| :--- | :--- | :--- | :--- |
| `all` / `bench` | `-a` | Standard | Default mode: hardware info, dual-stack IP, disk I/O, speedtest, and paste link |
| `fast` | `-f` | Fast | 128MB quick I/O + streamlined speedtest nodes + paste link |
| `info` | `-i` | System Info | CPU, RAM, disk, virtualization, TCP CC, and kernel details only |
| `io` | `-io` | Disk I/O | 3 consecutive writes on a verified physical filesystem |
| `speed` | `-speed` | Speedtest | Ookla dynamic nearby nodes / Cloudflare fallback + paste link |
| `ip` | `-ip` | Network Info | IPv4 ASN/ISP, geolocation, and IPv6 online status |
| `share` | `-s` | Share | Same as standard mode; optional 2nd arg specifies paste service (`paste_rs` / `clbin`) |
| `version` | `-v` | Version | Print script version |

### `storage-audit.sh`

| Option | Description |
| :--- | :--- |
| `-d, --dir <path>` | Target directory or mountpoint to benchmark (auto-detects physical disk) |
| `-g, --gb <N>` | Sustained sequential write size in GiB (default: `10`; also accepts positional `<N>`) |
| `-f, --fast` | Fast mode (`4 GiB` sustained write) |
| `--deep` | Deep mode (`20 GiB` sustained write for large host write caches) |
| `--en` / `--zh` | Output language (`--en` default, `--zh` for Simplified Chinese) |
| `--no-net` | Skip Cloudflare dual-stack network throughput test |
| `--no-install` | Do not auto-install missing dependencies (`fio` / `curl`) |
| `--no-color` | Disable ANSI terminal colors (also respects `NO_COLOR`) |
| `-o, --output <file>` | Save ANSI-stripped plain-text report to a local file |
| `-s, --share` | Upload clean report with multi-provider fallback (`paste.rs` / `dpaste` / `c-net`) |
| `-v, --version` | Show script version |
| `-h, --help` | Display help message |

---

## Sample Output

### `superbench.sh`

```text
----------------------------------------------------------------------
 Superbench.sh -- Modernized Edition v2.0.0
 Thanks  : Special thanks to Oldking (oldking.net) & Teddysun (teddysun.com)
 Mode    : Standard    WorkDir : /tmp/superbench.8Kx92a
----------------------------------------------------------------------
 CPU Model            : AMD EPYC 7763 64-Core Processor
 CPU Cores            : 4 Cores (2445 MHz, x86_64)
 CPU Cache            : 512 KB
 OS                   : Debian GNU/Linux 12 (bookworm) (64 Bit) kvm
 Kernel               : 6.1.0-18-amd64
 Total Space          : 6.8 GB / 49.1 GB
 Total RAM            : 412 MB / 3918 MB (890 MB Buff/Cache)
 Total SWAP           : 0 MB / 1024 MB
 Uptime               : 14 days 6 hour 22 min
 Load Average         : 0.08, 0.03, 0.01
 TCP CC               : bbr
 IPv4 ASN & ISP       : AS13335 Cloudflare, Inc.
 IPv4 Location        : Los Angeles, California / US
 IPv6 Status          : Online
----------------------------------------------------------------------
 I/O Test Directory   : /root
 I/O Speed( 1.0GB )   : 1.2 GB/s
 I/O Speed( 1.0GB )   : 1.4 GB/s
 I/O Speed( 1.0GB )   : 1.3 GB/s
 Average I/O Speed    : 1331.2 MB/s
----------------------------------------------------------------------
 Node Name             Upload Speed    Download Speed    Latency     
 Speedtest Default     942.15 Mbit/s   958.40 Mbit/s     1.82 ms     
 Frontier   Los Angel  885.40 Mbit/s   912.30 Mbit/s     3.45 ms     
----------------------------------------------------------------------
 Finished in  : 1 min 12 sec
 Timestamp    : 2026-11-08 21:53:00 (GMT+8)
 Results Log  : /tmp/superbench.8Kx92a/superbench.log
------
