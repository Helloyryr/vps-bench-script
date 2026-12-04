
#!/usr/bin/env bash
# ==============================================================================
# VPS-Craft IP Infrastructure Quality & Network Diagnostic Tool (ip.sh)
# ==============================================================================
# Purpose:
#   Objective IP infrastructure reputation (VIPI), BGP routing topology,
#   RFC 8805 Geofeed verification, public service exposure (Shodan InternetDB),
#   FCrDNS closure, and email deliverability RBL/DNSBL diagnostics for server
#   operations, hosting providers, SMTP administrators, and CDN engineering.
#
# Architecture (Zero-Waste Split):
#   - Local Direct Queries: ipwho.is / ipinfo.io, Team Cymru Origin ASN,
#     RIPEstat (prefix-overview, asn-neighbours, whois, rpki-validation),
#     RDAP (RFC 9877 Geofeed), Shodan InternetDB, PTR/FCrDNS, and direct DNSBL.
#   - Edge Worker CLI API:  GET /cli-ip (self-IP only, KV threat feeds,
#     Cloudflare Radar ASN traffic, shared reputation cache & Turnstile unlock).
#
# License: MIT License
#   Copyright (c) 2026 VPS-Craft Contributors
#   Permission is hereby granted, free of charge, to any person obtaining a copy
#   of this software and associated documentation files (the "Software"), to deal
#   in the Software without restriction, including without limitation the rights
#   to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
#   copies of the Software, and to permit persons to whom the Software is
#   furnished to do so, subject to the following conditions:
#   The above copyright notice and this permission notice shall be included in
#   all copies or substantial portions of the Software.
#   THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
#   IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
#   FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.
#
# Data Attribution:
#   Shodan InternetDB, RIPEstat (RIPE NCC), Team Cymru, RDAP / RIRs,
#   IPsum, FireHOL, Spamhaus DROP / ZEN, Barracuda BRBL, SpamCop, PSBL,
#   AbuseIPDB, GreyNoise, IPregistry, Cloudflare Radar.
# ==============================================================================

set -o pipefail

# ------------------------------------------------------------------------------
# 1. Constants & Default Configuration
# ------------------------------------------------------------------------------
SCRIPT_VERSION="v1.0.0"
PROJECT_URL="https://vps-craft.com"
DEFAULT_EDGE_URL="https://edge.vps-craft.com"
USER_AGENT="VPS-Craft-IP-Diag/${SCRIPT_VERSION}"

EDGE_URL="${VPS_CRAFT_EDGE_URL:-$DEFAULT_EDGE_URL}"
AUTH_TOKEN="${VPS_CRAFT_TOKEN:-}"
LANG_CODE="${VPS_CRAFT_LANG:-zh}"

MODE_V4=0
MODE_V6=0
OPT_JSON=0
OPT_PRIVACY=0
OPT_UNLOCK=0
OPT_NO_WORKER=0
OPT_NON_INTERACTIVE=0
OPT_NO_COLOR=0
HTTP_TIMEOUT=8

JSON_ENGINE=""
DNS_CLIENT=""
LOCAL_RESOLVER=""
TMP_DIR=""
LAST_WORKER_TS=0

# ------------------------------------------------------------------------------
# 2. ANSI Colors & Theme Helpers
# ------------------------------------------------------------------------------
C_RESET=""
C_BOLD=""
C_DIM=""
C_UNDER=""
C_CYAN=""
C_BLUE=""
C_GREEN=""
C_YELLOW=""
C_RED=""
C_GRAY=""
BG_GREEN=""
BG_YELLOW=""
BG_RED=""
BG_CYAN=""
BG_GRAY=""

init_colors() {
  if [ "$OPT_NO_COLOR" -eq 1 ] || [ "$OPT_JSON" -eq 1 ] || [ -n "${NO_COLOR:-}" ]; then
    return
  fi
  C_RESET=$'\033[0m'
  C_BOLD=$'\033[1m'
  C_DIM=$'\033[2m'
  C_UNDER=$'\033[4m'
  C_CYAN=$'\033[36m'
  C_BLUE=$'\033[34m'
  C_GREEN=$'\033[32m'
  C_YELLOW=$'\033[33m'
  C_RED=$'\033[31m'
  C_GRAY=$'\033[90m'

  BG_GREEN=$'\033[42;30;1m'
  BG_YELLOW=$'\033[43;30;1m'
  BG_RED=$'\033[41;97;1m'
  BG_CYAN=$'\033[46;30;1m'
  BG_GRAY=$'\033[100;97;1m'
}

badge() {
  local style="$1"
  local text="$2"
  if [ -z "$C_RESET" ]; then
    printf '[%s]' "$text"
    return
  fi
  case "$style" in
    green)  printf '%s %s %s' "$BG_GREEN" "$text" "$C_RESET" ;;
    yellow) printf '%s %s %s' "$BG_YELLOW" "$text" "$C_RESET" ;;
    red)    printf '%s %s %s' "$BG_RED" "$text" "$C_RESET" ;;
    cyan)   printf '%s %s %s' "$BG_CYAN" "$text" "$C_RESET" ;;
    *)      printf '%s %s %s' "$BG_GRAY" "$text" "$C_RESET" ;;
  esac
}

# Exact visual-width bilingual label printer (22 display columns, zero subshells)
print_kv() {
  local key="$1"
  local value="$2"
  local label=""
  local pad=""

  if [ "$LANG_CODE" = "en" ]; then
    case "$key" in
      ip)         label="IP Address:";          pad="           " ;;
      asn)        label="ASN / Holder:";        pad="         " ;;
      org)        label="Organization / ISP:";  pad="   " ;;
      geo)        label="Location (Geo):";      pad="       " ;;
      reg)        label="Registry (RIR):";      pad="       " ;;
      tz)         label="Timezone / Coords:";   pad="    " ;;
      origin_ref) label="Netblock Origin Ref:"; pad="  " ;;
      net_type)   label="Network / Company:";   pad="    " ;;
      ptr)        label="Reverse DNS (PTR):";   pad="    " ;;
      bgp_prefix) label="BGP Routed Prefix:";   pad="    " ;;
      rpki)       label="RPKI ROA Status:";     pad="      " ;;
      geofeed)    label="RFC 8805 Geofeed:";    pad="     " ;;
      bgp_nb)     label="BGP Neighbours:";      pad="       " ;;
      transit)    label="Upstream Transit:";    pad="     " ;;
      exposure)   label="Public Exposure:";     pad="      " ;;
      ports)      label="Open Ports / Tags:";   pad="    " ;;
      cve)        label="CPE / CVE Records:";   pad="    " ;;
      feeds)      label="Threat Feeds (KV):";   pad="    " ;;
      radar)      label="CF Radar Traffic:";    pad="     " ;;
      deep_intel) label="Shared Intel Cache:";  pad="   " ;;
      signals)    label="Relay / Risk Flags:";  pad="   " ;;
      resolver)   label="DNSBL Resolver:";      pad="       " ;;
      rbl_zones)  label="Email RBL Status:";    pad="     " ;;
      rbl_stats)  label="RBL Summary:";         pad="          " ;;
      vipi_score) label="VIPI Infra Score:";    pad="     " ;;
      gauge)      label="Health Scale:";        pad="         " ;;
      matrix)     label="Provider Matrix:";     pad="      " ;;
      *)          label="${key}:";              pad="  " ;;
    esac
  else
    case "$key" in
      ip)         label="IP 地址:";             pad="              " ;;
      asn)        label="自治系统号:";          pad="           " ;;
      org)        label="运营机构 / ISP:";      pad="       " ;;
      geo)        label="使用地 (Geo):";        pad="         " ;;
      reg)        label="注册地 (RIR):";        pad="         " ;;
      tz)         label="时区 / 坐标:";         pad="          " ;;
      origin_ref) label="网段属性参考:";        pad="         " ;;
      net_type)   label="网络 / 公司属性:";     pad="      " ;;
      ptr)        label="反向解析 (PTR):";      pad="       " ;;
      bgp_prefix) label="BGP 路由前缀:";        pad="         " ;;
      rpki)       label="RPKI ROA 校验:";       pad="        " ;;
      geofeed)    label="RFC 8805 Geofeed:";    pad="     " ;;
      bgp_nb)     label="BGP 邻居拓扑:";        pad="         " ;;
      transit)    label="上游转接占比:";        pad="         " ;;
      exposure)   label="公网暴露面状态:";      pad="       " ;;
      ports)      label="开放端口 / 标签:";     pad="      " ;;
      cve)        label="软件指纹 / CVE:";      pad="       " ;;
      feeds)      label="聚合威胁情报库:";      pad="       " ;;
      radar)      label="Radar ASN 流量:";      pad="       " ;;
      deep_intel) label="深度共享缓存:";        pad="         " ;;
      signals)    label="中继 / 共享信号:";     pad="      " ;;
      resolver)   label="DNSBL 查询解析器:";    pad="     " ;;
      rbl_zones)  label="RBL 邮件黑名单:";      pad="       " ;;
      rbl_stats)  label="RBL 检查统计:";        pad="         " ;;
      vipi_score) label="VIPI 综合评分:";       pad="        " ;;
      gauge)      label="健康度标尺:";          pad="           " ;;
      matrix)     label="数据源状态矩阵:";      pad="       " ;;
      *)          label="${key}:";              pad="  " ;;
    esac
  fi

  printf '  %s%s%s%s%s\n' "$C_CYAN" "$label" "$C_RESET" "$pad" "$value"
}

msg_t() {
  local zh="$1"
  local en="$2"
  if [ "$LANG_CODE" = "en" ]; then
    printf '%s' "$en"
  else
    printf '%s' "$zh"
  fi
}

log_status() {
  if [ "$OPT_JSON" -eq 0 ]; then
    printf '%s[INFO]%s %s\n' "$C_DIM" "$C_RESET" "$1" >&2
  fi
}

log_warn() {
  printf '%s[WARN]%s %s\n' "$C_YELLOW" "$C_RESET" "$1" >&2
}

log_err() {
  printf '%s[ERROR]%s %s\n' "$C_RED" "$C_RESET" "$1" >&2
}

# ------------------------------------------------------------------------------
# 3. Cleanup Trap, Validators & Network Utilities
# ------------------------------------------------------------------------------
cleanup() {
  if [ -n "$TMP_DIR" ] && [ -d "$TMP_DIR" ]; then
    rm -rf "$TMP_DIR"
  fi
}

init_workspace() {
  TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/vpscraft-ip.XXXXXX")" || {
    log_err "Failed to create temporary directory."
    exit 1
  }
  trap cleanup EXIT INT TERM
}

validate_ipv4() {
  local ip="$1"
  printf '%s' "$ip" | awk -F'.' '
    NF == 4 {
      ok = 1
      for (i = 1; i <= 4; i++) {
        if ($i !~ /^[0-9]+$/ || $i + 0 < 0 || $i + 0 > 255) ok = 0
      }
      exit(ok ? 0 : 1)
    }
    { exit 1 }
  '
}

validate_ipv6() {
  local ip="$1"
  case "$ip" in
    *:*)
      printf '%s' "$ip" | grep -Eq '^[0-9a-fA-F:]+$' || return 1
      # Reject triple colons or multiple ::
      case "$ip" in
        *:::*|*:*:*:*:*:*:*:*:*|*::*::*) return 1 ;;
      esac
      return 0
      ;;
    *) return 1 ;;
  esac
}

is_private_ip() {
  local ip="$1"
  case "$ip" in
    10.*|127.*|169.254.*|192.168.*|0.*) return 0 ;;
    172.1[6-9].*|172.2[0-9].*|172.3[0-1].*) return 0 ;;
    100.6[4-9].*|100.[7-9][0-9].*|100.1[0-1][0-9].*|100.12[0-7].*) return 0 ;;
    ::1|fe80:*|FE80:*|fc*|FC*|fd*|FD*) return 0 ;;
    *) return 1 ;;
  esac
}

sanitize_asn() {
  local raw="$1"
  printf '%s' "$raw" | sed -n 's/^[Aa][Ss]//; s/[^0-9].*$//; /^[0-9][0-9]*$/p'
}

# Expand any valid IPv6 address into 8 lowercase 4-hex-digit groups (colon-separated)
canonicalize_ipv6() {
  local ip="$1"
  printf '%s\n' "$ip" | awk '
    {
      s = tolower($0)
      n = split(s, halves, "::")
      if (n == 1) {
        nl = split(halves[1], L, ":")
        nr = 0
      } else {
        nl = (halves[1] == "" ? 0 : split(halves[1], L, ":"))
        nr = (halves[2] == "" ? 0 : split(halves[2], R, ":"))
      }
      missing = 8 - nl - nr
      out = ""
      for (i = 1; i <= nl; i++) {
        g = L[i]
        while (length(g) < 4) g = "0" g
        out = (out == "" ? g : out ":" g)
      }
      for (i = 1; i <= missing; i++) {
        out = (out == "" ? "0000" : out ":0000")
      }
      for (i = 1; i <= nr; i++) {
        g = R[i]
        while (length(g) < 4) g = "0" g
        out = (out == "" ? g : out ":" g)
      }
      print out
    }
  '
}

reverse_ipv4() {
  local ip="$1"
  printf '%s\n' "$ip" | awk -F'.' '{print $4 "." $3 "." $2 "." $1}'
}

reverse_ipv6_nibbles() {
  local ip="$1"
  local canon=""
  canon="$(canonicalize_ipv6 "$ip")"
  printf '%s\n' "$canon" | awk '
    {
      gsub(/:/, "", $0)
      out = ""
      for (i = length($0); i >= 1; i--) {
        ch = substr($0, i, 1)
        out = (out == "" ? ch : out "." ch)
      }
      print out
    }
  '
}

mask_ip() {
  local ip="$1"
  if [ "$OPT_PRIVACY" -eq 0 ] || [ -z "$ip" ]; then
    printf '%s' "$ip"
    return
  fi
  case "$ip" in
    *:*)
      local canon=""
      canon="$(canonicalize_ipv6 "$ip")"
      printf '%s\n' "$canon" | awk -F':' '{printf "%s:%s:*:*:*:*:*:*", $1, $2}'
      ;;
    *.*)
      printf '%s\n' "$ip" | awk -F'.' '{printf "%s.%s.*.*", $1, $2}'
      ;;
    *)
      printf '%s' "$ip"
      ;;
  esac
}

mask_ptr_if_needed() {
  local ptr="$1"
  local raw_ip="$2"
  if [ "$OPT_PRIVACY" -eq 0 ] || [ -z "$ptr" ]; then
    printf '%s' "$ptr"
    return
  fi
  # Mask if PTR embeds dotted/dashed octets of the raw IPv4
  case "$raw_ip" in
    *.*)
      local o1 o2 o3 o4
      IFS='.' read -r o1 o2 o3 o4 <<EOF
$raw_ip
EOF
      if printf '%s' "$ptr" | grep -Eq "(${o1}[.-]${o2}[.-]${o3}[.-]${o4}|${o4}[.-]${o3}[.-]${o2}[.-]${o1})"; then
        printf '%s' "[masked-ptr]"
        return
      fi
      ;;
  esac
  printf '%s' "$ptr"
}

urlencode_simple() {
  local raw="$1"
  printf '%s' "$raw" | sed 's/%/%25/g; s/\//%2F/g; s/:/%3A/g; s/ /%20/g'
}

json_escape() {
  printf '%s' "$1" | awk '
    BEGIN { ORS = "" }
    {
      if (NR > 1) printf "\\n"
      gsub(/\\/, "\\\\")
      gsub(/"/, "\\\"")
      gsub(/\t/, "\\t")
      gsub(/\r/, "\\r")
      printf "%s", $0
    }
  '
}

json_str_or_null() {
  if [ -z "$1" ]; then
    printf 'null'
  else
    printf '"%s"' "$(json_escape "$1")"
  fi
}

json_num_or_null() {
  if printf '%s' "$1" | grep -Eq '^-?[0-9]+(\.[0-9]+)?$'; then
    printf '%s' "$1"
  else
    printf 'null'
  fi
}

json_bool_or_null() {
  case "$1" in
    true|false) printf '%s' "$1" ;;
    *)          printf 'null' ;;
  esac
}

