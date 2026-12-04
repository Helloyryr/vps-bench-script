# VPS Bench Script 评测工具集

[English](README.md) | **简体中文**

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Platform: Linux](https://img.shields.io/badge/Platform-Linux-lightgrey.svg)](#平台与架构支持)
[![Shell: Bash](https://img.shields.io/badge/Shell-Bash-green.svg)](#快速开始)

一套面向现代 Linux 服务器的综合性能评测与大盘鸡深度审计脚本，专为 **KVM、LXC、OpenVZ、Docker、ARM64 及物理独立服务器** 打造。

全套脚本彻底移除过时的 Python 2 与 `jq` 等外部解析依赖，强制校验 HTTPS 证书，智能绕过 `noexec` 与 `tmpfs` 干扰，并在结束或中断后实现零残留安全清理。

---

## 脚本矩阵

| 脚本 | 定位 | 适用场景 | 核心能力 |
| :--- | :--- | :--- | :--- |
| **`superbench.sh`** | 通用综合性能评测 | 常规云主机 / VPS 快速摸底 | 硬件规格、`noexec`/`tmpfs` 自适应 `dd` I/O、Ookla Speedtest 动态节点 + CF 兜底、双栈 IP/ASN、自动云端日志分享 |
| **`storage-audit.sh`** | 存储型 VPS 深度审计 | 大盘鸡 / HDD / RAID / 缓存盘验货 | 内存与 Cgroup 超开检测、分段 1 GiB 持续写入防缓存悬崖、实时 IOwait & CPU Steal 监控、4K 小文件元数据、FIO 矩阵、自适应双栈 CF 吞吐 |

---

## 快速开始

### 1. 通用综合评测 (`superbench.sh`)

```bash
# 标准完整测试（curl 一键运行）
curl -fsSL https://raw.githubusercontent.com/Helloyryr/vps-bench-script/main/superbench.sh | bash

# 标准完整测试（wget 一键运行）
wget -qO- https://raw.githubusercontent.com/Helloyryr/vps-bench-script/main/superbench.sh | bash

# 快速模式（128MB 快速 I/O + 精简测速节点）
curl -fsSL https://raw.githubusercontent.com/Helloyryr/vps-bench-script/main/superbench.sh | bash -s -- fast

# 仅硬件信息 / 仅磁盘 I/O / 仅网络测速 / 仅双栈 IP 归属地
curl -fsSL https://raw.githubusercontent.com/Helloyryr/vps-bench-script/main/superbench.sh | bash -s -- info
curl -fsSL https://raw.githubusercontent.com/Helloyryr/vps-bench-script/main/superbench.sh | bash -s -- io
curl -fsSL https://raw.githubusercontent.com/Helloyryr/vps-bench-script/main/superbench.sh | bash -s -- speed
curl -fsSL https://raw.githubusercontent.com/Helloyryr/vps-bench-script/main/superbench.sh | bash -s -- ip
```

### 2. 大盘鸡深度存储审计 (`storage-audit.sh`)

```bash
# 标准完整审计（10 GiB 持续写入测试，默认英文输出）
curl -fsSL https://raw.githubusercontent.com/Helloyryr/vps-bench-script/main/storage-audit.sh | bash

# 使用 wget 一键运行
wget -qO- https://raw.githubusercontent.com/Helloyryr/vps-bench-script/main/storage-audit.sh | bash

# 简体中文输出 + 快速模式 (4 GiB) + 生成云端分享链接
curl -fsSL https://raw.githubusercontent.com/Helloyryr/vps-bench-script/main/storage-audit.sh | bash -s -- --zh -f -s

# 指定独立挂载的数据盘目录测试（例如 /mnt/data）
curl -fsSL https://raw.githubusercontent.com/Helloyryr/vps-bench-script/main/storage-audit.sh | bash -s -- --zh -d /mnt/data

# 深度模式（20 GiB 持续写入，专治大宿主机写缓存）
curl -fsSL https://raw.githubusercontent.com/Helloyryr/vps-bench-script/main/storage-audit.sh | bash -s -- --zh --deep
```

### 3. 下载到本地运行

```bash
curl -fsSLO https://raw.githubusercontent.com/Helloyryr/vps-bench-script/main/superbench.sh
curl -fsSLO https://raw.githubusercontent.com/Helloyryr/vps-bench-script/main/storage-audit.sh
chmod +x superbench.sh storage-audit.sh

./superbench.sh
./storage-audit.sh --zh -f
```


#### 4. 一键运行与常见示例

> 提示：推荐使用 `bash <(curl -sL ...)` 而非 `curl ... | bash`，前者可保留标准输入为交互终端（支持 Turnstile 交互解锁提示）。

```bash
# 1. 标准双栈诊断（自动探测 IPv4 / IPv6，本机直连免费源 + Edge Worker 聚合威胁库）
bash <(curl -sL https://raw.githubusercontent.com/Helloyryr/vps-bench-script/main/ip.sh)

# 2. 仅测 IPv4 + 截图隐私脱敏（隐藏 IP 末两段，如 198.51.*.*）
bash <(curl -sL https://raw.githubusercontent.com/Helloyryr/vps-bench-script/main/ip.sh) -4 -p

# 3. 英文报告 + 主动开启 Turnstile 深度信誉缓存解锁引导
bash <(curl -sL https://raw.githubusercontent.com/Helloyryr/vps-bench-script/main/ip.sh) -l en --unlock

# 4. 纯本机直连离线模式（不请求任何 Worker 接口，零配额消耗）
bash ip.sh --no-worker

# 5. 非交互 / CI 管道输出结构化 JSON（可直接接入监控或 jq 处理）
bash ip.sh -4 -j -y | jq .

# 开启 Turnstile 深度信誉解锁（将点亮 IPregistry / AbuseIPDB / GreyNoise 完整矩阵）
bash <(curl -sL https://raw.githubusercontent.com/Helloyryr/vps-bench-script/main/ip.sh) -4 --unlock

```

##### 4.1. 完整参数速查

| 参数 | 说明 |
| :--- | :--- |
| `-4`, `--v4` / `-6`, `--v6` | 指定仅测试 IPv4 或 IPv6；不传时自动探测双栈 |
| `-j`, `--json` | 输出结构化 JSON 报告到 `stdout`（无彩色转义码，静默交互） |
| `-l <zh\|en>`, `--lang` | 中英双语切换（默认 `zh`，支持环境变量 `VPS_CRAFT_LANG`） |
| `-p`, `--privacy` | 脱敏输出 IP（IPv4 隐藏末两段，IPv6 隐藏后六段）及含 IP 的 PTR |
| `--unlock` | 当 Worker 返回 `unlockRequired: true` 时进入交互式浏览器验证解锁流程 |
| `-y`, `--yes` | 非交互/CI 模式，跳过解锁确认并直接优雅降级输出已有数据 |
| `--no-worker` | 纯本机直连模式，完全跳过 `edge.vps-craft.com` |
| `--token <TOKEN>` | 传入可选授权 Bearer Token（优先级高于 `VPS_CRAFT_TOKEN`） |
| `--edge-url <URL>` | 覆盖 Worker 基础域名（默认 `https://edge.vps-craft.com`，同 `VPS_CRAFT_EDGE_URL`） |
| `-t <SEC>`, `--timeout` | 单次 HTTP 请求超时秒数（2–30 秒，默认 8 秒） |
| `--no-color` | 关闭终端配色（同样自动遵循 `NO_COLOR` 环境变量） |



---

## 核心特性

### `superbench.sh` (Modernized Edition v2.0)
- **严密的目录权限自适应**：
  - **绕过 `noexec` 限制**：按 `/tmp`、`/var/tmp`、`~/.cache`、`$PWD` 优先级探测并实际执行微型探针，解决安全加固服务器 `Permission denied` 报错。
  - **防 `tmpfs` 内存盘干扰**：自动过滤 `tmpfs`、`ramfs`、`devtmpfs`、`overlay`、`squashfs` 与只读目录，确保测出真实物理块设备速度。
  - **非 Root 权限优雅降级**：支持普通用户运行，自动识别免密 `sudo` 或降级为用户态测试。
- **智能动态节点与全功能兜底**：
  - 集成官方 Ookla Speedtest CLI (1.2.0)，动态拉取周边就近节点（45s 超时保护）；不可用时自动切换纯 `curl` Cloudflare CDN 延迟/下载/上传全项测速。
- **纯 Bash 零残留清理**：原生 Bash + POSIX `awk`/`sed` 完成解析，退出自动剥离 ANSI 控制符上传分享并销毁工作区。

### `storage-audit.sh` (Deep Storage Audit v2.1)
- **基础硬件与超开探测**：识别 `virtio_balloon` 内存气球、Kernel Samepage Merging (`KSM`)、Cgroup v2 隐形 IO/RAM 限额，并精准反查测试目录所在物理盘的 `rotational` 与调度队列。
- **持续写入防缓存悬崖**：按 1 GiB 分段执行 `O_DIRECT`（不兼容时自动降级 `fdatasync`/`fsync`）持续写入与无缓存读取，逐段采集 **IOwait %** 与 **CPU Steal %**，对比前 2G 与后续稳态均速，自动标出 `[Cache Cliff]` 或 `[Steady]`。
- **小文件元数据 & FIO 矩阵**：实测 2000 个 4KB 小文件 `创建+sync` 与 `删除` 耗时；运行时探针自动选择可用引擎（`libaio`/`psync`）与 `direct` 模式，复用测试文件完成 `1M Seq (QD1)`、`256K Mix 70R/30W (QD4)`、`4K Rand (QD1)` 吞吐与延迟矩阵。
- **自适应双栈 Cloudflare 吞吐**：支持 IPv4/IPv6 双栈自动探测，先跑 5MB 探针定档以兼顾 10Mbps 小水管不超时、万兆鸡能爬出 TCP 慢启动（且包体积控制在 95MB 以内规避 CF 403 限制），支持单线程/4线程并发下载、上传与 HTTPS CacheFly 回退。
- **国际双语与多剪贴板容灾**：默认英文，支持 `--zh` 一键切换中文、`NO_COLOR`/非 TTY 自动去色、`-o` 导出纯文本报告，以及 `--share` 四重剪贴板容灾（`paste.rs` -> `dpaste.com` -> `dpaste.org` -> `paste.c-net.org`）。

---

## 命令参数说明

### `superbench.sh`

| 参数选项 | 简写 | 运行模式 | 功能说明 |
| :--- | :--- | :--- | :--- |
| `all` / `bench` | `-a` | 标准模式 | 默认模式，依次执行硬件信息、双栈 IP、磁盘 I/O、多节点测速并生成云端日志链接 |
| `fast` | `-f` | 快速模式 | 采用 128MB 数据块快速 I/O 测试，精简测速节点数量并生成分享链接 |
| `info` | `-i` | 仅系统信息 | 仅输出 CPU、内存、磁盘、虚拟化、TCP 拥塞控制与内核信息 |
| `io` | `-io` | 仅磁盘测试 | 仅在真实物理磁盘目录执行三次连续写入测试并计算平均速度 |
| `speed` | `-speed` | 仅网络测速 | 仅执行 Ookla Speedtest 动态就近节点与 Cloudflare 兜底测速 |
| `ip` | `-ip` | 仅网络信息 | 仅检测 IPv4 ASN/ISP、地理位置及 IPv6 在线状态 |
| `share` | `-s` | 结果分享 | 等同标准模式，支持第 2 参数指定剪贴板服务（`paste_rs` / `clbin`） |
| `version` | `-v` | 版本信息 | 查看脚本版本号 |

### `storage-audit.sh`

| 参数选项 | 说明 |
| :--- | :--- |
| `-d, --dir <path>` | 指定待测挂载点或目录（默认优先选择当前有效物理盘或 `/var/tmp`） |
| `-g, --gb <N>` | 持续写入测试总大小，单位 GiB（默认 `10`，也可直接作为位置参数传入数字） |
| `-f, --fast` | 快速模式（`4 GiB` 持续写入测试） |
| `--deep` | 深度模式（`20 GiB` 持续写入测试，用于探测宿主机大缓存） |
| `--en` / `--zh` | 切换输出语言（默认 `--en` 英文，加 `--zh` 切换简体中文） |
| `--no-net` | 跳过 Cloudflare 网络吞吐测试，仅测存储与系统 |
| `--no-install` | 禁止自动安装缺失依赖（`fio` / `curl`） |
| `--no-color` | 关闭终端 ANSI 彩色输出（同时兼容 `NO_COLOR` 环境变量） |
| `-o, --output <file>` | 剥离 ANSI 控制符并保存纯文本报告到本地文件 |
| `-s, --share` | 将纯净报告上传至云端剪贴板生成分享链接 |
| `-v, --version` | 查看脚本版本号 |
| `-h, --help` | 查看帮助说明 |

---

## 运行输出示例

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
----------------------------------------------------------------------
```

### `storage-audit.sh`

```text
----------------------------------------------------------------------
 Storage Audit v2.1.1   |  https://github.com/Helloyryr/vps-bench-script
 测试时间              : 2026-12-03 08:54 UTC  (Storage VPS 深度无滤镜实测)
 测试目录              : /root/storage-audit.kBgkNI  (ext4)
----------------------------------------------------------------------
 CPU 规格              : E5-2680 v2 @ 2.80GHz (2 vCPU @ 2800MHz, x86_64, AES-NI)
 系统 / 虚拟化         : Ubuntu 24.04 LTS (kvm / 6.8.0)
 内存 / Swap           : 2.4 GB (2.0 GB Free) | Swap: 1.3 GB
 超开特征检测          : Balloon:Yes | KSM:Off
 磁盘可用空间          : 22G Free / 29G Total (20%)  [/dev/vda2 (ext4)]
 Inode / 队列          : 1696218 Free (10%) | vda (HDD/Virt/mq-deadline)
 TCP / 空载监控        : cubic + pfifo_fast | IOwait:0.0% Steal:0.0%
----------------------------------------------------------------------
 [持续大文件防缓存悬崖测试] 4 x 1GiB Write + Read (O_DIRECT)
 进度      写入速度        IOwait     Steal      累计均速
----------------------------------------------------------------------
 01 GiB    1175.7 MiB/s    34.3%      0.6%       1175.7 MiB/s
 02 GiB    505.4 MiB/s     35.0%      0.2%       706.9 MiB/s
 03 GiB    358.7 MiB/s     44.0%      0.2%       534.1 MiB/s
 04 GiB    470.2 MiB/s     41.4%      0.2%       516.5 MiB/s
----------------------------------------------------------------------
 持续写入均速          : 516.5 MiB/s  (前2G: 706.9 -> 稳态: 406.9 MiB/s) [Cache Cliff]
 高压并发负载          : Peak IOwait: 44.0%  |  Peak CPU Steal: 0.6%
 读取速度(4G/无缓存)   : 714.1 MiB/s  (IOwait: 42.7% | Steal: 3.4%)
----------------------------------------------------------------------
 4K小文件(2000个)      : 创建+sync: 0.28s (7143 files/s) | 删除: 0.11s

 FIO (O_DIRECT) Read         Write        IOPS(R/W)       Lat(R/W)
 1M Seq (QD1)   864 MiB/s    420 MiB/s    863/420         1.06/2.20ms
 256K Mix (QD4) 749 MiB/s    319 MiB/s    2997/1277       1.14/0.30ms
 4K Rand (QD1)  8.5 MiB/s    8.5 MiB/s    2175/2180       0.24/0.15ms
----------------------------------------------------------------------
 Cloudflare 节点       : SJC (IPv4)  |  IPv4: Online  IPv6: Offline
 单线程 CF 下载        : 621.74 Mbps (74.12 MiB/s)  [50MB, TTFB 0.10s]
 4 线程并发下载        : 645.53 Mbps (76.95 MiB/s)  [140MB]
 单线程 CF 上传        : 450.36 Mbps (53.69 MiB/s)  [20MB]
----------------------------------------------------------------------
 [OK] 测试完成，临时文件已无残留清理 (89s) | Storage Audit v2.1.1
----------------------------------------------------------------------
```

---

## 平台与架构支持

- **CPU 架构**：`x86_64`、`aarch64` (ARM64)、`armv7l` (`armhf`)、`i386`
- **Linux 发行版**：Debian、Ubuntu、CentOS、Rocky Linux、AlmaLinux、Fedora、Alpine Linux (`apk` / BusyBox)、Arch Linux (`pacman`)、openSUSE (`zypper`)
- **虚拟化与容器**：KVM、独立物理机、LXC、OpenVZ、Docker / Podman、Cgroup v2

## 安全性与工程设计说明

- **绝不盲目升级系统软件**：绝不在生产环境执行全量 `yum update`，仅按需静默安装缺失的基础工具（`curl`/`wget`/`tar`/`fio`）并附带超时保护（也可用 `--no-install` 跳过）。
- **强制 HTTPS 证书校验**：彻底移除 `--no-check-certificate` 与 `curl -k` 等不安全参数，防止中间人攻击（MITM）。
- **沙箱化临时目录与残留自愈**：所有测试文件与日志均存放在 `chmod 700` 的 `mktemp -d` 隔离目录中；无论正常结束还是 `Ctrl+C` 中断，均通过信号捕获终止后台子进程（`pkill -P $$`）并彻底清空工作区。

## 致谢与开源协议

- **灵感与早期版本致谢**：
  - [Oldking](https://www.oldking.net) - `Superbench.sh`
  - [Teddysun](https://teddysun.com) - `Bench.sh`
- **开源协议**：本项目采用 [MIT License](LICENSE) 开源发布，欢迎提交 Issue 与 Pull Request 共同完善跨平台兼容性。
