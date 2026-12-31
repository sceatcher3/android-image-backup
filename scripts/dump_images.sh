#!/usr/bin/env bash
#==============================================================================
# dump_images.sh  v3.0.0
#
#   把 Android 设备的关键镜像分区提取到脚本所在目录. 不联网, 不上传.
#
#   默认分区: boot init_boot vendor_boot recovery dtbo vbmeta vbmeta_system vbmeta_vendor
#             (设备上不存在的会自动跳过, 也可用 -p 指定)
#   默认落地: 脚本所在目录, 产物只有 *.img (要设备信息用 --list)
#   依赖: bash 4+, dd, root.
#   用法:
#     adb push dump_images.sh /data/local/tmp/
#     adb root
#     adb shell sh /data/local/tmp/dump_images.sh
#   Termux:
#     su -c "sh /sdcard/dump_images.sh"
#==============================================================================
set -Eeuo pipefail

VERSION="3.0.0"

#------------------------------------------------------------------ 默认配置
DEFAULT_PARTITIONS="boot init_boot vendor_boot recovery dtbo vbmeta vbmeta_system vbmeta_vendor"
EXTRA_CANDIDATES="misc dtb"

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)
OUTDIR=""
PART_LIST="$DEFAULT_PARTITIONS"
DRY_RUN=0
BOTH_SLOTS=0
DO_LIST=0
ASSUME_YES=0

SLOT=""
BYNAME=""
WORKDIR=""
MODEL="unknown"
DEVICE="unknown"
BRAND="unknown"
BUILD_ID="unknown"
ANDROID_VER="unknown"

TARGETS=()
DONE_NAMES=()
FAILED_NAMES=()

#------------------------------------------------------------------ 基础工具
log()  { echo "[*] $*"; }
ok()   { echo "[+] $*"; }
warn() { echo "[!] $*" >&2; }
die()  { echo "[x] $*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }
fsize() { stat -c %s "$1" 2>/dev/null || echo 0; }

human() {
  local b="$1"
  if [ "$b" -ge 1073741824 ]; then echo "$((b / 1073741824)) GiB"
  elif [ "$b" -ge 1048576 ]; then echo "$((b / 1048576)) MiB"
  elif [ "$b" -ge 1024 ]; then echo "$((b / 1024)) KiB"
  else echo "$b B"; fi
}

pad() { printf "%-14s" "$1"; }

cleanup() {
  if [ -n "$WORKDIR" ] && [ -d "$WORKDIR" ]; then rm -rf "$WORKDIR"; fi
  return 0
}

on_err() {
  local rc=$?
  warn "命令失败, 退出码 $rc; 已完成的产物保留在 $OUTDIR"
  exit "$rc"
}
trap cleanup EXIT
trap on_err ERR

usage() {
  echo "dump_images.sh v$VERSION - 提取 Android 关键分区镜像到脚本所在目录(不联网)"
  echo ""
  echo "用法: $0 [选项]"
  echo ""
  echo "  -d, --outdir DIR      镜像落地目录 (默认: 脚本所在目录)"
  echo "  -p, --partitions LIST 逗号分隔的分区名, 或 all (含 misc/dtb)"
  echo "      --both-slots      连 _a / _b 两个槽一起提取"
  echo "      --list            只列出检测到的分区和大小"
  echo "      --dry-run         只检查环境并打印计划, 不提取"
  echo "  -y, --yes             跳过交互确认"
  echo "  -h, --help            显示本帮助"
  echo ""
  echo "产物只有 *.img, 直接落在落地目录里."
  echo "退出码: 0 成功  1 参数或运行错误  3 环境不满足  5 部分分区提取失败"
}

parse_args() {
  while [ $# -gt 0 ]; do
    case "$1" in
      -d|--outdir)     OUTDIR="$2"; shift 2 ;;
      -p|--partitions) PART_LIST="$2"; shift 2 ;;
      --both-slots)    BOTH_SLOTS=1; shift ;;
      --list)          DO_LIST=1; shift ;;
      --dry-run)       DRY_RUN=1; shift ;;
      -y|--yes)        ASSUME_YES=1; shift ;;
      -h|--help)       usage; exit 0 ;;
      *)               usage; die "未知参数: $1" ;;
    esac
  done
  [ -n "$PART_LIST" ] || die "分区列表为空"
}