# ------------------------------------------------------------------------------
# 4. Dependency Detection & Zero-Hard-Dependency JSON Engine
# ------------------------------------------------------------------------------
check_dependencies() {
  if ! command -v curl >/dev/null 2>&1; then
    log_err "$(msg_t \
      '未检测到 curl，请先安装（如 apt install -y curl / yum install -y curl / apk add curl）。' \
      'curl is required. Install it first (e.g., apt install -y curl / apk add curl).')"
    exit 1
  fi

  if command -v jq >/dev/null 2>&1; then
    JSON_ENGINE="jq"
  elif command -v python3 >/dev/null 2>&1; then
    JSON_ENGINE="python3"
  elif command -v awk >/dev/null 2>&1; then
    JSON_ENGINE="awk"
    log_warn "$(msg_t \
      '未检测到 jq/python3，已自动启用内置 POSIX awk JSON 解析兜底模式（建议安装 jq 以获最佳性能）。' \
      'jq/python3 not found; using built-in POSIX awk JSON fallback parser.')"
  else
    log_err "No JSON parser available (requires jq, python3, or awk)."
    exit 1
  fi

  if command -v dig >/dev/null 2>&1; then
    DNS_CLIENT="dig"
  elif command -v host >/dev/null 2>&1; then
    DNS_CLIENT="host"
  elif command -v nslookup >/dev/null 2>&1; then
    DNS_CLIENT="nslookup"
  else
    DNS_CLIENT="doh"
  fi

  detect_local_resolver
}

detect_local_resolver() {
  LOCAL_RESOLVER=""
  if [ -r /etc/resolv.conf ]; then
    LOCAL_RESOLVER="$(awk '/^[[:space:]]*nameserver[[:space:]]+/ {print $2; exit}' /etc/resolv.conf 2>/dev/null)"
  fi
  if [ -z "$LOCAL_RESOLVER" ] && command -v scutil >/dev/null 2>&1; then
    LOCAL_RESOLVER="$(scutil --dns 2>/dev/null | awk '/nameserver\[0\]/ {print $3; exit}')"
  fi
  if [ -z "$LOCAL_RESOLVER" ]; then
    LOCAL_RESOLVER="system-default"
  fi
}

# Flatten arbitrary JSON file into "dot.path<TAB>value" via POSIX awk (Tier 3 fallback)
awk_flatten_json() {
  local file="$1"
  local cache="${file}.flat"
  if [ -s "$cache" ]; then
    printf '%s' "$cache"
    return 0
  fi
  awk '
    function skip_ws(    c) {
      while (pos <= len) {
        c = substr(src, pos, 1)
        if (c == " " || c == "\t" || c == "\r" || c == "\n") pos++
        else break
      }
    }
    function parse_string(    res, c, esc) {
      pos++
      res = ""
      while (pos <= len) {
        c = substr(src, pos, 1)
        if (c == "\\") {
          pos++
          esc = substr(src, pos, 1)
          if (esc == "\"" || esc == "\\" || esc == "/") res = res esc
          else if (esc == "n" || esc == "r" || esc == "t") res = res " "
          else if (esc == "u") {
            res = res "\\u" substr(src, pos + 1, 4)
            pos += 4
          } else res = res esc
          pos++
        } else if (c == "\"") {
          pos++
          return res
        } else {
          if (c == "\t" || c == "\n" || c == "\r") res = res " "
          else res = res c
          pos++
        }
      }
      return res
    }
    function parse_primitive(    start, c) {
      start = pos
      while (pos <= len) {
        c = substr(src, pos, 1)
        if (c == "," || c == "}" || c == "]" || c == " " || c == "\t" || c == "\r" || c == "\n") break
        pos++
      }
      return substr(src, start, pos - start)
    }
    function parse_object(prefix,    k, np, c) {
      pos++
      skip_ws()
      if (substr(src, pos, 1) == "}") { pos++; return }
      while (pos <= len) {
        skip_ws()
        if (substr(src, pos, 1) != "\"") break
        k = parse_string()
        skip_ws()
        if (substr(src, pos, 1) == ":") pos++
        skip_ws()
        np = (prefix == "" ? k : prefix "." k)
        parse_value(np)
        skip_ws()
        c = substr(src, pos, 1)
        if (c == ",") { pos++; continue }
        if (c == "}") { pos++; break }
        break
      }
    }
    function parse_array(prefix,    idx, np, c) {
      pos++
      skip_ws()
      if (substr(src, pos, 1) == "]") {
        printf "%s.__len__\t0\n", prefix
        pos++
        return
      }
      idx = 0
      while (pos <= len) {
        skip_ws()
        np = (prefix == "" ? idx : prefix "." idx)
        parse_value(np)
        idx++
        skip_ws()
        c = substr(src, pos, 1)
        if (c == ",") { pos++; continue }
        if (c == "]") { pos++; break }
        break
      }
      printf "%s.__len__\t%d\n", prefix, idx
    }
    function parse_value(prefix,    c, v) {
      skip_ws()
      c = substr(src, pos, 1)
      if (c == "{") {
        parse_object(prefix)
      } else if (c == "[") {
        parse_array(prefix)
      } else if (c == "\"") {
        v = parse_string()
        printf "%s\t%s\n", prefix, v
      } else {
        v = parse_primitive()
        if (v != "null" && v != "") printf "%s\t%s\n", prefix, v
      }
    }
    { src = (NR == 1 ? $0 : src " " $0) }
    END {
      len = length(src)
      pos = 1
      if (len > 0) parse_value("")
    }
  ' "$file" > "$cache" 2>/dev/null
  printf '%s' "$cache"
}

# Read a scalar value at dot-separated path (e.g. "data.threatFeeds.ipsumLevel", "data.asns.0.asn")
json_get() {
  local file="$1"
  local path="$2"
  [ -s "$file" ] || return 0

  case "$JSON_ENGINE" in
    jq)
      local jq_path=""
      jq_path="$(printf '%s\n' "$path" | awk -F'.' '{
        out = ""
        for (i = 1; i <= NF; i++) {
          if ($i ~ /^[0-9]+$/) out = out "[" $i "]"
          else out = out "." $i
        }
        print out
      }')"
      jq -r "(${jq_path})? | if . == null or type == \"object\" or type == \"array\" then empty else tostring end" "$file" 2>/dev/null
      ;;
    python3)
      python3 - "$file" "$path" <<'PY' 2>/dev/null
import json, sys
try:
    with open(sys.argv[1], "r", encoding="utf-8", errors="replace") as f:
        cur = json.load(f)
    for part in sys.argv[2].split("."):
        if isinstance(cur, list):
            cur = cur[int(part)]
        elif isinstance(cur, dict):
            cur = cur[part]
        else:
            sys.exit(0)
    if cur is None or isinstance(cur, (dict, list)):
        sys.exit(0)
    if isinstance(cur, bool):
        print("true" if cur else "false")
    else:
        print(str(cur))
except Exception:
    pass
PY
      ;;
    awk)
      local cache=""
      cache="$(awk_flatten_json "$file")"
      awk -F'\t' -v p="$path" '$1 == p { print $2; exit }' "$cache" 2>/dev/null
      ;;
  esac
}

# Read array length at dot-separated path
json_array_len() {
  local file="$1"
  local path="$2"
  [ -s "$file" ] || { printf '0'; return 0; }

  case "$JSON_ENGINE" in
    jq)
      local jq_path=""
      jq_path="$(printf '%s\n' "$path" | awk -F'.' '{
        out = ""
        for (i = 1; i <= NF; i++) {
          if ($i ~ /^[0-9]+$/) out = out "[" $i "]"
          else out = out "." $i
        }
        print out
      }')"
      jq -r "(${jq_path})? | if type == \"array\" then length else 0 end" "$file" 2>/dev/null
      ;;
    python3)
      python3 - "$file" "$path" <<'PY' 2>/dev/null
import json, sys
try:
    with open(sys.argv[1], "r", encoding="utf-8", errors="replace") as f:
        cur = json.load(f)
    for part in sys.argv[2].split("."):
        if isinstance(cur, list):
            cur = cur[int(part)]
        elif isinstance(cur, dict):
            cur = cur[part]
        else:
            print(0)
            sys.exit(0)
    print(len(cur) if isinstance(cur, list) else 0)
except Exception:
    print(0)
PY
      ;;
    awk)
      local cache="" val=""
      cache="$(awk_flatten_json "$file")"
      val="$(awk -F'\t' -v p="${path}.__len__" '$1 == p { print $2; exit }' "$cache" 2>/dev/null)"
      printf '%s' "${val:-0}"
      ;;
  esac
}

# Read primitive array items newline-separated
json_array_items() {
  local file="$1"
  local path="$2"
  [ -s "$file" ] || return 0
  local n=0 i=0 item=""
  n="$(json_array_len "$file" "$path")"
  if ! printf '%s' "$n" | grep -Eq '^[0-9]+$'; then
    return 0
  fi
  while [ "$i" -lt "$n" ]; do
    item="$(json_get "$file" "${path}.${i}")"
    if [ -n "$item" ]; then
      printf '%s\n' "$item"
    fi
    i=$((i + 1))
  done
}

# ------------------------------------------------------------------------------
# 5. DNS Resolution Layer (Local Direct Preferred + DoH Fallback)
# ------------------------------------------------------------------------------
dns_query_doh() {
  local qname="$1"
  local qtype="$2"
  local out_file="$3"
  local type_num=1
  case "$qtype" in
    A)    type_num=1 ;;
    PTR)  type_num=12 ;;
    TXT)  type_num=16 ;;
    AAAA) type_num=28 ;;
  esac

  curl -s --connect-timeout 4 --max-time "$HTTP_TIMEOUT" \
    -A "$USER_AGENT" -H "Accept: application/dns-json" \
    "https://dns.google/resolve?name=${qname}&type=${qtype}" > "$out_file" 2>/dev/null || return 1

  local n=0 i=0 rtype="" rdata=""
  n="$(json_array_len "$out_file" "Answer")"
  while [ "$i" -lt "$n" ]; do
    rtype="$(json_get "$out_file" "Answer.${i}.type")"
    rdata="$(json_get "$out_file" "Answer.${i}.data")"
    if [ "$rtype" = "$type_num" ] && [ -n "$rdata" ]; then
      printf '%s\n' "$rdata" | sed 's/^"//; s/"$//'
    fi
    i=$((i + 1))
  done
}

dns_query_local() {
  local qname="$1"
  local qtype="$2"
  case "$DNS_CLIENT" in
    dig)
      dig +short +time=3 +tries=1 "$qname" "$qtype" 2>/dev/null | sed 's/^"//; s/"$//'
      ;;
    host)
      case "$qtype" in
        A)    host -W 3 -t A "$qname" 2>/dev/null | awk '/has address / {print $NF}' ;;
        AAAA) host -W 3 -t AAAA "$qname" 2>/dev/null | awk '/has IPv6 address / {print $NF}' ;;
        PTR)  host -W 3 -t PTR "$qname" 2>/dev/null | awk '/domain name pointer / {print $NF}' ;;
        TXT)  host -W 3 -t TXT "$qname" 2>/dev/null | sed -n 's/.*descriptive text "//; s/"$//p' ;;
      esac
      ;;
    nslookup)
      case "$qtype" in
        A)
          nslookup -timeout=3 -type=A "$qname" 2>/dev/null | awk '
            /^Name:/ { seen = 1; next }
            seen && /^Address/ { sub(/^Address[^:]*:[[:space:]]*/, ""); if ($0 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) print }
          '
          ;;
        AAAA)
          nslookup -timeout=3 -type=AAAA "$qname" 2>/dev/null | awk '
            /^Name:/ { seen = 1; next }
            seen && /^Address/ { sub(/^Address[^:]*:[[:space:]]*/, ""); if ($0 ~ /:/) print }
          '
          ;;
        PTR)
          nslookup -timeout=3 -type=PTR "$qname" 2>/dev/null | awk -F'name = ' 'NF > 1 { gsub(/[[:space:]]+$/, "", $2); print $2 }'
          ;;
        TXT)
          nslookup -timeout=3 -type=TXT "$qname" 2>/dev/null | sed -n 's/.*text = "//; s/"$//p'
          ;;
      esac
      ;;
    *)
      return 1
      ;;
  esac
}

# Query DNS with optional DoH fallback (disable DoH fallback for Spamhaus RBL checks)
dns_query() {
  local qname="$1"
  local qtype="$2"
  local allow_doh="$3"
  local tmp_doh="$4"
  local res=""

  if [ "$DNS_CLIENT" != "doh" ]; then
    res="$(dns_query_local "$qname" "$qtype")"
    if [ -n "$res" ]; then
      printf '%s\n' "$res"
      return 0
    fi
  fi

  if [ "$allow_doh" = "1" ]; then
    dns_query_doh "$qname" "$qtype" "$tmp_doh"
  fi
}

# ------------------------------------------------------------------------------
# 6. Module A: Public Egress IP & Basic Attribution (Local Direct)
# ------------------------------------------------------------------------------
detect_egress_ip() {
  local fam="$1" # 4 or 6
  local prefix="$2"
  local ip=""
  local raw_file="${TMP_DIR}/${prefix}_ipwhois.json"
  local info_file="${TMP_DIR}/${prefix}_ipinfo.json"
  local trace_file="${TMP_DIR}/${prefix}_trace.txt"

  # 1) Try ipwho.is over forced address family
  if curl "-${fam}" -s --connect-timeout 4 --max-time "$HTTP_TIMEOUT" \
      -A "$USER_AGENT" "https://ipwho.is/" > "$raw_file" 2>/dev/null; then
    local ok_flag=""
    ok_flag="$(json_get "$raw_file" "success")"
    ip="$(json_get "$raw_file" "ip")"
    if [ "$ok_flag" = "true" ] && [ -n "$ip" ]; then
      if { [ "$fam" = "4" ] && validate_ipv4 "$ip"; } || { [ "$fam" = "6" ] && validate_ipv6 "$ip"; }; then
        printf '%s' "$ip"
        return 0
      fi
    fi
  fi
  : > "$raw_file"

  # 2) Fallback: Cloudflare trace (supports both IPv4 & IPv6 reliably)
  if curl "-${fam}" -s --connect-timeout 4 --max-time "$HTTP_TIMEOUT" \
      -A "$USER_AGENT" "https://www.cloudflare.com/cdn-cgi/trace" > "$trace_file" 2>/dev/null; then
    ip="$(awk -F'=' '$1 == "ip" {print $2; exit}' "$trace_file" | tr -d '\r')"
  fi

  # 3) Fallback: ipinfo.io/ip or api.ipify.org / api6.ipify.org
  if [ -z "$ip" ]; then
    local ipify_url="https://api.ipify.org"
    [ "$fam" = "6" ] && ipify_url="https://api6.ipify.org"
    ip="$(curl "-${fam}" -s --connect-timeout 4 --max-time "$HTTP_TIMEOUT" -A "$USER_AGENT" "$ipify_url" 2>/dev/null | tr -d '\r\n ')"
  fi

  if [ -z "$ip" ]; then
    return 1
  fi

  if { [ "$fam" = "4" ] && ! validate_ipv4 "$ip"; } || { [ "$fam" = "6" ] && ! validate_ipv6 "$ip"; }; then
    return 1
  fi

  # Enrich geo/basic metadata over default stack (so IPv6 gets geo even if ipwho.is lacks AAAA)
  curl -s --connect-timeout 4 --max-time "$HTTP_TIMEOUT" \
    -A "$USER_AGENT" "https://ipwho.is/${ip}" > "$raw_file" 2>/dev/null || true
  if [ "$(json_get "$raw_file" "success")" != "true" ]; then
    curl -s --connect-timeout 4 --max-time "$HTTP_TIMEOUT" \
      -A "$USER_AGENT" "https://ipinfo.io/${ip}/json" > "$info_file" 2>/dev/null || true
  fi

  printf '%s' "$ip"
  return 0
}

# ------------------------------------------------------------------------------
# 7. Module B: Local Direct Collectors (Parallelized)
# ------------------------------------------------------------------------------
collect_cymru() {
  local fam="$1"
  local ip="$2"
  local out="$3"
  local qname=""
  if [ "$fam" = "4" ]; then
    qname="$(reverse_ipv4 "$ip").origin.asn.cymru.com"
  else
    qname="$(reverse_ipv6_nibbles "$ip").origin6.asn.cymru.com"
  fi
  dns_query "$qname" "TXT" "1" "${out}.doh" | head -n 1 > "$out"
}

