#!/usr/bin/env bash
# Storage Audit v3.0.3 -- Deep, Anti-Cheat & Unfiltered Storage VPS Benchmark
# Part of vps-bench-script (https://github.com/Helloyryr/vps-bench-script)
# Usage: bash storage-audit.sh [options] [write_gb]

export LC_ALL=C
export PATH="$PATH:/usr/local/sbin:/usr/sbin:/sbin"

VERSION="3.0.3"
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

# ==============================================================================
# Help & Argument Parsing
# ==============================================================================
show_help() {
  cat <<'EOF'
Storage Audit v3.0.3 - Deep & Anti-Cheat Storage VPS Benchmark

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

while [ $# -gt 0 ]; do
  case "$1" in
    -d|--dir)
      [ -n "${2:-}" ] || { echo "Error: --dir requires a path argument" >&2; exit 1; }
      TARGET_DIR="$2"; shift 2 ;;
    -g|--gb)
      [ -n "${2:-}" ] || { echo "Error: --gb requires an integer" >&2; exit 1; }
      TEST_GB="$2"; shift 2 ;;
    -f|--fast) TEST_GB=4; FAST_MODE=1; shift ;;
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

# Fail fast if output report path is not writable
if [ -n "$OUT_FILE" ]; then
  _out_dir=$(dirname -- "$OUT_FILE")
  if [ ! -d "$_out_dir" ] || [ ! -w "$_out_dir" ]; then
    echo "Error: output directory '$_out_dir' does not exist or is not writable" >&2
    exit 1
  fi
  if [ -e "$OUT_FILE" ] && { [ -d "$OUT_FILE" ] || [ ! -w "$OUT_FILE" ]; }; then
    echo "Error: output file '$OUT_FILE' is a directory or not writable" >&2
    exit 1
  fi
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
# Safe Filesystem Detection, Process Tree Kill & Sandbox Cleanup
# ==============================================================================
normalize_dir() {
  local p="$1"
  while [ "${#p}" -gt 1 ] && [ "${p%/}" != "$p" ]; do
    p="${p%/}"
  done
  printf "%s" "$p"
}

get_fstype() {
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

is_ram_fs() {
  case "$1" in
    tmpfs|devtmpfs|ramfs) return 0 ;;
    *) return 1 ;;
  esac
}

can_write_probe() {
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

is_preferred_fs_dir() {
  local d="$1" tier="$2" ft
  can_write_probe "$d" || return 1
  ft=$(get_fstype "$d")
  case "$ft" in
    ""|tmpfs|devtmpfs|ramfs|squashfs|proc|sysfs|cgroup|cgroup2|debugfs|tracefs|devpts)
      return 1 ;;
    overlay|overlayfs|fuse*)
      [ "$tier" = "2" ] && return 0 || return 1 ;;
    *)
      return 0 ;;
  esac
}

