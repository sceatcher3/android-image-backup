#!/usr/bin/env bash
#==============================================================================
# dump_images.sh  v2.0.0
#
#   把 Android 设备的关键镜像分区提取到设备本地目录. 不联网, 不上传, 不需要 token.
#
#   默认分区: boot init_boot vendor_boot recovery dtbo vbmeta vbmeta_system vbmeta_vendor
#             (设备上不存在的会自动跳过, 也可用 -p 指定)
#   默认落地: /sdcard/Download/android-images-<时间>  (文件管理器可见, 方便 adb pull)
#   附带产物: SHA256SUMS + MANIFEST.json (无 jq 时写 MANIFEST.txt)
#
#   镜像只留本地. 要把这批镜像取到电脑, 在 PC 端跑同仓库的 pull_images.sh.
#   本仓库的 GitHub Release 只分发工具本身, 从不存放镜像.
#
#   依赖: bash 4+, dd, sha256sum, root.  jq 可选(只影响 MANIFEST 格式).
#   用法:
#     adb push dump_images.sh /data/local/tmp/
#     adb root
#     adb shell sh /data/local/tmp/dump_images.sh
#   Termux:
#     su -c "sh /sdcard/dump_images.sh"
#==============================================================================
set -Eeuo pipefail

VERSION="2.0.0"

#------------------------------------------------------------------ 默认配置
DEFAULT_PARTITIONS="boot init_boot vendor_boot recovery dtbo vbmeta vbmeta_system vbmeta_vendor"
EXTRA_CANDIDATES="misc dtb"

OUTDIR=""
PART_LIST="$DEFAULT_PARTITIONS"
DRY_RUN=0
BOTH_SLOTS=0
DO_LIST=0
ASSUME_YES=0
HAS_JQ=0
MANIFEST_NAME="MANIFEST.json"

TS=$(date +%Y%m%d-%H%M%S)
SLOT=""
BYNAME=""
WORKDIR=""
MODEL="unknown"
DEVICE="unknown"
BRAND="unknown"
BUILD_ID="unknown"
ANDROID_VER="unknown"
FINGERPRINT="unknown"
PATCH_LEVEL="unknown"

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

sha256_of() { sha256sum "$1" | cut -d " " -f 1; }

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
  echo "dump_images.sh v$VERSION - 提取 Android 关键分区镜像到设备本地(不联网)"
  echo ""
  echo "用法: $0 [选项]"
  echo ""
  echo "  -d, --outdir DIR      镜像落地目录 (默认 /sdcard/Download/android-images-<时间>)"
  echo "  -p, --partitions LIST 逗号分隔的分区名, 或 all (含 misc/dtb)"
  echo "      --both-slots      连 _a / _b 两个槽一起提取"
  echo "      --list            只列出检测到的分区和大小"
  echo "      --dry-run         只检查环境并打印计划, 不提取"
  echo "      --no-upload       兼容旧版的无操作旗标(本版从不上传)"
  echo "  -y, --yes             跳过交互确认"
  echo "  -h, --help            显示本帮助"
  echo ""
  echo "镜像取到电脑: 在 PC 端跑 pull_images.sh"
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
      --no-upload)     warn "--no-upload 已无意义: 本版从不上传, 忽略该旗标"; shift ;;
      -y|--yes)        ASSUME_YES=1; shift ;;
      -h|--help)       usage; exit 0 ;;
      -t|--token|-o|--owner|-r|--repo|--tag|--public|--clean)
                       usage; die "参数 $1 属于已移除的上传功能; 镜像只保存本地, 不再上传" ;;
      *)               usage; die "未知参数: $1" ;;
    esac
  done
  [ -n "$PART_LIST" ] || die "分区列表为空"
}

