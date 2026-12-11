#!/usr/bin/env bash
# Storage Audit v3.1.0 -- Modular, Anti-Cheat & Unfiltered Storage VPS Benchmark
# Part of vps-bench-script (https://github.com/Helloyryr/vps-bench-script)
# Tested target matrix: Ubuntu 22.04/24.04/26.04, Debian 11/12/13, Rocky Linux 8/9/10, Alpine
# Usage: bash storage-audit.sh [options] [write_gb]

export LC_ALL=C
export PATH="$PATH:/usr/local/sbin:/usr/sbin:/sbin"

# ==============================================================================
# MODULE 1: Configuration, Shared State & CLI Parsing
# ==============================================================================
VERSION="3.1.0"
TEST_GB=10
SMALL_FILES=2000
FAST_MODE=0
LANG_MODE="en"
TARGET_DIR=""
RUN_NET=1
AUTO_INSTALL=1
SHARE_LOG=0
OUT_FILE=""
USE_COLOR=1

# Runtime & Sandbox State
IS_TTY=0
RED=""; GREEN=""; YELLOW=""; CYAN=""; DIM=""; BOLD=""; NC=""
WORKDIR=""
WORK_FSTYPE=""
IS_RAM_FS=0
FIFO_DIR=""
UP_TMP_FILE=""
TEE_PID=""
BG_PIDS=()
CLEANED=0

# Hardware / Topology State
ARCH=""
CPU_CORES=1
CPU_MODEL=""
CPU_MHZ=""
AES_FLAG=""
MEM_TOTAL_KB=0
MEM_TOTAL="N/A"
MEM_AVAIL="N/A"
SWAP_TOTAL="N/A"
CG_INFO=""
DISK_BASE=""
DISK_ROTA="-1"
DISK_SCHED="none"
DISK_DISCARD="N/A"
DISK_QUEUE_STR="N/A"
IDLE_WAIT="0.0"
IDLE_ST="0.0"

# FIO Capability State
HAS_FIO=0
FIO_ENG=""
FIO_DIR=1
FIO_TERSE_OK=0
FIO_SEED_OK=0
FIO_FALLOC_OK=0

# Benchmark Telemetry Shared with Verdict Engine
PREFILLED_FILE=""
SEQ_TL_AVG="-1"
CLIFF_STATE="none"
PK_W="0.0"
PK_S="0.0"
FIO_RAN=0
FIO_ERR_CNT=0
R4_IO_N="-1"; W4_IO_N="-1"; R4_LT_N="-1"; W4_LT_N="-1"; R4_P99_N="-1"; W4_P99_N="-1"
R4Q_IO_N="-1"; W4Q_IO_N="-1"; R4Q_LT_N="-1"; W4Q_LT_N="-1"; R4Q_P99_N="-1"; W4Q_P99_N="-1"

cli_show_help() {
  cat <<EOF
Storage Audit v${VERSION} - Deep & Anti-Cheat Storage VPS Benchmark

Usage:
  bash storage-audit.sh [OPTIONS] [write_gb]

Options:
  -d, --dir <path>      Target directory/mountpoint to benchmark
  -g, --gb <N>          Sustained sequential write size in GiB (default: 10)
  -f, --fast            Fast mode (4 GiB sustained write + shorter FIO)
      --deep            Deep mode (20 GiB sustained write)
      --zh              Output report in Simplified Chinese
      --en              Output report in English (default)
      --no-net          Skip network throughput test
      --no-install      Do not auto-install missing tools (fio / curl)
      --no-color        Disable ANSI colors
  -o, --output <file>   Save plain-text report to file
  -s, --share           Upload clean report to paste service
  -v, --version         Show version
  -h, --help            Show this help message
EOF
}

cli_parse_args() {
  while [ $# -gt 0 ]; do
    case "$1" in
      -d|--dir)
        [ -n "${2:-}" ] || { echo "Error: --dir requires a path argument" >&2; exit 1; }
        TARGET_DIR="$2"; shift 2 ;;
      -g|--gb)
        [ -n "${2:-}" ] || { echo "Error: --gb requires an integer" >&2; exit 1; }
        TEST_GB="$2"; shift 2 ;;
      -f|--fast)    TEST_GB=4; FAST_MODE=1; shift ;;
      --deep)       TEST_GB=20; shift ;;
      --zh|--cn)    LANG_MODE="zh"; shift ;;
      --en)         LANG_MODE="en"; shift ;;
      --no-net)     RUN_NET=0; shift ;;
      --no-install) AUTO_INSTALL=0; shift ;;
      --no-color)   USE_COLOR=0; shift ;;
      -o|--output)
        [ -n "${2:-}" ] || { echo "Error: --output requires a file path" >&2; exit 1; }
        OUT_FILE="$2"; shift 2 ;;
      -s|--share)   SHARE_LOG=1; shift ;;
      -v|--version) echo "storage-audit.sh v${VERSION}"; exit 0 ;;
      -h|--help)    cli_show_help; exit 0 ;;
      *)
        if [[ "$1" =~ ^[0-9]+$ ]]; then
          TEST_GB="$1"; shift
        else
          echo "Unknown option: $1 (use --help for usage)" >&2; exit 1
        fi ;;
    esac
  done
}

cli_validate() {
  if ! [[ "$TEST_GB" =~ ^[0-9]+$ ]] || [ "$TEST_GB" -lt 1 ]; then
    echo "Error: write_gb must be a positive integer (got: $TEST_GB)" >&2
    exit 1
  fi
  if [ -n "$OUT_FILE" ]; then
    local out_dir
    out_dir=$(dirname -- "$OUT_FILE")
    if [ ! -d "$out_dir" ] || [ ! -w "$out_dir" ]; then
      echo "Error: output directory '$out_dir' does not exist or is not writable" >&2
      exit 1
    fi
    if [ -e "$OUT_FILE" ] && { [ -d "$OUT_FILE" ] || [ ! -w "$OUT_FILE" ]; }; then
      echo "Error: output file '$OUT_FILE' is a directory or not writable" >&2
      exit 1
    fi
  fi
}

# ==============================================================================
# MODULE 2: UI, ANSI Colors & i18n Formatting
# ==============================================================================
ui_init() {
  IS_TTY=0
  [ -t 1 ] && IS_TTY=1
  if [ "$IS_TTY" -eq 1 ] && [ "$USE_COLOR" -eq 1 ] && [ -z "${NO_COLOR:-}" ]; then
    RED=$'\033[0;31m'
    GREEN=$'\033[0;32m'
    YELLOW=$'\033[0;33m'
    CYAN=$'\033[0;36m'
    DIM=$'\033[0;90m'
    BOLD=$'\033[1m'
    NC=$'\033[0m'
  else
    RED=""; GREEN=""; YELLOW=""; CYAN=""; DIM=""; BOLD=""; NC=""
  fi
}

tr_msg() {
  if [ "$LANG_MODE" = "zh" ]; then printf "%s" "$2"; else printf "%s" "$1"; fi
}

ui_hr() {
  printf "%s----------------------------------------------------------------------%s\n" "$DIM" "$NC"
}

ui_status() {
  [ "$IS_TTY" -eq 1 ] || return 0
  printf "\r\033[K %s%s%s" "$YELLOW" "$1" "$NC" >&2
}

ui_status_clear() {
  [ "$IS_TTY" -eq 1 ] || return 0
  printf "\r\033[K" >&2
}

ui_kv() {
  local label="$1" val="$2" color="${3:-$CYAN}" pad
  pad=$(awk -v lbl="$label" 'BEGIN {
    n = 0; b = length(lbl);
    for (i = 1; i <= b; i++) if (substr(lbl, i, 1) > "\177") n++;
    w = b - int(n / 3);
    p = 21 - w; if (p < 1) p = 1;
    printf "%d", p;
  }')
  printf " %s%*s : %s%s%s\n" "$label" "$pad" "" "$color" "$val" "$NC"
}

ui_seq_row() {
  awk -v c1="$1" -v c2="$2" -v c3="$3" -v c4="$4" -v c5="$5" \
      -v k2="$6" -v k3="$7" -v k4="$8" -v nc="$NC" '
    function dw(s,   b, i, n) {
      n = 0; b = length(s);
      for (i = 1; i <= b; i++) if (substr(s, i, 1) > "\177") n++;
      return b - int(n / 3);
    }
    function pad(s, w,   d, j, sp) {
      d = w - dw(s); sp = "";
      for (j = 0; j < d; j++) sp = sp " ";
      return s sp;
    }
    BEGIN {
      printf " %s  %s  %s  %s  %s\n",
        pad(c1, 8),
        k2 pad(c2, 14) nc,
        k3 pad(c3, 9) nc,
        k4 pad(c4, 9) nc,
        pad(c5, 14);
    }'
}

ui_fio_row() {
  printf " %-13s %s%-10s%s %s%-10s%s %-11s %s%-10s%s %s%-10s%s\n" \
    "$1" "$CYAN" "${2:--}" "$NC" "$GREEN" "${3:--}" "$NC" \
    "${4:--}/${5:--}" "$YELLOW" "${6:--}/${7:--}" "$NC" "$DIM" "${8:--}/${9:--}" "$NC"
}

# ==============================================================================
# MODULE 3: Runtime Sandbox, Filesystem Guard, Clock & CPU Telemetry
# ==============================================================================
fs_normalize_dir() {
  local p="$1"
  while [ "${#p}" -gt 1 ] && [ "${p%/}" != "$p" ]; do
    p="${p%/}"
  done
  printf "%s" "$p"
}

fs_get_fstype() {
  local dir="$1" ft="" mp=""
  if command -v findmnt >/dev/null 2>&1; then
    ft=$(findmnt -no FSTYPE --target "$dir" 2>/dev/null | head -n1)
  fi
  if [ -z "$ft" ] || [ "$ft" = "-" ]; then
    ft=$(df -PT "$dir" 2>/dev/null | awk 'NR==2 {print $2}')
  fi
  if [ -z "$ft" ] || [ "$ft" = "-" ]; then
    mp=$(df -P "$dir" 2>/dev/null | awk 'NR==2 {print $NF}')
    if [ -n "$mp" ] && [ -r /proc/mounts ]; then
      ft=$(awk -v m="$mp" '$2==m {t=$3} END {print t}' /proc/mounts)
    fi
  fi
  printf "%s" "$ft"
}

fs_is_ram() {
  case "$1" in
    tmpfs|devtmpfs|ramfs) return 0 ;;
    *) return 1 ;;
  esac
}

fs_can_write_probe() {
  local d="$1" probe
  [ -d "$d" ] && [ -w "$d" ] || return 1
  if [ "$d" = "/" ]; then
    probe=$(mktemp "/.sa_ro_test.XXXXXX" 2>/dev/null) || return 1
  else
    probe=$(mktemp "${d}/.sa_ro_test.XXXXXX" 2>/dev/null) || return 1
  fi
  rm -f "$probe" 2>/dev/null
  return 0
}

fs_is_preferred_dir() {
  local d="$1" tier="$2" ft
  fs_can_write_probe "$d" || return 1
  ft=$(fs_get_fstype "$d")
  case "$ft" in
    ""|tmpfs|devtmpfs|ramfs|squashfs|proc|sysfs|cgroup|cgroup2|debugfs|tracefs|devpts)
      return 1 ;;
    overlay|overlayfs|fuse*)
      [ "$tier" = "2" ] && return 0 || return 1 ;;
    *)
      return 0 ;;
  esac
}

fs_pick_base_dir() {
  if [ -n "$TARGET_DIR" ]; then
    [ -d "$TARGET_DIR" ] || { echo "Error: target directory '$TARGET_DIR' does not exist" >&2; exit 1; }
    fs_can_write_probe "$TARGET_DIR" || { echo "Error: target directory '$TARGET_DIR' is not writable" >&2; exit 1; }
    fs_normalize_dir "$TARGET_DIR"
    return 0
  fi

  local candidates=() c
  case "$PWD" in
    /|/bin*|/boot*|/dev*|/etc*|/lib*|/proc*|/run*|/sbin*|/sys*|/tmp|/tmp/*|/usr*|/var) ;;
    *) candidates+=("$PWD") ;;
  esac
  candidates+=("/var/tmp" "/root")
  [ -n "${HOME:-}" ] && candidates+=("$HOME")

  # Tier 1: real block/network filesystems (immune to Debian 13 /tmp tmpfs)
  for c in "${candidates[@]}"; do
    [ -n "$c" ] || continue
    if fs_is_preferred_dir "$c" 1; then
      fs_normalize_dir "$c"; return 0
    fi
  done

  # Tier 2: container overlay / FUSE filesystems (still avoid tmpfs)
  for c in "${candidates[@]}"; do
    [ -n "$c" ] || continue
    if fs_is_preferred_dir "$c" 2; then
      fs_normalize_dir "$c"; return 0
    fi
  done

  # Tier 3: last-resort writable directory
  for c in "/var/tmp" "/tmp" "$PWD"; do
    if fs_can_write_probe "$c"; then
      fs_normalize_dir "$c"; return 0
    fi
  done
  return 1
}

runtime_kill_descendants() {
  local root_pid="$1" pids=""
  if [ -r /proc/self/stat ]; then
    pids=$(cat /proc/[0-9]*/stat 2>/dev/null | awk -v root="$root_pid" '
      {
        pid = $1;
        sub(/^.*\) /, "");
        ppid = $2;
        children[ppid] = children[ppid] " " pid;
      }
      END {
        q[1] = root; head = 1; tail = 1;
        while (head <= tail) {
          cur = q[head++];
          n = split(children[cur], arr, " ");
          for (i = 1; i <= n; i++) {
            if (arr[i] != "" && !seen[arr[i]]++) {
              q[++tail] = arr[i];
              out = out " " arr[i];
            }
          }
        }
        print out;
      }
    ')
    [ -n "$pids" ] && kill -TERM $pids >/dev/null 2>&1 || true
  elif command -v pkill >/dev/null 2>&1; then
    pkill -P "$root_pid" >/dev/null 2>&1 || true
  fi
}