preflight() {
  if ! have dd; then
    warn "缺少依赖: dd"
    echo "  Termux : pkg install coreutils"
    echo "  Debian : apt install coreutils"
    exit 3
  fi
  if ! have getprop; then
    warn "没有 getprop, 不像是 Android 设备, 机型信息将标记为 unknown"
  fi
}

need_root() {
  if [ "$(id -u)" -eq 0 ]; then return 0; fi
  warn "读取块设备需要 root"
  echo "  adb   : adb root && adb shell sh $0 ..."
  echo "  Termux: su -c \"sh $0 ...\""
  exit 3
}

#------------------------------------------------------------------ 设备信息
prop() { getprop "$1" 2>/dev/null || true; }

detect_device() {
  if have getprop; then
    MODEL=$(prop ro.product.model)
    DEVICE=$(prop ro.product.device)
    BRAND=$(prop ro.product.brand)
    BUILD_ID=$(prop ro.build.display.id)
    ANDROID_VER=$(prop ro.build.version.release)
    SLOT=$(prop ro.boot.slot_suffix)
  fi
  if [ -z "${SLOT:-}" ] && [ -r /proc/cmdline ]; then
    SLOT=$(grep -o "androidboot.slot_suffix=[^ ]*" /proc/cmdline 2>/dev/null | head -n 1 | cut -d "=" -f 2 || true)
  fi
  MODEL="${MODEL:-unknown}"
  DEVICE="${DEVICE:-unknown}"
  BRAND="${BRAND:-unknown}"
  BUILD_ID="${BUILD_ID:-unknown}"
  ANDROID_VER="${ANDROID_VER:-unknown}"
}

find_byname() {
  local d
  for d in /dev/block/by-name /dev/block/bootdevice/by-name \
           /dev/block/platform/*/by-name /dev/block/platform/*/*/by-name; do
    if [ -d "$d" ]; then echo "$d"; return 0; fi
  done
  return 1
}

resolve_partition() {
  local name="$1" cand
  for cand in "$BYNAME/$name" "$BYNAME/$name$SLOT"; do
    if [ -e "$cand" ]; then echo "$cand"; return 0; fi
  done
  return 1
}

part_size() {
  local dev="$1" n="" real base
  if have blockdev; then
    n=$(blockdev --getsize64 "$dev" 2>/dev/null || true)
  fi
  if [ -z "$n" ] || [ "$n" = "0" ]; then
    real=$(readlink -f "$dev" 2>/dev/null || echo "$dev")
    base=$(basename "$real")
    if [ -r "/sys/class/block/$base/size" ]; then
      n=$(( $(cat "/sys/class/block/$base/size") * 512 ))
    fi
  fi
  echo "${n:-0}"
}

build_targets() {
  local n
  TARGETS=()
  if [ "$PART_LIST" = "all" ]; then
    for n in $DEFAULT_PARTITIONS $EXTRA_CANDIDATES; do
      if resolve_partition "$n" >/dev/null; then TARGETS+=("$n"); fi
    done
    return 0
  fi
  for n in $(echo "$PART_LIST" | tr "," " "); do
    if resolve_partition "$n" >/dev/null; then TARGETS+=("$n"); else warn "设备上没有分区 $n, 跳过"; fi
  done
  if [ "$BOTH_SLOTS" -eq 1 ]; then
    local expanded=() base
    for base in "${TARGETS[@]}"; do
      if [ -e "$BYNAME/${base}_a" ] || [ -e "$BYNAME/${base}_b" ]; then
        [ -e "$BYNAME/${base}_a" ] && expanded+=("${base}_a")
        [ -e "$BYNAME/${base}_b" ] && expanded+=("${base}_b")
      else
        expanded+=("$base")
      fi
    done
    TARGETS=("${expanded[@]}")
  fi
}

list_only() {
  local n p s
  echo "by-name 目录 : $BYNAME"
  echo "当前槽位     : ${SLOT:-无 (单槽设备)}"
  echo "机型         : $BRAND $MODEL ($DEVICE) / Android $ANDROID_VER / $BUILD_ID"
  echo ""
  echo "可用关键分区:"
  for n in $DEFAULT_PARTITIONS $EXTRA_CANDIDATES; do
    if p=$(resolve_partition "$n"); then
      s=$(part_size "$p")
      if [ "$s" = "0" ]; then echo "  $(pad "$n") ?  ($p)"; else echo "  $(pad "$n") $(human "$s")  ($p)"; fi
    fi
  done
}