collect_ripestat_prefix() {
  local ip="$1"
  local out="$2"
  local enc=""
  enc="$(urlencode_simple "$ip")"
  curl -s --connect-timeout 4 --max-time "$HTTP_TIMEOUT" -A "$USER_AGENT" \
    "https://stat.ripe.net/data/prefix-overview/data.json?resource=${enc}&sourceapp=vps-craft-cli" > "$out" 2>/dev/null || true
}

collect_ripestat_whois() {
  local ip="$1"
  local out="$2"
  local enc=""
  enc="$(urlencode_simple "$ip")"
  curl -s --connect-timeout 4 --max-time "$HTTP_TIMEOUT" -A "$USER_AGENT" \
    "https://stat.ripe.net/data/whois/data.json?resource=${enc}&sourceapp=vps-craft-cli" > "$out" 2>/dev/null || true
}

collect_rdap() {
  local ip="$1"
  local out="$2"
  curl -sL --max-redirs 3 --connect-timeout 4 --max-time "$HTTP_TIMEOUT" \
    -A "$USER_AGENT" -H "Accept: application/rdap+json, application/json" \
    "https://rdap.org/ip/${ip}" > "$out" 2>/dev/null || true
}

collect_shodan() {
  local ip="$1"
  local body_out="$2"
  local code_out="$3"
  local resp=""
  local code=""
  resp="$(curl -s --connect-timeout 4 --max-time "$HTTP_TIMEOUT" \
    -A "$USER_AGENT" -w '\n%{http_code}' "https://internetdb.shodan.io/${ip}" 2>/dev/null)" || true
  code="$(printf '%s\n' "$resp" | tail -n 1)"
  printf '%s' "$code" > "$code_out"
  printf '%s\n' "$resp" | sed '$d' > "$body_out"
}

collect_ptr_fcrdns() {
  local fam="$1"
  local ip="$2"
  local out="$3"
  local rev="" ptr="" fwd_type="A" fwd_list="" status="none"

  if [ "$fam" = "4" ]; then
    rev="$(reverse_ipv4 "$ip").in-addr.arpa"
    fwd_type="A"
  else
    rev="$(reverse_ipv6_nibbles "$ip").ip6.arpa"
    fwd_type="AAAA"
  fi

  ptr="$(dns_query "$rev" "PTR" "1" "${out}.ptr.doh" | head -n 1 | sed 's/\.$//')"
  if [ -n "$ptr" ]; then
    status="mismatch"
    fwd_list="$(dns_query "$ptr" "$fwd_type" "1" "${out}.fwd.doh")"
    local target_norm="$ip"
    [ "$fam" = "6" ] && target_norm="$(canonicalize_ipv6 "$ip")"

    local line="" line_norm=""
    while IFS= read -r line; do
      [ -z "$line" ] && continue
      if [ "$fam" = "6" ]; then
        validate_ipv6 "$line" || continue
        line_norm="$(canonicalize_ipv6 "$line")"
      else
        validate_ipv4 "$line" || continue
        line_norm="$line"
      fi
      if [ "$line_norm" = "$target_norm" ]; then
        status="pass"
        break
      fi
    done <<EOF
$fwd_list
EOF
  fi

  printf 'ptr=%s\nstatus=%s\n' "$ptr" "$status" > "$out"
}

# Anti-false-positive Email RBL Checker
# - Never queries dbl.spamhaus.org (domain blacklist) for IPs
# - Never double-counts cbl.abuseat.org / pbl.spamhaus.org alongside zen.spamhaus.org
# - Filters 127.255.255.* (Spamhaus Open Resolver Refused codes) and verifies RFC 5782 canary
# - Clearly separates Spamhaus PBL (neutral policy range) from SBL/CSS/XBL/DROP (high-risk)
collect_rbl_suite() {
  local fam="$1"
  local ip="$2"
  local out_dir="$3"
  local rev=""

  if [ "$fam" = "4" ]; then
    rev="$(reverse_ipv4 "$ip")"
  else
    rev="$(reverse_ipv6_nibbles "$ip")"
  fi

  # 1) RFC 5782 Spamhaus Canary (2.0.0.127.zen.spamhaus.org) via LOCAL resolver only
  (
    if [ "$DNS_CLIENT" = "doh" ]; then
      printf 'doh_blocked\n' > "${out_dir}/rbl_canary"
    else
      local ans=""
      ans="$(dns_query_local "2.0.0.127.zen.spamhaus.org" "A" | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' || true)"
      if printf '%s\n' "$ans" | grep -Eq '^127\.255\.255\.'; then
        printf 'refused\n' > "${out_dir}/rbl_canary"
      elif printf '%s\n' "$ans" | grep -Eq '^127\.0\.0\.'; then
        printf 'ok\n' > "${out_dir}/rbl_canary"
      else
        printf 'blocked\n' > "${out_dir}/rbl_canary"
      fi
    fi
  ) &
  local pid_c=$!

  # 2) Spamhaus ZEN (supports both IPv4 & IPv6)
  (
    if [ "$DNS_CLIENT" = "doh" ]; then
      : > "${out_dir}/rbl_zen"
    else
      dns_query_local "${rev}.zen.spamhaus.org" "A" \
        | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' > "${out_dir}/rbl_zen" || true
    fi
  ) &
  local pid_z=$!

  # 3) IPv4-only RBLs (Barracuda, SpamCop, PSBL)
  local pid_b="" pid_s="" pid_p=""
  if [ "$fam" = "4" ]; then
    (
      dns_query "${rev}.b.barracudacentral.org" "A" "1" "${out_dir}/rbl_barracuda.doh" \
        | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' > "${out_dir}/rbl_barracuda" || true
    ) &
    pid_b=$!

    (
      dns_query "${rev}.bl.spamcop.net" "A" "1" "${out_dir}/rbl_spamcop.doh" \
        | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' > "${out_dir}/rbl_spamcop" || true
    ) &
    pid_s=$!

    (
      dns_query "${rev}.psbl.surriel.com" "A" "1" "${out_dir}/rbl_psbl.doh" \
        | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' > "${out_dir}/rbl_psbl" || true
    ) &
    pid_p=$!
  fi

  wait "$pid_c" "$pid_z" 2>/dev/null || true
  [ -n "$pid_b" ] && wait "$pid_b" 2>/dev/null || true
  [ -n "$pid_s" ] && wait "$pid_s" 2>/dev/null || true
  [ -n "$pid_p" ] && wait "$pid_p" 2>/dev/null || true
}

collect_ripestat_neighbours() {
  local asn="$1"
  local out="$2"
  [ -z "$asn" ] && return 0
  curl -s --connect-timeout 4 --max-time "$HTTP_TIMEOUT" -A "$USER_AGENT" \
    "https://stat.ripe.net/data/asn-neighbours/data.json?resource=AS${asn}&sourceapp=vps-craft-cli" > "$out" 2>/dev/null || true
}

collect_ripestat_rpki() {
  local asn="$1"
  local prefix="$2"
  local out="$3"
  [ -z "$asn" ] || [ -z "$prefix" ] && return 0
  local enc_p=""
  enc_p="$(urlencode_simple "$prefix")"
  curl -s --connect-timeout 4 --max-time "$HTTP_TIMEOUT" -A "$USER_AGENT" \
    "https://stat.ripe.net/data/rpki-validation/data.json?resource=AS${asn}&prefix=${enc_p}&sourceapp=vps-craft-cli" > "$out" 2>/dev/null || true
}

# Extract RIR country, netname, and RFC 8805/9632/9877 Geofeed URL from RIPEstat WHOIS + RDAP
extract_registry_and_geofeed() {
  local whois_file="$1"
  local rdap_file="$2"
  local out_file="$3"
  local reg_cc="" netname="" geofeed=""

  # 1) RDAP structured extraction
  if [ -s "$rdap_file" ]; then
    reg_cc="$(json_get "$rdap_file" "country")"
    netname="$(json_get "$rdap_file" "name")"

    # Check RFC 9877 RDAP links[].rel == "geofeed"
    local ln=0 i=0 rel="" href=""
    ln="$(json_array_len "$rdap_file" "links")"
    while [ "$i" -lt "$ln" ]; do
      rel="$(json_get "$rdap_file" "links.${i}.rel" | tr '[:upper:]' '[:lower:]')"
      if [ "$rel" = "geofeed" ]; then
        href="$(json_get "$rdap_file" "links.${i}.href")"
        if printf '%s' "$href" | grep -Eq '^https?://'; then
          geofeed="$href"
          break
        fi
      fi
      i=$((i + 1))
    done

    # Fallback: scan RDAP text for "Geofeed https://..."
    if [ -z "$geofeed" ]; then
      geofeed="$(grep -Eo '[Gg][Ee][Oo][Ff][Ee][Ee][Dd][[:space:]:]+https?://[^"[:space:]\\]+' "$rdap_file" 2>/dev/null \
        | head -n 1 | sed 's/^[Gg][Ee][Oo][Ff][Ee][Ee][Dd][[:space:]:]*//')"
    fi
  fi

  # 2) RIPEstat WHOIS extraction (supplement missing fields)
  if [ -s "$whois_file" ]; then
    if [ -z "$geofeed" ]; then
      # Match either {"key":"geofeed","value":"https://..."} or remarks "Geofeed https://..."
      geofeed="$(grep -Eo '"key"[[:space:]]*:[[:space:]]*"[Gg][Ee][Oo][Ff][Ee][Ee][Dd]"[[:space:]]*,[[:space:]]*"value"[[:space:]]*:[[:space:]]*"https?://[^"]+"' "$whois_file" 2>/dev/null \
        | head -n 1 | sed 's/.*"value"[[:space:]]*:[[:space:]]*"//; s/"$//')"
    fi
    if [ -z "$geofeed" ]; then
      geofeed="$(grep -Eo '[Gg][Ee][Oo][Ff][Ee][Ee][Dd][[:space:]:]+https?://[^"[:space:]\\]+' "$whois_file" 2>/dev/null \
        | head -n 1 | sed 's/^[Gg][Ee][Oo][Ff][Ee][Ee][Dd][[:space:]:]*//')"
    fi
    if [ -z "$reg_cc" ]; then
      reg_cc="$(grep -Eo '"key"[[:space:]]*:[[:space:]]*"[Cc][Oo][Uu][Nn][Tt][Rr][Yy]"[[:space:]]*,[[:space:]]*"value"[[:space:]]*:[[:space:]]*"[A-Za-z]{2}"' "$whois_file" 2>/dev/null \
        | head -n 1 | sed 's/.*"value"[[:space:]]*:[[:space:]]*"//; s/"$//')"
    fi
    if [ -z "$netname" ]; then
      netname="$(grep -Eo '"key"[[:space:]]*:[[:space:]]*"[Nn][Ee][Tt][Nn][Aa][Mm][Ee]"[[:space:]]*,[[:space:]]*"value"[[:space:]]*:[[:space:]]*"[^"]+"' "$whois_file" 2>/dev/null \
        | head -n 1 | sed 's/.*"value"[[:space:]]*:[[:space:]]*"//; s/"$//')"
    fi
  fi

  reg_cc="$(printf '%s' "$reg_cc" | tr '[:lower:]' '[:upper:]')"
  printf 'reg_cc=%s\nnetname=%s\ngeofeed=%s\n' "$reg_cc" "$netname" "$geofeed" > "$out_file"
}

# ------------------------------------------------------------------------------
# 8. Module C: VPS-Craft Edge Worker Client (GET /cli-ip) & Turnstile Unlock
# ------------------------------------------------------------------------------
call_edge_worker() {
  local fam="$1"
  local asn="$2"
  local body_file="$3"
  local hdr_file="$4"
  local code_file="$5"

  local base="${EDGE_URL%/}"
  local url="${base}/cli-ip"
  if [ -n "$asn" ] && printf '%s' "$asn" | grep -Eq '^[0-9]+$'; then
    url="${url}?asn=${asn}"
  fi

  local http_code="000"
  : > "$hdr_file"
  : > "$body_file"

  if [ -n "$AUTH_TOKEN" ]; then
    # Guard against control chars/quotes in token before passing via curl stdin config
    if printf '%s' "$AUTH_TOKEN" | grep -Eq '["\r\n]'; then
      log_warn "$(msg_t 'VPS_CRAFT_TOKEN 包含非法字符，已忽略授权头。' 'VPS_CRAFT_TOKEN contains invalid characters; ignoring Authorization header.')"
      http_code="$(curl "-${fam}" -s --connect-timeout 5 --max-time "$HTTP_TIMEOUT" \
        -A "$USER_AGENT" -D "$hdr_file" -o "$body_file" -w '%{http_code}' "$url" 2>/dev/null)" || http_code="000"
    else
      # Pass Authorization via stdin (-K -) so token never leaks to `ps aux`
      http_code="$(printf 'header = "Authorization: Bearer %s"\n' "$AUTH_TOKEN" \
        | curl "-${fam}" -s --connect-timeout 5 --max-time "$HTTP_TIMEOUT" \
          -A "$USER_AGENT" -K - -D "$hdr_file" -o "$body_file" -w '%{http_code}' "$url" 2>/dev/null)" || http_code="000"
    fi
  else
    http_code="$(curl "-${fam}" -s --connect-timeout 5 --max-time "$HTTP_TIMEOUT" \
      -A "$USER_AGENT" -D "$hdr_file" -o "$body_file" -w '%{http_code}' "$url" 2>/dev/null)" || http_code="000"
  fi

  LAST_WORKER_TS="$(date +%s)"
  printf '%s' "$http_code" > "$code_file"
}

get_retry_after() {
  local hdr_file="$1"
  [ -s "$hdr_file" ] || return 0
  awk 'BEGIN{IGNORECASE=1} /^retry-after:/ { gsub(/\r/, ""); sub(/^[^:]+:[[:space:]]*/, ""); print; exit }' "$hdr_file" 2>/dev/null
}