runtime_cleanup() {
  [ "$CLEANED" -eq 1 ] && return 0
  CLEANED=1
  if [ "${#BG_PIDS[@]}" -gt 0 ]; then
    kill -TERM "${BG_PIDS[@]}" >/dev/null 2>&1 || true
  fi
  [ -n "$TEE_PID" ] && kill -TERM "$TEE_PID" >/dev/null 2>&1 || true
  runtime_kill_descendants "$$"
  wait >/dev/null 2>&1 || true
  [ -n "$UP_TMP_FILE" ] && [ -f "$UP_TMP_FILE" ] && rm -f "$UP_TMP_FILE" >/dev/null 2>&1 || true
  [ -n "$FIFO_DIR" ] && [ "$FIFO_DIR" != "/" ] && [ -d "$FIFO_DIR" ] && rm -rf "$FIFO_DIR" >/dev/null 2>&1 || true
  [ -n "$WORKDIR" ] && [ "$WORKDIR" != "/" ] && [ -d "$WORKDIR" ] && rm -rf "$WORKDIR" >/dev/null 2>&1 || true
}

runtime_init_workdir() {
  trap runtime_cleanup EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM

  local base_dir
  base_dir=$(fs_pick_base_dir) || { echo "Error: no writable directory found" >&2; exit 1; }
  if [ "$base_dir" = "/" ]; then
    WORKDIR=$(mktemp -d "/storage-audit.XXXXXX") || { echo "Error: cannot create workdir in /" >&2; exit 1; }
  else
    WORKDIR=$(mktemp -d "${base_dir}/storage-audit.XXXXXX") || { echo "Error: cannot create workdir in $base_dir" >&2; exit 1; }
  fi
  chmod 700 "$WORKDIR" 2>/dev/null || true

  WORK_FSTYPE=$(fs_get_fstype "$WORKDIR")
  IS_RAM_FS=0
  fs_is_ram "$WORK_FSTYPE" && IS_RAM_FS=1
}

time_now_ms() {
  # Bash 5+ built-in $EPOCHREALTIME (immune to Ubuntu 26.04 uutils date %3N bug);
  # Rocky Linux 8 (Bash 4.4) automatically falls back to monotonic /proc/uptime
  if [ -n "${EPOCHREALTIME:-}" ]; then
    local er="$EPOCHREALTIME" s us
    s="${er%.*}"
    us="${er#*.}000"
    printf "%s" "$(( s * 1000 + 10#${us:0:3} ))"
  elif [ -r /proc/uptime ]; then
    awk '{printf "%.0f", $1 * 1000}' /proc/uptime
  else
    printf "%s" "$(( $(date +%s) * 1000 ))"
  fi
}

cpu_read_stat() {
  if [ -r /proc/stat ]; then
    awk '/^cpu / {print $2+0, $3+0, $4+0, $5+0, $6+0, $7+0, $8+0, $9+0; exit}' /proc/stat
  else
    printf "0 0 0 0 0 0 0 0"
  fi
}

cpu_calc_pct() {
  awk -v s1="$1" -v s2="$2" -v m="$3" 'BEGIN {
    split(s1, a, " "); split(s2, b, " ");
    tot = 0;
    for (k = 1; k <= 8; k++) {
      d[k] = b[k] - a[k];
      if (d[k] < 0) d[k] = 0;
      tot += d[k];
    }
    if (tot <= 0) { printf "0.0"; exit; }
    if (m == 1) printf "%.1f", d[5] * 100.0 / tot;
    else if (m == 2) printf "%.1f", d[8] * 100.0 / tot;
    else printf "%.1f", d[4] * 100.0 / tot;
  }'
}

run_with_timeout() {
  local secs="$1"; shift
  if command -v timeout >/dev/null 2>&1; then
    timeout "$secs" "$@"
  else
    "$@"
  fi
}

# ==============================================================================
# MODULE 4: Cross-Distro Dependency Manager (Debian/Ubuntu/Rocky/RHEL/Alpine)
# ==============================================================================
pkg_ensure_deps() {
  [ "$AUTO_INSTALL" -eq 1 ] || return 0
  local need_fio=0 need_curl=0 need_libaio=0
  local label_list=()

  if ! command -v fio >/dev/null 2>&1; then
    need_fio=1; label_list+=("fio")
  elif command -v dnf >/dev/null 2>&1; then
    # Rocky Linux 9/10 & RHEL 9/10 split libaio into fio-engine-libaio
    if ! fio --enghelp 2>/dev/null | grep -qw 'libaio'; then
      need_libaio=1; label_list+=("fio-engine-libaio")
    fi
  fi

  if ! command -v curl >/dev/null 2>&1; then
    need_curl=1; label_list+=("curl")
  fi

  [ "${#label_list[@]}" -gt 0 ] || return 0

  local sudo_cmd=()
  if [ "$(id -u)" -ne 0 ]; then
    if command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
      sudo_cmd=("sudo" "-n")
    else
      return 0
    fi
  fi

  ui_status "$(tr_msg "Installing dependencies: ${label_list[*]}..." "正在安装依赖: ${label_list[*]}...")"
  if command -v apt-get >/dev/null 2>&1; then
    local apt_pkgs=()
    [ "$need_fio" -eq 1 ] && apt_pkgs+=("fio")
    [ "$need_curl" -eq 1 ] && apt_pkgs+=("curl")
    if [ "${#apt_pkgs[@]}" -gt 0 ]; then
      # Put env AFTER sudo (survives env_reset); suspend Ubuntu 22.04/24.04/26.04 needrestart; wait on dpkg lock
      run_with_timeout 60 "${sudo_cmd[@]}" env DEBIAN_FRONTEND=noninteractive NEEDRESTART_SUSPEND=1 NEEDRESTART_MODE=l \
        apt-get -o DPkg::Lock::Timeout=30 update -qq >/dev/null 2>&1 || true
      run_with_timeout 120 "${sudo_cmd[@]}" env DEBIAN_FRONTEND=noninteractive NEEDRESTART_SUSPEND=1 NEEDRESTART_MODE=l \
        apt-get -o DPkg::Lock::Timeout=30 install -y -qq --no-install-recommends "${apt_pkgs[@]}" >/dev/null 2>&1 || true
    fi
  elif command -v dnf >/dev/null 2>&1; then
    # Install fio & fio-engine-libaio separately from curl (avoids Rocky 9 curl-minimal conflict aborting fio)
    if [ "$need_fio" -eq 1 ]; then
      run_with_timeout 120 "${sudo_cmd[@]}" dnf install -y -q fio >/dev/null 2>&1 || true
      if command -v fio >/dev/null 2>&1 && ! fio --enghelp 2>/dev/null | grep -qw 'libaio'; then
        need_libaio=1
      fi
    fi
    if [ "$need_libaio" -eq 1 ]; then
      run_with_timeout 90 "${sudo_cmd[@]}" dnf install -y -q fio-engine-libaio >/dev/null 2>&1 || true
    fi
    if [ "$need_curl" -eq 1 ]; then
      run_with_timeout 90 "${sudo_cmd[@]}" dnf install -y -q --allowerasing curl >/dev/null 2>&1 || true
    fi
  elif command -v yum >/dev/null 2>&1; then
    local yum_pkgs=()
    [ "$need_fio" -eq 1 ] && yum_pkgs+=("fio")
    [ "$need_curl" -eq 1 ] && yum_pkgs+=("curl")
    [ "${#yum_pkgs[@]}" -gt 0 ] && run_with_timeout 120 "${sudo_cmd[@]}" yum install -y -q "${yum_pkgs[@]}" >/dev/null 2>&1 || true
  elif command -v apk >/dev/null 2>&1; then
    local apk_pkgs=()
    [ "$need_fio" -eq 1 ] && apk_pkgs+=("fio")
    [ "$need_curl" -eq 1 ] && apk_pkgs+=("curl")
    [ "${#apk_pkgs[@]}" -gt 0 ] && run_with_timeout 60 "${sudo_cmd[@]}" apk add --no-cache -q "${apk_pkgs[@]}" >/dev/null 2>&1 || true
  elif command -v pacman >/dev/null 2>&1; then
    local pac_pkgs=()
    [ "$need_fio" -eq 1 ] && pac_pkgs+=("fio")
    [ "$need_curl" -eq 1 ] && pac_pkgs+=("curl")
    [ "${#pac_pkgs[@]}" -gt 0 ] && run_with_timeout 120 "${sudo_cmd[@]}" pacman -Sy --noconfirm --needed "${pac_pkgs[@]}" >/dev/null 2>&1 || true
  elif command -v zypper >/dev/null 2>&1; then
    local zyp_pkgs=()
    [ "$need_fio" -eq 1 ] && zyp_pkgs+=("fio")
    [ "$need_curl" -eq 1 ] && zyp_pkgs+=("curl")
    [ "${#zyp_pkgs[@]}" -gt 0 ] && run_with_timeout 120 "${sudo_cmd[@]}" zypper --non-interactive install -y "${zyp_pkgs[@]}" >/dev/null 2>&1 || true
  fi
  ui_status_clear
}

# ==============================================================================
# MODULE 5: FIO Capability Probe & Official Terse v3 Machine Parser
# ==============================================================================
fio_probe() {
  HAS_FIO=0; FIO_ENG=""; FIO_DIR=1; FIO_TERSE_OK=0; FIO_SEED_OK=0; FIO_FALLOC_OK=0
  command -v fio >/dev/null 2>&1 || return 0

  local probe_file="$WORKDIR/.fio_probe" dmode eng out engines=()
  for dmode in 1 0; do
    # In buffered mode (direct=0), Linux libaio degrades to synchronous blocking I/O,
    # so prefer io_uring -> psync (multi-job) -> libaio
    if [ "$dmode" -eq 1 ]; then
      engines=("libaio" "io_uring" "psync")
    else
      engines=("io_uring" "psync" "libaio")
    fi
    for eng in "${engines[@]}"; do
      if out=$(fio --name=p --filename="$probe_file" --size=64k --bs=4k --rw=write \
          --direct="$dmode" --ioengine="$eng" --minimal --terse-version=3 --eta=never 2>/dev/null); then
        if printf "%s\n" "$out" | awk -F';' '$1=="3" && NF>=87 {ok=1} END{exit !ok}'; then
          HAS_FIO=1; FIO_ENG="$eng"; FIO_DIR="$dmode"; FIO_TERSE_OK=1
          break 2
        fi
      fi
    done
  done

  if [ "$HAS_FIO" -eq 1 ]; then
    if fio --name=p2 --filename="$probe_file" --size=64k --bs=4k --rw=write \
        --direct="$FIO_DIR" --ioengine="$FIO_ENG" --randseed=1 --scramble_buffers=1 \
        --minimal --terse-version=3 --eta=never >/dev/null 2>&1; then
      FIO_SEED_OK=1
    fi
    if fio --name=p3 --filename="$probe_file" --size=64k --bs=4k --rw=write \
        --direct="$FIO_DIR" --ioengine="$FIO_ENG" --fallocate=none \
        --minimal --terse-version=3 --eta=never >/dev/null 2>&1; then
      FIO_FALLOC_OK=1
    fi
  fi
  rm -f "$probe_file"
}