pick_base_dir() {
  if [ -n "$TARGET_DIR" ]; then
    [ -d "$TARGET_DIR" ] || { echo "Error: target directory '$TARGET_DIR' does not exist" >&2; exit 1; }
    can_write_probe "$TARGET_DIR" || { echo "Error: target directory '$TARGET_DIR' is not writable" >&2; exit 1; }
    normalize_dir "$TARGET_DIR"
    return 0
  fi

  local candidates=() c
  case "$PWD" in
    /|/bin*|/boot*|/dev*|/etc*|/lib*|/proc*|/run*|/sbin*|/sys*|/tmp|/tmp/*|/usr*|/var) ;;
    *) candidates+=("$PWD") ;;
  esac
  candidates+=("/var/tmp" "/root")
  [ -n "${HOME:-}" ] && candidates+=("$HOME")

  # Tier 1: real block/network filesystems (exclude overlay & tmpfs, incl. Debian 13 /tmp tmpfs)
  for c in "${candidates[@]}"; do
    [ -n "$c" ] || continue
    if is_preferred_fs_dir "$c" 1; then
      normalize_dir "$c"; return 0
    fi
  done

  # Tier 2: container overlay / FUSE filesystems (still avoid tmpfs)
  for c in "${candidates[@]}"; do
    [ -n "$c" ] || continue
    if is_preferred_fs_dir "$c" 2; then
      normalize_dir "$c"; return 0
    fi
  done

  # Tier 3: last-resort writable directory
  for c in "/var/tmp" "/tmp" "$PWD"; do
    if can_write_probe "$c"; then
      normalize_dir "$c"; return 0
    fi
  done
  return 1
}

WORKDIR=""
FIFO_DIR=""
UP_TMP_FILE=""
TEE_PID=""
BG_PIDS=()
CLEANED=0

kill_descendants() {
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

cleanup() {
  [ "$CLEANED" -eq 1 ] && return 0
  CLEANED=1
  if [ "${#BG_PIDS[@]}" -gt 0 ]; then
    kill -TERM "${BG_PIDS[@]}" >/dev/null 2>&1 || true
  fi
  [ -n "$TEE_PID" ] && kill -TERM "$TEE_PID" >/dev/null 2>&1 || true
  kill_descendants "$$"
  wait >/dev/null 2>&1 || true
  [ -n "$UP_TMP_FILE" ] && [ -f "$UP_TMP_FILE" ] && rm -f "$UP_TMP_FILE" >/dev/null 2>&1 || true
  [ -n "$FIFO_DIR" ] && [ "$FIFO_DIR" != "/" ] && [ -d "$FIFO_DIR" ] && rm -rf "$FIFO_DIR" >/dev/null 2>&1 || true
  [ -n "$WORKDIR" ] && [ "$WORKDIR" != "/" ] && [ -d "$WORKDIR" ] && rm -rf "$WORKDIR" >/dev/null 2>&1 || true
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

BASE_DIR=$(pick_base_dir) || { echo "Error: no writable directory found" >&2; exit 1; }
if [ "$BASE_DIR" = "/" ]; then
  WORKDIR=$(mktemp -d "/storage-audit.XXXXXX") || { echo "Error: cannot create workdir in /" >&2; exit 1; }
else
  WORKDIR=$(mktemp -d "${BASE_DIR}/storage-audit.XXXXXX") || { echo "Error: cannot create workdir in $BASE_DIR" >&2; exit 1; }
fi
chmod 700 "$WORKDIR" 2>/dev/null || true

WORK_FSTYPE=$(get_fstype "$WORKDIR")
IS_RAM_FS=0
is_ram_fs "$WORK_FSTYPE" && IS_RAM_FS=1

# ==============================================================================
# Helpers: Time (uutils-Safe), CPU Stat, Pkg Install, FIO Probe & Terse Parser
# ==============================================================================
now_ms() {
  # Prefer Bash 5+ built-in $EPOCHREALTIME (0 forks, immune to Ubuntu 26.04 uutils date %3N bugs)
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

ensure_tools() {
  [ "$AUTO_INSTALL" -eq 1 ] || return 0
  local need=()
  command -v fio  >/dev/null 2>&1 || need+=("fio")
  command -v curl >/dev/null 2>&1 || need+=("curl")
  [ "${#need[@]}" -gt 0 ] || return 0

  local sudo_cmd=()
  if [ "$(id -u)" -ne 0 ]; then
    if command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
      sudo_cmd=("sudo" "-n")
    else
      return 0
    fi
  fi

  status_msg "$(tr_msg "Installing dependencies: ${need[*]}..." "正在安装依赖: ${need[*]}...")"
  if command -v apt-get >/dev/null 2>&1; then
    # Put env AFTER sudo (survives env_reset); suspend Ubuntu 22.04/24.04/26.04 needrestart; wait on dpkg lock
    run_with_timeout 60 "${sudo_cmd[@]}" env DEBIAN_FRONTEND=noninteractive NEEDRESTART_SUSPEND=1 NEEDRESTART_MODE=l \
      apt-get -o DPkg::Lock::Timeout=30 update -qq >/dev/null 2>&1 || true
    run_with_timeout 120 "${sudo_cmd[@]}" env DEBIAN_FRONTEND=noninteractive NEEDRESTART_SUSPEND=1 NEEDRESTART_MODE=l \
      apt-get -o DPkg::Lock::Timeout=30 install -y -qq --no-install-recommends "${need[@]}" >/dev/null 2>&1 || true
  elif command -v dnf >/dev/null 2>&1; then
    run_with_timeout 120 "${sudo_cmd[@]}" dnf install -y -q "${need[@]}" >/dev/null 2>&1 || true
  elif command -v yum >/dev/null 2>&1; then
    run_with_timeout 120 "${sudo_cmd[@]}" yum install -y -q "${need[@]}" >/dev/null 2>&1 || true
  elif command -v apk >/dev/null 2>&1; then
    run_with_timeout 60 "${sudo_cmd[@]}" apk add --no-cache -q "${need[@]}" >/dev/null 2>&1 || true
  elif command -v pacman >/dev/null 2>&1; then
    run_with_timeout 120 "${sudo_cmd[@]}" pacman -Sy --noconfirm --needed "${need[@]}" >/dev/null 2>&1 || true
  elif command -v zypper >/dev/null 2>&1; then
    run_with_timeout 120 "${sudo_cmd[@]}" zypper --non-interactive install -y "${need[@]}" >/dev/null 2>&1 || true
  fi
  status_clear
}

# Global FIO capabilities discovered once via safe probe
HAS_FIO=0
FIO_ENG=""
FIO_DIR=1
FIO_TERSE_OK=0
FIO_SEED_OK=0
FIO_FALLOC_OK=0

probe_fio() {
  command -v fio >/dev/null 2>&1 || return 0
  local probe_file="$WORKDIR/.fio_probe" dmode eng out
  for dmode in 1 0; do
    for eng in libaio io_uring psync; do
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

# Parse fio --minimal --terse-version=3 output into 19 pipe-delimited fields:
# 1:err 2:r_bw 3:w_bw 4:r_iops 5:w_iops 6:r_avg 7:w_avg 8:r_p99 9:w_p99
# 10:r_kib 11:w_kib 12:r_io_n 13:w_io_n 14:r_ms 15:w_ms 16:r_p99_ms 17:w_p99_ms 18:r_rt 19:w_rt
parse_fio_terse() {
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
# System, Hardware, Cgroup v1/v2 & Block Topology Probes
# ==============================================================================
detect_virt() {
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

detect_cpu_info() {
  ARCH=$(uname -m 2>/dev/null || echo "unknown")
  CPU_CORES=$(nproc 2>/dev/null || grep -c '^processor' /proc/cpuinfo 2>/dev/null || echo 1)
  CPU_MODEL=""
  CPU_MHZ=""

  if command -v lscpu >/dev/null 2>&1; then
    local lscpu_out
    lscpu_out=$(lscpu 2>/dev/null)
    # Match indented fields introduced in util-linux >= 2.37 (Ubuntu 22.04+/Debian 12+)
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

detect_cgroup_caps() {
  CG_INFO=""
  local cg_rel="" cg_dir="/sys/fs/cgroup"
  if [ -f /sys/fs/cgroup/cgroup.controllers ]; then
    # Cgroup v2
    cg_rel=$(awk -F: '$1=="0" {print $3; exit}' /proc/self/cgroup 2>/dev/null)
    [ -n "$cg_rel" ] && [ -d "/sys/fs/cgroup${cg_rel}" ] && cg_dir="/sys/fs/cgroup${cg_rel}"

    local f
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
    # Cgroup v1 fallback
    if [ -r /sys/fs/cgroup/cpu/cpu.cfs_quota_us ] && [ -r /sys/fs/cgroup/cpu/cpu.cfs_period_us ]; then
      local q1 p1 cap1
      q1=$(cat /sys/fs/cgroup/cpu/cpu.cfs_quota_us 2>/dev/null)
      p1=$(cat /sys/fs/cgroup/cpu/cpu.cfs_period_us 2>/dev/null)
      if [[ "$q1" =~ ^[0-9]+$ ]] && [ "$q1" -gt 0 ] && [[ "$p1" =~ ^[0-9]+$ ]] && [ "$p1" -gt 0 ]; then
        cap1=$(awk -v q="$q1" -v p="$p1" -v c="$CPU_CORES" 'BEGIN { v=q/p; if (v < c - 0.05) printf "%.1f", v }')
        [ -n "$cap1" ] && CG_INFO="${CG_INFO} | CPU-Cap:${cap1}c"
      fi
    fi
    if [ -r /sys/fs/cgroup/memory/memory.limit_in_bytes ] && [ "${MEM_TOTAL_KB:-0}" -gt 0 ]; then
      local cm1
      cm1=$(cat /sys/fs/cgroup/memory/memory.limit_in_bytes 2>/dev/null)
      if [[ "$cm1" =~ ^[0-9]+$ ]] && [ "$cm1" -lt 1125899906842624 ] && [ "$cm1" -lt $((MEM_TOTAL_KB * 1024)) ]; then
        CG_INFO="${CG_INFO} | RAM-Cap:$((cm1 / 1048576))M"
      fi
    fi
    if [ -r /sys/fs/cgroup/blkio/blkio.throttle.write_bps_device ] && [ -s /sys/fs/cgroup/blkio/blkio.throttle.write_bps_device ]; then
      CG_INFO="${CG_INFO} | IO-Cap:Yes"
    fi
  fi
}

# Deep block device resolver (partitions, NVMe, Btrfs subvols, LVM, LUKS, MDRAID)
DISK_BASE=""
DISK_ROTA="-1"
DISK_SCHED="none"
DISK_DISCARD="N/A"
DISK_QUEUE_STR="N/A"

strip_part_name() {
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

detect_disk_info() {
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
    base=$(strip_part_name "$base")
    while [ "$depth" -lt 6 ] && [ -d "/sys/block/$base/slaves" ]; do
      slave=$(ls "/sys/block/$base/slaves" 2>/dev/null | head -n1)
      [ -n "$slave" ] || break
      base=$(strip_part_name "$slave")
      depth=$((depth + 1))
    done
  fi

  if [ -n "$base" ] && [ -r "/sys/block/$base/queue/rotational" ]; then
    DISK_BASE="$base"
    DISK_ROTA=$(cat "/sys/block/$base/queue/rotational" 2>/dev/null)
    # Use substr instead of bracket-class gsub for 100% mawk/gawk/BusyBox compatibility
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
    if [ "$DISK_ROTA" = "1" ]; then
      media_tag="rotational=1"
    else
      media_tag="SSD/NVMe"
    fi
    DISK_QUEUE_STR="${DISK_BASE} (${media_tag} / ${DISK_SCHED} / ${DISK_DISCARD})"
  fi
}

# ==============================================================================
# Run Audit Report
# ==============================================================================
run_audit() {
  ensure_tools
  probe_fio

  local start_ts
  start_ts=$(date +%s)

  hr
  printf " %sStorage Audit v%s%s   |  %shttps://github.com/Helloyryr/vps-bench-script%s\n" "$BOLD" "$VERSION" "$NC" "$CYAN" "$NC"
  kv "$(tr_msg "Timestamp" "测试时间")" "$(date -u '+%Y-%m-%d %H:%M UTC')  (${GREEN}$(tr_msg "Anti-Cheat Storage VPS Audit" "Storage VPS 深度无滤镜实测")${NC})" ""
  kv "$(tr_msg "WorkDir" "测试目录")" "${WORKDIR}  (${YELLOW}${WORK_FSTYPE:-unknown}${NC})" "$CYAN"
  if [ "$IS_RAM_FS" -eq 1 ]; then
    kv "$(tr_msg "WARNING" "严重警告")" "$(tr_msg "RAM-backed FS (${WORK_FSTYPE}) detected! Results reflect RAM, NOT disk!" "检测到内存文件系统 (${WORK_FSTYPE})！以下测速反映的是内存而非真实硬盘！")" "$RED"
  fi
  hr

  # --- 1. Hardware, Virtualization, Cgroups & Overselling ---
  local OS_NAME VIRT_TYPE BALLOON KSM_STAT KSM_TEXT
  OS_NAME=$(awk -F= '/^PRETTY_NAME=/{gsub(/"/,"",$2); print $2; exit}' /etc/os-release 2>/dev/null || uname -s)
  VIRT_TYPE=$(detect_virt)
  detect_cpu_info
  detect_mem_info
  detect_cgroup_caps

  if grep -qw 'virtio_balloon' /proc/modules 2>/dev/null || [ -d /sys/bus/virtio/drivers/virtio_balloon ]; then
    BALLOON="Balloon:Yes"
  else
    BALLOON="Balloon:No"
  fi
  KSM_STAT=$([ -r /sys/kernel/mm/ksm/run ] && cat /sys/kernel/mm/ksm/run 2>/dev/null || echo "0")
  [ "$KSM_STAT" = "1" ] && KSM_TEXT="KSM:On" || KSM_TEXT="KSM:Off"

  local DF_SRC DF_CAP INODE_INFO
  if command -v findmnt >/dev/null 2>&1; then
    DF_SRC=$(findmnt -no SOURCE --target "$WORKDIR" 2>/dev/null | head -n1)
  fi
  [ -z "$DF_SRC" ] && DF_SRC=$(df -P "$WORKDIR" 2>/dev/null | awk 'NR==2 {print $1}')
  DF_CAP=$(df -Ph "$WORKDIR" 2>/dev/null | awk 'NR==2 && NF>=5 {print $4 " Free / " $2 " Total (" $5 ")"}')
  [ -z "$DF_CAP" ] && DF_CAP=$(df -Pk "$WORKDIR" 2>/dev/null | awk 'NR==2 {printf "%.1fG Free / %.1fG Total (%s)", $4/1048576, $2/1048576, $5}')
  INODE_INFO=$(df -Pi "$WORKDIR" 2>/dev/null | awk 'NR==2 && NF>=5 {if (($2+0)==0) print "Dynamic"; else print $4 " Free (" $5 ")"}')
  [ -z "$INODE_INFO" ] && INODE_INFO="N/A"
  detect_disk_info "$DF_SRC" "$WORK_FSTYPE"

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
  kv "$(tr_msg "Disk Space" "磁盘可用空间")" "${DF_CAP}  [${DF_SRC} (${WORK_FSTYPE:-unknown})]" "$YELLOW"
  kv "$(tr_msg "Inodes / Queue" "Inode / 队列")" "${INODE_INFO} | ${DISK_QUEUE_STR}" "$CYAN"
  kv "$(tr_msg "TCP / Idle Load" "TCP / 空载监控")" "${TCP_CC} + ${TCP_QD} | IOwait:${IDLE_WAIT}% Steal:${IDLE_ST}%" "$CYAN"
  hr

  # --- 2. Anti-Cheat Sustained Sequential Write / Read (Cache-Cliff Test) ---
  local AVAIL_MIB MAX_SAFE_GB
  AVAIL_MIB=$(df -Pk "$WORKDIR" 2>/dev/null | awk 'NR==2 {printf "%.0f", $4 / 1024}')
  AVAIL_MIB=${AVAIL_MIB:-0}
  MAX_SAFE_GB=$(( (AVAIL_MIB - 2048) / 1024 ))

  local PREFILLED_FILE=""
  local SEQ_TL_AVG="-1"
  local CLIFF_STATE="none"
  local PK_W="0.0" PK_S="0.0"

  if [ "$MAX_SAFE_GB" -ge 2 ]; then
    local ACTUAL_GB=$TEST_GB
    [ "$ACTUAL_GB" -gt "$MAX_SAFE_GB" ] && ACTUAL_GB=$MAX_SAFE_GB

    local USE_FIO_SEQ=0 SEQ_TAG=""
    local DD_WFLAGS=() DD_RFLAGS=() DD_MODE="BUFFERED"
    if [ "$HAS_FIO" -eq 1 ] && [ "$FIO_TERSE_OK" -eq 1 ]; then
      USE_FIO_SEQ=1
      if [ "$FIO_DIR" -eq 1 ]; then
        SEQ_TAG="O_DIRECT+fsync / RandomData"
      else
        SEQ_TAG="Buffered+fsync / RandomData"
      fi
    else
      if dd if=/dev/zero of="$WORKDIR/.probe" bs=4096 count=1 oflag=direct conv=fdatasync >/dev/null 2>&1; then
        DD_WFLAGS=("oflag=direct" "conv=fdatasync"); DD_MODE="O_DIRECT+FDATASYNC"
      elif dd if=/dev/zero of="$WORKDIR/.probe" bs=4096 count=1 oflag=direct >/dev/null 2>&1; then
        DD_WFLAGS=("oflag=direct"); DD_MODE="O_DIRECT"
      elif dd if=/dev/zero of="$WORKDIR/.probe" bs=4096 count=1 conv=fdatasync >/dev/null 2>&1; then
        DD_WFLAGS=("conv=fdatasync"); DD_MODE="FDATASYNC"
      elif dd if=/dev/zero of="$WORKDIR/.probe" bs=4096 count=1 conv=fsync >/dev/null 2>&1; then
        DD_WFLAGS=("conv=fsync"); DD_MODE="FSYNC"
      fi
      if dd if="$WORKDIR/.probe" of=/dev/null bs=4096 count=1 iflag=direct >/dev/null 2>&1; then
        DD_RFLAGS=("iflag=direct")
      fi
      rm -f "$WORKDIR/.probe"
      SEQ_TAG="${DD_MODE} / ZeroFill-Fallback"
    fi

    printf " %s[%s]%s %s x 1GiB Write + Read (%s%s%s)\n" \
      "$BOLD" "$(tr_msg "Sustained Sequential Test" "持续大文件防缓存悬崖测试")" "$NC" \
      "$ACTUAL_GB" "$YELLOW" "$SEQ_TAG" "$NC"
    if [ "$USE_FIO_SEQ" -eq 0 ]; then
      printf " %s%s%s\n" "$DIM" "$(tr_msg "Note: fio unavailable; /dev/zero fallback may inflate on ZFS/Ceph compression." "提示: 未检测到 fio，降级 /dev/zero 写入（在 ZFS/Ceph 压缩存储上可能虚高）。")" "$NC"
    fi
    print_seq_row \
      "$(tr_msg "Chunk" "进度")" \
      "$(tr_msg "Write Speed" "写入速度")" \
      "IOwait" "Steal" \
      "$(tr_msg "Cumulative" "累计均速")" "" "" ""
    hr

    local SUM_MS=0 MIN_SPD="999999" MAX_SPD="0"
    local CHUNK_MS=()
    local i c1 c2 t1 t2 dms spd avg iw st write_ok=1 written_chunks=0
    local fio_seq_opts=()
    [ "$FIO_FALLOC_OK" -eq 1 ] && fio_seq_opts+=("--fallocate=none")

    for ((i = 1; i <= ACTUAL_GB; i++)); do
      c1=$(read_cpu_stat); t1=$(now_ms)
      dms=0
      if [ "$USE_FIO_SEQ" -eq 1 ]; then
        local seed_opts=() f_raw f_err f_wrt
        [ "$FIO_SEED_OK" -eq 1 ] && seed_opts=("--randseed=${i}" "--scramble_buffers=1")
        f_raw=$(fio --name="sqw_${i}" --filename="$WORKDIR/chunk_${i}.bin" --size=1G --bs=1M --rw=write \
          --direct="$FIO_DIR" --ioengine="$FIO_ENG" --iodepth=1 --numjobs=1 --end_fsync=1 \
          "${fio_seq_opts[@]}" "${seed_opts[@]}" --group_reporting --minimal --terse-version=3 --eta=never 2>/dev/null | parse_fio_terse)
        t2=$(now_ms); c2=$(read_cpu_stat)
        IFS='|' read -r f_err _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ f_wrt <<< "$f_raw"
        if [ "${f_err:-1}" -ne 0 ] || [ ! -s "$WORKDIR/chunk_${i}.bin" ]; then
          write_ok=0
          printf " %02d GiB    %sFailed (Write Error / Disk Full)%s\n" "$i" "$RED" "$NC"
          break
        fi
        if [ "${f_wrt:-0}" -gt 0 ]; then
          dms="$f_wrt"
        else
          dms=$((t2 - t1))
        fi
      else
        if ! dd if=/dev/zero of="$WORKDIR/chunk_${i}.bin" bs=1M count=1024 "${DD_WFLAGS[@]}" >/dev/null 2>&1; then
          write_ok=0
          printf " %02d GiB    %sFailed (Write Error / Disk Full)%s\n" "$i" "$RED" "$NC"
          break
        fi
        [ "$DD_MODE" = "BUFFERED" ] && sync
        t2=$(now_ms); c2=$(read_cpu_stat)
        dms=$((t2 - t1))
      fi

      [ "$dms" -le 0 ] && dms=1
      written_chunks=$i
      CHUNK_MS[$i]=$dms
      SUM_MS=$((SUM_MS + dms))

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

      if [ "$written_chunks" -ge 4 ]; then
        local f2_ms=$(( CHUNK_MS[1] + CHUNK_MS[2] ))
        local tail_cnt=$(( (written_chunks * 35 + 99) / 100 ))
        [ "$tail_cnt" -lt 2 ] && tail_cnt=2
        local tail_start=$(( written_chunks - tail_cnt + 1 ))
        local tl_ms=0 k
        for ((k = tail_start; k <= written_chunks; k++)); do
          tl_ms=$((tl_ms + CHUNK_MS[k]))
        done
        local F2_AVG TL_AVG CLIFF_TAG
        F2_AVG=$(awk -v s="$f2_ms" 'BEGIN { printf "%.1f", (2 * 1024000.0) / s }')
        TL_AVG=$(awk -v n="$tail_cnt" -v s="$tl_ms" 'BEGIN { printf "%.1f", (n * 1024000.0) / s }')
        SEQ_TL_AVG="$TL_AVG"

        CLIFF_STATE=$(awk -v f="$F2_AVG" -v t="$TL_AVG" -v mn="$MIN_SPD" -v mx="$MAX_SPD" 'BEGIN {
          if ((f > 0 && t < f * 0.60) || (mx > 0 && t < mx * 0.50)) print "cliff";
          else if (mx > 0 && mn < mx * 0.45) print "throttled";
          else print "steady";
        }')
        case "$CLIFF_STATE" in
          cliff)     CLIFF_TAG="${RED}[Cache Cliff]${NC}" ;;
          throttled) CLIFF_TAG="${YELLOW}[Throttled/Jitter]${NC}" ;;
          *)         CLIFF_TAG="${GREEN}[Steady]${NC}" ;;
        esac

        kv "$(tr_msg "Sustained Write Avg" "持续写入均速")" \
          "${W_AVG} MiB/s  ($(tr_msg "First 2G" "前2G"): ${F2_AVG} -> $(tr_msg "Tail ${tail_cnt}G" "稳态后${tail_cnt}G"): ${GREEN}${TL_AVG} MiB/s${NC}) ${CLIFF_TAG}" "$YELLOW"
      else
        SEQ_TL_AVG="$W_AVG"
        CLIFF_STATE="steady"
        kv "$(tr_msg "Sustained Write Avg" "持续写入均速")" "${W_AVG} MiB/s  (Min: ${MIN_SPD} / Peak: ${MAX_SPD})" "$YELLOW"
      fi
      kv "$(tr_msg "Peak Host Load" "高压并发负载")" "Peak IOwait: ${YELLOW}${PK_W}%${NC}  |  Peak CPU Steal: ${GREEN}${PK_S}%${NC}" ""

      if [ "$write_ok" -eq 1 ]; then
        local R_CNT=$written_chunks R_TAG
        [ "$R_CNT" -gt 4 ] && R_CNT=4
        local c_r1 t_r1 c_r2 t_r2 r_dms=0 r_ok=1

        if [ "$USE_FIO_SEQ" -eq 1 ]; then
          [ "$FIO_DIR" -eq 1 ] && R_TAG="O_DIRECT" || R_TAG="$(tr_msg "Buffered" "缓存读")"
          status_msg "$(tr_msg "Testing ${R_CNT} GiB cold read (${R_TAG})..." "正在测试 ${R_CNT} GiB 冷数据读取 (${R_TAG})...")"
          c_r1=$(read_cpu_stat); t_r1=$(now_ms)
          for ((i = 1; i <= R_CNT; i++)); do
            local r_raw r_err r_rt
            r_raw=$(fio --name="sqr_${i}" --filename="$WORKDIR/chunk_${i}.bin" --size=1G --bs=1M --rw=read \
              --direct="$FIO_DIR" --ioengine="$FIO_ENG" --iodepth=1 --numjobs=1 --invalidate=1 \
              --group_reporting --minimal --terse-version=3 --eta=never 2>/dev/null | parse_fio_terse)
            IFS='|' read -r r_err _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ r_rt _ <<< "$r_raw"
            if [ "${r_err:-1}" -ne 0 ]; then
              r_ok=0; break
            fi
            r_dms=$((r_dms + ${r_rt:-0}))
          done
          t_r2=$(now_ms); c_r2=$(read_cpu_stat)
          [ "$r_dms" -le 0 ] && r_dms=$((t_r2 - t_r1))
        else
          [ "${#DD_RFLAGS[@]}" -gt 0 ] && R_TAG="O_DIRECT" || R_TAG="$(tr_msg "PageCache" "页缓存")"
          status_msg "$(tr_msg "Testing ${R_CNT} GiB read (${R_TAG})..." "正在测试 ${R_CNT} GiB 读取 (${R_TAG})...")"
          c_r1=$(read_cpu_stat); t_r1=$(now_ms)
          for ((i = 1; i <= R_CNT; i++)); do
            if ! dd if="$WORKDIR/chunk_${i}.bin" of=/dev/null bs=1M "${DD_RFLAGS[@]}" >/dev/null 2>&1; then
              r_ok=0; break
            fi
          done
          t_r2=$(now_ms); c_r2=$(read_cpu_stat)
          r_dms=$((t_r2 - t_r1))
        fi
        status_clear

        if [ "$r_ok" -eq 1 ]; then
          [ "$r_dms" -le 0 ] && r_dms=1
          local R_AVG
          R_AVG=$(awk -v n="$R_CNT" -v d="$r_dms" 'BEGIN { printf "%.1f", (n * 1024000.0) / d }')
          kv "$(tr_msg "Read (${R_CNT}G, ${R_TAG})" "读取速度(${R_CNT}G/${R_TAG})")" \
            "${R_AVG} MiB/s  (IOwait: $(get_cpu_metric "$c_r1" "$c_r2" 1)% | Steal: $(get_cpu_metric "$c_r1" "$c_r2" 2)%)" "$CYAN"
        else
          kv "$(tr_msg "Read Test" "读取测试")" "Failed" "$RED"
        fi
      fi
    fi

    # Retain 1 cold, untouched pre-filled random 1 GiB chunk for FIO Matrix (anti-unwritten-extent)
    if [ "$USE_FIO_SEQ" -eq 1 ] && [ "$write_ok" -eq 1 ] && [ "$written_chunks" -ge 1 ]; then
      local keep_idx=1
      [ "$written_chunks" -ge 5 ] && keep_idx=5
      if [ -f "$WORKDIR/chunk_${keep_idx}.bin" ]; then
        mv "$WORKDIR/chunk_${keep_idx}.bin" "$WORKDIR/fio_cold.bin" 2>/dev/null && PREFILLED_FILE="$WORKDIR/fio_cold.bin"
      fi
    fi
    rm -f "$WORKDIR"/chunk_*.bin
    sync -f "$WORKDIR" 2>/dev/null || sync
  else
    kv "$(tr_msg "Sequential Test" "持续大文件测试")" \
      "$(tr_msg "Skipped (Free space < 4 GiB: ${AVAIL_MIB} MiB)" "已跳过 (可用空间不足 4 GiB: ${AVAIL_MIB} MiB)")" "$YELLOW"
  fi
  hr

  # --- 3. Small-File Metadata & Zero-Cheating FIO Matrix ---
  local TOTAL_INODES FREE_INODES
  TOTAL_INODES=$(df -Pi "$WORKDIR" 2>/dev/null | awk 'NR==2 && NF>=5 {print $2+0}')
  FREE_INODES=$(df -Pi "$WORKDIR" 2>/dev/null | awk 'NR==2 && NF>=5 {print $4+0}')
  if [ -z "$TOTAL_INODES" ] || [ "$TOTAL_INODES" -eq 0 ] || [ "${FREE_INODES:-0}" -gt $((SMALL_FILES + 500)) ]; then
    local SM_DIR="$WORKDIR/smallfiles"
    mkdir -p "$SM_DIR"
    status_msg "$(tr_msg "Testing ${SMALL_FILES} x 4KB small-file create/sync/delete..." "正在测试 ${SMALL_FILES} 个 4KB 小文件读写...")"
    local t_sf1 t_sf2 t_rm1 t_rm2 sf_ok=1
    t_sf1=$(now_ms)
    if ! awk -v n="$SMALL_FILES" -v dir="$SM_DIR" 'BEGIN {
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
    sync -f "$SM_DIR" 2>/dev/null || sync
    t_sf2=$(now_ms)
    t_rm1=$(now_ms); rm -rf "$SM_DIR"; sync -f "$WORKDIR" 2>/dev/null || sync; t_rm2=$(now_ms)
    status_clear

    if [ "$sf_ok" -eq 1 ]; then
      local SF_C SF_R SF_D
      SF_C=$(awk -v a="$t_sf1" -v b="$t_sf2" 'BEGIN { d=(b-a)/1000.0; printf "%.2f", (d<=0?0.01:d) }')
      SF_R=$(awk -v n="$SMALL_FILES" -v d="$SF_C" 'BEGIN { printf "%.0f", n/d }')
      SF_D=$(awk -v a="$t_rm1" -v b="$t_rm2" 'BEGIN { d=(b-a)/1000.0; printf "%.2f", (d<=0?0.01:d) }')
      kv "$(tr_msg "4K Files (${SMALL_FILES})" "4K小文件(${SMALL_FILES}个)")" \
        "$(tr_msg "Create+sync" "创建+sync"): ${GREEN}${SF_C}s${NC} (${SF_R} files/s) | $(tr_msg "Delete" "删除"): ${GREEN}${SF_D}s${NC}" ""
    else
      kv "$(tr_msg "4K Small Files" "4K小文件测试")" "Failed (Write/Quota Error)" "$RED"
    fi
  else
    kv "$(tr_msg "4K Small Files" "4K小文件测试")" "$(tr_msg "Skipped (Low free inodes: ${FREE_INODES})" "已跳过 (剩余 Inode 不足: ${FREE_INODES})")" "$YELLOW"
  fi

  local FIO_RAN=0
  local R4_IO_N="-1" W4_IO_N="-1" R4_LT_N="-1" W4_LT_N="-1" R4_P99_N="-1" W4_P99_N="-1"
  local R4Q_IO_N="-1" W4Q_IO_N="-1" R4Q_LT_N="-1" W4Q_LT_N="-1" R4Q_P99_N="-1" W4Q_P99_N="-1"

  if [ "$HAS_FIO" -eq 1 ] && [ "$FIO_TERSE_OK" -eq 1 ]; then
    AVAIL_MIB=$(df -Pk "$WORKDIR" 2>/dev/null | awk 'NR==2 {printf "%.0f", $4 / 1024}')
    AVAIL_MIB=${AVAIL_MIB:-0}

    local FIO_FILE="" FIO_SZ=""
    if [ -n "$PREFILLED_FILE" ] && [ -f "$PREFILLED_FILE" ]; then
      FIO_FILE="$PREFILLED_FILE"
      FIO_SZ="1G"
    elif [ "$AVAIL_MIB" -ge 600 ]; then
      FIO_FILE="$WORKDIR/fio_work.bin"
      if [ "$AVAIL_MIB" -ge 1400 ]; then FIO_SZ="512M"; else FIO_SZ="256M"; fi
      status_msg "$(tr_msg "[FIO Prep] Pre-filling ${FIO_SZ} real random blocks (anti-sparse)..." "[FIO 预热] 正在填满 ${FIO_SZ} 随机数据块 (防止未写区段作弊)...")"
      local prep_opts=()
      [ "$FIO_FALLOC_OK" -eq 1 ] && prep_opts+=("--fallocate=none")
      [ "$FIO_SEED_OK" -eq 1 ] && prep_opts+=("--randseed=42" "--scramble_buffers=1")
      if ! fio --name=prep --filename="$FIO_FILE" --size="$FIO_SZ" --bs=1M --rw=write \
          --direct="$FIO_DIR" --ioengine="$FIO_ENG" --iodepth=1 --numjobs=1 --end_fsync=1 \
          "${prep_opts[@]}" --eta=never >/dev/null 2>&1; then
        rm -f "$FIO_FILE"; FIO_FILE=""
      fi
      status_clear
    fi

    if [ -n "$FIO_FILE" ] && [ -s "$FIO_FILE" ]; then
      local FIO_SEQ_RT=10 FIO_RND_RT=15 FIO_RAMP=2
      [ "$FAST_MODE" -eq 1 ] && { FIO_SEQ_RT=8; FIO_RND_RT=10; }

      local fio_common=("--filename=$FIO_FILE" "--size=$FIO_SZ" "--direct=$FIO_DIR" "--ioengine=$FIO_ENG" \
        "--invalidate=1" "--overwrite=1" "--time_based" "--ramp_time=$FIO_RAMP" \
        "--group_reporting" "--minimal" "--terse-version=3" "--eta=never")
      [ "$FIO_DIR" -eq 0 ] && fio_common+=("--end_fsync=1")
      [ "$FIO_SEED_OK" -eq 1 ] && fio_common+=("--scramble_buffers=1")

      local FIO_DIR_SHORT="O_DIRECT" FIO_MODE_TAG="O_DIRECT/${FIO_ENG}"
      if [ "$FIO_DIR" -eq 0 ]; then
        FIO_DIR_SHORT="Buffered"
        FIO_MODE_TAG="Buffered/${FIO_ENG}"
      fi

      local MIX_LABEL="256K Mix(QD4)" MIX_CONC=("--iodepth=4" "--numjobs=1")
      local Q32_LABEL="4K Rand(QD32)" Q32_CONC=("--iodepth=32" "--numjobs=1")
      if [ "$FIO_ENG" = "psync" ]; then
        MIX_LABEL="256K Mix (4T)"  MIX_CONC=("--iodepth=1" "--numjobs=4")
        Q32_LABEL="4K Rand (8T)"   Q32_CONC=("--iodepth=1" "--numjobs=8")
      fi

      local RAW_4 RAW_4Q RAW_M RAW_R RAW_W

      # Execution Order: Coldest 4K QD1 FIRST for purest uncached latency!
      status_msg "[FIO 1/5] 4K RandRW QD1 Latency (${FIO_RND_RT}s, ${FIO_MODE_TAG})..."
      RAW_4=$(fio --name=r4 --bs=4k --rw=randrw --rwmixread=50 --iodepth=1 --numjobs=1 \
        --norandommap --randrepeat=0 --runtime="$FIO_RND_RT" "${fio_common[@]}" 2>/dev/null | parse_fio_terse)

      status_msg "[FIO 2/5] ${Q32_LABEL} IOPS Ceiling (${FIO_RND_RT}s, ${FIO_MODE_TAG})..."
      RAW_4Q=$(fio --name=r4q --bs=4k --rw=randrw --rwmixread=50 "${Q32_CONC[@]}" \
        --norandommap --randrepeat=0 --runtime="$FIO_RND_RT" "${fio_common[@]}" 2>/dev/null | parse_fio_terse)

      status_msg "[FIO 3/5] ${MIX_LABEL} 70R/30W (${FIO_RND_RT}s, ${FIO_MODE_TAG})..."
      RAW_M=$(fio --name=mx --bs=256k --rw=rw --rwmixread=70 "${MIX_CONC[@]}" \
        --runtime="$FIO_RND_RT" "${fio_common[@]}" 2>/dev/null | parse_fio_terse)

      status_msg "[FIO 4/5] 1M Seq Read (${FIO_SEQ_RT}s, ${FIO_MODE_TAG})..."
      RAW_R=$(fio --name=sr --bs=1M --rw=read --iodepth=1 --numjobs=1 \
        --runtime="$FIO_SEQ_RT" "${fio_common[@]}" 2>/dev/null | parse_fio_terse)

      status_msg "[FIO 5/5] 1M Seq Write (${FIO_SEQ_RT}s, ${FIO_MODE_TAG})..."
      RAW_W=$(fio --name=sw --bs=1M --rw=write --iodepth=1 --numjobs=1 \
        --runtime="$FIO_SEQ_RT" "${fio_common[@]}" 2>/dev/null | parse_fio_terse)

      rm -f "$FIO_FILE"
      status_clear

      local E_R R1_BW R1_IO R1_LT R1_P99
      local E_W W1_BW W1_IO W1_LT W1_P99
      local E_M RM_BW WM_BW RM_IO WM_IO RM_LT WM_LT RM_P99 WM_P99
      local E_4 R4_BW W4_BW R4_IO W4_IO R4_LT W4_LT R4_P99 W4_P99
      local E_4Q R4Q_BW W4Q_BW R4Q_IO W4Q_IO R4Q_LT W4Q_LT R4Q_P99 W4Q_P99

      IFS='|' read -r E_R R1_BW _ R1_IO _ R1_LT _ R1_P99 _ _ _ _ _ _ _ _ _ _ _ <<< "$RAW_R"
      IFS='|' read -r E_W _ W1_BW _ W1_IO _ W1_LT _ W1_P99 _ _ _ _ _ _ _ _ _ _ <<< "$RAW_W"
      IFS='|' read -r E_M RM_BW WM_BW RM_IO WM_IO RM_LT WM_LT RM_P99 WM_P99 _ _ _ _ _ _ _ _ _ _ <<< "$RAW_M"
      IFS='|' read -r E_4 R4_BW W4_BW R4_IO W4_IO R4_LT W4_LT R4_P99 W4_P99 _ _ R4_IO_N W4_IO_N R4_LT_N W4_LT_N R4_P99_N W4_P99_N _ _ <<< "$RAW_4"
      IFS='|' read -r E_4Q R4Q_BW W4Q_BW R4Q_IO W4Q_IO R4Q_LT W4Q_LT R4Q_P99 W4Q_P99 _ _ R4Q_IO_N W4Q_IO_N R4Q_LT_N W4Q_LT_N R4Q_P99_N W4Q_P99_N _ _ <<< "$RAW_4Q"

      FIO_RAN=1
      echo ""
      # Strict 70-column layout (zero line wrapping even in split-pane terminals)
      printf " %-13s %-10s %-10s %-11s %-10s %-10s\n" \
        "FIO(${FIO_DIR_SHORT})" "Read" "Write" "IOPS(R/W)" "Avg(ms)" "p99(ms)"
      printf " %-13s %s%-10s%s %s%-10s%s %-11s %s%-10s%s %s%-10s%s\n" \
        "1M Seq (QD1)" "$CYAN" "${R1_BW:--}" "$NC" "$GREEN" "${W1_BW:--}" "$NC" "${R1_IO:--}/${W1_IO:--}" "$YELLOW" "${R1_LT:--}/${W1_LT:--}" "$NC" "$DIM" "${R1_P99:--}/${W1_P99:--}" "$NC"
      printf " %-13s %s%-10s%s %s%-10s%s %-11s %s%-10s%s %s%-10s%s\n" \
        "$MIX_LABEL" "$CYAN" "${RM_BW:--}" "$NC" "$GREEN" "${WM_BW:--}" "$NC" "${RM_IO:--}/${WM_IO:--}" "$YELLOW" "${RM_LT:--}/${WM_LT:--}" "$NC" "$DIM" "${RM_P99:--}/${WM_P99:--}" "$NC"
      printf " %-13s %s%-10s%s %s%-10s%s %-11s %s%-10s%s %s%-10s%s\n" \
        "4K Rand (QD1)" "$CYAN" "${R4_BW:--}" "$NC" "$GREEN" "${W4_BW:--}" "$NC" "${R4_IO:--}/${W4_IO:--}" "$YELLOW" "${R4_LT:--}/${W4_LT:--}" "$NC" "$DIM" "${R4_P99:--}/${W4_P99:--}" "$NC"
      printf " %-13s %s%-10s%s %s%-10s%s %-11s %s%-10s%s %s%-10s%s\n" \
        "$Q32_LABEL" "$CYAN" "${R4Q_BW:--}" "$NC" "$GREEN" "${W4Q_BW:--}" "$NC" "${R4Q_IO:--}/${W4Q_IO:--}" "$YELLOW" "${R4Q_LT:--}/${W4Q_LT:--}" "$NC" "$DIM" "${R4Q_P99:--}/${W4Q_P99:--}" "$NC"
    else
      rm -f "$PREFILLED_FILE" 2>/dev/null || true
      kv "FIO Benchmark" "$(tr_msg "Skipped (Free space < 600 MiB or prep error)" "已跳过 (剩余空间不足 600 MiB 或预热失败)")" "$YELLOW"
    fi
  else
    rm -f "$PREFILLED_FILE" 2>/dev/null || true
    kv "FIO Benchmark" "$(tr_msg "Not installed (install fio for random I/O & p99 latency matrix)" "未安装 fio (跳过随机 IOPS / p99 尾延迟测试)")" "$YELLOW"
  fi

  # --- 3.5 Automated Media Fingerprint & Anomaly Verdict Engine ---
  if [ "$FIO_RAN" -eq 1 ]; then
    hr
    local VERDICT_OUT V_COLOR V_TEXT F_COLOR F_TEXT
    VERDICT_OUT=$(awk \
      -v ram="$IS_RAM_FS" \
      -v fdir="$FIO_DIR" \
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
    IFS='|' read -r V_COLOR V_TEXT F_COLOR F_TEXT <<< "$VERDICT_OUT"
    local vc_ansi="$GREEN" fc_ansi="$GREEN"
    case "$V_COLOR" in RED) vc_ansi="$RED" ;; YELLOW) vc_ansi="$YELLOW" ;; CYAN) vc_ansi="$CYAN" ;; esac
    case "$F_COLOR" in RED) fc_ansi="$RED" ;; YELLOW) fc_ansi="$YELLOW" ;; CYAN) fc_ansi="$CYAN" ;; esac

    kv "$(tr_msg "Media Verdict" "存储介质鉴定")" "$V_TEXT" "$vc_ansi"
    kv "$(tr_msg "Audit Flags" "异常特征诊断")" "$F_TEXT" "$fc_ansi"
  fi
  hr

  # --- 4. Adaptive Dual-Stack Cloudflare Throughput (Handshake-Compensated) ---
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
      local PROBE_OUT PR_TTFB PR_TOT PR_SPD PR_SZ SZ_LINE DL_BYTES MT_BYTES UP_MB
      PROBE_OUT=$(curl "$IP_OPT" -s -L --max-time 12 -A "$CF_UA" -H "Referer: $CF_REF" -o /dev/null \
        -w "%{http_code}|%{time_starttransfer}|%{time_total}|%{speed_download}|%{size_download}" \
        "https://speed.cloudflare.com/__down?bytes=5000000" 2>/dev/null)
      IFS='|' read -r _ PR_TTFB PR_TOT PR_SPD PR_SZ <<< "$PROBE_OUT"

      SZ_LINE=$(awk -v s="${PR_SPD:-0}" -v t="${PR_TTFB:-0}" -v tot="${PR_TOT:-0}" -v b="${PR_SZ:-0}" 'BEGIN {
        xfer = tot - t;
        eff = (b > 0 && xfer >= 0.02) ? (b / xfer) : s;
        mbps = eff * 8.0 / 1e6;
        if (mbps < 30)       print "15000000|10000000|5";
        else if (mbps < 300) print "50000000|35000000|20";
        else                 print "95000000|75000000|50";
      }')
      IFS='|' read -r DL_BYTES MT_BYTES UP_MB <<< "$SZ_LINE"

      local CF_1T CF_RAY CF_CODE CF_TTFB CF_TTOT CF_SPD CF_SIZE CF_1T_STR
      CF_1T=$(curl "$IP_OPT" -s -L --max-time 45 -A "$CF_UA" -H "Referer: $CF_REF" -D "$WORKDIR/cf_hdr" -o /dev/null \
        -w "%{http_code}|%{time_starttransfer}|%{time_total}|%{speed_download}|%{size_download}" \
        "https://speed.cloudflare.com/__down?bytes=${DL_BYTES}" 2>/dev/null)
      CF_RAY=$(grep -i '^cf-ray:' "$WORKDIR/cf_hdr" 2>/dev/null | tail -n1 | awk -F'-' '{print $NF}' | tr -d '\r\n ')
      [ -z "$CF_RAY" ] && CF_RAY="$TRACE_COLO"
      IFS='|' read -r CF_CODE CF_TTFB CF_TTOT CF_SPD CF_SIZE <<< "$CF_1T"

      if [ "$CF_CODE" = "200" ] && [ "${CF_SIZE:-0}" -ge 2000000 ]; then
        CF_1T_STR=$(awk -v s="$CF_SPD" -v t="$CF_TTFB" -v tot="$CF_TTOT" -v b="$CF_SIZE" 'BEGIN {
          xfer = tot - t;
          eff = (xfer >= 0.08) ? (b / xfer) : s;
          printf "%.2f Mbps (%.2f MiB/s)  [%.0fMB, TTFB %.2fs]", eff*8/1e6, eff/1048576, b/1e6, t;
        }')
      else
        local CF_FB FB_CODE FB_TTFB FB_TTOT FB_SPD FB_SIZE
        CF_FB=$(curl "$IP_OPT" -s -L --max-time 45 -o /dev/null \
          -w "%{http_code}|%{time_starttransfer}|%{time_total}|%{speed_download}|%{size_download}" \
          "https://cachefly.cachefly.net/100mb.test" 2>/dev/null)
        IFS='|' read -r FB_CODE FB_TTFB FB_TTOT FB_SPD FB_SIZE <<< "$CF_FB"
        if [ "$FB_CODE" = "200" ] && [ "${FB_SIZE:-0}" -ge 5000000 ]; then
          CF_1T_STR=$(awk -v s="$FB_SPD" -v t="$FB_TTFB" -v tot="$FB_TTOT" -v b="$FB_SIZE" 'BEGIN {
            xfer = tot - t;
            eff = (xfer >= 0.08) ? (b / xfer) : s;
            printf "%.2f Mbps (%.2f MiB/s)  [CacheFly %.0fMB]", eff*8/1e6, eff/1048576, b/1e6;
          }')
        else
          CF_1T_STR="Failed (HTTP ${CF_CODE:-000})"
        fi
      fi

      local t_4d1 t_4d2 d4_ms CF_4T_STR k pid
      BG_PIDS=()
      t_4d1=$(now_ms)
      for k in 1 2 3 4; do
        curl "$IP_OPT" -s -L --max-time 45 -A "$CF_UA" -H "Referer: $CF_REF" -o /dev/null \
          -w "%{http_code}|%{size_download}|%{time_total}|%{time_starttransfer}\n" \
          "https://speed.cloudflare.com/__down?bytes=${MT_BYTES}" \
          > "$WORKDIR/cf4_${k}.out" 2>/dev/null &
        BG_PIDS+=("$!")
      done
      for pid in "${BG_PIDS[@]}"; do wait "$pid" 2>/dev/null || true; done
      BG_PIDS=()
      t_4d2=$(now_ms)
      d4_ms=$((t_4d2 - t_4d1)); [ "$d4_ms" -le 0 ] && d4_ms=1

      CF_4T_STR=$(awk -F'|' -v wall_s="$(awk -v d="$d4_ms" 'BEGIN{printf "%.4f", d/1000.0}')" '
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

      local CF_UP_STR="Failed (Payload Gen Error)"
      UP_TMP_FILE="$WORKDIR/up.bin"
      if [ -d /dev/shm ] && [ -w /dev/shm ]; then
        local shm_mib
        shm_mib=$(df -Pk /dev/shm 2>/dev/null | awk 'NR==2 {printf "%.0f", $4/1024}')
        if [ "${shm_mib:-0}" -gt $((UP_MB + 20)) ]; then
          UP_TMP_FILE=$(mktemp "/dev/shm/sa_up.XXXXXX" 2>/dev/null || printf "%s/up.bin" "$WORKDIR")
        fi
      fi

      if dd if=/dev/zero of="$UP_TMP_FILE" bs=1000000 count="$UP_MB" >/dev/null 2>&1 && [ -s "$UP_TMP_FILE" ]; then
        local CF_UP UP_CODE UP_PRE UP_TOT UP_SPD UP_SIZE
        # Disable Expect: 100-continue to avoid 1s stall on older curl (Debian 11 / Ubuntu 22.04)
        CF_UP=$(curl "$IP_OPT" -s -L --max-time 45 -A "$CF_UA" -H "Referer: $CF_REF" -H "Expect:" -o /dev/null \
          -X POST --data-binary "@$UP_TMP_FILE" \
          -w "%{http_code}|%{time_pretransfer}|%{time_total}|%{speed_upload}|%{size_upload}" \
          "https://speed.cloudflare.com/__up" 2>/dev/null)
        IFS='|' read -r UP_CODE UP_PRE UP_TOT UP_SPD UP_SIZE <<< "$CF_UP"
        if [ "$UP_CODE" = "200" ] && [ "${UP_SIZE:-0}" -ge 1000000 ]; then
          CF_UP_STR=$(awk -v s="$UP_SPD" -v p="$UP_PRE" -v tot="$UP_TOT" -v b="$UP_SIZE" 'BEGIN {
            xfer = tot - p;
            eff = (xfer >= 0.08) ? (b / xfer) : s;
            printf "%.2f Mbps (%.2f MiB/s)  [%.0fMB]", eff*8/1e6, eff/1048576, b/1e6;
          }')
        else
          CF_UP_STR="Failed (HTTP ${UP_CODE:-000})"
        fi
      fi
      rm -f "$UP_TMP_FILE" 2>/dev/null || true
      UP_TMP_FILE=""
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

# ==============================================================================
# Main Execution & Safe Report Capture (No Subshell Signal Loss)
# ==============================================================================
if [ -n "$OUT_FILE" ] || [ "$SHARE_LOG" -eq 1 ]; then
  LOG_RAW="$WORKDIR/audit.raw.log"
  FIFO_DIR=$(mktemp -d "/tmp/sa-fifo.XXXXXX" 2>/dev/null || printf "%s" "$WORKDIR")
  if mkfifo "$FIFO_DIR/out.fifo" 2>/dev/null; then
    tee "$LOG_RAW" < "$FIFO_DIR/out.fifo" &
    TEE_PID=$!
    run_audit > "$FIFO_DIR/out.fifo"
    wait "$TEE_PID" 2>/dev/null || true
    TEE_PID=""
  else
    run_audit | tee "$LOG_RAW"
  fi

  ESC_CH=$(printf '\033')
  sed "s/${ESC_CH}\[[0-9;]*[a-zA-Z]//g" "$LOG_RAW" | tr -d '\r' > "$WORKDIR/audit.clean.log"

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