# Interactive Turnstile Unlock Collaboration (strictly respects 4 req/min limit)
maybe_prompt_turnstile_unlock() {
  local fam="$1"
  local asn="$2"
  local body_file="$3"
  local hdr_file="$4"
  local code_file="$5"

  # Skip in non-interactive, JSON, CI, or --no-worker modes
  if [ "$OPT_NO_WORKER" -eq 1 ] || [ "$OPT_NON_INTERACTIVE" -eq 1 ] || [ "$OPT_JSON" -eq 1 ]; then
    return 0
  fi
  if [ -n "${CI:-}" ] || [ ! -t 0 ] || [ ! -t 1 ]; then
    return 0
  fi

  local code=""
  code="$(cat "$code_file" 2>/dev/null)"
  [ "$code" = "200" ] || return 0

  local unlock_req="" turnstile_ready="" unlock_url=""
  unlock_req="$(json_get "$body_file" "data.unlockRequired")"
  turnstile_ready="$(json_get "$body_file" "data.turnstileReady")"
  unlock_url="$(json_get "$body_file" "data.unlockUrl")"

  if [ "$unlock_req" != "true" ] || [ "$turnstile_ready" != "true" ] || [ -z "$unlock_url" ]; then
    return 0
  fi

  # Validate URL scheme before displaying
  if ! printf '%s' "$unlock_url" | grep -Eq '^https://'; then
    return 0
  fi

  local attempt=0
  local max_attempts=2
  local retry_body="${body_file}.retry"
  local retry_hdr="${hdr_file}.retry"
  local retry_code="${code_file}.retry"

  printf '\n' >&2
  printf '%s%s%s\n' "$C_YELLOW" \
    "$(msg_t \
      '全网共享缓存暂未收录当前 IP 的深度信誉数据（AbuseIPDB / GreyNoise / IPregistry），可打开下方链接完成人机验证解锁（或直接按 Enter 输出当前报告）：' \
      'Deep shared reputation cache (AbuseIPDB / GreyNoise / IPregistry) is not yet populated for this IP. Open the link below to complete Turnstile verification (or press Enter to output the current report):')" \
    "$C_RESET" >&2
  printf '  %s%s%s%s\n' "$C_CYAN" "$C_UNDER" "$unlock_url" "$C_RESET" >&2

  while [ "$attempt" -lt "$max_attempts" ]; do
    local ans=""
    if [ "$OPT_UNLOCK" -eq 1 ] && [ "$attempt" -eq 0 ]; then
      printf '%s' "$(msg_t \
        '  完成浏览器验证后请按 [Enter] 拉取完整缓存（输入 s 跳过）: ' \
        '  Complete browser verification then press [Enter] to fetch full cache (or type s to skip): ')" >&2
      read -r ans || return 0
      case "$ans" in
        s|S|n|N|q|Q) return 0 ;;
      esac
    else
      printf '%s' "$(msg_t \
        '  输入 u 并在完成验证后按 Enter 拉取完整情报，或直接按 Enter 跳过 [Enter/u]: ' \
        '  Type u after completing verification to refresh, or press Enter to skip [Enter/u]: ')" >&2
      read -r ans || return 0
      case "$ans" in
        u|U|y|Y|r|R) ;;
        *) return 0 ;;
      esac
    fi

    # Rate-limit guard: wait if < 16s elapsed on subsequent retries (4 req/min cap)
    local now_ts elapsed wait_sec
    now_ts="$(date +%s)"
    elapsed=$((now_ts - LAST_WORKER_TS))
    if [ "$attempt" -gt 0 ] && [ "$elapsed" -lt 16 ]; then
      wait_sec=$((16 - elapsed))
      log_status "$(msg_t "遵守限流冷却，等待 ${wait_sec} 秒后重试..." "Respecting rate-limit cooldown, waiting ${wait_sec}s before retry...")"
      sleep "$wait_sec"
    fi

    log_status "$(msg_t '正在重新查询 VPS-Craft Edge Worker 深度缓存...' 'Re-querying VPS-Craft Edge Worker shared cache...')"
    call_edge_worker "$fam" "$asn" "$retry_body" "$retry_hdr" "$retry_code"

    local rcode=""
    rcode="$(cat "$retry_code" 2>/dev/null)"
    if [ "$rcode" = "200" ] && [ "$(json_get "$retry_body" "ok")" = "true" ]; then
      local still_locked=""
      still_locked="$(json_get "$retry_body" "data.unlockRequired")"
      # Always preserve latest valid 200 payload
      cp "$retry_body" "$body_file"
      cp "$retry_hdr" "$hdr_file"
      cp "$retry_code" "$code_file"
      rm -f "${body_file}.flat"
      if [ "$still_locked" != "true" ]; then
        log_status "$(msg_t '深度信誉缓存已解锁，已加载完整数据。' 'Deep reputation cache unlocked; full intelligence loaded.')"
        return 0
      fi
      attempt=$((attempt + 1))
      if [ "$attempt" -lt "$max_attempts" ]; then
        log_warn "$(msg_t '缓存尚未就绪（可能验证尚未提交），可稍后再试或直接按 Enter 输出当前报告。' 'Cache not yet populated; wait a few seconds and retry, or press Enter to continue.')"
      fi
    elif [ "$rcode" = "429" ]; then
      local ra=""
      ra="$(get_retry_after "$retry_hdr")"
      log_warn "$(msg_t "触发 Worker 频率限制（HTTP 429，建议 ${ra:-60}s 后重试），将保留已获取数据继续输出。" "Worker rate limit reached (HTTP 429; retry after ${ra:-60}s). Proceeding with existing data.")"
      return 0
    else
      log_warn "$(msg_t "刷新请求返回 HTTP ${rcode}，保留首次查询结果继续输出。" "Refresh returned HTTP ${rcode}; keeping initial response.")"
      return 0
    fi
  done
}

# ------------------------------------------------------------------------------
# 9. Module D: Run Full Pipeline for One Address Family (IPv4 or IPv6)
# ------------------------------------------------------------------------------
run_family_diagnostics() {
  local fam="$1" # 4 or 6
  local pfx="v${fam}"
  local work="${TMP_DIR}/${pfx}"
  mkdir -p "$work"

  log_status "$(msg_t "正在探测本机 IPv${fam} 出口地址与基础归属..." "Detecting public IPv${fam} egress address & basic attribution...")"

  local raw_ip=""
  raw_ip="$(detect_egress_ip "$fam" "$pfx")"
  if [ -z "$raw_ip" ]; then
    return 1
  fi

  if is_private_ip "$raw_ip"; then
    log_warn "$(msg_t "检测到的 IPv${fam} 地址 (${raw_ip}) 为内网/保留地址，跳过深度查询。" "Detected IPv${fam} (${raw_ip}) is private/reserved; skipping.")"
    return 1
  fi

  local disp_ip=""
  disp_ip="$(mask_ip "$raw_ip")"
  log_status "$(msg_t "IPv${fam} 出口: ${disp_ip} — 正在并发执行本机直连诊断（Cymru / RIPEstat / RDAP / Shodan / PTR / RBL）..." "IPv${fam} egress: ${disp_ip} — running parallel local probes (Cymru / RIPEstat / RDAP / Shodan / PTR / RBL)...")"

  # ---- Stage 1: Parallel Local Direct Queries (Zero Worker Quota) ----
  collect_cymru "$fam" "$raw_ip" "${work}/cymru.txt" &
  local pid_cymru=$!

  collect_ripestat_prefix "$raw_ip" "${work}/ripe_prefix.json" &
  local pid_prefix=$!

  collect_ripestat_whois "$raw_ip" "${work}/ripe_whois.json" &
  local pid_whois=$!

  collect_rdap "$raw_ip" "${work}/rdap.json" &
  local pid_rdap=$!

  collect_shodan "$raw_ip" "${work}/shodan.json" "${work}/shodan.code" &
  local pid_shodan=$!

  collect_ptr_fcrdns "$fam" "$raw_ip" "${work}/ptr.kv" &
  local pid_ptr=$!

  collect_rbl_suite "$fam" "$raw_ip" "$work" &
  local pid_rbl=$!

  # Wait for ASN & prefix sources first so Stage 2 (Worker + Neighbours + RPKI) can start immediately
  wait "$pid_cymru" "$pid_prefix" 2>/dev/null || true

  # ---- Parse Basic Geo + Cymru + RIPEstat Prefix to resolve authoritative ASN ----
  local ipwhois_f="${TMP_DIR}/${pfx}_ipwhois.json"
  local ipinfo_f="${TMP_DIR}/${pfx}_ipinfo.json"

  local geo_country="" geo_cc="" geo_region="" geo_city="" geo_lat="" geo_lon="" geo_tz=""
  local geo_org="" geo_isp="" geo_asn=""
  if [ -s "$ipwhois_f" ] && [ "$(json_get "$ipwhois_f" "success")" = "true" ]; then
    geo_country="$(json_get "$ipwhois_f" "country")"
    geo_cc="$(json_get "$ipwhois_f" "country_code")"
    geo_region="$(json_get "$ipwhois_f" "region")"
    geo_city="$(json_get "$ipwhois_f" "city")"
    geo_lat="$(json_get "$ipwhois_f" "latitude")"
    geo_lon="$(json_get "$ipwhois_f" "longitude")"
    geo_tz="$(json_get "$ipwhois_f" "timezone.id")"
    geo_asn="$(sanitize_asn "$(json_get "$ipwhois_f" "connection.asn")")"
    geo_org="$(json_get "$ipwhois_f" "connection.org")"
    geo_isp="$(json_get "$ipwhois_f" "connection.isp")"
  elif [ -s "$ipinfo_f" ]; then
    geo_cc="$(json_get "$ipinfo_f" "country")"
    geo_region="$(json_get "$ipinfo_f" "region")"
    geo_city="$(json_get "$ipinfo_f" "city")"
    geo_tz="$(json_get "$ipinfo_f" "timezone")"
    local loc_pair="" org_line=""
    loc_pair="$(json_get "$ipinfo_f" "loc")"
    geo_lat="$(printf '%s' "$loc_pair" | cut -d',' -f1)"
    geo_lon="$(printf '%s' "$loc_pair" | cut -d',' -f2)"
    org_line="$(json_get "$ipinfo_f" "org")"
    geo_asn="$(sanitize_asn "$(printf '%s' "$org_line" | awk '{print $1}')")"
    geo_org="$(printf '%s' "$org_line" | sed 's/^AS[0-9][0-9]*[[:space:]]*//')"
    geo_isp="$geo_org"
  fi
  geo_cc="$(printf '%s' "$geo_cc" | tr '[:lower:]' '[:upper:]')"

  local cymru_line="" cymru_asn="" cymru_prefix="" cymru_cc="" cymru_rir="" cymru_alloc=""
  cymru_line="$(cat "${work}/cymru.txt" 2>/dev/null)"
  if [ -n "$cymru_line" ]; then
    cymru_asn="$(sanitize_asn "$(printf '%s' "$cymru_line" | awk -F'|' '{gsub(/^[[:space:]]+|[[:space:]]+$/, "", $1); print $1}' | awk '{print $1}')")"
    cymru_prefix="$(printf '%s' "$cymru_line" | awk -F'|' '{gsub(/^[[:space:]]+|[[:space:]]+$/, "", $2); print $2}')"
    cymru_cc="$(printf '%s' "$cymru_line" | awk -F'|' '{gsub(/^[[:space:]]+|[[:space:]]+$/, "", $3); print toupper($3)}')"
    cymru_rir="$(printf '%s' "$cymru_line" | awk -F'|' '{gsub(/^[[:space:]]+|[[:space:]]+$/, "", $4); print tolower($4)}')"
    cymru_alloc="$(printf '%s' "$cymru_line" | awk -F'|' '{gsub(/^[[:space:]]+|[[:space:]]+$/, "", $5); print $5}')"
  fi

  local ripe_prefix="" ripe_announced="" ripe_asn="" ripe_holder=""
  if [ -s "${work}/ripe_prefix.json" ]; then
    ripe_prefix="$(json_get "${work}/ripe_prefix.json" "data.resource")"
    ripe_announced="$(json_get "${work}/ripe_prefix.json" "data.announced")"
    ripe_asn="$(sanitize_asn "$(json_get "${work}/ripe_prefix.json" "data.asns.0.asn")")"
    ripe_holder="$(json_get "${work}/ripe_prefix.json" "data.asns.0.holder")"
  fi

  local asn="${cymru_asn:-${ripe_asn:-$geo_asn}}"
  local bgp_prefix="${ripe_prefix:-$cymru_prefix}"
  local prefix_len=""
  if printf '%s' "$bgp_prefix" | grep -q '/'; then
    prefix_len="$(printf '%s' "$bgp_prefix" | awk -F'/' '{print $2}')"
  fi

  # ---- Stage 2: ASN-dependent RIPEstat + VPS-Craft Edge Worker /cli-ip ----
  collect_ripestat_neighbours "$asn" "${work}/ripe_nb.json" &
  local pid_nb=$!

  collect_ripestat_rpki "$asn" "$bgp_prefix" "${work}/ripe_rpki.json" &
  local pid_rpki=$!

  local pid_worker=""
  if [ "$OPT_NO_WORKER" -eq 0 ]; then
    log_status "$(msg_t "正在请求 VPS-Craft Edge Worker (/cli-ip${asn:+?asn=$asn})..." "Querying VPS-Craft Edge Worker (/cli-ip${asn:+?asn=$asn})...")"
    call_edge_worker "$fam" "$asn" "${work}/worker.json" "${work}/worker.hdr" "${work}/worker.code" &
    pid_worker=$!
  fi

  # Wait for all remaining Stage 1 & Stage 2 background jobs
  wait "$pid_whois" "$pid_rdap" "$pid_shodan" "$pid_ptr" "$pid_rbl" "$pid_nb" "$pid_rpki" 2>/dev/null || true
  [ -n "$pid_worker" ] && wait "$pid_worker" 2>/dev/null || true

  # ---- Optional Interactive Turnstile Unlock Collaboration ----
  if [ "$OPT_NO_WORKER" -eq 0 ]; then
    maybe_prompt_turnstile_unlock "$fam" "$asn" "${work}/worker.json" "${work}/worker.hdr" "${work}/worker.code"
  fi

  # ---- Parse Registry / Geofeed ----
  extract_registry_and_geofeed "${work}/ripe_whois.json" "${work}/rdap.json" "${work}/reg.kv"
  local reg_cc="" reg_netname="" geofeed_url=""
  reg_cc="$(awk -F'=' '$1=="reg_cc"{print $2}' "${work}/reg.kv")"
  reg_netname="$(awk -F'=' '$1=="netname"{print $2}' "${work}/reg.kv")"
  geofeed_url="$(awk -F'=' '$1=="geofeed"{sub(/^geofeed=/,""); print}' "${work}/reg.kv")"
  [ -z "$reg_cc" ] && reg_cc="$cymru_cc"

  # Determine objective Native vs Broadcast Reference
  local origin_ref_key="unknown"
  if [ -n "$reg_cc" ] && [ -n "$geo_cc" ]; then
    if [ "$reg_cc" = "$geo_cc" ]; then
      origin_ref_key="native-consistent"
    elif [ -n "$geofeed_url" ]; then
      origin_ref_key="broadcast-geofeed"
    else
      origin_ref_key="broadcast-cross-region"
    fi
  fi

  # ---- Parse PTR & FCrDNS ----
  local ptr_raw="" ptr_disp="" fcrdns_status="none"
  ptr_raw="$(awk -F'=' '$1=="ptr"{print $2}' "${work}/ptr.kv")"
  fcrdns_status="$(awk -F'=' '$1=="status"{print $2}' "${work}/ptr.kv")"
  [ -z "$fcrdns_status" ] && fcrdns_status="none"
  ptr_disp="$(mask_ptr_if_needed "$ptr_raw" "$raw_ip")"

  # ---- Parse RIPEstat Neighbours & RPKI ----
  local nb_left="" nb_right="" nb_uncertain="" nb_unique="" left_transit_pct=""
  if [ -s "${work}/ripe_nb.json" ]; then
    nb_left="$(json_get "${work}/ripe_nb.json" "data.neighbour_counts.left")"
    nb_right="$(json_get "${work}/ripe_nb.json" "data.neighbour_counts.right")"
    nb_uncertain="$(json_get "${work}/ripe_nb.json" "data.neighbour_counts.uncertain")"
    nb_unique="$(json_get "${work}/ripe_nb.json" "data.neighbour_counts.unique")"
    if printf '%s' "$nb_left" | grep -Eq '^[0-9]+$' && printf '%s' "$nb_right" | grep -Eq '^[0-9]+$'; then
      left_transit_pct="$(awk -v l="$nb_left" -v r="$nb_right" -v u="${nb_unique:-0}" '
        BEGIN {
          denom = l + r
          if (denom > 0) printf "%.1f", (l * 100.0) / denom
          else if (u > 0) printf "%.1f", (l * 100.0) / u
        }
      ')"
    fi
  fi

  local rpki_status="unknown"
  if [ -s "${work}/ripe_rpki.json" ]; then
    local rs=""
    rs="$(json_get "${work}/ripe_rpki.json" "data.status")"
    [ -n "$rs" ] && rpki_status="$rs"
  fi

  # ---- Parse Shodan InternetDB ----
  local shodan_code="" shodan_status="unavailable"
  local shodan_ports="" shodan_tags="" shodan_cpes="" shodan_vulns=""
  local shodan_port_cnt=0 shodan_vuln_cnt=0 shodan_risky_ports=""
  shodan_code="$(cat "${work}/shodan.code" 2>/dev/null)"
  if [ "$shodan_code" = "404" ]; then
    shodan_status="clean"
  elif [ "$shodan_code" = "200" ] && [ -s "${work}/shodan.json" ]; then
    shodan_status="exposed"
    shodan_port_cnt="$(json_array_len "${work}/shodan.json" "ports")"
    shodan_vuln_cnt="$(json_array_len "${work}/shodan.json" "vulns")"
    shodan_ports="$(json_array_items "${work}/shodan.json" "ports" | paste -sd',' - | sed 's/,/, /g')"
    shodan_tags="$(json_array_items "${work}/shodan.json" "tags" | paste -sd',' - | sed 's/,/, /g')"
    shodan_cpes="$(json_array_items "${work}/shodan.json" "cpes" | head -n 4 | paste -sd',' - | sed 's/,/, /g')"
    shodan_vulns="$(json_array_items "${work}/shodan.json" "vulns" | head -n 5 | paste -sd',' - | sed 's/,/, /g')"
    if [ "${shodan_port_cnt:-0}" -eq 0 ]; then
      shodan_status="clean"
    else
      # Identify notable operational/relay/admin ports neutrally
      local p=""
      while IFS= read -r p; do
        case "$p" in
          23|1080|3128|3389|5900|6379|8118|9200|11211|27017)
            shodan_risky_ports="${shodan_risky_ports:+${shodan_risky_ports}, }${p}"
            ;;
        esac
      done <<EOF