# Parse fio --minimal --terse-version=3 into 19 pipe-delimited fields:
# 1:err 2:r_bw 3:w_bw 4:r_iops 5:w_iops 6:r_avg 7:w_avg 8:r_p99 9:w_p99
# 10:r_kib 11:w_kib 12:r_io_n 13:w_io_n 14:r_ms 15:w_ms 16:r_p99_ms 17:w_p99_ms 18:r_rt 19:w_rt
fio_parse_terse() {
  awk -F';' '
    function fmt_bw(kib) {
      if (kib <= 0) return "-";
      if (kib >= 1048576) return sprintf("%.2f GiB/s", kib / 1048576.0);
      if (kib >= 102400)  return sprintf("%.0f MiB/s", kib / 1024.0);
      if (kib >= 1024)    return sprintf("%.1f MiB/s", kib / 1024.0);
      return sprintf("%.0f KiB/s", kib);
    }
    function fmt_iops(v) {
      if (v <= 0) return "-";
      if (v >= 1000000) return sprintf("%.2fM", v / 1000000.0);
      if (v >= 100000)  return sprintf("%.0fk", v / 1000.0);
      if (v >= 10000)   return sprintf("%.1fk", v / 1000.0);
      if (v >= 1000)    return sprintf("%.2fk", v / 1000.0);
      return sprintf("%.0f", v);
    }
    function fmt_ms(us,   ms) {
      if (us < 0) return "-";
      ms = us / 1000.0;
      if (ms >= 100) return sprintf("%.0f", ms);
      if (ms >= 10)  return sprintf("%.1f", ms);
      return sprintf("%.2f", ms);
    }
    function get_p99(start, end,   k, p) {
      for (k = start; k <= end; k++) {
        if ($k ~ /^99\.0+%=/) {
          split($k, p, "=");
          return p[2] + 0;
        }
      }
      return -1;
    }
    $1 == "3" && NF >= 87 {
      found = 1;
      err = $5 + 0;
      r_kb = $6 + 0; r_bw = $7 + 0; r_io = $8 + 0; r_rt = $9 + 0;
      r_us = ($16 + 0 > 0) ? ($16 + 0) : (($40 + 0 > 0) ? ($40 + 0) : -1);
      r_99 = get_p99(18, 37);

      w_kb = $47 + 0; w_bw = $48 + 0; w_io = $49 + 0; w_rt = $50 + 0;
      w_us = ($57 + 0 > 0) ? ($57 + 0) : (($81 + 0 > 0) ? ($81 + 0) : -1);
      w_99 = get_p99(59, 78);

      has_r = (r_kb > 0 || r_io > 0);
      has_w = (w_kb > 0 || w_io > 0);

      printf "%d|%s|%s|%s|%s|%s|%s|%s|%s|%.0f|%.0f|%.2f|%.2f|%.3f|%.3f|%.3f|%.3f|%.0f|%.0f\n",
        err,
        (has_r ? fmt_bw(r_bw) : "-"),
        (has_w ? fmt_bw(w_bw) : "-"),
        (has_r ? fmt_iops(r_io) : "-"),
        (has_w ? fmt_iops(w_io) : "-"),
        (has_r ? fmt_ms(r_us) : "-"),
        (has_w ? fmt_ms(w_us) : "-"),
        (has_r ? fmt_ms(r_99) : "-"),
        (has_w ? fmt_ms(w_99) : "-"),
        (has_r ? r_bw : -1),
        (has_w ? w_bw : -1),
        (has_r ? r_io : -1),
        (has_w ? w_io : -1),
        (has_r && r_us >= 0 ? r_us / 1000.0 : -1),
        (has_w && w_us >= 0 ? w_us / 1000.0 : -1),
        (has_r && r_99 >= 0 ? r_99 / 1000.0 : -1),
        (has_w && w_99 >= 0 ? w_99 / 1000.0 : -1),
        r_rt, w_rt;
      exit;
    }
    END {
      if (!found) print "1|-|-|-|-|-|-|-|-|-1|-1|-1|-1|-1|-1|-1|-1|0|0";
    }
  '
}

# ==============================================================================
# MODULE 6: System, Hardware, Cgroup v1/v2 & Block Topology Probes
# ==============================================================================
sys_detect_virt() {
  local v="" rc=1
  if command -v systemd-detect-virt >/dev/null 2>&1; then
    v=$(systemd-detect-virt 2>/dev/null); rc=$?
    if [ "$rc" -eq 0 ] && [ -n "$v" ] && [ "$v" != "none" ]; then
      printf "%s" "$v"; return 0
    fi
  fi
  if grep -qi 'microsoft\|wsl' /proc/version 2>/dev/null; then
    printf "wsl"
  elif [ -e /proc/user_beancounters ] && [ ! -d /proc/bc ]; then
    printf "openvz"
  elif [ -f /.dockerenv ]; then
    printf "docker"
  elif [ -f /run/.containerenv ]; then
    printf "podman"
  elif tr '\0' '\n' < /proc/1/environ 2>/dev/null | grep -q '^container=lxc$' || grep -q 'lxc' /proc/1/cgroup 2>/dev/null; then
    printf "lxc"
  else
    local dmi=""
    [ -r /sys/class/dmi/id/product_name ] && dmi=$(cat /sys/class/dmi/id/product_name 2>/dev/null)
    [ -r /sys/class/dmi/id/sys_vendor ] && dmi="$dmi $(cat /sys/class/dmi/id/sys_vendor 2>/dev/null)"
    case "$dmi" in
      *KVM*|*QEMU*) printf "kvm" ;;
      *VMware*) printf "vmware" ;;
      *Microsoft*|*Hyper-V*) printf "hyper-v" ;;
      *VirtualBox*|*innotek*) printf "virtualbox" ;;
      *Xen*) printf "xen" ;;
      *Bochs*) printf "bochs" ;;
      *Google*) printf "gce" ;;
      *Amazon*) printf "aws-nitro" ;;
      *)
        if grep -qw 'hypervisor' /proc/cpuinfo 2>/dev/null; then
          printf "vm"
        else
          printf "bare-metal"
        fi ;;
    esac
  fi
}

sys_detect_cpu() {
  ARCH=$(uname -m 2>/dev/null || echo "unknown")
  CPU_CORES=$(nproc 2>/dev/null || grep -c '^processor' /proc/cpuinfo 2>/dev/null || echo 1)
  CPU_MODEL=""
  CPU_MHZ=""

  if command -v lscpu >/dev/null 2>&1; then
    local lscpu_out
    lscpu_out=$(lscpu 2>/dev/null)
    # Match indented fields from util-linux >= 2.37 (Ubuntu 22.04+, Debian 12+, Rocky 9+)
    CPU_MODEL=$(printf "%s\n" "$lscpu_out" | awk -F: '/^[ \t]*Model name:/ {gsub(/^[ \t]+|[ \t]+$/, "", $2); print $2; exit}')
    [ "$CPU_MODEL" = "-" ] && CPU_MODEL=""
    CPU_MHZ=$(printf "%s\n" "$lscpu_out" | awk -F: '/^[ \t]*CPU (max )?MHz:/ {gsub(/^[ \t]+/, "", $2); printf "%.0f", $2; exit}')
  fi

  if [ -z "$CPU_MODEL" ] && [ -r /proc/cpuinfo ]; then
    CPU_MODEL=$(awk -F: '/^(model name|Hardware|Processor)/ {gsub(/^[ \t]+|[ \t]+$/, "", $2); print $2; exit}' /proc/cpuinfo)
    if [ -z "$CPU_MODEL" ]; then
      local arm_part
      arm_part=$(awk -F: '/^CPU part/ {gsub(/^[ \t]+/, "", $2); print tolower($2); exit}' /proc/cpuinfo)
      case "$arm_part" in
        0xd03) CPU_MODEL="ARM Cortex-A53" ;;
        0xd05) CPU_MODEL="ARM Cortex-A55" ;;
        0xd07) CPU_MODEL="ARM Cortex-A57" ;;
        0xd08) CPU_MODEL="ARM Cortex-A72" ;;
        0xd0b) CPU_MODEL="ARM Cortex-A76" ;;
        0xd0c) CPU_MODEL="ARM Neoverse-N1" ;;
        0xd40) CPU_MODEL="ARM Neoverse-V1" ;;
        0xd49) CPU_MODEL="ARM Neoverse-N2" ;;
        0xac3|0xac4) CPU_MODEL="Ampere Altra" ;;
      esac
    fi
  fi
  CPU_MODEL=$(printf "%s" "$CPU_MODEL" | sed 's/(R)//g; s/(TM)//g; s/ CPU / /g; s/  */ /g; s/^ //; s/ $//')
  [ -z "$CPU_MODEL" ] && CPU_MODEL="Generic $ARCH"

  if [ -z "$CPU_MHZ" ] || [ "$CPU_MHZ" = "0" ]; then
    CPU_MHZ=$(awk -F: '/^cpu MHz/ {printf "%.0f", $2; exit}' /proc/cpuinfo 2>/dev/null)
  fi
  if { [ -z "$CPU_MHZ" ] || [ "$CPU_MHZ" = "0" ]; } && [ -r /sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq ]; then
    CPU_MHZ=$(awk '{printf "%.0f", $1/1000}' /sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq 2>/dev/null)
  fi

  local has_aes
  has_aes=$(awk '/^(flags|Features)/ && /(^|[ \t])aes([ \t]|$)/ {f=1} END {print f+0}' /proc/cpuinfo 2>/dev/null)
  if [ "$has_aes" -eq 1 ]; then
    case "$ARCH" in
      aarch64*|arm*) AES_FLAG="ARM-AES" ;;
      *) AES_FLAG="AES-NI" ;;
    esac
  else
    AES_FLAG="No-AES"
  fi
}

sys_detect_mem() {
  MEM_TOTAL_KB=0
  if [ -r /proc/meminfo ]; then
    local mem_line
    mem_line=$(awk '
      /^MemTotal:/     {mt=$2}
      /^MemAvailable:/ {ma=$2}
      /^MemFree:/      {mf=$2}
      /^Buffers:/      {bf=$2}
      /^Cached:/       {ca=$2}
      /^SReclaimable:/ {sr=$2}
      /^SwapTotal:/    {st=$2}
      END {
        if (ma == 0) ma = mf + bf + ca + sr;
        printf "%.0f|%.1f GB|%.1f GB|%.1f GB", mt, mt/1048576, ma/1048576, st/1048576;
      }
    ' /proc/meminfo)
    IFS='|' read -r MEM_TOTAL_KB MEM_TOTAL MEM_AVAIL SWAP_TOTAL <<< "$mem_line"
  else
    MEM_TOTAL="N/A"; MEM_AVAIL="N/A"; SWAP_TOTAL="N/A"
  fi
}

sys_detect_cgroups() {
  CG_INFO=""
  local f
  if [ -f /sys/fs/cgroup/cgroup.controllers ]; then
    # Cgroup v2 (Ubuntu 22.04+, Debian 11+, Rocky Linux 9+)
    local cg_rel cg_dir="/sys/fs/cgroup"
    cg_rel=$(awk -F: '$1=="0" {print $3; exit}' /proc/self/cgroup 2>/dev/null)
    [ -n "$cg_rel" ] && [ -d "/sys/fs/cgroup${cg_rel}" ] && cg_dir="/sys/fs/cgroup${cg_rel}"

    for f in "${cg_dir}/cpu.max" "/sys/fs/cgroup/cpu.max"; do
      if [ -r "$f" ]; then
        local q p cap_cores
        read -r q p < "$f" 2>/dev/null
        if [[ "$q" =~ ^[0-9]+$ ]] && [[ "$p" =~ ^[0-9]+$ ]] && [ "$p" -gt 0 ]; then
          cap_cores=$(awk -v q="$q" -v p="$p" -v c="$CPU_CORES" 'BEGIN { v=q/p; if (v < c - 0.05) printf "%.1f", v }')
          if [ -n "$cap_cores" ]; then
            CG_INFO="${CG_INFO} | CPU-Cap:${cap_cores}c"
            break
          fi
        fi
      fi
    done

    for f in "${cg_dir}/memory.max" "/sys/fs/cgroup/memory.max"; do
      if [ -r "$f" ] && [ "${MEM_TOTAL_KB:-0}" -gt 0 ]; then
        local cm
        cm=$(cat "$f" 2>/dev/null)
        if [[ "$cm" =~ ^[0-9]+$ ]] && [ "$cm" -lt $((MEM_TOTAL_KB * 1024)) ]; then
          CG_INFO="${CG_INFO} | RAM-Cap:$((cm / 1048576))M"
          break
        fi
      fi
    done

    for f in "${cg_dir}/io.max" "/sys/fs/cgroup/io.max"; do
      if [ -r "$f" ]; then
        if awk 'NF>1 && /[rw](bps|iops)=[0-9]/ {f=1} END{exit !f}' "$f" 2>/dev/null; then
          CG_INFO="${CG_INFO} | IO-Cap:Yes"
          break
        fi
      fi
    done
  else
    # Cgroup v1 with nested slice resolution (Rocky Linux 8, older Docker/LXC)
    local v1_cpu_rel v1_mem_rel v1_blk_rel
    local cpu_dir="/sys/fs/cgroup/cpu" mem_dir="/sys/fs/cgroup/memory" blk_dir="/sys/fs/cgroup/blkio"
    v1_cpu_rel=$(awk -F: '$2 ~ /(^|,)cpu(,|$)/ {print $3; exit}' /proc/self/cgroup 2>/dev/null)
    v1_mem_rel=$(awk -F: '$2 ~ /(^|,)memory(,|$)/ {print $3; exit}' /proc/self/cgroup 2>/dev/null)
    v1_blk_rel=$(awk -F: '$2 ~ /(^|,)blkio(,|$)/ {print $3; exit}' /proc/self/cgroup 2>/dev/null)
    [ -n "$v1_cpu_rel" ] && [ -d "${cpu_dir}${v1_cpu_rel}" ] && cpu_dir="${cpu_dir}${v1_cpu_rel}"
    [ -n "$v1_mem_rel" ] && [ -d "${mem_dir}${v1_mem_rel}" ] && mem_dir="${mem_dir}${v1_mem_rel}"
    [ -n "$v1_blk_rel" ] && [ -d "${blk_dir}${v1_blk_rel}" ] && blk_dir="${blk_dir}${v1_blk_rel}"

    local d
    for d in "$cpu_dir" "/sys/fs/cgroup/cpu"; do
      if [ -r "${d}/cpu.cfs_quota_us" ] && [ -r "${d}/cpu.cfs_period_us" ]; then
        local q1 p1 cap1
        q1=$(cat "${d}/cpu.cfs_quota_us" 2>/dev/null)
        p1=$(cat "${d}/cpu.cfs_period_us" 2>/dev/null)
        if [[ "$q1" =~ ^[0-9]+$ ]] && [ "$q1" -gt 0 ] && [[ "$p1" =~ ^[0-9]+$ ]] && [ "$p1" -gt 0 ]; then
          cap1=$(awk -v q="$q1" -v p="$p1" -v c="$CPU_CORES" 'BEGIN { v=q/p; if (v < c - 0.05) printf "%.1f", v }')
          if [ -n "$cap1" ]; then
            CG_INFO="${CG_INFO} | CPU-Cap:${cap1}c"
            break
          fi
        fi
      fi
    done

    for d in "$mem_dir" "/sys/fs/cgroup/memory"; do
      if [ -r "${d}/memory.limit_in_bytes" ] && [ "${MEM_TOTAL_KB:-0}" -gt 0 ]; then
        local cm1
        cm1=$(cat "${d}/memory.limit_in_bytes" 2>/dev/null)
        if [[ "$cm1" =~ ^[0-9]+$ ]] && [ "$cm1" -lt 1125899906842624 ] && [ "$cm1" -lt $((MEM_TOTAL_KB * 1024)) ]; then
          CG_INFO="${CG_INFO} | RAM-Cap:$((cm1 / 1048576))M"
          break
        fi
      fi
    done

    for d in "$blk_dir" "/sys/fs/cgroup/blkio"; do
      if [ -r "${d}/blkio.throttle.write_bps_device" ] && [ -s "${d}/blkio.throttle.write_bps_device" ]; then
        CG_INFO="${CG_INFO} | IO-Cap:Yes"
        break
      fi
    done
  fi
}

sys_strip_part_name() {
  local b="$1" t
  if [ -d "/sys/block/$b" ]; then printf "%s" "$b"; return 0; fi
  case "$b" in
    nvme*p[0-9]*)   t="${b%p[0-9]*}" ;;
    mmcblk*p[0-9]*) t="${b%p[0-9]*}" ;;
    loop*p[0-9]*)   t="${b%p[0-9]*}" ;;
    *[0-9])         t=$(printf "%s" "$b" | sed 's/[0-9]*$//') ;;
    *)              t="$b" ;;
  esac
  [ -d "/sys/block/$t" ] && printf "%s" "$t" || printf "%s" "$b"
}

