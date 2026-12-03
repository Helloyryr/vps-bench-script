#!/usr/bin/env bash
# Storage Audit v2.1.1 -- Deep & Unfiltered Storage VPS Benchmark
# Part of vps-bench-script (https://github.com/Helloyryr/vps-bench-script)
# Usage: bash storage-audit.sh [options] [write_gb]

export LC_ALL=C

VERSION="2.1.1"
TEST_GB=10
SMALL_FILES=2000
LANG_MODE="en"
TARGET_DIR=""
RUN_NET=1
AUTO_INSTALL=1
SHARE_LOG=0
OUT_FILE=""
USE_COLOR=1

# ==============================================================================
# Help & Argument Parsing
# ==============================================================================
show_help() {
  cat <<'EOF'
Storage Audit v2.1.1 - Deep Storage VPS Benchmark

Usage:
  bash storage-audit.sh [OPTIONS] [write_gb]

Options:
  -d, --dir <path>      Target directory/mountpoint to benchmark
  -g, --gb <N>          Sustained sequential write size in GiB (default: 10)
  -f, --fast            Fast mode (4 GiB sustained write)
      --deep            Deep mode (20 GiB sustained write)
      --zh              Output report in Simplified Chinese
      --en              Output report in English (default)
      --no-net          Skip network throughput test
      --no-install      Do not auto-install missing tools (fio / curl)
      --no-color        Disable ANSI colors
  -o, --output <file>   Save plain-text report to file
  -s, --share           Upload clean report to paste.rs
  -v, --version         Show version
  -h, --help            Show this help message
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    -d|--dir)
      [ -n "${2:-}" ] || { echo "Error: --dir requires a path argument" >&2; exit 1; }
      TARGET_DIR="$2"; shift 2 ;;
    -g|--gb)
      [ -n "${2:-}" ] || { echo "Error: --gb requires an integer" >&2; exit 1; }
      TEST_GB="$2"; shift 2 ;;
    -f|--fast) TEST_GB=4; shift ;;
    --deep)    TEST_GB=20; shift ;;
    --zh|--cn) LANG_MODE="zh"; shift ;;
    --en)      LANG_MODE="en"; shift ;;
    --no-net)  RUN_NET=0; shift ;;
    --no-install) AUTO_INSTALL=0; shift ;;
    --no-color) USE_COLOR=0; shift ;;
    -o|--output)
      [ -n "${2:-}" ] || { echo "Error: --output requires a file path" >&2; exit 1; }
      OUT_FILE="$2"; shift 2 ;;
    -s|--share) SHARE_LOG=1; shift ;;
    -v|--version) echo "storage-audit.sh v${VERSION}"; exit 0 ;;
    -h|--help) show_help; exit 0 ;;
    *)
      if [[ "$1" =~ ^[0-9]+$ ]]; then
        TEST_GB="$1"; shift
      else
        echo "Unknown option: $1 (use --help for usage)" >&2; exit 1
      fi ;;
  esac
done

if ! [[ "$TEST_GB" =~ ^[0-9]+$ ]] || [ "$TEST_GB" -lt 1 ]; then
  echo "Error: write_gb must be a positive integer (got: $TEST_GB)" >&2
  exit 1
fi

# ==============================================================================
# Terminal / Color / i18n Setup
# ==============================================================================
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

tr_msg() {
  if [ "$LANG_MODE" = "zh" ]; then printf "%s" "$2"; else printf "%s" "$1"; fi
}

hr() {
  printf "%s----------------------------------------------------------------------%s\n" "$DIM" "$NC"
}

status_msg() {
  [ "$IS_TTY" -eq 1 ] || return 0
  printf "\r\033[K %s%s%s" "$YELLOW" "$1" "$NC" >&2
}

status_clear() {
  [ "$IS_TTY" -eq 1 ] || return 0
  printf "\r\033[K" >&2
}

kv() {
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

print_seq_row() {
  # UTF-8 display-width aware 5-column printer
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

# ==============================================================================
# Safe Filesystem Detection & Sandbox Cleanup
# ==============================================================================
get_fstype() {
  local dir="$1" ft mp
  ft=$(df -PT "$dir" 2>/dev/null | awk 'NR==2 {print $2}')
  if [ -z "$ft" ] || [ "$ft" = "-" ]; then
    mp=$(df -P "$dir" 2>/dev/null | awk 'NR==2 {print $NF}')
    if [ -n "$mp" ] && [ -r /proc/mounts ]; then
      ft=$(awk -v m="$mp" '$2==m {t=$3} END {print t}' /proc/mounts)
    fi
  fi
  printf "%s" "$ft"
}

is_real_writable_dir() {
  local d="$1" ft probe
  [ -d "$d" ] && [ -w "$d" ] || return 1
  ft=$(get_fstype "$d")
  case "$ft" in
    ""|tmpfs|devtmpfs|ramfs|squashfs|overlay|proc|sysfs|cgroup|cgroup2) return 1 ;;
  esac
  probe=$(mktemp "${d}/.sa_ro_test.XXXXXX" 2>/dev/null) || return 1
  rm -f "$probe" 2>/dev/null
  return 0
}

pick_base_dir() {
  if [ -n "$TARGET_DIR" ]; then
    [ -d "$TARGET_DIR" ] || { echo "Error: target directory '$TARGET_DIR' does not exist" >&2; exit 1; }
    [ -w "$TARGET_DIR" ] || { echo "Error: target directory '$TARGET_DIR' is not writable" >&2; exit 1; }
    printf "%s" "${TARGET_DIR%/}"
    return 0
  fi

  local candidates=""
  case "$PWD" in
    /|/bin*|/boot*|/dev*|/etc*|/lib*|/proc*|/run*|/sbin*|/sys*|/tmp|/usr*|/var) ;;
    *) candidates="$PWD" ;;
  esac
  candidates="$candidates /var/tmp /root ${HOME:-}"

  local c
  for c in $candidates; do
    [ -n "$c" ] || continue
    if is_real_writable_dir "$c"; then
      printf "%s" "${c%/}"
      return 0
    fi
  done

  for c in /var/tmp /tmp "$PWD"; do
    if [ -d "$c" ] && [ -w "$c" ]; then
      printf "%s" "${c%/}"
      return 0
    fi
  done
  return 1
}

WORKDIR=""
BG_PIDS=""