$(json_array_items "${work}/shodan.json" "ports")
EOF
    fi
  fi

  # ---- Parse RBL Suite (Strict Return-Code Decoding) ----
  local rbl_canary=""
  rbl_canary="$(cat "${work}/rbl_canary" 2>/dev/null)"
  [ -z "$rbl_canary" ] && rbl_canary="blocked"

  local rbl_checked=0 rbl_clean=0 rbl_policy=0 rbl_listed=0 rbl_refused=0
  local zen_status="unverified" zen_detail=""
  local bar_status="na" bar_detail=""
  local sc_status="na" sc_detail=""
  local psbl_status="na" psbl_detail=""

  # Decode Spamhaus ZEN
  local zen_raw=""
  zen_raw="$(cat "${work}/rbl_zen" 2>/dev/null)"
  if printf '%s\n' "$zen_raw" | grep -Eq '^127\.255\.255\.'; then
    zen_status="refused"
    zen_detail="Query Refused (Open Resolver)"
    rbl_refused=$((rbl_refused + 1))
  elif [ -n "$zen_raw" ]; then
    local has_high=0 has_pbl=0 tags="" a="" last_oct=""
    while IFS= read -r a; do
      case "$a" in
        127.0.0.*)
          last_oct="${a##*.}"
          case "$last_oct" in
            2)       has_high=1; tags="${tags:+${tags}+}SBL" ;;
            3)       has_high=1; tags="${tags:+${tags}+}CSS" ;;
            4|5|6|7) has_high=1; tags="${tags:+${tags}+}XBL" ;;
            9)       has_high=1; tags="${tags:+${tags}+}DROP" ;;
            10|11)   has_pbl=1;  tags="${tags:+${tags}+}PBL" ;;
          esac
          ;;
      esac
    done <<EOF
$zen_raw
EOF
    if [ "$has_high" -eq 1 ]; then
      zen_status="listed"
      zen_detail="$tags"
      rbl_checked=$((rbl_checked + 1))
      rbl_listed=$((rbl_listed + 1))
    elif [ "$has_pbl" -eq 1 ]; then
      zen_status="policy"
      zen_detail="PBL"
      rbl_checked=$((rbl_checked + 1))
      rbl_policy=$((rbl_policy + 1))
    else
      zen_status="refused"
      zen_detail="Unexpected Code"
      rbl_refused=$((rbl_refused + 1))
    fi
  else
    case "$rbl_canary" in
      ok)
        zen_status="clean"
        zen_detail="Clean"
        rbl_checked=$((rbl_checked + 1))
        rbl_clean=$((rbl_clean + 1))
        ;;
      refused)
        zen_status="refused"
        zen_detail="Query Refused (Open Resolver)"
        rbl_refused=$((rbl_refused + 1))
        ;;
      doh_blocked)
        zen_status="refused"
        zen_detail="Unverified (DoH Open Resolver)"
        rbl_refused=$((rbl_refused + 1))
        ;;
      *)
        zen_status="refused"
        zen_detail="Unverified (Public/Blocked Resolver)"
        rbl_refused=$((rbl_refused + 1))
        ;;
    esac
  fi

  # Decode IPv4-only RBL zones helper
  decode_ipv4_rbl() {
    local file="$1"
    local raw=""
    raw="$(cat "$file" 2>/dev/null)"
    if printf '%s\n' "$raw" | grep -Eq '^127\.255\.'; then
      printf 'refused|Query Refused'
    elif printf '%s\n' "$raw" | grep -Eq '^127\.0\.0\.2$'; then
      printf 'listed|127.0.0.2'
    elif printf '%s\n' "$raw" | grep -Eq '^127\.0\.'; then
      printf 'listed|%s' "$(printf '%s\n' "$raw" | head -n 1)"
    else
      printf 'clean|Clean'
    fi
  }

  if [ "$fam" = "4" ]; then
    local pair=""
    pair="$(decode_ipv4_rbl "${work}/rbl_barracuda")"
    bar_status="${pair%%|*}"; bar_detail="${pair#*|}"
    case "$bar_status" in
      clean)   rbl_checked=$((rbl_checked + 1)); rbl_clean=$((rbl_clean + 1)) ;;
      listed)  rbl_checked=$((rbl_checked + 1)); rbl_listed=$((rbl_listed + 1)) ;;
      refused) rbl_refused=$((rbl_refused + 1)) ;;
    esac

    pair="$(decode_ipv4_rbl "${work}/rbl_spamcop")"
    sc_status="${pair%%|*}"; sc_detail="${pair#*|}"
    case "$sc_status" in
      clean)   rbl_checked=$((rbl_checked + 1)); rbl_clean=$((rbl_clean + 1)) ;;
      listed)  rbl_checked=$((rbl_checked + 1)); rbl_listed=$((rbl_listed + 1)) ;;
      refused) rbl_refused=$((rbl_refused + 1)) ;;
    esac

    pair="$(decode_ipv4_rbl "${work}/rbl_psbl")"
    psbl_status="${pair%%|*}"; psbl_detail="${pair#*|}"
    case "$psbl_status" in
      clean)   rbl_checked=$((rbl_checked + 1)); rbl_clean=$((rbl_clean + 1)) ;;
      listed)  rbl_checked=$((rbl_checked + 1)); rbl_listed=$((rbl_listed + 1)) ;;
      refused) rbl_refused=$((rbl_refused + 1)) ;;
    esac
  fi

  # ---- Parse VPS-Craft Edge Worker /cli-ip Response ----
  local w_status="skipped" w_http="" w_err_code="" w_retry_after=""
  local w_subnet="" w_score="" w_grade="" w_tier=""
  local w_auth_key="" w_auth_lvl="" w_auth_zh="" w_auth_en=""
  local w_unlock_req="" w_unlock_url="" w_turnstile=""
  local w_tf_avail="" w_tf_synced="" w_tf_ipsum="" w_tf_firehol="" w_tf_drop="" w_tf_matched="" w_tf_updated=""
  local w_auto_pct="" w_human_pct="" w_abuse_score="" w_abuse_reports=""
  local w_gn_status="" w_gn_class="" w_gn_riot="" w_gn_noise="" w_gn_name=""
  local w_comp_type="" w_conn_type=""
  local w_is_cloud="" w_is_abuser="" w_is_attacker="" w_relay_sig="" w_shared_sig=""

  if [ "$OPT_NO_WORKER" -eq 0 ]; then
    w_http="$(cat "${work}/worker.code" 2>/dev/null)"
    if [ "$w_http" = "200" ] && [ "$(json_get "${work}/worker.json" "ok")" = "true" ]; then
      w_status="ok"
      local wf="${work}/worker.json"
      w_subnet="$(json_get "$wf" "data.subnetPrefix")"
      w_score="$(json_get "$wf" "data.deepScore")"
      w_grade="$(json_get "$wf" "data.grade")"
      w_tier="$(json_get "$wf" "data.accessTier")"

      w_auth_key="$(json_get "$wf" "data.authenticity.key")"
      w_auth_lvl="$(json_get "$wf" "data.authenticity.level")"
      w_auth_zh="$(json_get "$wf" "data.authenticity.label.zh")"
      w_auth_en="$(json_get "$wf" "data.authenticity.label.en")"

      w_unlock_req="$(json_get "$wf" "data.unlockRequired")"
      w_unlock_url="$(json_get "$wf" "data.unlockUrl")"
      w_turnstile="$(json_get "$wf" "data.turnstileReady")"

      w_tf_avail="$(json_get "$wf" "data.threatFeeds.available")"
      w_tf_synced="$(json_get "$wf" "data.threatFeeds.synced")"
      w_tf_ipsum="$(json_get "$wf" "data.threatFeeds.ipsumLevel")"
      w_tf_firehol="$(json_get "$wf" "data.threatFeeds.fireholListed")"
      w_tf_drop="$(json_get "$wf" "data.threatFeeds.spamhausDrop")"
      w_tf_updated="$(json_get "$wf" "data.threatFeeds.updatedAt")"
      w_tf_matched="$(json_array_items "$wf" "data.threatFeeds.matchedFeeds" | paste -sd',' - | sed 's/,/, /g')"

      w_auto_pct="$(json_get "$wf" "data.sharedAccess.automationPct")"
      w_human_pct="$(json_get "$wf" "data.sharedAccess.humanPct")"
      w_abuse_score="$(json_get "$wf" "data.sharedAccess.abuseScore")"
      w_abuse_reports="$(json_get "$wf" "data.sharedAccess.totalReports")"

      w_gn_status="$(json_get "$wf" "data.sharedAccess.scannerNoise.status")"
      w_gn_class="$(json_get "$wf" "data.sharedAccess.scannerNoise.classification")"
      w_gn_riot="$(json_get "$wf" "data.sharedAccess.scannerNoise.riot")"
      w_gn_noise="$(json_get "$wf" "data.sharedAccess.scannerNoise.noise")"
      w_gn_name="$(json_get "$wf" "data.sharedAccess.scannerNoise.name")"

      w_comp_type="$(json_get "$wf" "data.sharedAccess.companyType")"
      w_conn_type="$(json_get "$wf" "data.sharedAccess.connectionType")"
      w_is_cloud="$(json_get "$wf" "data.sharedAccess.isCloudProvider")"
      w_is_abuser="$(json_get "$wf" "data.sharedAccess.isAbuser")"
      w_is_attacker="$(json_get "$wf" "data.sharedAccess.isAttacker")"
      w_relay_sig="$(json_get "$wf" "data.sharedAccess.commercialRelaySignal")"
      w_shared_sig="$(json_get "$wf" "data.sharedAccess.sharedEgressSignal")"
    elif [ "$w_http" = "429" ]; then
      w_status="rate_limited"
      w_err_code="RATE_LIMITED"
      w_retry_after="$(get_retry_after "${work}/worker.hdr")"
    elif [ "$w_http" = "403" ] || [ "$w_http" = "400" ]; then
      w_status="error"
      w_err_code="$(json_get "${work}/worker.json" "code")"
      [ -z "$w_err_code" ] && w_err_code="HTTP_${w_http}"
    else
      w_status="error"
      w_err_code="HTTP_${w_http:-000}"
    fi
  fi

  # ---- Compute Final Score (Authoritative Worker VIPI or Local Baseline) ----
  local final_score="" final_grade="" score_source="worker-vipi"
  if [ "$w_status" = "ok" ] && printf '%s' "$w_score" | grep -Eq '^[0-9]+$'; then
    final_score="$w_score"
    final_grade="${w_grade:-$(score_to_grade "$final_score")}"
    score_source="worker-vipi"
  else
    score_source="local-baseline"
    local base=100
    if [ "$rbl_listed" -gt 0 ]; then
      local rbl_pen=$((rbl_listed * 25))
      [ "$rbl_pen" -gt 55 ] && rbl_pen=55
      base=$((base - rbl_pen))
    fi
    [ "$fcrdns_status" = "none" ] && base=$((base - 5))
    [ "$fcrdns_status" = "mismatch" ] && base=$((base - 8))
    [ "$rpki_status" = "invalid" ] && base=$((base - 15))
    if [ "${shodan_vuln_cnt:-0}" -gt 0 ]; then
      base=$((base - 15))
    fi
    if [ -n "$shodan_risky_ports" ]; then
      base=$((base - 10))
    fi
    [ "$base" -lt 0 ] && base=0
    final_score="$base"
    final_grade="$(score_to_grade "$final_score")"
  fi

  # ---- Output Mode Branch: JSON vs Terminal Report ----
  if [ "$OPT_JSON" -eq 1 ]; then
    emit_family_json > "${work}/result.json"
  else
    render_family_terminal
  fi

  return 0
}

score_to_grade() {
  local s="${1:-0}"
  if [ "$s" -ge 90 ]; then printf 'A'
  elif [ "$s" -ge 75 ]; then printf 'B'
  elif [ "$s" -ge 60 ]; then printf 'C'
  elif [ "$s" -ge 45 ]; then printf 'D'
  else printf 'F'
  fi
}

# ------------------------------------------------------------------------------
# 10. Module E: Terminal Card/Table Renderer
# ------------------------------------------------------------------------------
render_health_bar() {
  local score="${1:-0}"
  local grade="$2"
  local width=40
  local filled=$(( (score * width + 50) / 100 ))
  [ "$filled" -lt 0 ] && filled=0
  [ "$filled" -gt "$width" ] && filled="$width"
  local empty=$((width - filled))

  local bar_color="$C_GREEN"
  if [ "$score" -lt 45 ]; then
    bar_color="$C_RED"
  elif [ "$score" -lt 75 ]; then
    bar_color="$C_YELLOW"
  fi

  local f_str="" e_str="" i=0
  while [ "$i" -lt "$filled" ]; do f_str="${f_str}#"; i=$((i + 1)); done
  i=0
  while [ "$i" -lt "$empty" ]; do e_str="${e_str}-"; i=$((i + 1)); done

  if [ -n "$C_RESET" ]; then
    # Color scale legend band (40 columns total)
    local l_red l_yel l_grn
    if [ "$LANG_CODE" = "en" ]; then
      l_red="HighRisk(0-44) "   # 15
      l_yel="Moderate(45-74) "  # 16
      l_grn="Healthy  "         # 9  -> 40 cols
    else
      l_red="高危(0-44)     "   # 15 cols
      l_yel="中等(45-74)     "  # 16 cols
      l_grn="优良     "         # 9 cols -> 40 cols
    fi
    print_kv "gauge" "${BG_RED}${l_red}${BG_YELLOW}${l_yel}${BG_GREEN}${l_grn}${C_RESET}"
    printf '                        %s%s%s%s%s  %s%s/100 [%s]%s\n' \
      "$bar_color" "$f_str" "$C_GRAY" "$e_str" "$C_RESET" "$C_BOLD" "$score" "$grade" "$C_RESET"
  else
    print_kv "gauge" "[${f_str}${e_str}] ${score}/100 [${grade}]"
  fi
}

render_rbl_badge() {
  local name="$1"
  local status="$2"
  local detail="$3"
  case "$status" in
    clean)
      printf '%s %s' "$name" "$(badge green "$(msg_t '正常' 'Clean')")"
      ;;
    policy)
      printf '%s %s' "$name" "$(badge cyan "$(msg_t 'PBL策略段' 'PBL Policy')")"
      ;;
    listed)
      printf '%s %s' "$name" "$(badge red "$(msg_t "命中:${detail}" "Listed:${detail}")")"
      ;;
    refused)
      printf '%s %s' "$name" "$(badge gray "$(msg_t '拒绝/受限' 'Refused')")"
      ;;
    na)
      printf '%s %s' "$name" "$(badge gray "N/A")"
      ;;
    *)
      printf '%s %s' "$name" "$(badge gray "$(msg_t '未校验' 'Unknown')")"
      ;;
  esac
}

