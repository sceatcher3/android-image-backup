#!/usr/bin/env bash
#==============================================================================
# pull_images.sh  v2.0.0   (PC 端)
#
#   把设备上 dump_images.sh 产出的镜像目录拉到电脑, 并立刻校验 SHA256.
#   默认取设备上最新的一批 android-images-*, 拉完校验不过就非零退出.
#
#   依赖: adb, sha256sum.  不联网.
#   adb 不在 PATH 时用 ADB 环境变量或 --adb 指定绝对路径:
#     ADB=/c/platform-tools/adb.exe ./pull_images.sh
#   用法:
#     ./pull_images.sh                 # 拉最新一批到 ./android-images-<时间>/
#     ./pull_images.sh --list          # 只看设备上有哪些批次
#     ./pull_images.sh -d /sdcard/Download/android-images-20261206-0010
#     ./pull_images.sh -o ~/backups -s emulator-5554
#==============================================================================
set -Eeuo pipefail

VERSION="2.0.0"
REMOTE_PARENT="/sdcard/Download"
REMOTE_DIR=""
OUTBASE="."
SERIAL=""
DO_LIST=0
ADB_BIN="${ADB:-adb}"

log()  { echo "[*] $*"; }
ok()   { echo "[+] $*"; }
warn() { echo "[!] $*" >&2; }
die()  { echo "[x] $*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

usage() {
  echo "pull_images.sh v$VERSION - 把设备上的镜像批次拉到电脑并校验"
  echo ""
  echo "用法: $0 [选项]"
  echo ""
  echo "  -d, --remote DIR   设备上的批次目录 (默认取 $REMOTE_PARENT 下最新一个)"
  echo "  -o, --out DIR      本地存放位置 (默认当前目录)"
  echo "  -s, --serial SN    指定 adb 设备序列号"
  echo "      --adb PATH     adb 可执行文件路径 (默认读 ADB 环境变量, 再退回 PATH 里的 adb)"
  echo "      --list         只列出设备上的批次"
  echo "  -h, --help         显示本帮助"
  echo ""
  echo "退出码: 0 成功  1 参数或运行错误  3 环境不满足  6 校验失败"
}

parse_args() {
  while [ $# -gt 0 ]; do
    case "$1" in
      -d|--remote)  REMOTE_DIR="$2"; shift 2 ;;
      -o|--out)     OUTBASE="$2"; shift 2 ;;
      -s|--serial)  SERIAL="$2"; shift 2 ;;
      --adb)        ADB_BIN="$2"; shift 2 ;;
      --list)       DO_LIST=1; shift ;;
      -h|--help)    usage; exit 0 ;;
      *)            usage; die "未知参数: $1" ;;
    esac
  done
}

# command -v 对含斜杠的路径不检查存在性(bash 5.3 实测返回 0), 所以分开判断
adb_ready() {
  case "$ADB_BIN" in
    */*) [ -f "$ADB_BIN" ] ;;
    *)   have "$ADB_BIN" ;;
  esac
}

preflight() {
  if ! adb_ready; then
    warn "找不到 adb: $ADB_BIN"
    echo "  装 Google platform-tools 并加进 PATH, 或用 --adb / ADB 指定绝对路径"
    echo "  https://developer.android.com/tools/releases/platform-tools"
    exit 3
  fi
  if ! have sha256sum; then
    warn "缺少 sha256sum, 无法校验镜像"
    exit 3
  fi
}

ADB=()

adb_sh() { "${ADB[@]}" shell "$@"; }

check_device() {
  local n
  n=$("${ADB[@]}" devices | tr -d "\r" | awk "NR>1 && \$2==\"device\"" | wc -l)
  if [ "$n" -eq 0 ]; then
    warn "没有已授权的 adb 设备"
    echo "  检查: adb devices -l   (手机上确认 USB 调试授权弹窗)"
    exit 3
  fi
  if [ "$n" -gt 1 ] && [ -z "$SERIAL" ]; then
    warn "检测到 $n 台设备, 用 -s 指定序列号"
    "${ADB[@]}" devices | tr -d "\r"
    exit 1
  fi
}

remote_batches() {
  adb_sh "ls -d $REMOTE_PARENT/android-images-* 2>/dev/null" 2>/dev/null \
    | tr -d "\r" | grep -E "^/" | sort || true
}

pick_remote() {
  if [ -n "$REMOTE_DIR" ]; then return 0; fi
  local batches last
  batches=$(remote_batches)
  if [ -z "$batches" ]; then
    die "设备 $REMOTE_PARENT 下没有 android-images-* 批次; 先在设备上跑 dump_images.sh, 或用 -d 指定目录"
  fi
  last=$(echo "$batches" | tail -n 1)
  REMOTE_DIR="$last"
  log "设备上共 $(echo "$batches" | wc -l) 批, 取最新: $REMOTE_DIR"
}

do_pull() {
  local base local_dir
  base=$(basename "$REMOTE_DIR")
  mkdir -p "$OUTBASE"
  local_dir="$OUTBASE/$base"
  if [ -e "$local_dir" ]; then
    die "本地已存在 $local_dir; 换个 -o 或先移走, 不覆盖既有备份"
  fi
  log "拉取 $REMOTE_DIR -> $local_dir"
  "${ADB[@]}" pull "$REMOTE_DIR" "$OUTBASE/" || die "adb pull 失败"
  [ -d "$local_dir" ] || die "拉取后没有 $local_dir"
  echo "$local_dir"
}

verify() {
  local dir="$1"
  if [ ! -f "$dir/SHA256SUMS" ]; then
    warn "$dir 里没有 SHA256SUMS, 无法校验"
    return 1
  fi
  log "校验 SHA256"
  if ( cd "$dir" && sha256sum -c SHA256SUMS ); then
    ok "校验通过"
    return 0
  fi
  warn "校验失败: 镜像在传输中损坏或不完整"
  return 1
}

main() {
  parse_args "$@"
  preflight
  ADB=("$ADB_BIN")
  if [ -n "$SERIAL" ]; then ADB+=(-s "$SERIAL"); fi
  check_device

  if [ "$DO_LIST" -eq 1 ]; then
    echo "设备上的批次 ($REMOTE_PARENT):"
    remote_batches | sed "s/^/  /"
    exit 0
  fi

  pick_remote
  local_dir=$(do_pull)
  echo ""
  if verify "$local_dir"; then
    ok "完成: $local_dir"
    ls -l "$local_dir"
  else
    warn "已拉到 $local_dir 但校验未通过, 不要用它刷机"
    exit 6
  fi
}

if [ "${DU_SOURCE_ONLY:-0}" != "1" ]; then main "$@"; fi
