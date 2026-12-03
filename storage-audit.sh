#!/usr/bin/env bash
# VPS-Craft Storage Audit v2.0 (Superbench-Style Clean Edition)
# Usage: bash storage-audit.sh [write_gb, default: 10]

export LC_ALL=C
TEST_GB="${1:-10}"
SMALL_FILES=2000

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[0;33m'; CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'

hr() { echo -e "${RED}------------------------------------------------------------------${NC}"; }

# 精确计算中文+ASCII视觉宽度并对齐输出 Key : Value
kv() {
  local label="$1" val="$2" color="${3:-$CYAN}"
  awk -v lbl="$label" -v val="$val" -v c="$color" -v nc="$NC" 'BEGIN {
    n = 0; b = length(lbl);
    for (i = 1; i <= b; i++) if (substr(lbl, i, 1) > "\177") n++;
    w = b - int(n / 3);
    pad = 17 - w; if (pad < 1) pad = 1;
    printf " %s%*s : %s%s%s\n", lbl, pad, "", c, val, nc;
  }'
}

pick_workdir() {
  local base="/var/tmp" fstype
  fstype=$(df -PT "$base" 2>/dev/null | awk 'NR==2 {print $2}')
  if [ -z "$fstype" ] || [ "$fstype" = "tmpfs" ] || [ "$fstype" = "devtmpfs" ]; then
    base="/root"; [ -w "$base" ] || base="$PWD"
  fi
  echo "${base}/vpscraft_audit_$$"
}

WORKDIR=$(pick_workdir)
mkdir -p "$WORKDIR" || { echo "无法创建临时目录 $WORKDIR"; exit 1; }
cleanup() { rm -rf "$WORKDIR"; }
trap cleanup EXIT INT TERM

now_ms() {
  local t; t=$(date +%s%3N 2>/dev/null)
  if [[ "$t" =~ ^[0-9]+$ ]]; then echo "$t"; else echo "$(( $(date +%s) * 1000 ))"; fi
}

read_cpu_stat() { awk '/^cpu / {print $2, $3, $4, $5, $6, $7, $8, $9}' /proc/stat; }

get_cpu_metric() {
  # arg3: 1=iowait, 2=steal, 3=idle
  awk -v s1="$1" -v s2="$2" -v m="$3" 'BEGIN {
    split(s1, a, " "); split(s2, b, " ");
    tot = (b[1]-a[1])+(b[2]-a[2])+(b[3]-a[3])+(b[4]-a[4])+(b[5]-a[5])+(b[6]-a[6])+(b[7]-a[7])+(b[8]-a[8]);
    if (tot <= 0) tot = 1;
    if (m == 1) printf "%.1f", (b[5]-a[5])*100/tot;
    else if (m == 2) printf "%.1f", (b[8]-a[8])*100/tot;
    else printf "%.1f", (b[4]-a[4])*100/tot;
  }'
}

ensure_tools() {
  local need=""
  command -v fio >/dev/null 2>&1 || need="$need fio"
  command -v curl >/dev/null 2>&1 || need="$need curl"
  if [ -n "$need" ] && [ "$(id -u)" -eq 0 ]; then
    printf " ${YELLOW}正在安装依赖:%s...${NC}\r" "$need"
    if command -v apt-get >/dev/null 2>&1; then
      DEBIAN_FRONTEND=noninteractive apt-get update -qq >/dev/null 2>&1
      DEBIAN_FRONTEND=noninteractive apt-get install -y -qq $need >/dev/null 2>&1
    elif command -v dnf >/dev/null 2>&1; then
      dnf install -y -q $need >/dev/null 2>&1
    elif command -v yum >/dev/null 2>&1; then
      yum install -y -q $need >/dev/null 2>&1
    elif command -v apk >/dev/null 2>&1; then
      apk add --no-cache -q $need >/dev/null 2>&1
    fi
    printf "\r\033[K"
  fi
}