choose_outdir() {
  if [ -n "$OUTDIR" ]; then return 0; fi
  OUTDIR="$SCRIPT_DIR"
}

#------------------------------------------------------------------ 提取
is_sparse() {
  local magic
  magic=$(od -An -tx1 -N4 "$1" 2>/dev/null | tr -d "[:space:]")
  [ "$magic" = "3aff26ed" ]
}

dump_one() {
  local name="$1" dev out want got attempt
  dev=$(resolve_partition "$name") || { warn "设备上没有 $name"; return 1; }
  out="$OUTDIR/$name.img"
  want=$(part_size "$dev")
  if [ "$want" = "0" ]; then warn "$name 无法确定大小, 跳过"; return 1; fi
  if [ -f "$out" ] && [ "$(fsize "$out")" = "$want" ]; then
    ok "$name.img 已存在且大小一致, 跳过提取"
    return 0
  fi
  log "提取 $name -> $out ($(human "$want"))"
  attempt=1
  while [ "$attempt" -le 2 ]; do
    rm -f "$out"
    dd if="$dev" of="$out" bs=4M 2>"$WORKDIR/dd.$attempt.log" || true
    got=$(fsize "$out")
    if [ "$got" = "$want" ]; then return 0; fi
    warn "$name 第 $attempt 次提取不完整 ($got / $want 字节)"
    attempt=$((attempt + 1))
  done
  warn "提取 $name 失败, 日志: $WORKDIR/dd.1.log"
  rm -f "$out"
  return 1
}

extract_all() {
  local n
  for n in "${TARGETS[@]}"; do
    if dump_one "$n"; then
      DONE_NAMES+=("$n")
      if is_sparse "$OUTDIR/$n.img"; then
        warn "$n.img 是 sparse 格式 (fastboot 可直接刷); 需要 raw 可用 simg2img 转换"
      fi
    else
      FAILED_NAMES+=("$n")
    fi
  done
  sync 2>/dev/null || true
}

#------------------------------------------------------------------ 主流程
main() {
  parse_args "$@"
  preflight
  WORKDIR=$(mktemp -d)
  detect_device
  choose_outdir
  BYNAME=$(find_byname) || die "找不到 by-name 目录, 这不像 Android 设备"
  build_targets

  if [ "$DO_LIST" -eq 1 ]; then list_only; exit 0; fi
  if [ "${#TARGETS[@]}" -eq 0 ]; then die "没有可提取的分区, 用 -p 指定或检查 root"; fi

  need_root
  if ! mkdir -p "$OUTDIR" || [ ! -w "$OUTDIR" ]; then
    die "目录不可写: $OUTDIR (用 -d 指定可写目录)"
  fi

  echo ""
  echo "设备 : $BRAND $MODEL ($DEVICE) / Android $ANDROID_VER / $BUILD_ID"
  echo "槽位 : ${SLOT:-单槽}"
  echo "分区 : ${TARGETS[*]}"
  echo "目录 : $OUTDIR"
  echo "上传 : 无 (镜像只保存本地)"
  echo ""
  if [ "$ASSUME_YES" -eq 0 ] && [ -t 0 ]; then
    printf "继续? [y/N] "
    read -r ans || ans=""
    case "$ans" in y|Y|yes|YES) : ;; *) die "已取消" ;; esac
  fi

  if [ "$DRY_RUN" -eq 1 ]; then ok "dry-run: 只做检查, 不提取"; return 0; fi

  extract_all
  if [ "${#DONE_NAMES[@]}" -eq 0 ]; then die "所有分区都提取失败"; fi

  echo ""
  ok "提取完成: ${#DONE_NAMES[@]} 个分区 -> $OUTDIR"
  echo "取到电脑: adb pull $OUTDIR"

  if [ "${#FAILED_NAMES[@]}" -gt 0 ]; then
    warn "以下分区提取失败: ${FAILED_NAMES[*]}"
    exit 5
  fi
}

if [ "${DU_SOURCE_ONLY:-0}" != "1" ]; then main "$@"; fi