cleanup() {
  [ -n "$BG_PIDS" ] && kill $BG_PIDS >/dev/null 2>&1 || true
  pkill -P $$ >/dev/null 2>&1 || true
  wait >/dev/null 2>&1 || true
  if [ -n "$WORKDIR" ] && [ -d "$WORKDIR" ]; then
    rm -rf "$WORKDIR" >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

BASE_DIR=$(pick_base_dir) || { echo "Error: no writable directory found" >&2; exit 1; }
WORKDIR=$(mktemp -d "${BASE_DIR}/storage-audit.XXXXXX") || { echo "Error: cannot create workdir in $BASE_DIR" >&2; exit 1; }
chmod 700 "$WORKDIR" 2>/dev/null || true

# ==============================================================================
# Helpers: Time, CPU Stat, Package Installation, FIO Parser
# ==============================================================================
now_ms() {
  local t
  t=$(date +%s%3N 2>/dev/null)
  if [[ "$t" =~ ^[0-9]+$ ]]; then
    printf "%s" "$t"
  elif [ -r /proc/uptime ]; then
    awk '{printf "%.0f", $1 * 1000}' /proc/uptime
  else
    printf "%s" "$(( $(date +%s) * 1000 ))"
  fi
}

read_cpu_stat() {
  if [ -r /proc/stat ]; then
    awk '/^cpu / {print $2+0, $3+0, $4+0, $5+0, $6+0, $7+0, $8+0, $9+0; exit}' /proc/stat
  else
    printf "0 0 0 0 0 0 0 0"
  fi
}

get_cpu_metric() {
  awk -v s1="$1" -v s2="$2" -v m="$3" 'BEGIN {
    split(s1, a, " "); split(s2, b, " ");
    tot = (b[1]-a[1])+(b[2]-a[2])+(b[3]-a[3])+(b[4]-a[4])+(b[5]-a[5])+(b[6]-a[6])+(b[7]-a[7])+(b[8]-a[8]);
    if (tot <= 0) { printf "0.0"; exit; }
    if (m == 1) printf "%.1f", (b[5]-a[5])*100.0/tot;
    else if (m == 2) printf "%.1f", (b[8]-a[8])*100.0/tot;
    else printf "%.1f", (b[4]-a[4])*100.0/tot;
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

ensure_tools() {
  [ "$AUTO_INSTALL" -eq 1 ] || return 0
  local need=""
  command -v fio  >/dev/null 2>&1 || need="$need fio"
  command -v curl >/dev/null 2>&1 || need="$need curl"
  [ -n "$need" ] || return 0

  local SUDO=""
  if [ "$(id -u)" -ne 0 ]; then
    if command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
      SUDO="sudo -n"
    else
      return 0
    fi
  fi

  status_msg "$(tr_msg "Installing dependencies:${need}..." "正在安装依赖:${need}...")"
  if command -v apt-get >/dev/null 2>&1; then
    run_with_timeout 60 env DEBIAN_FRONTEND=noninteractive $SUDO apt-get update -qq >/dev/null 2>&1 || true
    run_with_timeout 90 env DEBIAN_FRONTEND=noninteractive $SUDO apt-get install -y -qq $need >/dev/null 2>&1 || true
  elif command -v dnf >/dev/null 2>&1; then
    run_with_timeout 90 $SUDO dnf install -y -q $need >/dev/null 2>&1 || true
  elif command -v yum >/dev/null 2>&1; then
    run_with_timeout 90 $SUDO yum install -y -q $need >/dev/null 2>&1 || true
  elif command -v apk >/dev/null 2>&1; then
    run_with_timeout 60 $SUDO apk add --no-cache -q $need >/dev/null 2>&1 || true
  elif command -v pacman >/dev/null 2>&1; then
    run_with_timeout 90 $SUDO pacman -Sy --noconfirm --needed $need >/dev/null 2>&1 || true
  elif command -v zypper >/dev/null 2>&1; then
    run_with_timeout 90 $SUDO zypper --non-interactive install -y $need >/dev/null 2>&1 || true
  fi
  status_clear
}

parse_fio() {
  awk '
    function fmt_bw(s,   v) {
      if (s == "" || s == "-") return "-";
      if (s ~ /GiB\/s$/)      { v = substr(s, 1, length(s)-5) + 0; return sprintf("%.2f GiB/s", v); }
      if (s ~ /GB\/s$/)       { v = (substr(s, 1, length(s)-4) + 0) * 0.93132; return sprintf("%.2f GiB/s", v); }
      if (s ~ /MiB\/s$/)      { v = substr(s, 1, length(s)-5) + 0; }
      else if (s ~ /MB\/s$/)  { v = (substr(s, 1, length(s)-4) + 0) * 0.95367; }
      else if (s ~ /KiB\/s$/) { v = (substr(s, 1, length(s)-5) + 0) / 1024.0; }
      else if (s ~ /KB\/s$/)  { v = (substr(s, 1, length(s)-4) + 0) * 1000.0 / 1048576.0; }
      else if (s ~ /B\/s$/)   { v = (substr(s, 1, length(s)-3) + 0) / 1048576.0; }
      else return s;
      if (v >= 1024) return sprintf("%.2f GiB/s", v / 1024.0);
      if (v >= 100)  return sprintf("%.0f MiB/s", v);
      if (v >= 1)    return sprintf("%.1f MiB/s", v);
      return sprintf("%.0f KiB/s", v * 1024.0);
    }
    /^[[:space:]]*read[[:space:]]*:/ {
      mode = "r";
      if (match($0, /[Ii][Oo][Pp][Ss]=[^,[:space:]]+/)) r_iops = substr($0, RSTART+5, RLENGTH-5);
      if (match($0, /[Bb][Ww]=[^ (,]+/))                r_bw   = substr($0, RSTART+3, RLENGTH-3);
    }
    /^[[:space:]]*write[[:space:]]*:/ {
      mode = "w";
      if (match($0, /[Ii][Oo][Pp][Ss]=[^,[:space:]]+/)) w_iops = substr($0, RSTART+5, RLENGTH-5);
      if (match($0, /[Bb][Ww]=[^ (,]+/))                w_bw   = substr($0, RSTART+3, RLENGTH-3);
    }
    /^[[:space:]]*clat \(/ {
      unit = "us";
      if (index($0, "(msec)")) unit = "ms";
      else if (index($0, "(nsec)")) unit = "ns";
      else if (index($0, "(sec)"))  unit = "s";
      if (match($0, /avg=[0-9.]+/)) {
        val = substr($0, RSTART+4, RLENGTH-4) + 0;
        if (unit == "us") val /= 1000.0;
        else if (unit == "ns") val /= 1000000.0;
        else if (unit == "s")  val *= 1000.0;
        lat = (val >= 100 ? sprintf("%.0f", val) : (val >= 10 ? sprintf("%.1f", val) : sprintf("%.2f", val)));
        if (mode == "r") r_lat = lat; else if (mode == "w") w_lat = lat;
      }
    }
    END {
      printf "%s|%s|%s|%s|%s|%s\n", fmt_bw(r_bw), fmt_bw(w_bw), (r_iops?r_iops:"-"), (w_iops?w_iops:"-"), (r_lat?r_lat:"-"), (w_lat?w_lat:"-");
    }
  '
}

# ==============================================================================
# System & Hardware Probes (Cross-Arch / Container / BusyBox Safe)
# ==============================================================================
detect_virt() {
  local v="" rc=1
  if command -v systemd-detect-virt >/dev/null 2>&1; then
    v=$(systemd-detect-virt 2>/dev/null); rc=$?
    if [ "$rc" -eq 0 ] && [ -n "$v" ] && [ "$v" != "none" ]; then
      printf "%s" "$v"; return 0
    fi
  fi
  if [ -e /proc/user_beancounters ] && [ ! -d /proc/bc ]; then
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

detect_cpu_info() {
  ARCH=$(uname -m 2>/dev/null || echo "unknown")
  CPU_CORES=$(nproc 2>/dev/null || grep -c '^processor' /proc/cpuinfo 2>/dev/null || echo 1)
  CPU_MODEL=""
  CPU_MHZ=""

  if command -v lscpu >/dev/null 2>&1; then
    local lscpu_out
    lscpu_out=$(lscpu 2>/dev/null)
    CPU_MODEL=$(printf "%s\n" "$lscpu_out" | awk -F: '/^Model name:/ {gsub(/^[ \t]+/, "", $2); print $2; exit}')
    [ "$CPU_MODEL" = "-" ] && CPU_MODEL=""
    CPU_MHZ=$(printf "%s\n" "$lscpu_out" | awk -F: '/^CPU (max )?MHz:/ {gsub(/^[ \t]+/, "", $2); printf "%.0f", $2; exit}')
  fi

  if [ -z "$CPU_MODEL" ] && [ -r /proc/cpuinfo ]; then
    CPU_MODEL=$(awk -F: '/^(model name|Hardware|Processor)/ {gsub(/^[ \t]+/, "", $2); print $2; exit}' /proc/cpuinfo)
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
  CPU_MODEL=$(printf "%s" "$CPU_MODEL" | sed 's/Intel(R) //g; s/Xeon(R) //g; s/CPU //g; s/  */ /g')
  [ -z "$CPU_MODEL" ] && CPU_MODEL="Generic $ARCH"

  if [ -z "$CPU_MHZ" ] || [ "$CPU_MHZ" = "0" ]; then
    CPU_MHZ=$(awk -F: '/^cpu MHz/ {printf "%.0f", $2; exit}' /proc/cpuinfo 2>/dev/null)
  fi
  if { [ -z "$CPU_MHZ" ] || [ "$CPU_MHZ" = "0" ]; } && [ -r /sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq ]; then
    CPU_MHZ=$(awk '{printf "%.0f", $1/1000}' /sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq 2>/dev/null)
  fi

  AES_FLAG=$(awk '/^(flags|Features)/ && /(^|[ \t])aes([ \t]|$)/ {f=1} END {print (f?"AES-NI":"No-AES")}' /proc/cpuinfo 2>/dev/null)
}

detect_mem_info() {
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

detect_disk_queue() {
  local src="$1" base="" dev=""
  dev=$(printf "%s" "$src" | awk '{gsub("^/dev/", ""); print}')
  if command -v lsblk >/dev/null 2>&1 && [ -b "$src" ]; then
    base=$(lsblk -no PKNAME "$src" 2>/dev/null | head -n1 | tr -d ' ')
  fi
  [ -z "$base" ] && base="$dev"
  if [ ! -d "/sys/block/$base" ]; then
    case "$base" in
      nvme*p[0-9]*)   base="${base%p[0-9]*}" ;;
      mmcblk*p[0-9]*) base="${base%p[0-9]*}" ;;
      *[0-9])
        local trimmed
        trimmed=$(printf "%s" "$base" | sed 's/[0-9]*$//')
        [ -d "/sys/block/$trimmed" ] && base="$trimmed" ;;
    esac
  fi
  if [ -n "$base" ] && [ -r "/sys/block/$base/queue/rotational" ]; then
    local rota sched media
    rota=$(cat "/sys/block/$base/queue/rotational" 2>/dev/null)
    [ "$rota" = "1" ] && media="HDD/Virt" || media="SSD/NVMe"
    sched=$(awk '{
      for (i=1; i<=NF; i++) if ($i ~ /^\[.*\]$/) { gsub(/[\[\]]/, "", $i); print $i; exit }
      print $1; exit
    }' "/sys/block/$base/queue/scheduler" 2>/dev/null)
    printf "%s (%s/%s)" "$base" "$media" "${sched:-none}"
  else
    printf "N/A"
  fi
}

# ==============================================================================
# Run Audit Report
# ==============================================================================
run_audit() {
  ensure_tools

  local start_ts
  start_ts=$(date +%s)

  hr
  printf " %sStorage Audit v%s%s   |  %shttps://github.com/Helloyryr/vps-bench-script%s\n" "$BOLD" "$VERSION" "$NC" "$CYAN" "$NC"
  kv "$(tr_msg "Timestamp" "测试时间")" "$(date -u '+%Y-%m-%d %H:%M UTC')  (${GREEN}$(tr_msg "Unfiltered Storage VPS Audit" "Storage VPS 深度无滤镜实测")${NC})" ""
  kv "$(tr_msg "WorkDir" "测试目录")" "${WORKDIR}  (${YELLOW}$(get_fstype "$WORKDIR")${NC})" "$CYAN"
  hr

  # --- 1. Hardware, Virtualization & Overselling ---
  local OS_NAME VIRT_TYPE BALLOON KSM_STAT KSM_TEXT CG_INFO=""
  OS_NAME=$(awk -F= '/^PRETTY_NAME=/{gsub(/"/,"",$2); print $2; exit}' /etc/os-release 2>/dev/null || uname -s)
  VIRT_TYPE=$(detect_virt)
  detect_cpu_info
  detect_mem_info

  if grep -qw 'virtio_balloon' /proc/modules 2>/dev/null || [ -d /sys/bus/virtio/drivers/virtio_balloon ]; then
    BALLOON="Balloon:Yes"
  else
    BALLOON="Balloon:No"
  fi
  KSM_STAT=$([ -r /sys/kernel/mm/ksm/run ] && cat /sys/kernel/mm/ksm/run 2>/dev/null || echo "0")
  [ "$KSM_STAT" = "1" ] && KSM_TEXT="KSM:On" || KSM_TEXT="KSM:Off"

  if [ -r /sys/fs/cgroup/io.max ]; then
    local cg_io
    cg_io=$(awk 'NF>1 {print $0; exit}' /sys/fs/cgroup/io.max 2>/dev/null)
    [ -n "$cg_io" ] && CG_INFO="${CG_INFO} | IO-Cap:Yes"
  fi
  if [ -r /sys/fs/cgroup/memory.max ] && [ "${MEM_TOTAL_KB:-0}" -gt 0 ]; then
    local cg_mem
    cg_mem=$(cat /sys/fs/cgroup/memory.max 2>/dev/null)
    if [[ "$cg_mem" =~ ^[0-9]+$ ]] && [ "$cg_mem" -lt $((MEM_TOTAL_KB * 1024)) ]; then
      CG_INFO="${CG_INFO} | RAM-Cap:$((cg_mem / 1048576))M"
    fi
  fi

  local DF_SRC DF_FT DF_CAP INODE_INFO DISK_Q
  DF_SRC=$(df -P "$WORKDIR" 2>/dev/null | awk 'NR==2 {print $1}')
  DF_FT=$(get_fstype "$WORKDIR")
  DF_CAP=$(df -Ph "$WORKDIR" 2>/dev/null | awk 'NR==2 && NF>=5 {print $4 " Free / " $2 " Total (" $5 ")"}')
  [ -z "$DF_CAP" ] && DF_CAP=$(df -Pk "$WORKDIR" 2>/dev/null | awk 'NR==2 {printf "%.1fG Free / %.1fG Total (%s)", $4/1048576, $2/1048576, $5}')
  INODE_INFO=$(df -Pi "$WORKDIR" 2>/dev/null | awk 'NR==2 && NF>=5 {if (($2+0)==0) print "Dynamic"; else print $4 " Free (" $5 ")"}')
  [ -z "$INODE_INFO" ] && INODE_INFO="N/A"
  DISK_Q=$(detect_disk_queue "$DF_SRC")

  local TCP_CC TCP_QD c_i1 c_i2 IDLE_WAIT IDLE_ST
  TCP_CC=$(cat /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null || echo "N/A")
  TCP_QD=$(cat /proc/sys/net/core/default_qdisc 2>/dev/null || echo "N/A")
  c_i1=$(read_cpu_stat); sleep 1; c_i2=$(read_cpu_stat)
  IDLE_WAIT=$(get_cpu_metric "$c_i1" "$c_i2" 1)
  IDLE_ST=$(get_cpu_metric "$c_i1" "$c_i2" 2)

  local CPU_FREQ_STR=""
  [ -n "$CPU_MHZ" ] && [ "$CPU_MHZ" != "0" ] && CPU_FREQ_STR=" @ ${CPU_MHZ}MHz"

  kv "$(tr_msg "CPU Model" "CPU 规格")" "${CPU_MODEL} (${YELLOW}${CPU_CORES} vCPU${CPU_FREQ_STR}, ${ARCH}${NC}, ${GREEN}${AES_FLAG}${NC})" "$CYAN"
  kv "$(tr_msg "OS / Virt" "系统 / 虚拟化")" "${OS_NAME} (${YELLOW}${VIRT_TYPE} / $(uname -r | cut -d- -f1)${NC})" "$CYAN"
  kv "$(tr_msg "Memory / Swap" "内存 / Swap")" "${MEM_TOTAL} (${MEM_AVAIL} Free) | Swap: ${SWAP_TOTAL}" "$CYAN"
  kv "$(tr_msg "Oversell Hints" "超开特征检测")" "${BALLOON} | ${KSM_TEXT}${CG_INFO}" "$GREEN"
  kv "$(tr_msg "Disk Space" "磁盘可用空间")" "${DF_CAP}  [${DF_SRC} (${DF_FT:-unknown})]" "$YELLOW"
  kv "$(tr_msg "Inodes / Queue" "Inode / 队列")" "${INODE_INFO} | ${DISK_Q}" "$CYAN"
  kv "$(tr_msg "TCP / Idle Load" "TCP / 空载监控")" "${TCP_CC} + ${TCP_QD} | IOwait:${IDLE_WAIT}% Steal:${IDLE_ST}%" "$CYAN"
  hr

  # --- 2. Sustained Sequential Write / Read (Cache-Cliff Test) ---
  local AVAIL_MIB MAX_SAFE_GB
  AVAIL_MIB=$(df -Pk "$WORKDIR" 2>/dev/null | awk 'NR==2 {printf "%.0f", $4 / 1024}')
  AVAIL_MIB=${AVAIL_MIB:-0}
  MAX_SAFE_GB=$(( (AVAIL_MIB - 2048) / 1024 ))

  local DD_WFLAG="" DD_RFLAG="" D_TAG="BUFFERED"
  if dd if=/dev/zero of="$WORKDIR/.probe" bs=4096 count=1 oflag=direct >/dev/null 2>&1; then
    DD_WFLAG="oflag=direct"; D_TAG="O_DIRECT"
    if dd if="$WORKDIR/.probe" of=/dev/null bs=4096 count=1 iflag=direct >/dev/null 2>&1; then
      DD_RFLAG="iflag=direct"
    fi
  elif dd if=/dev/zero of="$WORKDIR/.probe" bs=4096 count=1 conv=fdatasync >/dev/null 2>&1; then
    DD_WFLAG="conv=fdatasync"; D_TAG="FDATASYNC"
  elif dd if=/dev/zero of="$WORKDIR/.probe" bs=4096 count=1 conv=fsync >/dev/null 2>&1; then
    DD_WFLAG="conv=fsync"; D_TAG="FSYNC"
  fi
  rm -f "$WORKDIR/.probe"

  if [ "$MAX_SAFE_GB" -ge 2 ]; then
    local ACTUAL_GB=$TEST_GB
    [ "$ACTUAL_GB" -gt "$MAX_SAFE_GB" ] && ACTUAL_GB=$MAX_SAFE_GB

    printf " %s[%s]%s %s x 1GiB Write + Read (%s%s%s)\n" \
      "$BOLD" "$(tr_msg "Sustained Sequential Test" "持续大文件防缓存悬崖测试")" "$NC" \
      "$ACTUAL_GB" "$YELLOW" "$D_TAG" "$NC"
    print_seq_row \
      "$(tr_msg "Chunk" "进度")" \
      "$(tr_msg "Write Speed" "写入速度")" \
      "IOwait" "Steal" \
      "$(tr_msg "Cumulative" "累计均速")" "" "" ""
    hr

    local SUM_MS=0 F2_MS=0 TL_MS=0 TL_CNT=0 PK_W="0.0" PK_S="0.0" MIN_SPD="999999" MAX_SPD="0"
    local i c1 c2 t1 t2 dms spd avg iw st dd_ok=1 written_chunks=0

    for ((i = 1; i <= ACTUAL_GB; i++)); do
      c1=$(read_cpu_stat); t1=$(now_ms)
      if ! dd if=/dev/zero of="$WORKDIR/chunk_${i}.bin" bs=1M count=1024 $DD_WFLAG >/dev/null 2>&1; then
        dd_ok=0
        printf " %02d GiB    %sFailed (Write Error / Disk Full)%s\n" "$i" "$RED" "$NC"
        break
      fi
      [ "$D_TAG" = "BUFFERED" ] && sync
      t2=$(now_ms); c2=$(read_cpu_stat)
      written_chunks=$i
      dms=$((t2 - t1)); [ "$dms" -le 0 ] && dms=1
      SUM_MS=$((SUM_MS + dms))
      if [ "$i" -le 2 ]; then
        F2_MS=$((F2_MS + dms))
      else
        TL_MS=$((TL_MS + dms)); TL_CNT=$((TL_CNT + 1))
      fi

      spd=$(awk -v d="$dms" 'BEGIN { printf "%.1f", 1024000.0 / d }')
      avg=$(awk -v n="$i" -v s="$SUM_MS" 'BEGIN { printf "%.1f", (n * 1024000.0) / s }')
      MIN_SPD=$(awk -v a="$MIN_SPD" -v b="$spd" 'BEGIN { print (b+0 < a+0) ? b : a }')
      MAX_SPD=$(awk -v a="$MAX_SPD" -v b="$spd" 'BEGIN { print (b+0 > a+0) ? b : a }')
      iw=$(get_cpu_metric "$c1" "$c2" 1); st=$(get_cpu_metric "$c1" "$c2" 2)
      PK_W=$(awk -v a="$PK_W" -v b="$iw" 'BEGIN { print (b+0 > a+0) ? b : a }')
      PK_S=$(awk -v a="$PK_S" -v b="$st" 'BEGIN { print (b+0 > a+0) ? b : a }')

      print_seq_row "$(printf '%02d GiB' "$i")" "${spd} MiB/s" "${iw}%" "${st}%" "${avg} MiB/s" "$CYAN" "$YELLOW" "$GREEN"
    done

    if [ "$written_chunks" -ge 1 ]; then
      hr
      local W_AVG
      W_AVG=$(awk -v n="$written_chunks" -v s="$SUM_MS" 'BEGIN { printf "%.1f", (n * 1024000.0) / s }')
      if [ "$TL_CNT" -gt 0 ]; then
        local F2_AVG TL_AVG CLIFF_TAG
        F2_AVG=$(awk -v s="$F2_MS" 'BEGIN { printf "%.1f", (2 * 1024000.0) / s }')
        TL_AVG=$(awk -v n="$TL_CNT" -v s="$TL_MS" 'BEGIN { printf "%.1f", (n * 1024000.0) / s }')
        CLIFF_TAG=$(awk -v f="$F2_AVG" -v t="$TL_AVG" -v r="$RED" -v g="$GREEN" -v nc="$NC" 'BEGIN {
          if (f > 0 && t < f * 0.60) printf "%s[Cache Cliff]%s", r, nc;
          else printf "%s[Steady]%s", g, nc;
        }')
        kv "$(tr_msg "Sustained Write Avg" "持续写入均速")" \
          "${W_AVG} MiB/s  ($(tr_msg "First 2G" "前2G"): ${F2_AVG} -> $(tr_msg "Tail" "稳态"): ${GREEN}${TL_AVG} MiB/s${NC}) ${CLIFF_TAG}" "$YELLOW"
      else
        kv "$(tr_msg "Sustained Write Avg" "持续写入均速")" "${W_AVG} MiB/s  (Min: ${MIN_SPD} / Peak: ${MAX_SPD})" "$YELLOW"
      fi
      kv "$(tr_msg "Peak Host Load" "高压并发负载")" "Peak IOwait: ${YELLOW}${PK_W}%${NC}  |  Peak CPU Steal: ${GREEN}${PK_S}%${NC}" ""

      if [ "$dd_ok" -eq 1 ]; then
        local R_CNT=$written_chunks R_TAG
        [ "$R_CNT" -gt 4 ] && R_CNT=4
        local R_FLAG="$DD_RFLAG"
        if [ -z "$R_FLAG" ]; then
          if dd if="$WORKDIR/chunk_1.bin" of=/dev/null bs=1M count=1 iflag=nocache >/dev/null 2>&1; then
            R_FLAG="iflag=nocache"; R_TAG="NOCACHE"
          else
            R_TAG="$(tr_msg "PageCache" "缓存读")"
          fi
        else
          R_TAG="$(tr_msg "Uncached" "无缓存")"
        fi

        status_msg "$(tr_msg "Testing ${R_CNT} GiB read (${R_TAG})..." "正在测试 ${R_CNT} GiB 读取 (${R_TAG})...")"
        local c_r1 t_r1 c_r2 t_r2 r_dms r_ok=1
        c_r1=$(read_cpu_stat); t_r1=$(now_ms)
        for ((i = 1; i <= R_CNT; i++)); do
          if ! dd if="$WORKDIR/chunk_${i}.bin" of=/dev/null bs=1M $R_FLAG >/dev/null 2>&1; then
            r_ok=0; break
          fi
        done
        t_r2=$(now_ms); c_r2=$(read_cpu_stat)
        status_clear

        if [ "$r_ok" -eq 1 ]; then
          r_dms=$((t_r2 - t_r1)); [ "$r_dms" -le 0 ] && r_dms=1
          local R_AVG
          R_AVG=$(awk -v n="$R_CNT" -v d="$r_dms" 'BEGIN { printf "%.1f", (n * 1024000.0) / d }')
          kv "$(tr_msg "Read (${R_CNT}G, ${R_TAG})" "读取速度(${R_CNT}G/${R_TAG})")" \
            "${R_AVG} MiB/s  (IOwait: $(get_cpu_metric "$c_r1" "$c_r2" 1)% | Steal: $(get_cpu_metric "$c_r1" "$c_r2" 2)%)" "$CYAN"
        else
          kv "$(tr_msg "Read Test" "读取测试")" "Failed" "$RED"
        fi
      fi
    fi
    rm -f "$WORKDIR"/chunk_*.bin
    sync -f "$WORKDIR" 2>/dev/null || sync
  else
    kv "$(tr_msg "Sequential Test" "持续大文件测试")" \
      "$(tr_msg "Skipped (Free space < 4 GiB: ${AVAIL_MIB} MiB)" "已跳过 (可用空间不足 4 GiB: ${AVAIL_MIB} MiB)")" "$YELLOW"
  fi
  hr

  # --- 3. Small-File Metadata & FIO Matrix ---
  local TOTAL_INODES FREE_INODES
  TOTAL_INODES=$(df -Pi "$WORKDIR" 2>/dev/null | awk 'NR==2 && NF>=5 {print $2+0}')
  FREE_INODES=$(df -Pi "$WORKDIR" 2>/dev/null | awk 'NR==2 && NF>=5 {print $4+0}')
  if [ -z "$TOTAL_INODES" ] || [ "$TOTAL_INODES" -eq 0 ] || [ "${FREE_INODES:-0}" -gt $((SMALL_FILES + 500)) ]; then
    local SM_DIR="$WORKDIR/smallfiles"
    mkdir -p "$SM_DIR"
    status_msg "$(tr_msg "Testing ${SMALL_FILES} x 4KB small-file create/sync/delete..." "正在测试 ${SMALL_FILES} 个 4KB 小文件读写...")"
    local t_sf1 t_sf2 t_rm1 t_rm2
    t_sf1=$(now_ms)
    awk -v n="$SMALL_FILES" -v dir="$SM_DIR" 'BEGIN {
      buf = sprintf("%4095s", "x");
      for (i = 1; i <= n; i++) { f = dir "/f_" i ".dat"; print buf > f; close(f); }
    }'
    sync -f "$SM_DIR" 2>/dev/null || sync
    t_sf2=$(now_ms)
    t_rm1=$(now_ms); rm -rf "$SM_DIR"; sync -f "$WORKDIR" 2>/dev/null || sync; t_rm2=$(now_ms)
    status_clear

    local SF_C SF_R SF_D
    SF_C=$(awk -v a="$t_sf1" -v b="$t_sf2" 'BEGIN { d=(b-a)/1000.0; printf "%.2f", (d<=0?0.01:d) }')
    SF_R=$(awk -v n="$SMALL_FILES" -v d="$SF_C" 'BEGIN { printf "%.0f", n/d }')
    SF_D=$(awk -v a="$t_rm1" -v b="$t_rm2" 'BEGIN { d=(b-a)/1000.0; printf "%.2f", (d<=0?0.01:d) }')
    kv "$(tr_msg "4K Files (${SMALL_FILES})" "4K小文件(${SMALL_FILES}个)")" \
      "$(tr_msg "Create+sync" "创建+sync"): ${GREEN}${SF_C}s${NC} (${SF_R} files/s) | $(tr_msg "Delete" "删除"): ${GREEN}${SF_D}s${NC}" ""
  else
    kv "$(tr_msg "4K Small Files" "4K小文件测试")" "$(tr_msg "Skipped (Low free inodes: ${FREE_INODES})" "已跳过 (剩余 Inode 不足: ${FREE_INODES})")" "$YELLOW"
  fi

  if command -v fio >/dev/null 2>&1; then
    AVAIL_MIB=$(df -Pk "$WORKDIR" 2>/dev/null | awk 'NR==2 {printf "%.0f", $4 / 1024}')
    AVAIL_MIB=${AVAIL_MIB:-0}
    local FIO_SEQ_SZ="2G" FIO_4K_SZ="512M"
    if [ "$AVAIL_MIB" -lt 2600 ]; then
      FIO_SEQ_SZ="512M"; FIO_4K_SZ="256M"
    fi

    if [ "$AVAIL_MIB" -ge 800 ]; then
      local FIO_ENG="" FIO_DIR=1 FIO_EXTRA=""
      local eng dmode
      for dmode in 1 0; do
        for eng in libaio psync; do
          if fio --name=p --filename="$WORKDIR/.fio_probe" --size=64k --bs=4k --rw=write \
              --direct="$dmode" --ioengine="$eng" >/dev/null 2>&1; then
            FIO_ENG="$eng"; FIO_DIR="$dmode"; break 2
          fi
        done
      done
      rm -f "$WORKDIR/.fio_probe"

      if [ -n "$FIO_ENG" ]; then
        [ "$FIO_DIR" -eq 0 ] && FIO_EXTRA="--end_fsync=1 --invalidate=1"
        local FIO_DIR_SHORT="O_DIRECT" FIO_MODE_TAG="O_DIRECT/${FIO_ENG}"
        if [ "$FIO_DIR" -eq 0 ]; then
          FIO_DIR_SHORT="Buffered"
          FIO_MODE_TAG="Buffered+fsync/${FIO_ENG}"
        fi

        local SEQ_FILE="$WORKDIR/fio_seq.bin"
        local R4_FILE="$WORKDIR/fio_4k.bin"

        status_msg "[FIO 1/4] 1M Seq Write (15s, ${FIO_MODE_TAG})..."
        local RAW_W RAW_R RAW_M RAW_4
        RAW_W=$(fio --name=sw --filename="$SEQ_FILE" --size="$FIO_SEQ_SZ" --bs=1M --rw=write \
          --direct="$FIO_DIR" --ioengine="$FIO_ENG" --iodepth=1 --numjobs=1 \
          --time_based --runtime=15 --group_reporting $FIO_EXTRA 2>/dev/null | parse_fio)

        status_msg "[FIO 2/4] 1M Seq Read (15s, ${FIO_MODE_TAG})..."
        RAW_R=$(fio --name=sr --filename="$SEQ_FILE" --size="$FIO_SEQ_SZ" --bs=1M --rw=read \
          --direct="$FIO_DIR" --ioengine="$FIO_ENG" --iodepth=1 --numjobs=1 \
          --time_based --runtime=15 --group_reporting $FIO_EXTRA 2>/dev/null | parse_fio)

        status_msg "[FIO 3/4] 256K 70R/30W Mix (20s, ${FIO_MODE_TAG})..."
        RAW_M=$(fio --name=mx --filename="$SEQ_FILE" --size="$FIO_SEQ_SZ" --bs=256k --rw=rw --rwmixread=70 \
          --direct="$FIO_DIR" --ioengine="$FIO_ENG" --iodepth=4 --numjobs=1 \
          --time_based --runtime=20 --group_reporting $FIO_EXTRA 2>/dev/null | parse_fio)
        rm -f "$SEQ_FILE"

        status_msg "[FIO 4/4] 4K RandRW QD1 Latency (15s, ${FIO_MODE_TAG})..."
        RAW_4=$(fio --name=r4 --filename="$R4_FILE" --size="$FIO_4K_SZ" --bs=4k --rw=randrw --rwmixread=50 \
          --direct="$FIO_DIR" --ioengine="$FIO_ENG" --iodepth=1 --numjobs=1 \
          --time_based --runtime=15 --group_reporting $FIO_EXTRA 2>/dev/null | parse_fio)
        rm -f "$R4_FILE"
        status_clear

        local R1_BW W1_BW R1_IO W1_IO R1_LT W1_LT
        local RM_BW WM_BW RM_IO WM_IO RM_LT WM_LT
        local R4_BW W4_BW R4_IO W4_IO R4_LT W4_LT
        IFS='|' read -r R1_BW _ R1_IO _ R1_LT _ <<< "$RAW_R"
        IFS='|' read -r _ W1_BW _ W1_IO _ W1_LT <<< "$RAW_W"
        IFS='|' read -r RM_BW WM_BW RM_IO WM_IO RM_LT WM_LT <<< "$RAW_M"
        IFS='|' read -r R4_BW W4_BW R4_IO W4_IO R4_LT W4_LT <<< "$RAW_4"

        echo ""
        printf " %-14s %-12s %-12s %-15s %-15s\n" \
          "FIO (${FIO_DIR_SHORT})" "Read" "Write" "IOPS(R/W)" "Lat(R/W)"
        printf " %-14s %s%-12s%s %s%-12s%s %-15s %s%-15s%s\n" \
          "1M Seq (QD1)" "$CYAN" "${R1_BW:--}" "$NC" "$GREEN" "${W1_BW:--}" "$NC" "${R1_IO:--}/${W1_IO:--}" "$YELLOW" "${R1_LT:--}/${W1_LT:--}ms" "$NC"
        printf " %-14s %s%-12s%s %s%-12s%s %-15s %s%-15s%s\n" \
          "256K Mix (QD4)" "$CYAN" "${RM_BW:--}" "$NC" "$GREEN" "${WM_BW:--}" "$NC" "${RM_IO:--}/${WM_IO:--}" "$YELLOW" "${RM_LT:--}/${WM_LT:--}ms" "$NC"
        printf " %-14s %s%-12s%s %s%-12s%s %-15s %s%-15s%s\n" \
          "4K Rand (QD1)" "$CYAN" "${R4_BW:--}" "$NC" "$GREEN" "${W4_BW:--}" "$NC" "${R4_IO:--}/${W4_IO:--}" "$YELLOW" "${R4_LT:--}/${W4_LT:--}ms" "$NC"
      else
        kv "FIO Benchmark" "$(tr_msg "Skipped (No usable FIO engine)" "已跳过 (无可用 FIO 引擎)")" "$YELLOW"
      fi
    else
      kv "FIO Benchmark" "$(tr_msg "Skipped (Free space < 800 MiB)" "已跳过 (剩余空间不足 800 MiB)")" "$YELLOW"
    fi
  else
    kv "FIO Benchmark" "$(tr_msg "Not installed (install fio for random I/O & latency matrix)" "未安装 fio (跳过随机/混合 IOPS 测试)")" "$YELLOW"
  fi
  hr

  # --- 4. Adaptive Dual-Stack Cloudflare Throughput ---
  if [ "$RUN_NET" -eq 1 ] && command -v curl >/dev/null 2>&1; then
    local CF_UA="Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 Chrome/130.0.0.0 Safari/537.36"
    local CF_REF="https://speed.cloudflare.com/"
    status_msg "$(tr_msg "Testing dual-stack connectivity & Cloudflare throughput..." "正在检测双栈连通性与 Cloudflare 节点吞吐...")"

    local V4_OK=0 V6_OK=0 IP_OPT="-4" IP_LABEL="IPv4" TRACE_V4="" TRACE_V6="" TRACE_COLO=""
    TRACE_V4=$(curl -4 -fsS --max-time 5 "https://www.cloudflare.com/cdn-cgi/trace" 2>/dev/null) && V4_OK=1
    TRACE_V6=$(curl -6 -fsS --max-time 5 "https://www.cloudflare.com/cdn-cgi/trace" 2>/dev/null) && V6_OK=1

    if [ "$V4_OK" -eq 0 ] && [ "$V6_OK" -eq 1 ]; then
      IP_OPT="-6"; IP_LABEL="IPv6"
      TRACE_COLO=$(printf "%s\n" "$TRACE_V6" | awk -F= '/^colo=/ {print $2; exit}' | tr -d '\r\n ')
    elif [ "$V4_OK" -eq 1 ]; then
      TRACE_COLO=$(printf "%s\n" "$TRACE_V4" | awk -F= '/^colo=/ {print $2; exit}' | tr -d '\r\n ')
    fi

    if [ "$V4_OK" -eq 1 ] || [ "$V6_OK" -eq 1 ]; then
      local PROBE_OUT PROBE_SPD SZ_LINE DL_BYTES MT_BYTES UP_MB
      PROBE_OUT=$(curl "$IP_OPT" -s -L --max-time 12 -A "$CF_UA" -H "Referer: $CF_REF" -o /dev/null \
        -w "%{http_code}|%{speed_download}" "https://speed.cloudflare.com/__down?bytes=5000000" 2>/dev/null)
      PROBE_SPD=$(printf "%s" "$PROBE_OUT" | cut -d'|' -f2)

      SZ_LINE=$(awk -v s="${PROBE_SPD:-0}" 'BEGIN {
        mbps = s * 8.0 / 1e6;
        if (mbps < 30)       print "15000000|10000000|5";
        else if (mbps < 300) print "50000000|35000000|20";
        else                 print "95000000|75000000|50";
      }')
      IFS='|' read -r DL_BYTES MT_BYTES UP_MB <<< "$SZ_LINE"

      local CF_1T CF_RAY CF_CODE CF_TTFB CF_SPD CF_SIZE CF_1T_STR
      CF_1T=$(curl "$IP_OPT" -s -L --max-time 45 -A "$CF_UA" -H "Referer: $CF_REF" -D "$WORKDIR/cf_hdr" -o /dev/null \
        -w "%{http_code}|%{time_starttransfer}|%{speed_download}|%{size_download}" \
        "https://speed.cloudflare.com/__down?bytes=${DL_BYTES}" 2>/dev/null)
      CF_RAY=$(grep -i '^cf-ray:' "$WORKDIR/cf_hdr" 2>/dev/null | tail -n1 | awk -F'-' '{print $NF}' | tr -d '\r\n ')
      [ -z "$CF_RAY" ] && CF_RAY="$TRACE_COLO"
      IFS='|' read -r CF_CODE CF_TTFB CF_SPD CF_SIZE <<< "$CF_1T"

      if [ "$CF_CODE" = "200" ] && [ "${CF_SIZE:-0}" -ge 2000000 ]; then
        CF_1T_STR=$(awk -v s="$CF_SPD" -v t="$CF_TTFB" -v b="$CF_SIZE" \
          'BEGIN { printf "%.2f Mbps (%.2f MiB/s)  [%.0fMB, TTFB %.2fs]", s*8/1e6, s/1048576, b/1e6, t }')
      else
        local CF_FB FB_CODE FB_SPD FB_SIZE
        CF_FB=$(curl "$IP_OPT" -s -L --max-time 45 -o /dev/null -w "%{http_code}|%{speed_download}|%{size_download}" \
          "https://cachefly.cachefly.net/100mb.test" 2>/dev/null)
        IFS='|' read -r FB_CODE FB_SPD FB_SIZE <<< "$CF_FB"
        if [ "$FB_CODE" = "200" ] && [ "${FB_SIZE:-0}" -ge 5000000 ]; then
          CF_1T_STR=$(awk -v s="$FB_SPD" -v b="$FB_SIZE" \
            'BEGIN { printf "%.2f Mbps (%.2f MiB/s)  [CacheFly %.0fMB]", s*8/1e6, s/1048576, b/1e6 }')
        else
          CF_1T_STR="Failed (HTTP ${CF_CODE:-000})"
        fi
      fi

      local t_4d1 t_4d2 d4_ms OK_BYTES CF_4T_STR k pid
      BG_PIDS=""
      t_4d1=$(now_ms)
      for k in 1 2 3 4; do
        curl "$IP_OPT" -s -L --max-time 45 -A "$CF_UA" -H "Referer: $CF_REF" -o /dev/null \
          -w "%{http_code}|%{size_download}\n" "https://speed.cloudflare.com/__down?bytes=${MT_BYTES}" \
          > "$WORKDIR/cf4_${k}.out" 2>/dev/null &
        BG_PIDS="$BG_PIDS $!"
      done
      for pid in $BG_PIDS; do wait "$pid" 2>/dev/null || true; done
      BG_PIDS=""
      t_4d2=$(now_ms)
      d4_ms=$((t_4d2 - t_4d1)); [ "$d4_ms" -le 0 ] && d4_ms=1
      OK_BYTES=$(awk -F'|' '$1=="200" {sum+=$2} END {printf "%.0f", sum+0}' "$WORKDIR"/cf4_*.out 2>/dev/null)
      if [ "${OK_BYTES:-0}" -ge 4000000 ]; then
        CF_4T_STR=$(awk -v b="$OK_BYTES" -v d="$d4_ms" \
          'BEGIN { printf "%.2f Mbps (%.2f MiB/s)  [%.0fMB]", (b*8.0)/(d/1000.0)/1e6, (b/1048576.0)/(d/1000.0), b/1e6 }')
      else
        CF_4T_STR="Failed (Bytes: ${OK_BYTES:-0})"
      fi

      local CF_UP_STR="Failed (Payload Gen Error)"
      if dd if=/dev/zero of="$WORKDIR/up.bin" bs=1000000 count="$UP_MB" >/dev/null 2>&1 && [ -s "$WORKDIR/up.bin" ]; then
        local CF_UP UP_CODE UP_SPD UP_SIZE
        CF_UP=$(curl "$IP_OPT" -s -L --max-time 45 -A "$CF_UA" -H "Referer: $CF_REF" -o /dev/null \
          -X POST --data-binary "@$WORKDIR/up.bin" -w "%{http_code}|%{speed_upload}|%{size_upload}" \
          "https://speed.cloudflare.com/__up" 2>/dev/null)
        IFS='|' read -r UP_CODE UP_SPD UP_SIZE <<< "$CF_UP"
        if [ "$UP_CODE" = "200" ] && [ "${UP_SIZE:-0}" -ge 1000000 ]; then
          CF_UP_STR=$(awk -v s="$UP_SPD" -v b="$UP_SIZE" \
            'BEGIN { printf "%.2f Mbps (%.2f MiB/s)  [%.0fMB]", s*8/1e6, s/1048576, b/1e6 }')
        else
          CF_UP_STR="Failed (HTTP ${UP_CODE:-000})"
        fi
      fi
      rm -f "$WORKDIR/up.bin"
      status_clear

      local V4_TXT V6_TXT
      [ "$V4_OK" -eq 1 ] && V4_TXT="${GREEN}Online${NC}" || V4_TXT="${YELLOW}Offline${NC}"
      [ "$V6_OK" -eq 1 ] && V6_TXT="${GREEN}Online${NC}" || V6_TXT="${YELLOW}Offline${NC}"

      kv "$(tr_msg "CF Edge / Stack" "Cloudflare 节点")" "${CF_RAY:-Unknown} (${IP_LABEL})  |  IPv4: ${V4_TXT}  IPv6: ${V6_TXT}" ""
      kv "$(tr_msg "CF Download (1T)" "单线程 CF 下载")" "${CF_1T_STR}" "$CYAN"
      kv "$(tr_msg "CF Download (4T)" "4 线程并发下载")" "${CF_4T_STR}" "$GREEN"
      kv "$(tr_msg "CF Upload (1T)" "单线程 CF 上传")" "${CF_UP_STR}" "$YELLOW"
    else
      status_clear
      kv "$(tr_msg "Network Test" "网络测速")" "$(tr_msg "Offline (Both IPv4 & IPv6 unreachable)" "网络不可达 (IPv4/IPv6 均离线)")" "$RED"
    fi
    hr
  fi

  local elapsed=$(( $(date +%s) - start_ts ))
  printf " %s[OK]%s %s (%ss) | %sStorage Audit v%s%s\n" \
    "$GREEN" "$NC" "$(tr_msg "Finished cleanly" "测试完成，临时文件已无残留清理")" "$elapsed" "$BOLD" "$VERSION" "$NC"
  hr
}

if [ -n "$OUT_FILE" ] || [ "$SHARE_LOG" -eq 1 ]; then
  LOG_RAW="$WORKDIR/audit.raw.log"
  run_audit | tee "$LOG_RAW"
  ESC_CH=$(printf '\033')
  sed "s/${ESC_CH}\[[0-9;]*[a-zA-Z]//g" "$LOG_RAW" > "$WORKDIR/audit.clean.log"

  if [ -n "$OUT_FILE" ]; then
    cp "$WORKDIR/audit.clean.log" "$OUT_FILE" && \
      printf " %sReport saved:%s %s\n" "$GREEN" "$NC" "$OUT_FILE"
  fi
  if [ "$SHARE_LOG" -eq 1 ] && command -v curl >/dev/null 2>&1; then
    PASTE_URL=""
    try_paste() {
      local url
      url=$("$@" 2>/dev/null | head -n1 | tr -d '\r\n "')
      case "$url" in
        https://*|http://*) PASTE_URL="$url"; return 0 ;;
      esac
      return 1
    }
    try_paste curl -fsS --max-time 15 --data-binary @"$WORKDIR/audit.clean.log" "https://paste.rs/" \
      || try_paste curl -fsS --max-time 15 -F "content=<-" "https://dpaste.com/api/v2/" < "$WORKDIR/audit.clean.log" \
      || try_paste curl -fsS --max-time 15 -F "format=url" -F "content=<-" "https://dpaste.org/api/" < "$WORKDIR/audit.clean.log" \
      || try_paste curl -fsS --max-time 15 --data-binary @"$WORKDIR/audit.clean.log" "https://paste.c-net.org/" \
      || true
    if [ -n "$PASTE_URL" ]; then
      printf " %sShare Link:%s %s\n" "$CYAN" "$NC" "$PASTE_URL"
    else
      printf " %sShare failed (all paste services unreachable or rate-limited)%s\n" "$YELLOW" "$NC"
    fi
  fi
else
  run_audit
fi