preflight() {
  local missing="" c
  for c in dd sha256sum; do
    have "$c" || missing="$missing $c"
  done
  if [ -n "$missing" ]; then
    warn "缺少依赖:$missing"
    echo "  Termux : pkg install coreutils"
    echo "  Debian : apt install coreutils"
    exit 3
  fi
  if have jq; then
    HAS_JQ=1
  else
    MANIFEST_NAME="MANIFEST.txt"
    warn "没有 jq, 清单将写成 MANIFEST.txt (纯文本); 需要 JSON 可 pkg install jq"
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
    FINGERPRINT=$(prop ro.build.fingerprint)
    PATCH_LEVEL=$(prop ro.build.version.security_patch)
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
  FINGERPRINT="${FINGERPRINT:-unknown}"
  PATCH_LEVEL="${PATCH_LEVEL:-unknown}"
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
  local d
  for d in /sdcard/Download /sdcard /data/local/tmp; do
    if [ -d "$d" ] && [ -w "$d" ]; then OUTDIR="$d/android-images-$TS"; return 0; fi
  done
  OUTDIR="$PWD/android-images-$TS"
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

#------------------------------------------------------------------ 本地产物
write_sums() {
  local name
  : > "$OUTDIR/SHA256SUMS"
  for name in "${DONE_NAMES[@]}"; do
    ( cd "$OUTDIR" && sha256sum "$name.img" >> SHA256SUMS )
  done
}

write_manifest() {
  local name size sha
  if [ "$HAS_JQ" -eq 1 ]; then
    local parts="[]"
    for name in "${DONE_NAMES[@]}"; do
      size=$(fsize "$OUTDIR/$name.img")
      sha=$(sha256_of "$OUTDIR/$name.img")
      parts=$(echo "$parts" | jq --arg n "$name" --argjson s "$size" --arg h "$sha" '. + [{name: $n, size: $s, sha256: $h}]')
    done
    jq -n --argjson parts "$parts" --arg gen "$TS" --arg brand "$BRAND" --arg model "$MODEL" \
      --arg device "$DEVICE" --arg android "$ANDROID_VER" --arg build "$BUILD_ID" \
      --arg fp "$FINGERPRINT" --arg patch "$PATCH_LEVEL" --arg slot "$SLOT" \
      '{generated: $gen, device: {brand: $brand, model: $model, codename: $device, android: $android, build: $build, fingerprint: $fp, security_patch: $patch, active_slot: $slot}, partitions: $parts}' \
      > "$OUTDIR/MANIFEST.json"
    MANIFEST_NAME="MANIFEST.json"
  else
    {
      echo "generated: $TS"
      echo "brand: $BRAND"
      echo "model: $MODEL"
      echo "codename: $DEVICE"
      echo "android: $ANDROID_VER"
      echo "build: $BUILD_ID"
      echo "fingerprint: $FINGERPRINT"
      echo "security_patch: $PATCH_LEVEL"
      echo "active_slot: $SLOT"
      echo ""
      echo "partitions:"
      for name in "${DONE_NAMES[@]}"; do
        size=$(fsize "$OUTDIR/$name.img")
        sha=$(sha256_of "$OUTDIR/$name.img")
        echo "  - name: $name"
        echo "    size: $size"
        echo "    sha256: $sha"
      done
    } > "$OUTDIR/MANIFEST.txt"
    MANIFEST_NAME="MANIFEST.txt"
  fi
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
  mkdir -p "$OUTDIR"

  echo ""
  echo "设备 : $BRAND $MODEL ($DEVICE) / Android $ANDROID_VER / $BUILD_ID"
  echo "槽位 : ${SLOT:-单槽}"
  echo "分区 : ${TARGETS[*]}"
  echo "目录 : $OUTDIR"
  echo "清单 : $MANIFEST_NAME"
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
  write_sums
  write_manifest

  echo ""
  ok "提取完成: ${#DONE_NAMES[@]} 个分区 -> $OUTDIR"
  echo "校验 : (cd $OUTDIR && sha256sum -c SHA256SUMS)"
  echo "取到电脑: 在 PC 端跑 pull_images.sh"

  if [ "${#FAILED_NAMES[@]}" -gt 0 ]; then
    warn "以下分区提取失败: ${FAILED_NAMES[*]}"
    exit 5
  fi
}

if [ "${DU_SOURCE_ONLY:-0}" != "1" ]; then main "$@"; fi