sys_detect_disk() {
  # Handles partitions, NVMe, Btrfs subvols ([/@...]), Rocky/RHEL LVM, LUKS, MDRAID, ZFS
  local src="${1%%\[*}" ft="$2" real_src="" base="" depth=0 slave=""
  DISK_BASE=""; DISK_ROTA="-1"; DISK_SCHED="none"; DISK_DISCARD="N/A"; DISK_QUEUE_STR="N/A"

  if [ "$ft" = "zfs" ] && [[ "$src" != /dev/* ]]; then
    DISK_QUEUE_STR="ZFS Pool (${src%%/*})"
    return 0
  fi

  if [ -e "$src" ]; then
    real_src=$(readlink -f "$src" 2>/dev/null || printf "%s" "$src")
  else
    real_src="$src"
  fi

  # -r (raw) strips ASCII tree prefixes like `└─` / `|-`
  if command -v lsblk >/dev/null 2>&1 && [ -b "$real_src" ]; then
    base=$(lsblk -srno NAME,TYPE "$real_src" 2>/dev/null | awk '$2=="disk" {print $1; exit}')
  fi

  if [ -z "$base" ] || [ ! -d "/sys/block/$base" ]; then
    base=$(printf "%s" "$real_src" | awk '{gsub("^/dev/", ""); print}')
    base=$(sys_strip_part_name "$base")
    while [ "$depth" -lt 6 ] && [ -d "/sys/block/$base/slaves" ]; do
      slave=$(ls "/sys/block/$base/slaves" 2>/dev/null | head -n1)
      [ -n "$slave" ] || break
      base=$(sys_strip_part_name "$slave")
      depth=$((depth + 1))
    done
  fi

  if [ -n "$base" ] && [ -r "/sys/block/$base/queue/rotational" ]; then
    DISK_BASE="$base"
    DISK_ROTA=$(cat "/sys/block/$base/queue/rotational" 2>/dev/null)
    DISK_SCHED=$(awk '{
      for (i=1; i<=NF; i++) if ($i ~ /^\[.*\]$/) { print substr($i, 2, length($i) - 2); exit }
      print $1; exit
    }' "/sys/block/$base/queue/scheduler" 2>/dev/null)
    [ -z "$DISK_SCHED" ] && DISK_SCHED="none"

    if [ -r "/sys/block/$base/queue/discard_max_bytes" ]; then
      local dmax
      dmax=$(cat "/sys/block/$base/queue/discard_max_bytes" 2>/dev/null)
      if [[ "$dmax" =~ ^[0-9]+$ ]] && [ "$dmax" -gt 0 ]; then
        DISK_DISCARD="TRIM:On"
      else
        DISK_DISCARD="TRIM:Off"
      fi
    fi

    local media_tag
    [ "$DISK_ROTA" = "1" ] && media_tag="rotational=1" || media_tag="SSD/NVMe"
    DISK_QUEUE_STR="${DISK_BASE} (${media_tag} / ${DISK_SCHED} / ${DISK_DISCARD})"
  fi
}

sys_print_overview() {
  local os_name virt_type balloon ksm_stat ksm_text df_src df_cap inode_info
  local tcp_cc tcp_qd c1 c2 cpu_freq_str=""

  os_name=$(awk -F= '/^PRETTY_NAME=/{gsub(/"/,"",$2); print $2; exit}' /etc/os-release 2>/dev/null || uname -s)
  virt_type=$(sys_detect_virt)
  sys_detect_cpu
  sys_detect_mem
  sys_detect_cgroups

  if grep -qw 'virtio_balloon' /proc/modules 2>/dev/null || [ -d /sys/bus/virtio/drivers/virtio_balloon ]; then
    balloon="Balloon:Yes"
  else
    balloon="Balloon:No"
  fi
  ksm_stat=$([ -r /sys/kernel/mm/ksm/run ] && cat /sys/kernel/mm/ksm/run 2>/dev/null || echo "0")
  [ "$ksm_stat" = "1" ] && ksm_text="KSM:On" || ksm_text="KSM:Off"

  if command -v findmnt >/dev/null 2>&1; then
    df_src=$(findmnt -no SOURCE --target "$WORKDIR" 2>/dev/null | head -n1)
  fi
  [ -z "$df_src" ] && df_src=$(df -P "$WORKDIR" 2>/dev/null | awk 'NR==2 {print $1}')
  df_cap=$(df -Ph "$WORKDIR" 2>/dev/null | awk 'NR==2 && NF>=5 {print $4 " Free / " $2 " Total (" $5 ")"}')
  [ -z "$df_cap" ] && df_cap=$(df -Pk "$WORKDIR" 2>/dev/null | awk 'NR==2 {printf "%.1fG Free / %.1fG Total (%s)", $4/1048576, $2/1048576, $5}')
  inode_info=$(df -Pi "$WORKDIR" 2>/dev/null | awk 'NR==2 && NF>=5 {if (($2+0)==0) print "Dynamic"; else print $4 " Free (" $5 ")"}')
  [ -z "$inode_info" ] && inode_info="N/A"
  sys_detect_disk "$df_src" "$WORK_FSTYPE"

  tcp_cc=$(cat /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null || echo "N/A")
  tcp_qd=$(cat /proc/sys/net/core/default_qdisc 2>/dev/null || echo "N/A")
  c1=$(cpu_read_stat); sleep 1; c2=$(cpu_read_stat)
  IDLE_WAIT=$(cpu_calc_pct "$c1" "$c2" 1)
  IDLE_ST=$(cpu_calc_pct "$c1" "$c2" 2)

  [ -n "$CPU_MHZ" ] && [ "$CPU_MHZ" != "0" ] && cpu_freq_str=" @ ${CPU_MHZ}MHz"

  ui_kv "$(tr_msg "CPU Model" "CPU 规格")" "${CPU_MODEL} (${YELLOW}${CPU_CORES} vCPU${cpu_freq_str}, ${ARCH}${NC}, ${GREEN}${AES_FLAG}${NC})" "$CYAN"
  ui_kv "$(tr_msg "OS / Virt" "系统 / 虚拟化")" "${os_name} (${YELLOW}${virt_type} / $(uname -r | cut -d- -f1)${NC})" "$CYAN"
  ui_kv "$(tr_msg "Memory / Swap" "内存 / Swap")" "${MEM_TOTAL} (${MEM_AVAIL} Free) | Swap: ${SWAP_TOTAL}" "$CYAN"
  ui_kv "$(tr_msg "Oversell Hints" "超开特征检测")" "${balloon} | ${ksm_text}${CG_INFO}" "$GREEN"
  ui_kv "$(tr_msg "Disk Space" "磁盘可用空间")" "${df_cap}  [${df_src} (${WORK_FSTYPE:-unknown})]" "$YELLOW"
  ui_kv "$(tr_msg "Inodes / Queue" "Inode / 队列")" "${inode_info} | ${DISK_QUEUE_STR}" "$CYAN"
  ui_kv "$(tr_msg "TCP / Idle Load" "TCP / 空载监控")" "${tcp_cc} + ${tcp_qd} | IOwait:${IDLE_WAIT}% Steal:${IDLE_ST}%" "$CYAN"
  ui_hr
}

# ==============================================================================
# MODULE 7: Storage Audit Benchmarks (Sequential, Small-File, FIO Matrix)
# ==============================================================================
bench_sustained_seq() {
  PREFILLED_FILE=""; SEQ_TL_AVG="-1"; CLIFF_STATE="none"; PK_W="0.0"; PK_S="0.0"

  local avail_mib max_safe_gb
  avail_mib=$(df -Pk "$WORKDIR" 2>/dev/null | awk 'NR==2 {printf "%.0f", $4 / 1024}')
  avail_mib=${avail_mib:-0}
  max_safe_gb=$(( (avail_mib - 2048) / 1024 ))

  if [ "$max_safe_gb" -lt 2 ]; then
    ui_kv "$(tr_msg "Sequential Test" "持续大文件测试")" \
      "$(tr_msg "Skipped (Free space < 4 GiB: ${avail_mib} MiB)" "已跳过 (可用空间不足 4 GiB: ${avail_mib} MiB)")" "$YELLOW"
    ui_hr
    return 0
  fi

  local actual_gb=$TEST_GB capped=0
  if [ "$actual_gb" -gt "$max_safe_gb" ]; then
    actual_gb=$max_safe_gb
    capped=1
  fi

  local use_fio_seq=0 seq_tag=""
  local dd_wflags=() dd_rflags=() dd_mode="BUFFERED"
  if [ "$HAS_FIO" -eq 1 ] && [ "$FIO_TERSE_OK" -eq 1 ]; then
    use_fio_seq=1
    if [ "$FIO_DIR" -eq 1 ]; then
      seq_tag="O_DIRECT+fsync / RandomData"
    else
      seq_tag="Buffered+fsync / RandomData"
    fi
  else
    if dd if=/dev/zero of="$WORKDIR/.probe" bs=4096 count=1 oflag=direct conv=fdatasync >/dev/null 2>&1; then
      dd_wflags=("oflag=direct" "conv=fdatasync"); dd_mode="O_DIRECT+FDATASYNC"
    elif dd if=/dev/zero of="$WORKDIR/.probe" bs=4096 count=1 oflag=direct >/dev/null 2>&1; then
      dd_wflags=("oflag=direct"); dd_mode="O_DIRECT"
    elif dd if=/dev/zero of="$WORKDIR/.probe" bs=4096 count=1 conv=fdatasync >/dev/null 2>&1; then
      dd_wflags=("conv=fdatasync"); dd_mode="FDATASYNC"
    elif dd if=/dev/zero of="$WORKDIR/.probe" bs=4096 count=1 conv=fsync >/dev/null 2>&1; then
      dd_wflags=("conv=fsync"); dd_mode="FSYNC"
    fi
    if dd if="$WORKDIR/.probe" of=/dev/null bs=4096 count=1 iflag=direct >/dev/null 2>&1; then
      dd_rflags=("iflag=direct")
    fi
    rm -f "$WORKDIR/.probe"
    seq_tag="${dd_mode} / ZeroFill-Fallback"
  fi

  printf " %s[%s]%s %s x 1GiB Write + Read (%s%s%s)\n" \
    "$BOLD" "$(tr_msg "Sustained Sequential Test" "持续大文件防缓存悬崖测试")" "$NC" \
    "$actual_gb" "$YELLOW" "$seq_tag" "$NC"
  if [ "$capped" -eq 1 ]; then
    printf " %s%s%s\n" "$DIM" "$(tr_msg "Note: capped from ${TEST_GB}G to ${actual_gb}G to preserve 2 GiB free headroom." "提示: 为保留 2 GiB 安全剩余空间，写入规模已由 ${TEST_GB}G 自动调整为 ${actual_gb}G。")" "$NC"
  fi
  if [ "$use_fio_seq" -eq 0 ]; then
    printf " %s%s%s\n" "$DIM" "$(tr_msg "Note: fio unavailable; /dev/zero fallback may inflate on ZFS/Ceph compression." "提示: 未检测到 fio，降级 /dev/zero 写入（在 ZFS/Ceph 压缩存储上可能虚高）。")" "$NC"
  fi
  ui_seq_row \
    "$(tr_msg "Chunk" "进度")" \
    "$(tr_msg "Write Speed" "写入速度")" \
    "IOwait" "Steal" \
    "$(tr_msg "Cumulative" "累计均速")" "" "" ""
  ui_hr

  local sum_ms=0 min_spd="999999" max_spd="0"
  local chunk_ms=()
  local i c1 c2 t1 t2 dms spd avg iw st write_ok=1 written_chunks=0
  local fio_seq_opts=()
  [ "$FIO_FALLOC_OK" -eq 1 ] && fio_seq_opts+=("--fallocate=none")

  for ((i = 1; i <= actual_gb; i++)); do
    c1=$(cpu_read_stat); t1=$(time_now_ms)
    dms=0
    if [ "$use_fio_seq" -eq 1 ]; then
      local seed_opts=() f_raw f_err f_wrt
      [ "$FIO_SEED_OK" -eq 1 ] && seed_opts=("--randseed=${i}" "--scramble_buffers=1")
      f_raw=$(fio --name="sqw_${i}" --filename="$WORKDIR/chunk_${i}.bin" --size=1G --bs=1M --rw=write \
        --direct="$FIO_DIR" --ioengine="$FIO_ENG" --iodepth=1 --numjobs=1 --end_fsync=1 \
        "${fio_seq_opts[@]}" "${seed_opts[@]}" --group_reporting --minimal --terse-version=3 --eta=never 2>/dev/null | fio_parse_terse)
      t2=$(time_now_ms); c2=$(cpu_read_stat)
      IFS='|' read -r f_err _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ f_wrt <<< "$f_raw"
      if [ "${f_err:-1}" -ne 0 ] || [ ! -s "$WORKDIR/chunk_${i}.bin" ]; then
        write_ok=0
        printf " %02d GiB    %sFailed (Write Error / Disk Full)%s\n" "$i" "$RED" "$NC"
        break
      fi
      if [ "${f_wrt:-0}" -gt 0 ]; then dms="$f_wrt"; else dms=$((t2 - t1)); fi
    else
      if ! dd if=/dev/zero of="$WORKDIR/chunk_${i}.bin" bs=1M count=1024 "${dd_wflags[@]}" >/dev/null 2>&1; then
        write_ok=0
        printf " %02d GiB    %sFailed (Write Error / Disk Full)%s\n" "$i" "$RED" "$NC"
        break
      fi
      [ "$dd_mode" = "BUFFERED" ] && sync
      t2=$(time_now_ms); c2=$(cpu_read_stat)
      dms=$((t2 - t1))
    fi

    [ "$dms" -le 0 ] && dms=1
    written_chunks=$i
    chunk_ms[$i]=$dms
    sum_ms=$((sum_ms + dms))

    spd=$(awk -v d="$dms" 'BEGIN { printf "%.1f", 1024000.0 / d }')
    avg=$(awk -v n="$i" -v s="$sum_ms" 'BEGIN { printf "%.1f", (n * 1024000.0) / s }')
    min_spd=$(awk -v a="$min_spd" -v b="$spd" 'BEGIN { print (b+0 < a+0) ? b : a }')
    max_spd=$(awk -v a="$max_spd" -v b="$spd" 'BEGIN { print (b+0 > a+0) ? b : a }')
    iw=$(cpu_calc_pct "$c1" "$c2" 1); st=$(cpu_calc_pct "$c1" "$c2" 2)
    PK_W=$(awk -v a="$PK_W" -v b="$iw" 'BEGIN { print (b+0 > a+0) ? b : a }')
    PK_S=$(awk -v a="$PK_S" -v b="$st" 'BEGIN { print (b+0 > a+0) ? b : a }')

    ui_seq_row "$(printf '%02d GiB' "$i")" "${spd} MiB/s" "${iw}%" "${st}%" "${avg} MiB/s" "$CYAN" "$YELLOW" "$GREEN"
  done

  if [ "$written_chunks" -ge 1 ]; then
    ui_hr
    local w_avg
    w_avg=$(awk -v n="$written_chunks" -v s="$sum_ms" 'BEGIN { printf "%.1f", (n * 1024000.0) / s }')

    if [ "$written_chunks" -ge 4 ]; then
      local f2_ms=$(( chunk_ms[1] + chunk_ms[2] ))
      local tail_cnt=$(( (written_chunks * 35 + 99) / 100 ))
      [ "$tail_cnt" -lt 2 ] && tail_cnt=2
      local tail_start=$(( written_chunks - tail_cnt + 1 ))
      local tl_ms=0 k
      for ((k = tail_start; k <= written_chunks; k++)); do
        tl_ms=$((tl_ms + chunk_ms[k]))
      done
      local f2_avg tl_avg cliff_tag
      f2_avg=$(awk -v s="$f2_ms" 'BEGIN { printf "%.1f", (2 * 1024000.0) / s }')
      tl_avg=$(awk -v n="$tail_cnt" -v s="$tl_ms" 'BEGIN { printf "%.1f", (n * 1024000.0) / s }')
      SEQ_TL_AVG="$tl_avg"

      CLIFF_STATE=$(awk -v f="$f2_avg" -v t="$tl_avg" -v mn="$min_spd" -v mx="$max_spd" 'BEGIN {
        if ((f > 0 && t < f * 0.60) || (mx > 0 && t < mx * 0.50)) print "cliff";
        else if (mx > 0 && mn < mx * 0.45) print "throttled";
        else print "steady";
      }')
      case "$CLIFF_STATE" in
        cliff)     cliff_tag="${RED}[Cache Cliff]${NC}" ;;
        throttled) cliff_tag="${YELLOW}[Throttled/Jitter]${NC}" ;;
        *)         cliff_tag="${GREEN}[Steady]${NC}" ;;
      esac

      ui_kv "$(tr_msg "Sustained Write Avg" "持续写入均速")" \
        "${w_avg} MiB/s  ($(tr_msg "First 2G" "前2G"): ${f2_avg} -> $(tr_msg "Tail ${tail_cnt}G" "稳态后${tail_cnt}G"): ${GREEN}${tl_avg} MiB/s${NC}) ${cliff_tag}" "$YELLOW"
    else
      SEQ_TL_AVG="$w_avg"
      CLIFF_STATE="steady"
      ui_kv "$(tr_msg "Sustained Write Avg" "持续写入均速")" "${w_avg} MiB/s  (Min: ${min_spd} / Peak: ${max_spd})" "$YELLOW"
    fi
    ui_kv "$(tr_msg "Peak Host Load" "高压并发负载")" "Peak IOwait: ${YELLOW}${PK_W}%${NC}  |  Peak CPU Steal: ${GREEN}${PK_S}%${NC}" ""

    if [ "$write_ok" -eq 1 ]; then
      local r_cnt=$written_chunks r_tag
      [ "$r_cnt" -gt 4 ] && r_cnt=4
      local cr1 tr1 cr2 tr2 r_dms=0 r_ok=1

      if [ "$use_fio_seq" -eq 1 ]; then
        [ "$FIO_DIR" -eq 1 ] && r_tag="O_DIRECT" || r_tag="$(tr_msg "Buffered" "缓存读")"
        ui_status "$(tr_msg "Testing ${r_cnt} GiB cold read (${r_tag})..." "正在测试 ${r_cnt} GiB 冷数据读取 (${r_tag})...")"
        cr1=$(cpu_read_stat); tr1=$(time_now_ms)
        for ((i = 1; i <= r_cnt; i++)); do
          local r_raw r_err r_rt
          r_raw=$(fio --name="sqr_${i}" --filename="$WORKDIR/chunk_${i}.bin" --size=1G --bs=1M --rw=read \
            --direct="$FIO_DIR" --ioengine="$FIO_ENG" --iodepth=1 --numjobs=1 --invalidate=1 \
            --group_reporting --minimal --terse-version=3 --eta=never 2>/dev/null | fio_parse_terse)
          IFS='|' read -r r_err _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ r_rt _ <<< "$r_raw"
          if [ "${r_err:-1}" -ne 0 ]; then r_ok=0; break; fi
          r_dms=$((r_dms + ${r_rt:-0}))
        done
        tr2=$(time_now_ms); cr2=$(cpu_read_stat)
        [ "$r_dms" -le 0 ] && r_dms=$((tr2 - tr1))
      else
        [ "${#dd_rflags[@]}" -gt 0 ] && r_tag="O_DIRECT" || r_tag="$(tr_msg "PageCache" "页缓存")"
        ui_status "$(tr_msg "Testing ${r_cnt} GiB read (${r_tag})..." "正在测试 ${r_cnt} GiB 读取 (${r_tag})...")"
        cr1=$(cpu_read_stat); tr1=$(time_now_ms)
        for ((i = 1; i <= r_cnt; i++)); do
          if ! dd if="$WORKDIR/chunk_${i}.bin" of=/dev/null bs=1M "${dd_rflags[@]}" >/dev/null 2>&1; then
            r_ok=0; break
          fi
        done
        tr2=$(time_now_ms); cr2=$(cpu_read_stat)
        r_dms=$((tr2 - tr1))
      fi
      ui_status_clear

      if [ "$r_ok" -eq 1 ]; then
        [ "$r_dms" -le 0 ] && r_dms=1
        local r_avg
        r_avg=$(awk -v n="$r_cnt" -v d="$r_dms" 'BEGIN { printf "%.1f", (n * 1024000.0) / d }')
        ui_kv "$(tr_msg "Read (${r_cnt}G, ${r_tag})" "读取速度(${r_cnt}G/${r_tag})")" \
          "${r_avg} MiB/s  (IOwait: $(cpu_calc_pct "$cr1" "$cr2" 1)% | Steal: $(cpu_calc_pct "$cr1" "$cr2" 2)%)" "$CYAN"
      else
        ui_kv "$(tr_msg "Read Test" "读取测试")" "Failed" "$RED"
      fi
    fi
  fi

  # Retain 1 cold, untouched pre-filled random 1 GiB chunk for FIO Matrix (eliminates unwritten-extent cheating)
  if [ "$use_fio_seq" -eq 1 ] && [ "$write_ok" -eq 1 ] && [ "$written_chunks" -ge 1 ]; then
    local keep_idx=1
    [ "$written_chunks" -ge 5 ] && keep_idx=5
    if [ -f "$WORKDIR/chunk_${keep_idx}.bin" ]; then
      mv "$WORKDIR/chunk_${keep_idx}.bin" "$WORKDIR/fio_cold.bin" 2>/dev/null && PREFILLED_FILE="$WORKDIR/fio_cold.bin"
    fi
  fi
  rm -f "$WORKDIR"/chunk_*.bin
  sync -f "$WORKDIR" 2>/dev/null || sync
  ui_hr
}

bench_small_files() {
  local total_inodes free_inodes
  total_inodes=$(df -Pi "$WORKDIR" 2>/dev/null | awk 'NR==2 && NF>=5 {print $2+0}')
  free_inodes=$(df -Pi "$WORKDIR" 2>/dev/null | awk 'NR==2 && NF>=5 {print $4+0}')

  if [ -n "$total_inodes" ] && [ "$total_inodes" -gt 0 ] && [ "${free_inodes:-0}" -le $((SMALL_FILES + 500)) ]; then
    ui_kv "$(tr_msg "4K Small Files" "4K小文件测试")" \
      "$(tr_msg "Skipped (Low free inodes: ${free_inodes})" "已跳过 (剩余 Inode 不足: ${free_inodes})")" "$YELLOW"
    return 0
  fi

  local sm_dir="$WORKDIR/smallfiles" t_sf1 t_sf2 t_rm1 t_rm2 sf_ok=1
  mkdir -p "$sm_dir"
  ui_status "$(tr_msg "Testing ${SMALL_FILES} x 4KB small-file create/sync/delete..." "正在测试 ${SMALL_FILES} 个 4KB 小文件读写...")"
  t_sf1=$(time_now_ms)
  if ! awk -v n="$SMALL_FILES" -v dir="$sm_dir" 'BEGIN {
    s = "";
    chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    for (k = 1; k <= 64; k++) {
      p = ((k * 17) % 64) + 1;
      s = s substr(chars, p) substr(chars, 1, p - 1);
    }
    for (i = 1; i <= n; i++) {
      f = dir "/f_" i ".dat";
      printf "%06d%s\n", i, substr(s, 1, 4089) > f;
      close(f);
    }
  }' 2>/dev/null; then
    sf_ok=0
  fi
  sync -f "$sm_dir" 2>/dev/null || sync
  t_sf2=$(time_now_ms)
  t_rm1=$(time_now_ms); rm -rf "$sm_dir"; sync -f "$WORKDIR" 2>/dev/null || sync; t_rm2=$(time_now_ms)
  ui_status_clear

  if [ "$sf_ok" -eq 1 ]; then
    local sf_c sf_r sf_d
    sf_c=$(awk -v a="$t_sf1" -v b="$t_sf2" 'BEGIN { d=(b-a)/1000.0; printf "%.2f", (d<=0?0.01:d) }')
    sf_r=$(awk -v n="$SMALL_FILES" -v d="$sf_c" 'BEGIN { printf "%.0f", n/d }')
    sf_d=$(awk -v a="$t_rm1" -v b="$t_rm2" 'BEGIN { d=(b-a)/1000.0; printf "%.2f", (d<=0?0.01:d) }')
    ui_kv "$(tr_msg "4K Files (${SMALL_FILES})" "4K小文件(${SMALL_FILES}个)")" \
      "$(tr_msg "Create+sync" "创建+sync"): ${GREEN}${sf_c}s${NC} (${sf_r} files/s) | $(tr_msg "Delete" "删除"): ${GREEN}${sf_d}s${NC}" ""
  else
    ui_kv "$(tr_msg "4K Small Files" "4K小文件测试")" "Failed (Write/Quota Error)" "$RED"
  fi
}

bench_fio_matrix() {
  FIO_RAN=0; FIO_ERR_CNT=0
  R4_IO_N="-1"; W4_IO_N="-1"; R4_LT_N="-1"; W4_LT_N="-1"; R4_P99_N="-1"; W4_P99_N="-1"
  R4Q_IO_N="-1"; W4Q_IO_N="-1"; R4Q_LT_N="-1"; W4Q_LT_N="-1"; R4Q_P99_N="-1"; W4Q_P99_N="-1"

  if [ "$HAS_FIO" -ne 1 ] || [ "$FIO_TERSE_OK" -ne 1 ]; then
    rm -f "$PREFILLED_FILE" 2>/dev/null || true
    ui_kv "FIO Benchmark" "$(tr_msg "Not installed (install fio for random I/O & p99 latency matrix)" "未安装 fio (跳过随机 IOPS / p99 尾延迟测试)")" "$YELLOW"
    return 0
  fi

  local avail_mib fio_file="" fio_sz=""
  avail_mib=$(df -Pk "$WORKDIR" 2>/dev/null | awk 'NR==2 {printf "%.0f", $4 / 1024}')
  avail_mib=${avail_mib:-0}

  if [ -n "$PREFILLED_FILE" ] && [ -f "$PREFILLED_FILE" ]; then
    fio_file="$PREFILLED_FILE"
    fio_sz="1G"
  elif [ "$avail_mib" -ge 600 ]; then
    fio_file="$WORKDIR/fio_work.bin"
    [ "$avail_mib" -ge 1400 ] && fio_sz="512M" || fio_sz="256M"
    ui_status "$(tr_msg "[FIO Prep] Pre-filling ${fio_sz} real random blocks (anti-sparse)..." "[FIO 预热] 正在填满 ${fio_sz} 随机数据块 (防止未写区段作弊)...")"
    local prep_opts=()
    [ "$FIO_FALLOC_OK" -eq 1 ] && prep_opts+=("--fallocate=none")
    [ "$FIO_SEED_OK" -eq 1 ] && prep_opts+=("--randseed=42" "--scramble_buffers=1")
    if ! fio --name=prep --filename="$fio_file" --size="$fio_sz" --bs=1M --rw=write \
        --direct="$FIO_DIR" --ioengine="$FIO_ENG" --iodepth=1 --numjobs=1 --end_fsync=1 \
        "${prep_opts[@]}" --eta=never >/dev/null 2>&1; then
      rm -f "$fio_file"; fio_file=""
    fi
    ui_status_clear
  fi

  if [ -z "$fio_file" ] || [ ! -s "$fio_file" ]; then
    rm -f "$PREFILLED_FILE" 2>/dev/null || true
    ui_kv "FIO Benchmark" "$(tr_msg "Skipped (Free space < 600 MiB or prep error)" "已跳过 (剩余空间不足 600 MiB 或预热失败)")" "$YELLOW"
    return 0
  fi

  local seq_rt=10 rnd_rt=15 ramp=2
  [ "$FAST_MODE" -eq 1 ] && { seq_rt=8; rnd_rt=10; }

  local fio_common=("--filename=$fio_file" "--size=$fio_sz" "--direct=$FIO_DIR" "--ioengine=$FIO_ENG" \
    "--invalidate=1" "--overwrite=1" "--time_based" "--ramp_time=$ramp" \
    "--group_reporting" "--minimal" "--terse-version=3" "--eta=never")
  [ "$FIO_DIR" -eq 0 ] && fio_common+=("--end_fsync=1")
  [ "$FIO_SEED_OK" -eq 1 ] && fio_common+=("--scramble_buffers=1")

  local dir_short="O_DIRECT" mode_tag="O_DIRECT/${FIO_ENG}"
  if [ "$FIO_DIR" -eq 0 ]; then
    dir_short="Buffered"
    mode_tag="Buffered/${FIO_ENG}"
  fi

  # True async queuing vs multi-job concurrency (psync or buffered libaio)
  local mix_label="256K Mix(QD4)" mix_conc=("--iodepth=4" "--numjobs=1")
  local q32_label="4K Rand(QD32)" q32_conc=("--iodepth=32" "--numjobs=1")
  if [ "$FIO_ENG" = "psync" ] || { [ "$FIO_ENG" = "libaio" ] && [ "$FIO_DIR" -eq 0 ]; }; then
    mix_label="256K Mix (4T)" mix_conc=("--iodepth=1" "--numjobs=4")
    q32_label="4K Rand (8T)"  q32_conc=("--iodepth=1" "--numjobs=8")
  fi

  local raw_4 raw_4q raw_m raw_r raw_w
  # Execute coldest 4K QD1 FIRST for purest uncached latency measurement
  ui_status "[FIO 1/5] 4K RandRW QD1 Latency (${rnd_rt}s, ${mode_tag})..."
  raw_4=$(fio --name=r4 --bs=4k --rw=randrw --rwmixread=50 --iodepth=1 --numjobs=1 \
    --norandommap --randrepeat=0 --runtime="$rnd_rt" "${fio_common[@]}" 2>/dev/null | fio_parse_terse)

  ui_status "[FIO 2/5] ${q32_label} IOPS Ceiling (${rnd_rt}s, ${mode_tag})..."
  raw_4q=$(fio --name=r4q --bs=4k --rw=randrw --rwmixread=50 "${q32_conc[@]}" \
    --norandommap --randrepeat=0 --runtime="$rnd_rt" "${fio_common[@]}" 2>/dev/null | fio_parse_terse)

  ui_status "[FIO 3/5] ${mix_label} 70R/30W (${rnd_rt}s, ${mode_tag})..."
  raw_m=$(fio --name=mx --bs=256k --rw=rw --rwmixread=70 "${mix_conc[@]}" \
    --runtime="$rnd_rt" "${fio_common[@]}" 2>/dev/null | fio_parse_terse)

  ui_status "[FIO 4/5] 1M Seq Read (${seq_rt}s, ${mode_tag})..."
  raw_r=$(fio --name=sr --bs=1M --rw=read --iodepth=1 --numjobs=1 \
    --runtime="$seq_rt" "${fio_common[@]}" 2>/dev/null | fio_parse_terse)

  ui_status "[FIO 5/5] 1M Seq Write (${seq_rt}s, ${mode_tag})..."
  raw_w=$(fio --name=sw --bs=1M --rw=write --iodepth=1 --numjobs=1 \
    --runtime="$seq_rt" "${fio_common[@]}" 2>/dev/null | fio_parse_terse)

  rm -f "$fio_file"
  ui_status_clear

  local er r1_bw r1_io r1_lt r1_p99
  local ew w1_bw w1_io w1_lt w1_p99
  local em rm_bw wm_bw rm_io wm_io rm_lt wm_lt rm_p99 wm_p99
  local e4 r4_bw w4_bw r4_io w4_io r4_lt w4_lt r4_p99 w4_p99
  local e4q r4q_bw w4q_bw r4q_io w4q_io r4q_lt w4q_lt r4q_p99 w4q_p99

  IFS='|' read -r er  r1_bw  _      r1_io  _      r1_lt  _      r1_p99  _       _ _ _        _        _        _        _         _         _ _ <<< "$raw_r"
  IFS='|' read -r ew  _      w1_bw  _      w1_io  _      w1_lt  _       w1_p99  _ _ _        _        _        _        _         _         _ _ <<< "$raw_w"
  IFS='|' read -r em  rm_bw  wm_bw  rm_io  wm_io  rm_lt  wm_lt  rm_p99  wm_p99  _ _ _        _        _        _        _         _         _ _ <<< "$raw_m"
  IFS='|' read -r e4  r4_bw  w4_bw  r4_io  w4_io  r4_lt  w4_lt  r4_p99  w4_p99  _ _ R4_IO_N  W4_IO_N  R4_LT_N  W4_LT_N  R4_P99_N  W4_P99_N  _ _ <<< "$raw_4"
  IFS='|' read -r e4q r4q_bw w4q_bw r4q_io w4q_io r4q_lt w4q_lt r4q_p99 w4q_p99 _ _ R4Q_IO_N W4Q_IO_N R4Q_LT_N W4Q_LT_N R4Q_P99_N W4Q_P99_N _ _ <<< "$raw_4q"

  local ec
  for ec in "${er:-1}" "${ew:-1}" "${em:-1}" "${e4:-1}" "${e4q:-1}"; do
    [ "$ec" -ne 0 ] && FIO_ERR_CNT=$((FIO_ERR_CNT + 1))
  done

  FIO_RAN=1
  echo ""
  # Strict 70-column layout (zero wrapping even in narrow split terminals)
  printf " %-13s %-10s %-10s %-11s %-10s %-10s\n" \
    "FIO(${dir_short})" "Read" "Write" "IOPS(R/W)" "Avg(ms)" "p99(ms)"
  ui_fio_row "1M Seq (QD1)"  "$r1_bw"  "$w1_bw"  "$r1_io"  "$w1_io"  "$r1_lt"  "$w1_lt"  "$r1_p99"  "$w1_p99"
  ui_fio_row "$mix_label"    "$rm_bw"  "$wm_bw"  "$rm_io"  "$wm_io"  "$rm_lt"  "$wm_lt"  "$rm_p99"  "$wm_p99"
  ui_fio_row "4K Rand (QD1)" "$r4_bw"  "$w4_bw"  "$r4_io"  "$w4_io"  "$r4_lt"  "$w4_lt"  "$r4_p99"  "$w4_p99"
  ui_fio_row "$q32_label"    "$r4q_bw" "$w4q_bw" "$r4q_io" "$w4q_io" "$r4q_lt" "$w4q_lt" "$r4q_p99" "$w4q_p99"
}

# ==============================================================================
# MODULE 8: Automated Storage Media Fingerprint & Anomaly Verdict Engine
# ==============================================================================
diag_evaluate_storage() {
  if [ "$FIO_RAN" -ne 1 ]; then
    ui_hr
    return 0
  fi

  ui_hr
  local verdict_out v_color v_text f_color f_text
  verdict_out=$(awk \
    -v ram="$IS_RAM_FS" \
    -v fdir="$FIO_DIR" \
    -v ferr="$FIO_ERR_CNT" \
    -v rota="$DISK_ROTA" \
    -v r_io="$R4_IO_N" -v w_io="$W4_IO_N" \
    -v r_lt="$R4_LT_N" -v w_lt="$W4_LT_N" \
    -v r_p99="$R4_P99_N" -v w_p99="$W4_P99_N" \
    -v q_rio="$R4Q_IO_N" -v q_wio="$W4Q_IO_N" \
    -v q_rlt="$R4Q_LT_N" -v q_wlt="$W4Q_LT_N" \
    -v q_rp99="$R4Q_P99_N" -v q_wp99="$W4Q_P99_N" \
    -v tl="$SEQ_TL_AVG" -v cliff="$CLIFF_STATE" \
    -v idlew="$IDLE_WAIT" -v pkw="$PK_W" -v pks="$PK_S" \
    -v zh="$( [ "$LANG_MODE" = "zh" ] && echo 1 || echo 0 )" '
    function fmt_io(v) {
      if (v >= 100000) return sprintf("%.0fk", v / 1000.0);
      if (v >= 10000)  return sprintf("%.1fk", v / 1000.0);
      if (v >= 1000)   return sprintf("%.2fk", v / 1000.0);
      return sprintf("%.0f", v);
    }
    function add_flag(cur, item) {
      return (cur == "") ? item : (cur ", " item);
    }
    BEGIN {
      t4 = ((r_io > 0) ? r_io : 0) + ((w_io > 0) ? w_io : 0);
      tq = ((q_rio > 0) ? q_rio : 0) + ((q_wio > 0) ? q_wio : 0);
      t4s = fmt_io(t4);
      tqs = fmt_io(tq);
      rls = (r_lt >= 0) ? sprintf("%.2f", r_lt) : "?";
      wls = (w_lt >= 0) ? sprintf("%.2f", w_lt) : "?";
      vc = "GREEN"; vt = "";

      if (ram == 1) {
        vc = "RED";
        if (zh) vt = "内存盘 (tmpfs/ramfs - 非物理磁盘)";
        else    vt = "RAM-Backed Filesystem (tmpfs/ramfs - NOT physical disk)";
      } else if (fdir == 0) {
        vc = "YELLOW";
        if (zh) vt = "Buffered 模式 (无法绕过页缓存，介质推断受限)";
        else    vt = "Buffered Mode (O_DIRECT unavailable; media inference limited)";
      } else if (r_lt < 0 || t4 <= 0) {
        vc = "YELLOW";
        if (zh) vt = "4K 测试数据缺失，无法完成介质指纹鉴定";
        else    vt = "Insufficient 4K telemetry for media fingerprinting";
      } else if (rota == 1 && r_lt < 1.0 && t4 > 1000) {
        if (cliff == "cliff" && tl > 0 && tl < 220) {
          vc = "YELLOW";
          if (zh) vt = sprintf("大缓存机械盘 / 分层缓存 (rotational=1; 4K快但写入悬崖跌至 %.0f MiB/s)", tl);
          else    vt = sprintf("SSD/RAM-Cached HDD (rotational=1; fast 4K but write cliff -> %.0f MiB/s)", tl);
        } else if (r_lt < 0.25 && (tq >= 20000 || tl >= 600)) {
          vc = "GREEN";
          if (zh) vt = sprintf("NVMe / 高速 SSD [Virt-Spoofed] (rotational=1，实测4K %sms/%s IOPS已修正)", rls, t4s);
          else    vt = sprintf("NVMe / Fast SSD (Virt-Spoofed: rotational=1 -> 4K %sms / %s IOPS)", rls, t4s);
        } else {
          vc = "GREEN";
          if (zh) vt = sprintf("SSD [Virt-Spoofed] (rotational=1，实测4K %sms/%s IOPS已修正)", rls, t4s);
          else    vt = sprintf("SSD (Virt-Spoofed: rotational=1 -> 4K %sms / %s IOPS)", rls, t4s);
        }
      } else if (rota == 1 && r_lt >= 3.0 && w_lt >= 0 && w_lt < 0.8) {
        vc = "YELLOW";
        if (zh) vt = sprintf("写回缓存 HDD (真实寻道读 %sms vs 写缓存 %sms)", rls, wls);
        else    vt = sprintf("Write-Back Cached HDD (Read seek %sms vs Write cache %sms)", rls, wls);
      } else if (rota == 0 && r_lt >= 5.0 && t4 < 300) {
        vc = "RED";
        if (zh) vt = sprintf("HDD 或严重限速存储 [反向异常] (sysfs报SSD，实测4K %sms/%s IOPS)", rls, t4s);
        else    vt = sprintf("HDD / Throttled SAN (Mismatch: rotational=0, but 4K %sms / %s IOPS)", rls, t4s);
      } else if (r_lt < 1.0 && t4 > 1000) {
        if (cliff == "cliff" && tl > 0 && tl < 220) {
          vc = "YELLOW";
          if (zh) vt = sprintf("TLC/QLC SSD (SLC缓存耗尽) 或分层盘 (稳态 %.0f MiB/s)", tl);
          else    vt = sprintf("TLC/QLC SSD (SLC Cache Exhausted) or Cached Tier (Tail %.0f MiB/s)", tl);
        } else if (r_lt < 0.25 && (tq >= 20000 || tl >= 600)) {
          vc = "GREEN";
          if (zh) vt = sprintf("NVMe SSD (已验真: 4K QD1 %sms | 高并发 %s IOPS)", rls, tqs);
          else    vt = sprintf("NVMe SSD (Verified: 4K QD1 %sms | High-QD %s IOPS)", rls, tqs);
        } else if (tq > 0 && tq < 6000 && r_lt < 0.8) {
          vc = "CYAN";
          if (zh) vt = sprintf("SSD / 云盘 (存在 QoS IOPS 限速墙 ~%s IOPS)", tqs);
          else    vt = sprintf("SSD / Cloud Block (QoS IOPS-Capped ~%s IOPS)", tqs);
        } else {
          vc = "GREEN";
          if (zh) vt = sprintf("SSD / 云盘 (已验真: 4K QD1 %sms | 高并发 %s IOPS)", rls, tqs);
          else    vt = sprintf("SSD / Cloud Block (Verified: 4K QD1 %sms | High-QD %s IOPS)", rls, tqs);
        }
      } else if (r_lt >= 3.0 || t4 < 500) {
        vc = "CYAN";
        if (zh) vt = sprintf("HDD / 机械盘阵列 (已确认: 4K读 %sms / %s IOPS)", rls, t4s);
        else    vt = sprintf("HDD / Spinning Array (Confirmed: 4K Read %sms / %s IOPS)", rls, t4s);
      } else {
        vc = "CYAN";
        if (zh) vt = sprintf("网络块存储 / Ceph / 共享 SSD (4K读 %sms / %s IOPS)", rls, t4s);
        else    vt = sprintf("Network Block / Ceph / Shared SSD (4K Read %sms / %s IOPS)", rls, t4s);
      }

      flags = ""; fc = "GREEN";
      if (ram == 1) {
        flags = add_flag(flags, zh ? "内存盘失真" : "RAM-Backed FS");
        fc = "RED";
      }
      if (ferr + 0 > 0) {
        if (zh) flags = add_flag(flags, sprintf("FIO部分任务异常(%d项)", ferr + 0));
        else    flags = add_flag(flags, sprintf("FIO Job Error(%d)", ferr + 0));
        fc = "RED";
      }
      if (cliff == "cliff") {
        flags = add_flag(flags, zh ? "写缓存悬崖" : "Write Cache Cliff");
        fc = "RED";
      } else if (cliff == "throttled") {
        flags = add_flag(flags, zh ? "写入限速/抖动" : "Write Throttling/Jitter");
        if (fc == "GREEN") fc = "YELLOW";
      }

      # QD1 single-IO tail spike
      mp99 = (r_p99 > w_p99) ? r_p99 : w_p99;
      if (mp99 >= 50.0 || (r_lt > 0 && r_p99 > r_lt * 20 && r_p99 >= 10.0)) {
        if (zh) flags = add_flag(flags, sprintf("QD1高尾延迟(p99=%.1fms)", mp99));
        else    flags = add_flag(flags, sprintf("QD1 Tail Spike(p99=%.1fms)", mp99));
        if (mp99 >= 50.0) fc = "RED";
        else if (fc == "GREEN") fc = "YELLOW";
      }

      # QD32 concurrent queue tail spike (10x ratio guard avoids false alarms on HDDs)
      q_avg = (q_rlt > q_wlt) ? q_rlt : q_wlt;
      q_p99 = (q_rp99 > q_wp99) ? q_rp99 : q_wp99;
      if (q_p99 >= 50.0 && q_avg > 0 && q_p99 > q_avg * 10.0) {
        if (zh) flags = add_flag(flags, sprintf("高并发尾延迟抖动(QD32 p99=%.1fms)", q_p99));
        else    flags = add_flag(flags, sprintf("High-QD Tail Spike(QD32 p99=%.1fms)", q_p99));
        if (q_p99 >= 150.0) fc = "RED";
        else if (fc == "GREEN") fc = "YELLOW";
      }

      if (pks + 0 >= 5.0) {
        if (zh) flags = add_flag(flags, sprintf("CPU超售抢占(Steal %.1f%%)", pks + 0));
        else    flags = add_flag(flags, sprintf("High CPU Steal(%.1f%%)", pks + 0));
        fc = "RED";
      }

      # Context-aware IOwait check (avoid false alarm on 1-vCPU fast SSDs)
      if (idlew + 0 >= 10.0) {
        if (zh) flags = add_flag(flags, sprintf("空载IO阻塞(Idle IOwait %.1f%%)", idlew + 0));
        else    flags = add_flag(flags, sprintf("Idle IO Contention(IOwait %.1f%%)", idlew + 0));
        fc = "RED";
      } else if (pkw + 0 >= 65.0 && ((tl > 0 && tl < 150) || r_lt >= 3.0)) {
        if (zh) flags = add_flag(flags, sprintf("高IO阻塞(IOwait %.1f%%)", pkw + 0));
        else    flags = add_flag(flags, sprintf("Heavy IOwait(%.1f%%)", pkw + 0));
        if (fc == "GREEN") fc = "YELLOW";
      }

      if (flags == "") {
        if (zh) flags = "健康 (无缓存悬崖 / 低抢占 / 尾延迟稳定)";
        else    flags = "Clean (No cache cliff, low steal, stable tail latency)";
      }
      printf "%s|%s|%s|%s\n", vc, vt, fc, flags;
    }'
  )

  IFS='|' read -r v_color v_text f_color f_text <<< "$verdict_out"
  local vc_ansi="$GREEN" fc_ansi="$GREEN"
  case "$v_color" in RED) vc_ansi="$RED" ;; YELLOW) vc_ansi="$YELLOW" ;; CYAN) vc_ansi="$CYAN" ;; esac
  case "$f_color" in RED) fc_ansi="$RED" ;; YELLOW) fc_ansi="$YELLOW" ;; CYAN) fc_ansi="$CYAN" ;; esac

  ui_kv "$(tr_msg "Media Verdict" "存储介质鉴定")" "$v_text" "$vc_ansi"
  ui_kv "$(tr_msg "Audit Flags" "异常特征诊断")" "$f_text" "$fc_ansi"
  ui_hr
}

# ==============================================================================
# MODULE 9: Network Audit, Report Capture/Share & Entrypoint
# ==============================================================================
net_bench_cloudflare() {
  [ "$RUN_NET" -eq 1 ] && command -v curl >/dev/null 2>&1 || return 0

  local cf_ua="Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 Chrome/130.0.0.0 Safari/537.36"
  local cf_ref="https://speed.cloudflare.com/"
  ui_status "$(tr_msg "Testing dual-stack connectivity & Cloudflare throughput..." "正在检测双栈连通性与 Cloudflare 节点吞吐...")"

  local v4_ok=0 v6_ok=0 ip_opt="-4" ip_label="IPv4" trace_v4="" trace_v6="" trace_colo=""
  trace_v4=$(curl -4 -fsS --max-time 5 "https://www.cloudflare.com/cdn-cgi/trace" 2>/dev/null) && v4_ok=1
  trace_v6=$(curl -6 -fsS --max-time 5 "https://www.cloudflare.com/cdn-cgi/trace" 2>/dev/null) && v6_ok=1

  if [ "$v4_ok" -eq 0 ] && [ "$v6_ok" -eq 1 ]; then
    ip_opt="-6"; ip_label="IPv6"
    trace_colo=$(printf "%s\n" "$trace_v6" | awk -F= '/^colo=/ {print $2; exit}' | tr -d '\r\n ')
  elif [ "$v4_ok" -eq 1 ]; then
    trace_colo=$(printf "%s\n" "$trace_v4" | awk -F= '/^colo=/ {print $2; exit}' | tr -d '\r\n ')
  fi

  if [ "$v4_ok" -eq 0 ] && [ "$v6_ok" -eq 0 ]; then
    ui_status_clear
    ui_kv "$(tr_msg "Network Test" "网络测速")" "$(tr_msg "Offline (Both IPv4 & IPv6 unreachable)" "网络不可达 (IPv4/IPv6 均离线)")" "$RED"
    ui_hr
    return 0
  fi

  # Adaptive payload sizing (handshake-compensated probe)
  local probe_out pr_ttfb pr_tot pr_spd pr_sz sz_line dl_bytes mt_bytes up_mb
  probe_out=$(curl "$ip_opt" -s -L --max-time 12 -A "$cf_ua" -H "Referer: $cf_ref" -o /dev/null \
    -w "%{http_code}|%{time_starttransfer}|%{time_total}|%{speed_download}|%{size_download}" \
    "https://speed.cloudflare.com/__down?bytes=5000000" 2>/dev/null)
  IFS='|' read -r _ pr_ttfb pr_tot pr_spd pr_sz <<< "$probe_out"

  sz_line=$(awk -v s="${pr_spd:-0}" -v t="${pr_ttfb:-0}" -v tot="${pr_tot:-0}" -v b="${pr_sz:-0}" 'BEGIN {
    xfer = tot - t;
    eff = (b > 0 && xfer >= 0.02) ? (b / xfer) : s;
    mbps = eff * 8.0 / 1e6;
    if (mbps < 30)       print "15000000|10000000|5";
    else if (mbps < 300) print "50000000|35000000|20";
    else                 print "95000000|75000000|50";
  }')
  IFS='|' read -r dl_bytes mt_bytes up_mb <<< "$sz_line"

  # 1-Thread Download
  local cf_1t cf_ray cf_code cf_ttfb cf_ttot cf_spd cf_size cf_1t_str
  cf_1t=$(curl "$ip_opt" -s -L --max-time 45 -A "$cf_ua" -H "Referer: $cf_ref" -D "$WORKDIR/cf_hdr" -o /dev/null \
    -w "%{http_code}|%{time_starttransfer}|%{time_total}|%{speed_download}|%{size_download}" \
    "https://speed.cloudflare.com/__down?bytes=${dl_bytes}" 2>/dev/null)
  cf_ray=$(grep -i '^cf-ray:' "$WORKDIR/cf_hdr" 2>/dev/null | tail -n1 | awk -F'-' '{print $NF}' | tr -d '\r\n ')
  [ -z "$cf_ray" ] && cf_ray="$trace_colo"
  IFS='|' read -r cf_code cf_ttfb cf_ttot cf_spd cf_size <<< "$cf_1t"

  if [ "$cf_code" = "200" ] && [ "${cf_size:-0}" -ge 2000000 ]; then
    cf_1t_str=$(awk -v s="$cf_spd" -v t="$cf_ttfb" -v tot="$cf_ttot" -v b="$cf_size" 'BEGIN {
      xfer = tot - t;
      eff = (xfer >= 0.08) ? (b / xfer) : s;
      printf "%.2f Mbps (%.2f MiB/s)  [%.0fMB, TTFB %.2fs]", eff*8/1e6, eff/1048576, b/1e6, t;
    }')
  else
    local cf_fb fb_code fb_ttfb fb_ttot fb_spd fb_size
    cf_fb=$(curl "$ip_opt" -s -L --max-time 45 -o /dev/null \
      -w "%{http_code}|%{time_starttransfer}|%{time_total}|%{speed_download}|%{size_download}" \
      "https://cachefly.cachefly.net/100mb.test" 2>/dev/null)
    IFS='|' read -r fb_code fb_ttfb fb_ttot fb_spd fb_size <<< "$cf_fb"
    if [ "$fb_code" = "200" ] && [ "${fb_size:-0}" -ge 5000000 ]; then
      cf_1t_str=$(awk -v s="$fb_spd" -v t="$fb_ttfb" -v tot="$fb_ttot" -v b="$fb_size" 'BEGIN {
        xfer = tot - t;
        eff = (xfer >= 0.08) ? (b / xfer) : s;
        printf "%.2f Mbps (%.2f MiB/s)  [CacheFly %.0fMB]", eff*8/1e6, eff/1048576, b/1e6;
      }')
    else
      cf_1t_str="Failed (HTTP ${cf_code:-000})"
    fi
  fi

  # 4-Thread Concurrent Download
  local t_4d1 t_4d2 d4_ms cf_4t_str k pid
  BG_PIDS=()
  t_4d1=$(time_now_ms)
  for k in 1 2 3 4; do
    curl "$ip_opt" -s -L --max-time 45 -A "$cf_ua" -H "Referer: $cf_ref" -o /dev/null \
      -w "%{http_code}|%{size_download}|%{time_total}|%{time_starttransfer}\n" \
      "https://speed.cloudflare.com/__down?bytes=${mt_bytes}" \
      > "$WORKDIR/cf4_${k}.out" 2>/dev/null &
    BG_PIDS+=("$!")
  done
  for pid in "${BG_PIDS[@]}"; do wait "$pid" 2>/dev/null || true; done
  BG_PIDS=()
  t_4d2=$(time_now_ms)
  d4_ms=$((t_4d2 - t_4d1)); [ "$d4_ms" -le 0 ] && d4_ms=1

  cf_4t_str=$(awk -F'|' -v wall_s="$(awk -v d="$d4_ms" 'BEGIN{printf "%.4f", d/1000.0}')" '
    $1 == "200" && $2 + 0 > 0 {
      sum += $2; cnt++;
      if ($3 + 0 > max_t) max_t = $3 + 0;
      if (min_ttfb == 0 || ($4 + 0 > 0 && $4 + 0 < min_ttfb)) min_ttfb = $4 + 0;
    }
    END {
      if (sum < 4000000 || cnt == 0) {
        printf "Failed (Bytes: %.0f)", sum + 0;
        exit;
      }
      eff_t = (cnt == 4) ? wall_s : ((max_t > 0 && max_t < wall_s) ? max_t : wall_s);
      if (eff_t - min_ttfb >= 0.15) eff_t = eff_t - min_ttfb;
      if (eff_t <= 0.05) eff_t = 0.05;
      printf "%.2f Mbps (%.2f MiB/s)  [%.0fMB, %d/4]", (sum*8.0)/eff_t/1e6, (sum/1048576.0)/eff_t, sum/1e6, cnt;
    }
  ' "$WORKDIR"/cf4_*.out 2>/dev/null)

  # 1-Thread Upload (stage payload in /dev/shm when possible; disable Expect: 100-continue)
  local cf_up_str="Failed (Payload Gen Error)"
  UP_TMP_FILE="$WORKDIR/up.bin"
  if [ -d /dev/shm ] && [ -w /dev/shm ]; then
    local shm_mib
    shm_mib=$(df -Pk /dev/shm 2>/dev/null | awk 'NR==2 {printf "%.0f", $4/1024}')
    if [ "${shm_mib:-0}" -gt $((up_mb + 20)) ]; then
      UP_TMP_FILE=$(mktemp "/dev/shm/sa_up.XXXXXX" 2>/dev/null || printf "%s/up.bin" "$WORKDIR")
    fi
  fi

  if dd if=/dev/zero of="$UP_TMP_FILE" bs=1000000 count="$up_mb" >/dev/null 2>&1 && [ -s "$UP_TMP_FILE" ]; then
    local cf_up up_code up_pre up_tot up_spd up_size
    cf_up=$(curl "$ip_opt" -s -L --max-time 45 -A "$cf_ua" -H "Referer: $cf_ref" -H "Expect:" -o /dev/null \
      -X POST --data-binary "@$UP_TMP_FILE" \
      -w "%{http_code}|%{time_pretransfer}|%{time_total}|%{speed_upload}|%{size_upload}" \
      "https://speed.cloudflare.com/__up" 2>/dev/null)
    IFS='|' read -r up_code up_pre up_tot up_spd up_size <<< "$cf_up"
    if [ "$up_code" = "200" ] && [ "${up_size:-0}" -ge 1000000 ]; then
      cf_up_str=$(awk -v s="$up_spd" -v p="$up_pre" -v tot="$up_tot" -v b="$up_size" 'BEGIN {
        xfer = tot - p;
        eff = (xfer >= 0.08) ? (b / xfer) : s;
        printf "%.2f Mbps (%.2f MiB/s)  [%.0fMB]", eff*8/1e6, eff/1048576, b/1e6;
      }')
    else
      cf_up_str="Failed (HTTP ${up_code:-000})"
    fi
  fi
  rm -f "$UP_TMP_FILE" 2>/dev/null || true
  UP_TMP_FILE=""
  ui_status_clear

  local v4_txt v6_txt
  [ "$v4_ok" -eq 1 ] && v4_txt="${GREEN}Online${NC}" || v4_txt="${YELLOW}Offline${NC}"
  [ "$v6_ok" -eq 1 ] && v6_txt="${GREEN}Online${NC}" || v6_txt="${YELLOW}Offline${NC}"

  ui_kv "$(tr_msg "CF Edge / Stack" "Cloudflare 节点")" "${cf_ray:-Unknown} (${ip_label})  |  IPv4: ${v4_txt}  IPv6: ${v6_txt}" ""
  ui_kv "$(tr_msg "CF Download (1T)" "单线程 CF 下载")" "${cf_1t_str}" "$CYAN"
  ui_kv "$(tr_msg "CF Download (4T)" "4 线程并发下载")" "${cf_4t_str}" "$GREEN"
  ui_kv "$(tr_msg "CF Upload (1T)" "单线程 CF 上传")" "${cf_up_str}" "$YELLOW"
  ui_hr
}

report_run() {
  pkg_ensure_deps
  fio_probe

  local start_ts
  start_ts=$(date +%s)

  ui_hr
  printf " %sStorage Audit v%s%s   |  %shttps://github.com/Helloyryr/vps-bench-script%s\n" "$BOLD" "$VERSION" "$NC" "$CYAN" "$NC"
  ui_kv "$(tr_msg "Timestamp" "测试时间")" "$(date -u '+%Y-%m-%d %H:%M UTC')  (${GREEN}$(tr_msg "Anti-Cheat Storage VPS Audit" "Storage VPS 深度无滤镜实测")${NC})" ""
  ui_kv "$(tr_msg "WorkDir" "测试目录")" "${WORKDIR}  (${YELLOW}${WORK_FSTYPE:-unknown}${NC})" "$CYAN"
  if [ "$IS_RAM_FS" -eq 1 ]; then
    ui_kv "$(tr_msg "WARNING" "严重警告")" "$(tr_msg "RAM-backed FS (${WORK_FSTYPE}) detected! Results reflect RAM, NOT disk!" "检测到内存文件系统 (${WORK_FSTYPE})！以下测速反映的是内存而非真实硬盘！")" "$RED"
  fi
  ui_hr

  sys_print_overview
  bench_sustained_seq
  bench_small_files
  bench_fio_matrix
  diag_evaluate_storage
  net_bench_cloudflare

  local elapsed=$(( $(date +%s) - start_ts ))
  printf " %s[OK]%s %s (%ss) | %sStorage Audit v%s%s\n" \
    "$GREEN" "$NC" "$(tr_msg "Finished cleanly" "测试完成，临时文件已无残留清理")" "$elapsed" "$BOLD" "$VERSION" "$NC"
  ui_hr
}

report_try_paste() {
  local url
  url=$("$@" 2>/dev/null | head -n1 | tr -d '\r\n "')
  case "$url" in
    https://*|http://*)
      case "$url" in
        *\<*|*\ *) return 1 ;;
        *) PASTE_URL="$url"; return 0 ;;
      esac ;;
  esac
  return 1
}

report_export_and_share() {
  local log_raw="$WORKDIR/audit.raw.log"
  local log_clean="$WORKDIR/audit.clean.log"
  FIFO_DIR=$(mktemp -d "/tmp/sa-fifo.XXXXXX" 2>/dev/null || printf "%s" "$WORKDIR")

  if mkfifo "$FIFO_DIR/out.fifo" 2>/dev/null; then
    tee "$log_raw" < "$FIFO_DIR/out.fifo" &
    TEE_PID=$!
    report_run > "$FIFO_DIR/out.fifo"
    wait "$TEE_PID" 2>/dev/null || true
    TEE_PID=""
  else
    report_run | tee "$log_raw"
  fi

  local esc_ch
  esc_ch=$(printf '\033')
  sed "s/${esc_ch}\[[0-9;]*[a-zA-Z]//g" "$log_raw" | tr -d '\r' > "$log_clean"

  if [ -n "$OUT_FILE" ]; then
    cp "$log_clean" "$OUT_FILE" && \
      printf " %sReport saved:%s %s\n" "$GREEN" "$NC" "$OUT_FILE"
  fi

  if [ "$SHARE_LOG" -eq 1 ] && command -v curl >/dev/null 2>&1; then
    PASTE_URL=""
    report_try_paste curl -fsS --max-time 15 --data-binary @"$log_clean" "https://paste.rs/" \
      || report_try_paste curl -fsS --max-time 15 -F "content=<-" "https://dpaste.com/api/v2/" < "$log_clean" \
      || report_try_paste curl -fsS --max-time 15 -F "format=url" -F "content=<-" "https://dpaste.org/api/" < "$log_clean" \
      || report_try_paste curl -fsS --max-time 15 --data-binary @"$log_clean" "https://paste.c-net.org/" \
      || true
    if [ -n "$PASTE_URL" ]; then
      printf " %sShare Link:%s %s\n" "$CYAN" "$NC" "$PASTE_URL"
    else
      printf " %sShare failed (all paste services unreachable or rate-limited)%s\n" "$YELLOW" "$NC"
    fi
  fi
}

main() {
  cli_parse_args "$@"
  cli_validate
  ui_init
  runtime_init_workdir

  if [ -n "$OUT_FILE" ] || [ "$SHARE_LOG" -eq 1 ]; then
    report_export_and_share
  else
    report_run
  fi
}

# Supports both direct execution (`bash storage-audit.sh` / `curl ... | bash`) and `source` unit testing
if [ -z "${BASH_SOURCE[0]:-}" ] || [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