render_family_terminal() {
  local now_utc=""
  now_utc="$(date -u +"%Y-%m-%d %H:%M:%S UTC")"
  local mode_label=""
  if [ "$OPT_NO_WORKER" -eq 1 ]; then
    mode_label="$(msg_t '纯本机直连' 'Local-Only')"
  elif [ -n "$AUTH_TOKEN" ]; then
    mode_label="$(msg_t '授权通道' 'Token-Auth')"
  else
    mode_label="$(msg_t '混合分流' 'Hybrid-Split')"
  fi

  local grade_style="green"
  case "$final_grade" in
    A|B) grade_style="green" ;;
    C)   grade_style="yellow" ;;
    *)   grade_style="red" ;;
  esac

  printf '\n'
  printf '%s############################################################################%s\n' "$C_BOLD" "$C_RESET"
  printf '  %s%s (IPv%s)%s   %s%s%s   %s\n' \
    "$C_BOLD" \
    "$(msg_t 'VPS-Craft IP 基础设施质量诊断报告' 'VPS-Craft IP Infrastructure Diagnostic Report')" \
    "$fam" "$C_RESET" \
    "$C_YELLOW" "$disp_ip" "$C_RESET" \
    "$(badge "$grade_style" "VIPI: ${final_score} / ${final_grade}")"
  printf '  %s%s%s  |  %s: %s  |  %s: %s\n' \
    "$C_CYAN" "$PROJECT_URL" "$C_RESET" \
    "$(msg_t '时间' 'Time')" "$now_utc" \
    "$(msg_t '模式' 'Mode')" "$mode_label (${SCRIPT_VERSION})"
  printf '%s############################################################################%s\n' "$C_BOLD" "$C_RESET"

  # ==================== SECTION 1 ====================
  printf '\n%s%s%s\n' "$C_BOLD" \
    "$(msg_t '一、基础归属与网络类型 (ipwho.is / Team Cymru / RDAP)' '1. Basic Attribution & Network Profile (ipwho.is / Team Cymru / RDAP)')" \
    "$C_RESET"

  local ip_line="$disp_ip"
  if [ -n "$w_subnet" ]; then
    ip_line="${ip_line}  ${C_DIM}($(msg_t '聚合段' 'Subnet'): ${w_subnet})${C_RESET}"
  elif [ -n "$bgp_prefix" ]; then
    ip_line="${ip_line}  ${C_DIM}(Prefix: ${bgp_prefix})${C_RESET}"
  fi
  print_kv "ip" "$ip_line"

  local asn_holder="${ripe_holder:-${geo_org:-N/A}}"
  if [ -n "$asn" ]; then
    print_kv "asn" "${C_BOLD}AS${asn}${C_RESET}  ${C_DIM}(${asn_holder})${C_RESET}"
  else
    print_kv "asn" "$(msg_t '未检出' 'N/A')"
  fi

  local org_disp="${geo_org:-${ripe_holder:-N/A}}"
  if [ -n "$geo_isp" ] && [ "$geo_isp" != "$geo_org" ]; then
    org_disp="${org_disp} / ${geo_isp}"
  fi
  print_kv "org" "$org_disp"

  local geo_loc=""
  [ -n "$geo_cc" ] && geo_loc="[${geo_cc}]"
  [ -n "$geo_country" ] && geo_loc="${geo_loc} ${geo_country}"
  [ -n "$geo_region" ] && geo_loc="${geo_loc}, ${geo_region}"
  [ -n "$geo_city" ] && geo_loc="${geo_loc}, ${geo_city}"
  print_kv "geo" "${geo_loc:-N/A}"

  local rir_up=""
  rir_up="$(printf '%s' "${cymru_rir:-N/A}" | tr '[:lower:]' '[:upper:]')"
  local reg_line=""
  [ -n "$reg_cc" ] && reg_line="[${reg_cc}] "
  reg_line="${reg_line}${rir_up}"
  [ -n "$cymru_alloc" ] && reg_line="${reg_line}  ${C_DIM}($(msg_t '分配日期' 'Allocated'): ${cymru_alloc})${C_RESET}"
  [ -n "$reg_netname" ] && reg_line="${reg_line}  ${C_DIM}[${reg_netname}]${C_RESET}"
  print_kv "reg" "$reg_line"

  if [ -n "$geo_tz" ] || [ -n "$geo_lat" ]; then
    local tz_line="${geo_tz:-N/A}"
    if [ -n "$geo_lat" ] && [ -n "$geo_lon" ]; then
      tz_line="${tz_line}  ${C_DIM}(${geo_lat}, ${geo_lon})${C_RESET}"
    fi
    print_kv "tz" "$tz_line"
  fi

  # Objective Native / Broadcast Reference
  local origin_badge=""
  case "$origin_ref_key" in
    native-consistent)
      origin_badge="$(badge green "$(msg_t '原生归属一致' 'Native Consistent')")  ${C_DIM}($(msg_t "注册地 ${reg_cc} = 使用地 ${geo_cc}" "Registry ${reg_cc} = Geo ${geo_cc}"))${C_RESET}"
      ;;
    broadcast-geofeed)
      origin_badge="$(badge cyan "$(msg_t '跨区广播 · 已声明 Geofeed' 'Broadcast · Geofeed Declared')")  ${C_DIM}($(msg_t "注册地 ${reg_cc} -> 使用地 ${geo_cc}" "Registry ${reg_cc} -> Geo ${geo_cc}"))${C_RESET}"
      ;;
    broadcast-cross-region)
      origin_badge="$(badge yellow "$(msg_t '跨区广播网段参考' 'Cross-Region Broadcast Ref')")  ${C_DIM}($(msg_t "注册地 ${reg_cc} ≠ 使用地 ${geo_cc}" "Registry ${reg_cc} != Geo ${geo_cc}"))${C_RESET}"
      ;;
    *)
      origin_badge="$(badge gray "$(msg_t '信息不足' 'Insufficient Data')")"
      ;;
  esac
  print_kv "origin_ref" "$origin_badge"

  # Network / Company Attributes (from Worker / IPregistry if available)
  local net_badges=""
  [ "$w_is_cloud" = "true" ] && net_badges="${net_badges}$(badge cyan "$(msg_t '云/托管设施' 'Cloud/Hosting')") "
  [ -n "$w_comp_type" ] && net_badges="${net_badges}$(badge gray "$(msg_t '公司' 'Org'): ${w_comp_type}") "
  [ -n "$w_conn_type" ] && net_badges="${net_badges}$(badge gray "$(msg_t '连接' 'Conn'): ${w_conn_type}") "
  if [ -z "$net_badges" ]; then
    if [ "$w_unlock_req" = "true" ]; then
      net_badges="${C_DIM}$(msg_t '待解锁深度缓存 (IPregistry)' 'Unlock required for IPregistry classification')${C_RESET}"
    else
      net_badges="${C_DIM}$(msg_t '未返回细分属性' 'Not classified')${C_RESET}"
    fi
  fi
  print_kv "net_type" "$net_badges"

  # PTR & FCrDNS
  local ptr_line=""
  case "$fcrdns_status" in
    pass)
      ptr_line="${ptr_disp}  $(badge green "$(msg_t 'FCrDNS 闭环通过' 'FCrDNS PASS')")"
      ;;
    mismatch)
      ptr_line="${ptr_disp}  $(badge yellow "$(msg_t '正向解析不一致' 'FCrDNS MISMATCH')")"
      ;;
    *)
      ptr_line="${C_DIM}$(msg_t '无 PTR 记录' 'No PTR Record')${C_RESET}  $(badge gray "$(msg_t '未配置反向解析' 'NO PTR')")"
      ;;
  esac
  print_kv "ptr" "$ptr_line"

  # ==================== SECTION 2 ====================
  printf '\n%s%s%s\n' "$C_BOLD" \
    "$(msg_t '二、BGP 拓扑、Geofeed 与公网暴露面 (RIPEstat / Shodan InternetDB)' '2. BGP Topology, Geofeed & Public Exposure (RIPEstat / Shodan InternetDB)')" \
    "$C_RESET"

  local prefix_note=""
  if [ -n "$bgp_prefix" ]; then
    local ann_str="$(msg_t '可见' 'Announced')"
    [ "$ripe_announced" = "false" ] && ann_str="$(msg_t '未宣告' 'Not Announced')"
    local gran_note=""
    if [ "$fam" = "4" ] && [ -n "$prefix_len" ] && [ "$prefix_len" -ge 24 ] 2>/dev/null; then
      gran_note=" | $(msg_t "细粒度 /${prefix_len} 段" "Fine-grained /${prefix_len}")"
    elif [ "$fam" = "6" ] && [ -n "$prefix_len" ] && [ "$prefix_len" -ge 48 ] 2>/dev/null; then
      gran_note=" | $(msg_t "细粒度 /${prefix_len} 段" "Fine-grained /${prefix_len}")"
    fi
    prefix_note="${bgp_prefix}  ${C_DIM}(${ann_str}${gran_note})${C_RESET}"
  else
    prefix_note="N/A"
  fi
  print_kv "bgp_prefix" "$prefix_note"

  local rpki_badge=""
  case "$rpki_status" in
    valid)   rpki_badge="$(badge green "VALID")" ;;
    invalid) rpki_badge="$(badge red "INVALID")" ;;
    *)       rpki_badge="$(badge gray "UNKNOWN / NOT FOUND")" ;;
  esac
  print_kv "rpki" "$rpki_badge"

  if [ -n "$geofeed_url" ]; then
    print_kv "geofeed" "$(badge green "$(msg_t '已声明' 'Declared')")  ${C_DIM}${geofeed_url}${C_RESET}"
  else
    print_kv "geofeed" "$(badge gray "$(msg_t '未声明' 'Not Declared')")"
  fi

  if [ -n "$nb_left" ] && [ -n "$nb_right" ]; then
    print_kv "bgp_nb" "$(msg_t "上游(Left): ${nb_left} | 下游(Right): ${nb_right} | 不确定: ${nb_uncertain:-0} | 独立邻居: ${nb_unique:-0}" \
      "Upstream(Left): ${nb_left} | Downstream(Right): ${nb_right} | Uncertain: ${nb_uncertain:-0} | Unique: ${nb_unique:-0}")"

    local transit_desc=""
    if [ -n "$left_transit_pct" ]; then
      local pct_int="${left_transit_pct%%.*}"
      if [ "${pct_int:-0}" -ge 75 ] && [ "${nb_right:-0}" -le 2 ] 2>/dev/null; then
        transit_desc="${C_YELLOW}${left_transit_pct}%${C_RESET}  ${C_DIM}($(msg_t '高上游转接占比 · 典型末梢/托管网段特征' 'High upstream transit share · Stub/Edge AS profile'))${C_RESET}"
      elif [ "${pct_int:-0}" -ge 60 ]; then
        transit_desc="${left_transit_pct}%  ${C_DIM}($(msg_t '上游转接依赖偏高' 'Elevated upstream transit share'))${C_RESET}"
      else
        transit_desc="${C_GREEN}${left_transit_pct}%${C_RESET}  ${C_DIM}($(msg_t '上下游互联均衡/具备汇聚能力' 'Balanced peering / transit profile'))${C_RESET}"
      fi
      print_kv "transit" "$transit_desc"
    fi
  else
    print_kv "bgp_nb" "${C_DIM}N/A${C_RESET}"
  fi

  # Public Exposure (Worker Authenticity + Shodan InternetDB)
  local exp_line=""
  if [ "$w_status" = "ok" ] && [ -n "$w_auth_zh" ]; then
    local auth_lbl="$w_auth_zh"
    [ "$LANG_CODE" = "en" ] && [ -n "$w_auth_en" ] && auth_lbl="$w_auth_en"
    exp_line="$(badge "${w_auth_lvl:-gray}" "$auth_lbl")  "
  fi

  case "$shodan_status" in
    clean)
      exp_line="${exp_line}$(badge green "$(msg_t '零公网端口暴露' 'Zero Port Exposure')")  ${C_DIM}(Shodan InternetDB: 404/Clean)${C_RESET}"
      print_kv "exposure" "$exp_line"
      print_kv "ports" "${C_DIM}$(msg_t '无公网可见开放端口记录' 'No open ports observed')${C_RESET}"
      ;;
    exposed)
      if [ -n "$shodan_risky_ports" ] || [ "${shodan_vuln_cnt:-0}" -gt 0 ]; then
        exp_line="${exp_line}$(badge yellow "$(msg_t "发现 ${shodan_port_cnt} 个公网端口" "${shodan_port_cnt} Open Ports")")"
      else
        exp_line="${exp_line}$(badge cyan "$(msg_t "发现 ${shodan_port_cnt} 个服务端口" "${shodan_port_cnt} Service Ports")")"
      fi
      print_kv "exposure" "$exp_line"
      local p_disp="${shodan_ports:-N/A}"
      [ -n "$shodan_tags" ] && p_disp="${p_disp}  ${C_DIM}[Tags: ${shodan_tags}]${C_RESET}"
      print_kv "ports" "$p_disp"
      local cve_line="CPE: ${shodan_cpes:-$(msg_t '无' 'None')} | CVE: "
      if [ "${shodan_vuln_cnt:-0}" -gt 0 ]; then
        cve_line="${cve_line}${C_RED}${shodan_vuln_cnt} (${shodan_vulns})${C_RESET}"
      else
        cve_line="${cve_line}${C_GREEN}0${C_RESET}"
      fi
      print_kv "cve" "$cve_line"
      ;;
    *)
      exp_line="${exp_line}$(badge gray "$(msg_t 'Shodan 查询暂不可用' 'Shodan Unavailable')")"
      print_kv "exposure" "$exp_line"
      ;;
  esac

  # ==================== SECTION 3 ====================
  printf '\n%s%s%s\n' "$C_BOLD" \
    "$(msg_t '三、威胁情报与 RBL 邮件黑名单 (Worker KV / Cloudflare Radar / 本机 DNSBL)' '3. Threat Intelligence & Email RBL (Worker KV / Cloudflare Radar / Local DNSBL)')" \
    "$C_RESET"

  if [ "$w_status" = "ok" ]; then
    # Local KV Aggregated Threat Feeds
    local tf_line=""
    if [ "$w_tf_avail" = "true" ]; then
      local ip_st="green"
      if printf '%s' "$w_tf_ipsum" | grep -Eq '^[0-9]+$'; then
        if [ "$w_tf_ipsum" -ge 4 ]; then ip_st="red"
        elif [ "$w_tf_ipsum" -ge 1 ]; then ip_st="yellow"
        fi
        tf_line="IPsum $(badge "$ip_st" "Lv.${w_tf_ipsum}/8")  "
      else
        tf_line="IPsum $(badge green "Lv.0/8")  "
      fi

      if [ "$w_tf_firehol" = "true" ]; then
        tf_line="${tf_line}FireHOL $(badge red "$(msg_t '命中' 'Listed')")  "
      else
        tf_line="${tf_line}FireHOL $(badge green "$(msg_t '正常' 'Clean')")  "
      fi

      if [ "$w_tf_drop" = "true" ]; then
        tf_line="${tf_line}Spamhaus DROP $(badge red "$(msg_t '命中' 'Listed')")"
      else
        tf_line="${tf_line}Spamhaus DROP $(badge green "$(msg_t '正常' 'Clean')")"
      fi
      [ -n "$w_tf_matched" ] && tf_line="${tf_line}  ${C_DIM}(${w_tf_matched})${C_RESET}"
    else
      tf_line="$(badge gray "$(msg_t '威胁库暂不可用' 'Threat Feeds Unavailable')")"
    fi
    print_kv "feeds" "$tf_line"

    # Cloudflare Radar ASN Traffic
    if [ -n "$w_human_pct" ] || [ -n "$w_auto_pct" ]; then
      local r_color="$C_GREEN"
      local auto_int="${w_auto_pct%%.*}"
      if printf '%s' "$auto_int" | grep -Eq '^[0-9]+$'; then
        [ "$auto_int" -ge 60 ] && r_color="$C_RED"
        [ "$auto_int" -ge 35 ] && [ "$auto_int" -lt 60 ] && r_color="$C_YELLOW"
      fi
      print_kv "radar" "$(msg_t "人类流量: ${C_GREEN}${w_human_pct:-N/A}%${C_RESET}  |  自动化/Bot 流量: ${r_color}${w_auto_pct:-N/A}%${C_RESET}" \
        "Human: ${C_GREEN}${w_human_pct:-N/A}%${C_RESET}  |  Automation/Bot: ${r_color}${w_auto_pct:-N/A}%${C_RESET}")"
    else
      print_kv "radar" "${C_DIM}$(msg_t '暂无该 ASN 流量占比数据' 'No Radar ASN traffic ratio available')${C_RESET}"
    fi

    # Shared Reputation Cache (AbuseIPDB / GreyNoise / IPregistry)
    local deep_line=""
    if [ -n "$w_abuse_score" ]; then
      local ab_st="green"
      [ "$w_abuse_score" -ge 50 ] 2>/dev/null && ab_st="red"
      [ "$w_abuse_score" -ge 15 ] && [ "$w_abuse_score" -lt 50 ] 2>/dev/null && ab_st="yellow"
      deep_line="AbuseIPDB $(badge "$ab_st" "${w_abuse_score}% (${w_abuse_reports:-0} reports)")  "
    elif [ "$w_unlock_req" = "true" ]; then
      deep_line="AbuseIPDB $(badge yellow "$(msg_t '待解锁' 'Unlock Req')")  "
    else
      deep_line="AbuseIPDB $(badge gray "N/A")  "
    fi

    if [ "$w_gn_status" = "unlock-required" ]; then
      deep_line="${deep_line}GreyNoise $(badge yellow "$(msg_t '待解锁' 'Unlock Req')")"
    elif [ "$w_gn_riot" = "true" ]; then
      deep_line="${deep_line}GreyNoise $(badge green "RIOT${w_gn_name:+: ${w_gn_name}}")"
    elif [ "$w_gn_noise" = "true" ]; then
      local gn_st="yellow"
      [ "$w_gn_class" = "malicious" ] && gn_st="red"
      deep_line="${deep_line}GreyNoise $(badge "$gn_st" "$(msg_t "扫描噪音(${w_gn_class:-unknown})" "Scanner(${w_gn_class:-unknown})")")"
    elif [ "$w_gn_status" = "not-found" ] || [ "$w_gn_status" = "clean" ] || [ "$w_gn_status" = "ok" ]; then
      deep_line="${deep_line}GreyNoise $(badge green "$(msg_t '未见恶意扫描' 'Unseen/Clean')")"
    else
      deep_line="${deep_line}GreyNoise $(badge gray "${w_gn_status:-N/A}")"
    fi
    print_kv "deep_intel" "$deep_line"

    # Relay / Shared Signals
    local yes_txt no_txt
    yes_txt="${C_YELLOW}$(msg_t '是' 'Yes')${C_RESET}"
    no_txt="${C_GREEN}$(msg_t '否' 'No')${C_RESET}"
    local s_relay="$no_txt" s_shared="$no_txt" s_abuse="$no_txt"
    [ "$w_relay_sig" = "true" ] && s_relay="$yes_txt"
    [ "$w_shared_sig" = "true" ] && s_shared="$yes_txt"
    if [ "$w_is_abuser" = "true" ] || [ "$w_is_attacker" = "true" ]; then
      s_abuse="${C_RED}$(msg_t '是' 'Yes')${C_RESET}"
    fi
    print_kv "signals" "$(msg_t "商业中继信号: ${s_relay} | 共享出口特征: ${s_shared} | 滥用/攻击标记: ${s_abuse}" \
      "Commercial Relay: ${s_relay} | Shared Egress: ${s_shared} | Abuser/Attacker: ${s_abuse}")"
  elif [ "$w_status" = "rate_limited" ]; then
    print_kv "feeds" "$(badge yellow "$(msg_t "Edge Worker 触发限流 (429, ${w_retry_after:-60}s 后重试)，已降级为本机直连数据" "Edge Worker rate-limited (429, retry after ${w_retry_after:-60}s); using local direct data")")"
  elif [ "$w_status" = "skipped" ]; then
    print_kv "feeds" "$(badge gray "$(msg_t '已启用 --no-worker 纯本机直连模式' 'Skipped (--no-worker local-only mode)')")"
  else
    print_kv "feeds" "$(badge gray "$(msg_t "Edge Worker 暂不可用 (${w_err_code})，已降级为本机直连数据" "Edge Worker unavailable (${w_err_code}); degraded gracefully to local data")")"
  fi

  # Local Direct DNSBL / Email RBL
  print_kv "resolver" "${LOCAL_RESOLVER}  ${C_DIM}($(msg_t '客户端' 'Client'): ${DNS_CLIENT} | Spamhaus Canary: ${rbl_canary})${C_RESET}"

  local rbl_row=""
  rbl_row="$(render_rbl_badge "Spamhaus ZEN" "$zen_status" "$zen_detail")  "
  rbl_row="${rbl_row}$(render_rbl_badge "Barracuda" "$bar_status" "$bar_detail")  "
  rbl_row="${rbl_row}$(render_rbl_badge "SpamCop" "$sc_status" "$sc_detail")  "
  rbl_row="${rbl_row}$(render_rbl_badge "PSBL" "$psbl_status" "$psbl_detail")"
  print_kv "rbl_zones" "$rbl_row"

  print_kv "rbl_stats" "$(msg_t \
    "有效校验: ${C_BOLD}${rbl_checked}${C_RESET} | 正常: ${C_GREEN}${rbl_clean}${C_RESET} | 策略段(PBL): ${C_CYAN}${rbl_policy}${C_RESET} | 高危命中: ${C_RED}${rbl_listed}${C_RESET} | 解析器受限: ${C_GRAY}${rbl_refused}${C_RESET}" \
    "Verified: ${C_BOLD}${rbl_checked}${C_RESET} | Clean: ${C_GREEN}${rbl_clean}${C_RESET} | Policy(PBL): ${C_CYAN}${rbl_policy}${C_RESET} | Listed: ${C_RED}${rbl_listed}${C_RESET} | Refused/Unverified: ${C_GRAY}${rbl_refused}${C_RESET}")"

  # ==================== SECTION 4 ====================
  printf '\n%s%s%s\n' "$C_BOLD" \
    "$(msg_t '四、综合基础设施评分 (VIPI) 与客观排查建议' '4. Composite Infrastructure Score (VIPI) & Objective Findings')" \
    "$C_RESET"

  local src_tag=""
  if [ "$score_source" = "worker-vipi" ]; then
    src_tag="Edge VIPI (${w_tier:-free})"
  else
    src_tag="$(msg_t '本机直连基准评估' 'Local Baseline Estimate')"
  fi

  print_kv "vipi_score" "${C_BOLD}${final_score} / 100${C_RESET}   $(msg_t '等级' 'Grade'): $(badge "$grade_style" "$final_grade")   ${C_DIM}[${src_tag}]${C_RESET}"
  render_health_bar "$final_score" "$final_grade"

  # Objective Diagnostic Findings (Worker findings + Local direct engineering findings)
  printf '  %s%s%s\n' "$C_CYAN" "$(msg_t '客观诊断发现与建议:' 'Objective Findings & Recommendations:')" "$C_RESET"
  local printed_finding=0

  # 1) Worker findings
  if [ "$w_status" = "ok" ]; then
    local fn_len=0 fi_idx=0 f_lvl="" f_msg=""
    fn_len="$(json_array_len "${work}/worker.json" "data.findings")"
    while [ "$fi_idx" -lt "${fn_len:-0}" ]; do
      f_lvl="$(json_get "${work}/worker.json" "data.findings.${fi_idx}.level")"
      if [ "$LANG_CODE" = "en" ]; then
        f_msg="$(json_get "${work}/worker.json" "data.findings.${fi_idx}.en")"
      else
        f_msg="$(json_get "${work}/worker.json" "data.findings.${fi_idx}.zh")"
      fi
      if [ -n "$f_msg" ]; then
        local f_st="gray" f_tag="INFO"
        case "$f_lvl" in
          ok|green)        f_st="green";  f_tag="$(msg_t '正常' 'OK')" ;;
          warn|yellow)     f_st="yellow"; f_tag="$(msg_t '提示' 'WARN')" ;;
          danger|red|high) f_st="red";    f_tag="$(msg_t '高危' 'HIGH')" ;;
          *)               f_st="cyan";   f_tag="$(msg_t '信息' 'INFO')" ;;
        esac
        printf '    %s %s\n' "$(badge "$f_st" "$f_tag")" "$f_msg"
        printed_finding=1
      fi
      fi_idx=$((fi_idx + 1))
    done
  fi

  # 2) Local Direct Findings
  if [ "$rbl_listed" -gt 0 ]; then
    printf '    %s %s\n' "$(badge red "$(msg_t '高危' 'HIGH')")" \
      "$(msg_t "检测到 ${rbl_listed} 项高危 RBL 邮件黑名单命中，建议先排查本机外发邮件队列与端口安全后再申请解封。" \
        "Detected ${rbl_listed} active high-risk email RBL listing(s). Audit outbound SMTP traffic before requesting delisting.")"
    printed_finding=1
  elif [ "$zen_status" = "policy" ]; then
    printf '    %s %s\n' "$(badge cyan "$(msg_t '说明' 'NOTE')")" \
      "$(msg_t 'Spamhaus 返回 PBL 策略段（通常用于宽带/非直发邮件网段，并非恶意垃圾源）；如需自建 SMTP 发信建议通过中继服务或向运营商申请静态 PTR。' \
        'Spamhaus returned PBL (policy range for dynamic/non-MTA networks, NOT a malicious spam listing). Use an authenticated SMTP relay for outbound mail.')"
    printed_finding=1
  elif [ "$zen_status" = "refused" ]; then
    printf '    %s %s\n' "$(badge gray "$(msg_t '说明' 'NOTE')")" \
      "$(msg_t "当前解析器 (${LOCAL_RESOLVER}) 无法直接校验 Spamhaus ZEN（公共递归 DNS 常被限流/拒绝）；若需精确 SMTP 诊断，建议改用本机 unbound 递归解析。" \
        "Current resolver (${LOCAL_RESOLVER}) cannot query Spamhaus ZEN directly (open resolvers are refused). Use a local non-forwarding resolver (e.g., unbound) for exact SMTP checks.")"
    printed_finding=1
  fi

  if [ "$fcrdns_status" = "none" ]; then
    printf '    %s %s\n' "$(badge yellow "$(msg_t '建议' 'TIP')")" \
      "$(msg_t '未配置反向 DNS (PTR)，若该服务器用于邮件发信 (SMTP)，建议在服务商面板设置与主机名闭环一致的 PTR 记录。' \
        'No PTR record configured. For outbound SMTP deliverability, configure matching PTR and A/AAAA records (FCrDNS).')"
    printed_finding=1
  elif [ "$fcrdns_status" = "mismatch" ]; then
    printf '    %s %s\n' "$(badge yellow "$(msg_t '建议' 'TIP')")" \
      "$(msg_t '存在 PTR 记录但正向解析未指回当前 IP（FCrDNS 未闭环），建议校对 DNS A/AAAA 记录。' \
        'PTR exists but forward A/AAAA lookup does not resolve back to this IP (FCrDNS mismatch).')"
    printed_finding=1
  fi

  if [ "${shodan_vuln_cnt:-0}" -gt 0 ]; then
    printf '    %s %s\n' "$(badge red "$(msg_t '安全' 'SEC')")" \
      "$(msg_t "Shodan InternetDB 关联到 ${shodan_vuln_cnt} 项潜在 CVE 记录，建议及时升级公网暴露服务并收敛防火墙规则。" \
        "Shodan InternetDB reports ${shodan_vuln_cnt} associated CVE(s). Patch exposed services and tighten firewall policies.")"
    printed_finding=1
  elif [ -n "$shodan_risky_ports" ]; then
    printf '    %s %s\n' "$(badge yellow "$(msg_t '安全' 'SEC')")" \
      "$(msg_t "Shodan 观测到敏感管理或转发端口暴露 (${shodan_risky_ports})，建议确认仅对受信任网段开放。" \
        "Shodan observed management/relay port(s) exposed publicly (${shodan_risky_ports}). Verify firewall access controls.")"
    printed_finding=1
  elif [ "$shodan_status" = "clean" ]; then
    printf '    %s %s\n' "$(badge green "$(msg_t '正常' 'OK')")" \
      "$(msg_t 'Shodan InternetDB 未检出公网暴露端口记录，基础暴露面收敛良好。' \
        'Shodan InternetDB shows zero publicly indexed open ports (clean exposure surface).')"
    printed_finding=1
  fi

  if [ "$rpki_status" = "invalid" ]; then
    printf '    %s %s\n' "$(badge red "$(msg_t '路由' 'BGP')")" \
      "$(msg_t 'BGP 前缀 RPKI ROA 校验为 INVALID，可能导致部分骨干网丢弃路由，建议联系上游运营商核查 ROA 配置。' \
        'BGP prefix RPKI ROA status is INVALID; major transit networks may drop routes. Contact upstream provider.')"
    printed_finding=1
  fi

  if [ "$w_status" = "ok" ] && [ "$w_unlock_req" = "true" ] && [ "$w_turnstile" = "true" ]; then
    printf '    %s %s\n' "$(badge cyan "$(msg_t '缓存' 'CACHE')")" \
      "$(msg_t '深度共享缓存（AbuseIPDB / GreyNoise / IPregistry）尚未收录该 IP，可附加 --unlock 参数交互解锁。' \
        'Shared deep cache (AbuseIPDB / GreyNoise / IPregistry) is not yet populated; run with --unlock to verify via browser.')"
    printed_finding=1
  fi

  if [ "$printed_finding" -eq 0 ]; then
    printf '    %s %s\n' "$(badge green "$(msg_t '正常' 'OK')")" \
      "$(msg_t '各项网络基础设施、路由与邮件信誉指标整体良好。' 'All checked network, BGP, exposure, and RBL indicators look healthy.')"
  fi

  # Provider Matrix
  local local_list="ipwho.is, Team Cymru, RIPEstat, RDAP, Shodan InternetDB, DNSBL(${DNS_CLIENT})"
  print_kv "matrix" "${C_DIM}[$(msg_t '本机直连' 'Local')]${C_RESET} ${local_list}"

  if [ "$w_status" = "ok" ]; then
    local pm_len=0 pm_i=0 pm_str="" pm_name="" pm_st="" pm_cached=""
    pm_len="$(json_array_len "${work}/worker.json" "data.providerMatrix")"
    while [ "$pm_i" -lt "${pm_len:-0}" ]; do
      pm_name="$(json_get "${work}/worker.json" "data.providerMatrix.${pm_i}.name")"
      pm_st="$(json_get "${work}/worker.json" "data.providerMatrix.${pm_i}.status")"
      pm_cached="$(json_get "${work}/worker.json" "data.providerMatrix.${pm_i}.cached")"
      if [ -n "$pm_name" ]; then
        local c_mark=""
        [ "$pm_cached" = "true" ] && c_mark=",cached"
        local st_col="$C_GRAY"
        case "$pm_st" in
          ok)              st_col="$C_GREEN" ;;
          unlock-required) st_col="$C_YELLOW" ;;
          error)           st_col="$C_RED" ;;
        esac
        pm_str="${pm_str:+${pm_str} | }${pm_name}(${st_col}${pm_st}${c_mark}${C_RESET})"
      fi
      pm_i=$((pm_i + 1))
    done
    if [ -n "$pm_str" ]; then
      printf '                        %s[%s]%s %s\n' "$C_DIM" "$(msg_t 'Edge KV' 'Edge KV')" "$C_RESET" "$pm_str"
    fi
  fi

  printf '%s============================================================================%s\n' "$C_DIM" "$C_RESET"
  printf '  %s%s%s\n' "$C_DIM" \
    "$(msg_t '数据致谢: Shodan InternetDB, RIPEstat, Team Cymru, RDAP, IPsum, FireHOL,' \
      'Data Credits: Shodan InternetDB, RIPEstat, Team Cymru, RDAP, IPsum, FireHOL,')" "$C_RESET"
  printf '  %s%s%s\n' "$C_DIM" \
    "$(msg_t '          Spamhaus DROP/ZEN, Barracuda, SpamCop, PSBL, AbuseIPDB, GreyNoise, Cloudflare Radar' \
      '              Spamhaus DROP/ZEN, Barracuda, SpamCop, PSBL, AbuseIPDB, GreyNoise, Cloudflare Radar')" "$C_RESET"
  printf '  %s%s%s\n' "$C_DIM" \
    "$(msg_t '合规声明: 仅用于服务器运维、主机托管、邮件送达(SMTP/RBL)与网络基础设施质量诊断。' \
      'Disclaimer: For server ops, hosting, SMTP/RBL deliverability, and infrastructure diagnostics only.')" "$C_RESET"
  printf '%s============================================================================%s\n' "$C_DIM" "$C_RESET"
}