parse_fio() {
  awk '
    function fmt_bw(s,   v) {
      if (s == "" || s == "-") return "-";
      if (s ~ /KiB\/s$/) {
        v = substr(s, 1, length(s)-5) + 0;
        if (v >= 1024) return sprintf("%.2f MiB/s", v / 1024.0);
        return sprintf("%.0f KiB/s", v);
      }
      if (s ~ /MiB\/s$/) {
        v = substr(s, 1, length(s)-5) + 0;
        if (v >= 1024) return sprintf("%.2f GiB/s", v / 1024.0);
        return (v >= 100 ? sprintf("%.0f MiB/s", v) : sprintf("%.1f MiB/s", v));
      }
      if (s ~ /GiB\/s$/) return sprintf("%.2f GiB/s", substr(s, 1, length(s)-5) + 0);
      return s;
    }
    /^[[:space:]]*read:/ {
      mode = "r";
      if (match($0, /IOPS=[^,]+/)) r_iops = substr($0, RSTART+5, RLENGTH-5);
      if (match($0, /BW=[^ (]+/))  r_bw   = substr($0, RSTART+3, RLENGTH-3);
    }
    /^[[:space:]]*write:/ {
      mode = "w";
      if (match($0, /IOPS=[^,]+/)) w_iops = substr($0, RSTART+5, RLENGTH-5);
      if (match($0, /BW=[^ (]+/))  w_bw   = substr($0, RSTART+3, RLENGTH-3);
    }
    /^[[:space:]]*clat \(/ {
      unit = "us";
      if (index($0, "(msec)")) unit = "ms";
      else if (index($0, "(nsec)")) unit = "ns";
      if (match($0, /avg=[0-9.]+/)) {
        val = substr($0, RSTART+4, RLENGTH-4) + 0;
        if (unit == "us") val /= 1000.0;
        else if (unit == "ns") val /= 1000000.0;
        lat = (val >= 10 ? sprintf("%.1f", val) : sprintf("%.2f", val));
        if (mode == "r") r_lat = lat; else if (mode == "w") w_lat = lat;
      }
    }
    END {
      printf "%s|%s|%s|%s|%s|%s\n", fmt_bw(r_bw), fmt_bw(w_bw), (r_iops?r_iops:"-"), (w_iops?w_iops:"-"), (r_lat?r_lat:"-"), (w_lat?w_lat:"-");
    }
  '
}

clear 2>/dev/null
ensure_tools

# ==============================================================================
# 头部横幅
# ==============================================================================
hr
echo -e " ${BOLD}VPS-Craft Storage Audit v2.0${NC}   |  ${CYAN}https://vps-craft.com${NC}"
kv "测试时间" "$(date -u '+%Y-%m-%d %H:%M UTC')  (${GREEN}Storage VPS 深度无滤镜实测${NC})" ""
hr

# ==============================================================================
# 一、基础配置与超开状态
# ==============================================================================
OS_NAME=$(awk -F= '/^PRETTY_NAME=/{gsub(/"/,"",$2); print $2; exit}' /etc/os-release 2>/dev/null || uname -o)
VIRT_TYPE=$(systemd-detect-virt 2>/dev/null || echo "kvm")
CPU_MODEL=$(awk -F: '/model name/ {gsub(/^[ \t]+/, "", $2); gsub(/Intel\(R\) |Xeon\(R\) |CPU /,"",$2); print $2; exit}' /proc/cpuinfo)
CPU_CORES=$(nproc 2>/dev/null || grep -c '^processor' /proc/cpuinfo)
CPU_MHZ=$(awk -F: '/cpu MHz/ {printf "%.0f", $2; exit}' /proc/cpuinfo)
AES_FLAG=$(grep -qow 'aes' /proc/cpuinfo && echo "AES-NI" || echo "No-AES")

MEM_TOTAL=$(free -m | awk '/^Mem:/ {printf "%.1f GB", $2/1024}')
MEM_AVAIL=$(free -m | awk '/^Mem:/ {printf "%.1f GB", $7/1024}')
SWAP_TOTAL=$(free -m | awk '/^Swap:/ {printf "%.1f GB", $2/1024}')
BALLOON=$(lsmod 2>/dev/null | grep -q 'virtio_balloon' && echo "Balloon:Yes" || echo "Balloon:No")
KSM_STAT=$([ -f /sys/kernel/mm/ksm/run ] && cat /sys/kernel/mm/ksm/run || echo "0")
[ "$KSM_STAT" = "1" ] && KSM_TEXT="KSM:On" || KSM_TEXT="KSM:Off"

DF_DEV=$(df -hT "$WORKDIR" | awk 'NR==2 {print $1 " (" $2 ")"}')
DF_CAP=$(df -hT "$WORKDIR" | awk 'NR==2 {print $5 " Free / " $3 " Total (" $6 ")"}')
INODE_INFO=$(df -i "$WORKDIR" | awk 'NR==2 {print $4 " Free (" $5 ")"}')
DISK_Q=$(lsblk -d -o NAME,ROTA,SCHED 2>/dev/null | awk '$1!~/^(NAME|sr|loop)/ {printf "%s(%s/%s) ", $1, ($2=="1"?"HDD/Virt":"SSD"), $3; exit}')

TCP_CC=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo "N/A")
TCP_QD=$(sysctl -n net.core.default_qdisc 2>/dev/null || echo "N/A")
c_i1=$(read_cpu_stat); sleep 2; c_i2=$(read_cpu_stat)
IDLE_WAIT=$(get_cpu_metric "$c_i1" "$c_i2" 1); IDLE_ST=$(get_cpu_metric "$c_i1" "$c_i2" 2)

kv "CPU 规格" "${CPU_MODEL} (${YELLOW}${CPU_CORES} vCPU @ ${CPU_MHZ}MHz${NC}, ${GREEN}${AES_FLAG}${NC})" "$CYAN"
kv "系统 / 虚拟化" "${OS_NAME} (${YELLOW}${VIRT_TYPE} / $(uname -r | cut -d- -f1)${NC})" "$CYAN"
kv "内存 / Swap" "${MEM_TOTAL} (${MEM_AVAIL} Free) | Swap: ${SWAP_TOTAL}" "$CYAN"
kv "内存超开特征" "${BALLOON}  |  ${KSM_TEXT}" "$GREEN"
kv "磁盘可用空间" "${DF_CAP}  [${DF_DEV}]" "$YELLOW"
kv "Inode / 队列" "${INODE_INFO} | ${DISK_Q:-N/A}" "$CYAN"
kv "TCP / 空载监控" "${TCP_CC} + ${TCP_QD} | Idle iowait:${IDLE_WAIT}% Steal:${IDLE_ST}%" "$CYAN"
hr

# ==============================================================================
# 二、持续写入防缓存悬崖测试
# ==============================================================================
AVAIL_MIB=$(df -Pm "$WORKDIR" | awk 'NR==2 {print $4}')
MAX_SAFE_GB=$(( (AVAIL_MIB - 2048) / 1024 ))
if [ "$MAX_SAFE_GB" -ge 2 ]; then
  ACTUAL_GB=$TEST_GB; [ "$ACTUAL_GB" -gt "$MAX_SAFE_GB" ] && ACTUAL_GB=$MAX_SAFE_GB
  DD_WFLAG="oflag=direct"; DD_RFLAG="iflag=direct"; D_TAG="O_DIRECT"
  if ! dd if=/dev/zero of="$WORKDIR/.probe" bs=4096 count=1 oflag=direct >/dev/null 2>&1; then
    DD_WFLAG="conv=fdatasync"; DD_RFLAG=""; D_TAG="FDATASYNC"
  fi
  rm -f "$WORKDIR/.probe"

  echo -e " ${BOLD}[持续大文件测试]${NC} ${ACTUAL_GB} x 1GiB Write + Read (${YELLOW}${D_TAG}${NC})"
  printf " %-8s  %-14s  %-10s  %-10s  %-14s\n" "Chunk" "Write Speed" "IOwait" "Steal" "Cumulative"
  hr

  SUM_MS=0; F2_MS=0; TL_MS=0; TL_CNT=0; PK_W="0.0"; PK_S="0.0"
  for i in $(seq 1 "$ACTUAL_GB"); do
    c1=$(read_cpu_stat); t1=$(now_ms)
    dd if=/dev/zero of="$WORKDIR/chunk_${i}.bin" bs=1M count=1024 $DD_WFLAG >/dev/null 2>&1
    t2=$(now_ms); c2=$(read_cpu_stat)
    dms=$((t2 - t1)); [ "$dms" -le 0 ] && dms=1
    SUM_MS=$((SUM_MS + dms))
    if [ "$i" -le 2 ]; then F2_MS=$((F2_MS + dms)); else TL_MS=$((TL_MS + dms)); TL_CNT=$((TL_CNT + 1)); fi

    spd=$(awk -v d="$dms" 'BEGIN { printf "%.1f MiB/s", 1024000.0 / d }')
    avg=$(awk -v n="$i" -v s="$SUM_MS" 'BEGIN { printf "%.1f MiB/s", (n * 1024000.0) / s }')
    iw=$(get_cpu_metric "$c1" "$c2" 1); st=$(get_cpu_metric "$c1" "$c2" 2)
    PK_W=$(awk -v a="$PK_W" -v b="$iw" 'BEGIN { print (b+0 > a+0) ? b : a }')
    PK_S=$(awk -v a="$PK_S" -v b="$st" 'BEGIN { print (b+0 > a+0) ? b : a }')
    printf " %02d GiB    ${CYAN}%-14s${NC}  ${YELLOW}%-10s${NC}  ${GREEN}%-10s${NC}  %-14s\n" "$i" "$spd" "${iw}%" "${st}%" "$avg"
  done

  hr
  W_AVG=$(awk -v n="$ACTUAL_GB" -v s="$SUM_MS" 'BEGIN { printf "%.1f", (n * 1024000.0) / s }')
  if [ "$TL_CNT" -gt 0 ]; then
    F2_AVG=$(awk -v s="$F2_MS" 'BEGIN { printf "%.1f", (2 * 1024000.0) / s }')
    TL_AVG=$(awk -v n="$TL_CNT" -v s="$TL_MS" 'BEGIN { printf "%.1f", (n * 1024000.0) / s }')
    kv "持续写入均速" "${W_AVG} MiB/s  (前2G: ${F2_AVG} -> 稳态: ${GREEN}${TL_AVG} MiB/s${NC})" "$YELLOW"
  else
    kv "持续写入均速" "${W_AVG} MiB/s" "$YELLOW"
  fi
  kv "高压并发负载" "Peak IOwait: ${YELLOW}${PK_W}%${NC}  |  Peak CPU Steal: ${GREEN}${PK_S}%${NC}" ""

  R_CNT=$ACTUAL_GB; [ "$R_CNT" -gt 4 ] && R_CNT=4
  printf " ${YELLOW}正在测试 ${R_CNT} GiB 无缓存读取...${NC}\r"
  c_r1=$(read_cpu_stat); t_r1=$(now_ms)
  for i in $(seq 1 "$R_CNT"); do dd if="$WORKDIR/chunk_${i}.bin" of=/dev/null bs=1M $DD_RFLAG >/dev/null 2>&1; done
  t_r2=$(now_ms); c_r2=$(read_cpu_stat)
  printf "\r\033[K"
  r_dms=$((t_r2 - t_r1)); [ "$r_dms" -le 0 ] && r_dms=1
  R_AVG=$(awk -v n="$R_CNT" -v d="$r_dms" 'BEGIN { printf "%.1f", (n * 1024000.0) / d }')
  kv "无缓存读取(${R_CNT}G)" "${R_AVG} MiB/s  (IOwait: $(get_cpu_metric "$c_r1" "$c_r2" 1)% | Steal: $(get_cpu_metric "$c_r1" "$c_r2" 2)%)" "$CYAN"
  rm -f "$WORKDIR"/chunk_*.bin; sync
fi
hr

# ==============================================================================
# 三、小文件元数据 & FIO 精简矩阵
# ==============================================================================
SM_DIR="$WORKDIR/smallfiles"; mkdir -p "$SM_DIR"
printf " ${YELLOW}正在测试 ${SMALL_FILES} 个 4KB 小文件读写...${NC}\r"
t_sf1=$(now_ms)
awk -v n="$SMALL_FILES" -v dir="$SM_DIR" 'BEGIN {
  buf = sprintf("%4095s", "x");
  for (i = 1; i <= n; i++) { f = dir "/f_" i ".dat"; print buf > f; close(f); }
}'
sync; t_sf2=$(now_ms)
t_rm1=$(now_ms); rm -rf "$SM_DIR"; sync; t_rm2=$(now_ms)
printf "\r\033[K"

SF_C=$(awk -v a="$t_sf1" -v b="$t_sf2" 'BEGIN { d=(b-a)/1000.0; printf "%.2f", (d<=0?0.01:d) }')
SF_R=$(awk -v n="$SMALL_FILES" -v d="$SF_C" 'BEGIN { printf "%.0f", n/d }')
SF_D=$(awk -v a="$t_rm1" -v b="$t_rm2" 'BEGIN { d=(b-a)/1000.0; printf "%.2f", (d<=0?0.01:d) }')

kv "4K小文件(${SMALL_FILES}个)" "创建+sync: ${GREEN}${SF_C}s${NC} (${SF_R} files/s) | 删除: ${GREEN}${SF_D}s${NC}" ""

if command -v fio >/dev/null 2>&1; then
  IOENG="psync"; fio --enghelp 2>/dev/null | grep -qw "libaio" && IOENG="libaio"

  printf " ${YELLOW}[FIO 1/4] 1M 单流顺序写入 (15s)...${NC}\r"
  RAW_W=$(fio --name=sw --directory="$WORKDIR" --size=2G --bs=1M --rw=write --direct=1 --ioengine="$IOENG" --iodepth=1 --numjobs=1 --time_based --runtime=15 --group_reporting 2>/dev/null | parse_fio)
  rm -f "$WORKDIR"/sw.*

  printf "\r\033[K ${YELLOW}[FIO 2/4] 1M 单流顺序读取 (15s)...${NC}\r"
  RAW_R=$(fio --name=sr --directory="$WORKDIR" --size=2G --bs=1M --rw=read --direct=1 --ioengine="$IOENG" --iodepth=1 --numjobs=1 --time_based --runtime=15 --group_reporting 2>/dev/null | parse_fio)
  rm -f "$WORKDIR"/sr.*

  printf "\r\033[K ${YELLOW}[FIO 3/4] 256K 70读/30写 混合并发 (20s)...${NC}\r"
  RAW_M=$(fio --name=mx --directory="$WORKDIR" --size=2G --bs=256k --rw=rw --rwmixread=70 --direct=1 --ioengine="$IOENG" --iodepth=4 --numjobs=1 --time_based --runtime=20 --group_reporting 2>/dev/null | parse_fio)
  rm -f "$WORKDIR"/mx.*

  printf "\r\033[K ${YELLOW}[FIO 4/4] 4K QD1 真实随机延迟 (15s)...${NC}\r"
  RAW_4=$(fio --name=r4 --directory="$WORKDIR" --size=512M --bs=4k --rw=randrw --rwmixread=50 --direct=1 --ioengine="$IOENG" --iodepth=1 --numjobs=1 --time_based --runtime=15 --group_reporting 2>/dev/null | parse_fio)
  rm -f "$WORKDIR"/r4.*
  printf "\r\033[K"

  # 合并 1M 读写单流为一行
  R1_BW=$(echo "$RAW_R" | cut -d'|' -f1); W1_BW=$(echo "$RAW_W" | cut -d'|' -f2)
  R1_IO=$(echo "$RAW_R" | cut -d'|' -f3); W1_IO=$(echo "$RAW_W" | cut -d'|' -f4)
  R1_LT=$(echo "$RAW_R" | cut -d'|' -f5); W1_LT=$(echo "$RAW_W" | cut -d'|' -f6)

  RM_BW=$(echo "$RAW_M" | cut -d'|' -f1); WM_BW=$(echo "$RAW_M" | cut -d'|' -f2)
  RM_IO=$(echo "$RAW_M" | cut -d'|' -f3); WM_IO=$(echo "$RAW_M" | cut -d'|' -f4)
  RM_LT=$(echo "$RAW_M" | cut -d'|' -f5); WM_LT=$(echo "$RAW_M" | cut -d'|' -f6)

  R4_BW=$(echo "$RAW_4" | cut -d'|' -f1); W4_BW=$(echo "$RAW_4" | cut -d'|' -f2)
  R4_IO=$(echo "$RAW_4" | cut -d'|' -f3); W4_IO=$(echo "$RAW_4" | cut -d'|' -f4)
  R4_LT=$(echo "$RAW_4" | cut -d'|' -f5); W4_LT=$(echo "$RAW_4" | cut -d'|' -f6)

  echo ""
  printf " %-14s %-11s %-11s %-12s %-13s\n" "FIO Scenario" "Read" "Write" "IOPS(R/W)" "Lat(R/W)"
  printf " %-14s ${CYAN}%-11s${NC} ${GREEN}%-11s${NC} %-12s ${YELLOW}%-13s${NC}\n" "1M Seq (QD1)" "$R1_BW" "$W1_BW" "${R1_IO}/${W1_IO}" "${R1_LT}/${W1_LT}ms"
  printf " %-14s ${CYAN}%-11s${NC} ${GREEN}%-11s${NC} %-12s ${YELLOW}%-13s${NC}\n" "256K Mix (QD4)" "$RM_BW" "$WM_BW" "${RM_IO}/${WM_IO}" "${RM_LT}/${WM_LT}ms"
  printf " %-14s ${CYAN}%-11s${NC} ${GREEN}%-11s${NC} %-12s ${YELLOW}%-13s${NC}\n" "4K Rand (QD1)" "$R4_BW" "$W4_BW" "${R4_IO}/${W4_IO}" "${R4_LT}/${W4_LT}ms"
fi
hr

# ==============================================================================
# 四、Cloudflare 云端吞吐 (修复 403 + 严格字节校验)
# ==============================================================================
if command -v curl >/dev/null 2>&1; then
  CF_UA="Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 Chrome/130.0.0.0 Safari/537.36"
  CF_REF="https://speed.cloudflare.com/"
  printf " ${YELLOW}正在测速 Cloudflare CDN 节点...${NC}\r"

  CF_1T=$(curl -4 -s -L --max-time 30 -A "$CF_UA" -H "Referer: $CF_REF" -D "$WORKDIR/cf_hdr" -o /dev/null -w "%{http_code}|%{time_starttransfer}|%{speed_download}|%{size_download}" "https://speed.cloudflare.com/__down?bytes=50000000" 2>/dev/null)
  CF_RAY=$(grep -i '^cf-ray:' "$WORKDIR/cf_hdr" 2>/dev/null | awk -F'-' '{print $NF}' | tr -d '\r\n ')
  CF_CODE=$(echo "$CF_1T" | cut -d'|' -f1); CF_TTFB=$(echo "$CF_1T" | cut -d'|' -f2)
  CF_SPD=$(echo "$CF_1T" | cut -d'|' -f3); CF_SIZE=$(echo "$CF_1T" | cut -d'|' -f4)

  if [ "$CF_CODE" = "200" ] && [ "${CF_SIZE:-0}" -ge 40000000 ]; then
    CF_1T_STR=$(awk -v s="$CF_SPD" -v t="$CF_TTFB" 'BEGIN { printf "%.2f Mbps (%.2f MiB/s)  [50MB, TTFB %.2fs]", s*8/1e6, s/1048576, t }')
  else
    CF_FB=$(curl -4 -s -L --max-time 30 -o /dev/null -w "%{http_code}|%{speed_download}|%{size_download}" "http://cachefly.cachefly.net/100mb.test" 2>/dev/null)
    FB_CODE=$(echo "$CF_FB" | cut -d'|' -f1); FB_SPD=$(echo "$CF_FB" | cut -d'|' -f2); FB_SIZE=$(echo "$CF_FB" | cut -d'|' -f3)
    if [ "$FB_CODE" = "200" ] && [ "${FB_SIZE:-0}" -ge 50000000 ]; then
      CF_1T_STR=$(awk -v s="$FB_SPD" 'BEGIN { printf "%.2f Mbps (%.2f MiB/s)  [CacheFly 100MB]", s*8/1e6, s/1048576 }')
    else
      CF_1T_STR="Failed (HTTP $CF_CODE)"
    fi
  fi

  t_4d1=$(now_ms)
  for k in 1 2 3 4; do
    curl -4 -s -L --max-time 30 -A "$CF_UA" -H "Referer: $CF_REF" -o /dev/null -w "%{http_code}|%{size_download}\n" "https://speed.cloudflare.com/__down?bytes=50000000" > "$WORKDIR/cf4_${k}.out" 2>/dev/null &
  done
  wait; t_4d2=$(now_ms)
  d4_ms=$((t_4d2 - t_4d1)); [ "$d4_ms" -le 0 ] && d4_ms=1
  OK_BYTES=$(awk -F'|' '$1=="200" {sum+=$2} END {printf "%.0f", sum}' "$WORKDIR"/cf4_*.out 2>/dev/null)
  if [ "${OK_BYTES:-0}" -ge 100000000 ]; then
    CF_4T_STR=$(awk -v b="$OK_BYTES" -v d="$d4_ms" 'BEGIN { printf "%.2f Mbps (%.2f MiB/s)  [%.0fMB]", (b*8.0)/(d/1000.0)/1e6, (b/1048576.0)/(d/1000.0), b/1e6 }')
  else
    CF_4T_STR="Failed (Bytes: ${OK_BYTES:-0})"
  fi

  dd if=/dev/zero of="$WORKDIR/up25.bin" bs=1M count=25 status=none 2>/dev/null
  CF_UP=$(curl -4 -s -L --max-time 30 -A "$CF_UA" -H "Referer: $CF_REF" -o /dev/null -X POST --data-binary "@$WORKDIR/up25.bin" -w "%{http_code}|%{speed_upload}" "https://speed.cloudflare.com/__up" 2>/dev/null)
  rm -f "$WORKDIR/up25.bin"
  UP_CODE=$(echo "$CF_UP" | cut -d'|' -f1); UP_SPD=$(echo "$CF_UP" | cut -d'|' -f2)
  if [ "$UP_CODE" = "200" ]; then
    CF_UP_STR=$(awk -v s="$UP_SPD" 'BEGIN { printf "%.2f Mbps (%.2f MiB/s)  [25MB]", s*8/1e6, s/1048576 }')
  else
    CF_UP_STR="Failed (HTTP $UP_CODE)"
  fi

  V6_STAT=$(curl -6 -s --max-time 4 -o /dev/null "https://speed.cloudflare.com/__down?bytes=1000" 2>/dev/null && echo "${GREEN}Online${NC}" || echo "${YELLOW}Offline${NC}")
  printf "\r\033[K"

  kv "Cloudflare 节点" "${CF_RAY:-Unknown}  |  IPv6: ${V6_STAT}" ""
  kv "单线程 CF 下载" "${CF_1T_STR}" "$CYAN"
  kv "4 线程并发下载" "${CF_4T_STR}" "$GREEN"
  kv "单线程 CF 上传" "${CF_UP_STR}" "$YELLOW"
fi

hr
echo -e " ${GREEN}[OK]${NC} Finished in clean state | ${BOLD}VPS-Craft Storage Audit${NC}"
hr