# ------------------------------------------------------------------------------
# 11. Module F: Structured JSON Report Builder (--json)
# ------------------------------------------------------------------------------
json_array_from_csv_nums() {
  local file="$1"
  local path="$2"
  local first=1 item=""
  printf '['
  while IFS= read -r item; do
    [ -z "$item" ] && continue
    [ "$first" -eq 0 ] && printf ','
    first=0
    json_num_or_null "$item"
  done <<EOF
$(json_array_items "$file" "$path")
EOF
  printf ']'
}

json_array_from_file_strs() {
  local file="$1"
  local path="$2"
  local first=1 item=""
  printf '['
  while IFS= read -r item; do
    [ -z "$item" ] && continue
    [ "$first" -eq 0 ] && printf ','
    first=0
    json_str_or_null "$item"
  done <<EOF
$(json_array_items "$file" "$path")
EOF
  printf ']'
}

emit_family_json() {
  local j_unlock_url="$w_unlock_url"
  [ "$OPT_PRIVACY" -eq 1 ] && j_unlock_url=""

  printf '{\n'
  printf '  "family": "ipv%s",\n' "$fam"
  printf '  "ip": %s,\n' "$(json_str_or_null "$disp_ip")"
  printf '  "basic": {\n'
  printf '    "country": %s,\n' "$(json_str_or_null "$geo_country")"
  printf '    "countryCode": %s,\n' "$(json_str_or_null "$geo_cc")"
  printf '    "region": %s,\n' "$(json_str_or_null "$geo_region")"
  printf '    "city": %s,\n' "$(json_str_or_null "$geo_city")"
  printf '    "latitude": %s,\n' "$(json_num_or_null "$geo_lat")"
  printf '    "longitude": %s,\n' "$(json_num_or_null "$geo_lon")"
  printf '    "timezone": %s,\n' "$(json_str_or_null "$geo_tz")"
  printf '    "org": %s,\n' "$(json_str_or_null "${geo_org:-$ripe_holder}")"
  printf '    "isp": %s,\n' "$(json_str_or_null "$geo_isp")"
  printf '    "registryCountry": %s,\n' "$(json_str_or_null "$reg_cc")"
  printf '    "netname": %s\n' "$(json_str_or_null "$reg_netname")"
  printf '  },\n'
  printf '  "dns": {\n'
  printf '    "ptr": %s,\n' "$(json_str_or_null "$ptr_disp")"
  printf '    "fcrdns": %s\n' "$(json_str_or_null "$fcrdns_status")"
  printf '  },\n'
  printf '  "bgp": {\n'
  printf '    "asn": %s,\n' "$(json_num_or_null "$asn")"
  printf '    "holder": %s,\n' "$(json_str_or_null "${ripe_holder:-$geo_org}")"
  printf '    "prefix": %s,\n' "$(json_str_or_null "$bgp_prefix")"
  printf '    "prefixLength": %s,\n' "$(json_num_or_null "$prefix_len")"
  printf '    "announced": %s,\n' "$(json_bool_or_null "$ripe_announced")"
  printf '    "rir": %s,\n' "$(json_str_or_null "$cymru_rir")"
  printf '    "allocated": %s,\n' "$(json_str_or_null "$cymru_alloc")"
  printf '    "rpkiStatus": %s,\n' "$(json_str_or_null "$rpki_status")"
  printf '    "originAttributeRef": %s,\n' "$(json_str_or_null "$origin_ref_key")"
  printf '    "geofeed": { "declared": %s, "url": %s },\n' \
    "$([ -n "$geofeed_url" ] && printf 'true' || printf 'false')" \
    "$(json_str_or_null "$geofeed_url")"
  printf '    "neighbours": {\n'
  printf '      "left": %s,\n' "$(json_num_or_null "$nb_left")"
  printf '      "right": %s,\n' "$(json_num_or_null "$nb_right")"
  printf '      "uncertain": %s,\n' "$(json_num_or_null "$nb_uncertain")"
  printf '      "unique": %s,\n' "$(json_num_or_null "$nb_unique")"
  printf '      "leftTransitPct": %s\n' "$(json_num_or_null "$left_transit_pct")"
  printf '    }\n'
  printf '  },\n'
  printf '  "exposure": {\n'
  printf '    "source": "shodan-internetdb",\n'
  printf '    "status": %s,\n' "$(json_str_or_null "$shodan_status")"
  printf '    "ports": %s,\n' "$([ "$shodan_status" = "exposed" ] && json_array_from_csv_nums "${work}/shodan.json" "ports" || printf '[]')"
  printf '    "tags": %s,\n' "$([ "$shodan_status" = "exposed" ] && json_array_from_file_strs "${work}/shodan.json" "tags" || printf '[]')"
  printf '    "cpes": %s,\n' "$([ "$shodan_status" = "exposed" ] && json_array_from_file_strs "${work}/shodan.json" "cpes" || printf '[]')"
  printf '    "vulns": %s\n' "$([ "$shodan_status" = "exposed" ] && json_array_from_file_strs "${work}/shodan.json" "vulns" || printf '[]')"
  printf '  },\n'
  printf '  "rbl": {\n'
  printf '    "resolver": %s,\n' "$(json_str_or_null "$LOCAL_RESOLVER")"
  printf '    "dnsClient": %s,\n' "$(json_str_or_null "$DNS_CLIENT")"
  printf '    "spamhausCanary": %s,\n' "$(json_str_or_null "$rbl_canary")"
  printf '    "summary": { "checked": %s, "clean": %s, "policy": %s, "listed": %s, "refused": %s },\n' \
    "$rbl_checked" "$rbl_clean" "$rbl_policy" "$rbl_listed" "$rbl_refused"
  printf '    "zones": [\n'
  printf '      { "zone": "zen.spamhaus.org", "status": %s, "detail": %s },\n' "$(json_str_or_null "$zen_status")" "$(json_str_or_null "$zen_detail")"
  printf '      { "zone": "b.barracudacentral.org", "status": %s, "detail": %s },\n' "$(json_str_or_null "$bar_status")" "$(json_str_or_null "$bar_detail")"
  printf '      { "zone": "bl.spamcop.net", "status": %s, "detail": %s },\n' "$(json_str_or_null "$sc_status")" "$(json_str_or_null "$sc_detail")"
  printf '      { "zone": "psbl.surriel.com", "status": %s, "detail": %s }\n' "$(json_str_or_null "$psbl_status")" "$(json_str_or_null "$psbl_detail")"
  printf '    ]\n'
  printf '  },\n'
  printf '  "worker": {\n'
  printf '    "status": %s,\n' "$(json_str_or_null "$w_status")"
  printf '    "httpCode": %s,\n' "$(json_num_or_null "$w_http")"
  printf '    "subnetPrefix": %s,\n' "$(json_str_or_null "$w_subnet")"
  printf '    "deepScore": %s,\n' "$(json_num_or_null "$w_score")"
  printf '    "grade": %s,\n' "$(json_str_or_null "$w_grade")"
  printf '    "accessTier": %s,\n' "$(json_str_or_null "$w_tier")"
  printf '    "unlockRequired": %s,\n' "$(json_bool_or_null "$w_unlock_req")"
  printf '    "unlockUrl": %s,\n' "$(json_str_or_null "$j_unlock_url")"
  printf '    "turnstileReady": %s,\n' "$(json_bool_or_null "$w_turnstile")"
  printf '    "authenticity": { "key": %s, "level": %s, "label": { "zh": %s, "en": %s } },\n' \
    "$(json_str_or_null "$w_auth_key")" "$(json_str_or_null "$w_auth_lvl")" \
    "$(json_str_or_null "$w_auth_zh")" "$(json_str_or_null "$w_auth_en")"
  printf '    "threatFeeds": {\n'
  printf '      "available": %s,\n' "$(json_bool_or_null "$w_tf_avail")"
  printf '      "synced": %s,\n' "$(json_bool_or_null "$w_tf_synced")"
  printf '      "ipsumLevel": %s,\n' "$(json_num_or_null "$w_tf_ipsum")"
  printf '      "fireholListed": %s,\n' "$(json_bool_or_null "$w_tf_firehol")"
  printf '      "spamhausDrop": %s,\n' "$(json_bool_or_null "$w_tf_drop")"
  printf '      "updatedAt": %s\n' "$(json_str_or_null "$w_tf_updated")"
  printf '    },\n'
  printf '    "sharedAccess": {\n'
  printf '      "automationPct": %s,\n' "$(json_num_or_null "$w_auto_pct")"
  printf '      "humanPct": %s,\n' "$(json_num_or_null "$w_human_pct")"
  printf '      "abuseScore": %s,\n' "$(json_num_or_null "$w_abuse_score")"
  printf '      "totalReports": %s,\n' "$(json_num_or_null "$w_abuse_reports")"
  printf '      "scannerNoiseStatus": %s,\n' "$(json_str_or_null "$w_gn_status")"
  printf '      "companyType": %s,\n' "$(json_str_or_null "$w_comp_type")"
  printf '      "connectionType": %s,\n' "$(json_str_or_null "$w_conn_type")"
  printf '      "isCloudProvider": %s,\n' "$(json_bool_or_null "$w_is_cloud")"
  printf '      "isAbuser": %s,\n' "$(json_bool_or_null "$w_is_abuser")"
  printf '      "isAttacker": %s,\n' "$(json_bool_or_null "$w_is_attacker")"
  printf '      "commercialRelaySignal": %s,\n' "$(json_bool_or_null "$w_relay_sig")"
  printf '      "sharedEgressSignal": %s\n' "$(json_bool_or_null "$w_shared_sig")"
  printf '    }\n'
  printf '  },\n'
  printf '  "summary": {\n'
  printf '    "score": %s,\n' "$(json_num_or_null "$final_score")"
  printf '    "grade": %s,\n' "$(json_str_or_null "$final_grade")"
  printf '    "scoreSource": %s\n' "$(json_str_or_null "$score_source")"
  printf '  }\n'
  printf '}'
}

# ------------------------------------------------------------------------------
# 12. Usage Help & Argument Parser
# ------------------------------------------------------------------------------
show_help() {
  if [ "$LANG_CODE" = "en" ]; then
    cat <<EOF
VPS-Craft IP Infrastructure Quality & Network Diagnostic Tool (${SCRIPT_VERSION})

Usage:
  bash ip.sh [options]

Options:
  -4, --v4                Test IPv4 egress only
  -6, --v6                Test IPv6 egress only
  -j, --json              Output structured JSON report to stdout
  -l, --lang <zh|en>      Output language (default: zh; env: VPS_CRAFT_LANG)
  -p, --privacy           Mask IP address suffix in report (e.g. 198.51.*.*)
  --unlock                Prompt interactive Cloudflare Turnstile cache unlock
  -y, --yes               Non-interactive / CI mode (skip interactive prompts)
  --no-worker             Local direct-connect mode only (skip Edge Worker)
  --token <token>         Optional Bearer token (or env: VPS_CRAFT_TOKEN)
  --edge-url <url>        Override Worker base URL (or env: VPS_CRAFT_EDGE_URL)
  -t, --timeout <sec>     HTTP timeout per request in seconds (default: 8)
  --no-color              Disable ANSI color output (also honors NO_COLOR)
  -v, --version           Show script version
  -h, --help              Show this help message
EOF
  else
    cat <<EOF
VPS-Craft IP 基础设施质量与网络诊断工具 (${SCRIPT_VERSION})

用法:
  bash ip.sh [参数]

参数选项:
  -4, --v4                仅检测 IPv4 出口
  -6, --v6                仅检测 IPv6 出口
  -j, --json              输出结构化 JSON 报告到标准输出
  -l, --lang <zh|en>      设置输出语言（默认: zh；环境变量: VPS_CRAFT_LANG）
  -p, --privacy           隐私脱敏模式，隐藏 IP 末两段（如 198.51.*.*）
  --unlock                开启交互式 Cloudflare Turnstile 缓存解锁引导
  -y, --yes               非交互 / CI 模式（跳过解锁交互提示）
  --no-worker             纯本机直连模式（不请求 Edge Worker，零配额消耗）
  --token <token>         可选授权 Token（或通过环境变量 VPS_CRAFT_TOKEN 传入）
  --edge-url <url>        覆盖 Worker 基础域名（或环境变量 VPS_CRAFT_EDGE_URL）
  -t, --timeout <sec>     单次 HTTP 请求超时秒数（默认: 8）
  --no-color              关闭 ANSI 终端配色（同时遵循 NO_COLOR 环境变量）
  -v, --version           查看脚本版本
  -h, --help              显示此帮助信息
EOF
  fi
}

parse_args() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -4|--v4) MODE_V4=1 ;;
      -6|--v6) MODE_V6=1 ;;
      -j|--json) OPT_JSON=1 ;;
      -p|--privacy) OPT_PRIVACY=1 ;;
      --unlock) OPT_UNLOCK=1 ;;
      -y|--yes|--non-interactive) OPT_NON_INTERACTIVE=1 ;;
      --no-worker) OPT_NO_WORKER=1 ;;
      --no-color) OPT_NO_COLOR=1 ;;
      -l|--lang)
        shift
        if [ -z "${1:-}" ]; then log_err "Missing argument for --lang"; exit 2; fi
        case "$1" in
          zh|ZH|cn|CN) LANG_CODE="zh" ;;
          en|EN)       LANG_CODE="en" ;;
          *) log_err "Unsupported language: $1 (use zh or en)"; exit 2 ;;
        esac
        ;;
      --token)
        shift
        if [ -z "${1:-}" ]; then log_err "Missing argument for --token"; exit 2; fi
        AUTH_TOKEN="$1"
        ;;
      --edge-url)
        shift
        if [ -z "${1:-}" ]; then log_err "Missing argument for --edge-url"; exit 2; fi
        if ! printf '%s' "$1" | grep -Eq '^https?://'; then
          log_err "Invalid --edge-url (must start with http:// or https://)"
          exit 2
        fi
        EDGE_URL="$1"
        ;;
      -t|--timeout)
        shift
        if ! printf '%s' "${1:-}" | grep -Eq '^[0-9]+$' || [ "$1" -lt 2 ] || [ "$1" -gt 30 ]; then
          log_err "Invalid --timeout (must be integer between 2 and 30)"
          exit 2
        fi
        HTTP_TIMEOUT="$1"
        ;;
      -v|--version)
        printf 'vps-craft-ip %s\n' "$SCRIPT_VERSION"
        exit 0
        ;;
      -h|--help)
        show_help
        exit 0
        ;;
      *)
        log_err "Unknown option: $1 (use -h for help)"
        exit 2
        ;;
    esac
    shift
  done

  # Default to auto dual-stack probing when neither -4 nor -6 is specified
  if [ "$MODE_V4" -eq 0 ] && [ "$MODE_V6" -eq 0 ]; then
    MODE_V4=1
    MODE_V6=1
  fi
}

# ------------------------------------------------------------------------------
# 13. Main Orchestrator
# ------------------------------------------------------------------------------
main() {
  parse_args "$@"
  init_colors
  init_workspace
  check_dependencies

  local tested_v4=0
  local tested_v6=0

  if [ "$MODE_V4" -eq 1 ]; then
    if run_family_diagnostics "4"; then
      tested_v4=1
    elif [ "$MODE_V6" -eq 0 ]; then
      log_err "$(msg_t '无法探测到可用的公网 IPv4 出口。' 'Unable to detect a public IPv4 egress address.')"
      exit 1
    fi
  fi

  if [ "$MODE_V6" -eq 1 ]; then
    if run_family_diagnostics "6"; then
      tested_v6=1
    elif [ "$MODE_V4" -eq 0 ]; then
      log_err "$(msg_t '无法探测到可用的公网 IPv6 出口。' 'Unable to detect a public IPv6 egress address.')"
      exit 1
    fi
  fi

  if [ "$tested_v4" -eq 0 ] && [ "$tested_v6" -eq 0 ]; then
    log_err "$(msg_t '未检测到可用的公网 IPv4 或 IPv6 出口，请检查服务器网络连通性。' 'No reachable public IPv4 or IPv6 egress detected.')"
    exit 1
  fi

  if [ "$OPT_JSON" -eq 1 ]; then
    local iso_ts=""
    iso_ts="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
    printf '{\n'
    printf '  "meta": {\n'
    printf '    "tool": "vps-craft-ip",\n'
    printf '    "version": %s,\n' "$(json_str_or_null "$SCRIPT_VERSION")"
    printf '    "timestamp": %s,\n' "$(json_str_or_null "$iso_ts")"
    printf '    "language": %s,\n' "$(json_str_or_null "$LANG_CODE")"
    printf '    "privacyMode": %s,\n' "$([ "$OPT_PRIVACY" -eq 1 ] && printf 'true' || printf 'false')"
    printf '    "workerEnabled": %s,\n' "$([ "$OPT_NO_WORKER" -eq 0 ] && printf 'true' || printf 'false')"
    printf '    "edgeUrl": %s,\n' "$(json_str_or_null "$EDGE_URL")"
    printf '    "jsonEngine": %s,\n' "$(json_str_or_null "$JSON_ENGINE")"
    printf '    "dnsClient": %s,\n' "$(json_str_or_null "$DNS_CLIENT")"
    printf '    "localResolver": %s\n' "$(json_str_or_null "$LOCAL_RESOLVER")"
    printf '  },\n'
    printf '  "results": [\n'
    local first_res=1
    if [ "$tested_v4" -eq 1 ] && [ -s "${TMP_DIR}/v4/result.json" ]; then
      cat "${TMP_DIR}/v4/result.json"
      first_res=0
    fi
    if [ "$tested_v6" -eq 1 ] && [ -s "${TMP_DIR}/v6/result.json" ]; then
      [ "$first_res" -eq 0 ] && printf ',\n'
      cat "${TMP_DIR}/v6/result.json"
    fi
    printf '\n  ]\n'
    printf '}\n'
  fi
}

main "$@"
