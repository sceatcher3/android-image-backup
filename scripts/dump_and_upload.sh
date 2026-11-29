#!/usr/bin/env bash
#==============================================================================
# dump_and_upload.sh  v1.1.0
#
#   提取 Android 设备的关键镜像分区, 上传到 GitHub Release 作为备份. 
#
#   默认分区: boot init_boot vendor_boot recovery dtbo vbmeta vbmeta_system vbmeta_vendor
#             (设备上不存在的会自动跳过, 也可用 -p 指定)
#   附带产物: SHA256SUMS / MANIFEST.json / 带校验表的 Release 说明
#
#   为什么走 Release 资产而不是仓库 contents API:
#     - contents API 单文件上限 100 MiB, 且要 base64 编码, 64 MiB 的 boot.img
#       会进一步膨胀; vendor_boot / super 之类直接失败.
#     - Release 资产单文件上限 2 GiB, 纯二进制上传, 可按文件名跳过重传,
#       下载链接稳定, 也不会把仓库历史撑爆.
#
#   依赖: bash 4+, curl, jq, dd, sha256sum, root.
#   用法:
#     adb root && adb push dump_and_upload.sh /data/local/tmp/ && \
#       adb shell sh /data/local/tmp/dump_and_upload.sh --public
#     su -c "sh /sdcard/dump_and_upload.sh -o 你的账号 -r phone-images"
#
#   认证:
#     token 只从环境变量 GH_TOKEN 或 -t 读取, 仓库里不保存任何凭据.
#       export GH_TOKEN=<你的 token>
#     需要 repo 作用域; 细粒度 token 需要 Contents: Read and write.
#==============================================================================
set -Eeuo pipefail

VERSION="1.1.0"

#------------------------------------------------------------------ 默认配置
DEFAULT_TOKEN="${DU_DEFAULT_TOKEN:-}"  # 只从环境变量兜底, 仓库内不保存凭据
API="https://api.github.com"
UPLOAD_HOST="https://uploads.github.com"
MAX_ASSET_BYTES=$((2 * 1024 * 1024 * 1024 - 1))
DEFAULT_PARTITIONS="boot init_boot vendor_boot recovery dtbo vbmeta vbmeta_system vbmeta_vendor"
EXTRA_CANDIDATES="misc dtb"

TOKEN="${GH_TOKEN:-$DEFAULT_TOKEN}"
OWNER="${GH_OWNER:-}"
REPO="${GH_REPO:-}"
OUTDIR=""
PART_LIST="$DEFAULT_PARTITIONS"
TAG=""
REL_NAME=""
REPO_DESC=""
VISIBILITY="private"
DO_UPLOAD=1
DO_KEEP=1
DRY_RUN=0
BOTH_SLOTS=0
DO_LIST=0
ASSUME_YES=0

TS=$(date +%Y%m%d-%H%M%S)
SLOT=""
BYNAME=""
WORKDIR=""
LOGIN=""
MODEL="unknown"
DEVICE="unknown"
BRAND="unknown"
BUILD_ID="unknown"
ANDROID_VER="unknown"
FINGERPRINT="unknown"
PATCH_LEVEL="unknown"
HTTP_CODE=""
HTTP_BODY=""
RELEASE_ID=""
RELEASE_HTML=""
RELEASE_BODY=""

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

sanitize() { echo "$1" | tr "[:upper:]" "[:lower:]" | sed "s/[^a-z0-9]/-/g; s/--*/-/g; s/^-//; s/-$//"; }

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
  echo "dump_and_upload.sh v$VERSION - 提取 Android 关键分区并上传到 GitHub Release"
  echo ""
  echo "用法: $0 [选项]"
  echo ""
  echo "  -t, --token TOKEN     GitHub PAT (默认读 GH_TOKEN 环境变量)"
  echo "  -o, --owner OWNER     仓库所有者 (默认 = token 所属账号)"
  echo "  -r, --repo NAME       仓库名 (默认 android-images-<代号>, 已存在则复用)"
  echo "  -d, --outdir DIR      镜像落地目录 (默认 /data/local/tmp/android-images-<时间>)"
  echo "  -p, --partitions LIST 逗号分隔的分区名, 或 all (含 misc/dtb)"
  echo "      --both-slots      连 _a / _b 两个槽一起提取"
  echo "      --list            只列出检测到的分区和大小"
  echo "      --no-upload       只提取, 不访问 GitHub"
  echo "      --public          仓库设为公开 (默认 private)"
  echo "      --clean           上传成功后删除本地镜像"
  echo "      --dry-run         只检查环境并打印计划, 不提取也不上传"
  echo "      --tag TAG         指定 Release tag (重跑可续传到同一个 Release)"
  echo "  -y, --yes             跳过交互确认"
  echo "  -h, --help            显示本帮助"
  echo ""
  echo "环境变量: GH_TOKEN  GH_OWNER  GH_REPO"
  echo "退出码: 0 成功  2 参数错误  3 环境不满足  4 认证失败  5 部分分区提取失败"
}

parse_args() {
  while [ $# -gt 0 ]; do
    case "$1" in
      -t|--token)      TOKEN="$2"; shift 2 ;;
      -o|--owner)      OWNER="$2"; shift 2 ;;
      -r|--repo)       REPO="$2"; shift 2 ;;
      -d|--outdir)     OUTDIR="$2"; shift 2 ;;
      -p|--partitions) PART_LIST="$2"; shift 2 ;;
      --tag)           TAG="$2"; shift 2 ;;
      --both-slots)    BOTH_SLOTS=1; shift ;;
      --list)          DO_LIST=1; shift ;;
      --no-upload)     DO_UPLOAD=0; shift ;;
      --public)        VISIBILITY="public"; shift ;;
      --clean)         DO_KEEP=0; shift ;;
      --dry-run)       DRY_RUN=1; DO_UPLOAD=0; shift ;;
      -y|--yes)        ASSUME_YES=1; shift ;;
      -h|--help)       usage; exit 0 ;;
      *)               usage; die "未知参数: $1" ;;
    esac
  done
  [ -n "$TOKEN" ] || die "没有 token: 用 -t 指定, 或 export GH_TOKEN=..."
  [ -n "$PART_LIST" ] || die "分区列表为空"
}

preflight() {
  local missing="" c
  for c in curl jq dd sha256sum; do
    have "$c" || missing="$missing $c"
  done
  if [ -n "$missing" ]; then
    warn "缺少依赖:$missing"
    echo "  Termux : pkg install curl jq coreutils"
    echo "  Debian : apt install curl jq coreutils"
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
  if [ -z "$REPO" ]; then
    REPO="android-images-$(sanitize "$DEVICE")"
  fi
  REPO_DESC="Android 分区镜像备份: $BRAND $MODEL ($DEVICE) Android $ANDROID_VER / $BUILD_ID"
  if [ -z "$TAG" ]; then TAG="backup-$TS"; fi
  if [ -z "$REL_NAME" ]; then REL_NAME="$MODEL ($DEVICE) - $BUILD_ID"; fi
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

#------------------------------------------------------------------ GitHub API
api() {
  local method="$1" path="$2"
  shift 2
  local url
  case "$path" in
    http*) url="$path" ;;
    *)     url="$API$path" ;;
  esac
  HTTP_BODY=""
  HTTP_CODE=$(curl -sS -X "$method" -o "$WORKDIR/http.body" -D "$WORKDIR/http.head" \
    -w "%{http_code}" \
    -H "Authorization: Bearer $TOKEN" \
    -H "Accept: application/vnd.github+json" \
    -H "X-GitHub-Api-Version: 2022-11-28" \
    "$@" "$url" 2>"$WORKDIR/http.err") || true
  if [ -f "$WORKDIR/http.body" ]; then HTTP_BODY=$(cat "$WORKDIR/http.body"); fi
  case "$HTTP_CODE" in
    2*) return 0 ;;
    *)  return 1 ;;
  esac
}

api_msg() { echo "$HTTP_BODY" | jq -r ".message // empty" 2>/dev/null | head -n 1; }

auth_check() {
  if ! api GET "/user"; then
    warn "GitHub 认证失败 (HTTP $HTTP_CODE): $(api_msg)"
    exit 4
  fi
  LOGIN=$(echo "$HTTP_BODY" | jq -r ".login")
  [ -n "$LOGIN" ] && [ "$LOGIN" != "null" ] || { warn "响应里没有 login, token 可能无效"; exit 4; }
  if [ -z "$OWNER" ]; then OWNER="$LOGIN"; fi
  ok "认证通过: $LOGIN"
  local scopes
  scopes=$(grep -i "^x-oauth-scopes:" "$WORKDIR/http.head" 2>/dev/null | cut -d ":" -f 2- | tr -d " " || true)
  if [ -n "$scopes" ]; then
    case ",$scopes," in
      *",repo,"*|*",public_repo,"*) : ;;
      *) warn "token 作用域为 [$scopes], 可能不足以创建仓库/上传资产" ;;
    esac
  else
    log "细粒度 token (无 x-oauth-scopes 头), 需要 Contents: Read and write 权限"
  fi
}

repo_payload() {
  local priv=0
  [ "$VISIBILITY" = "private" ] && priv=1
  jq -n --arg n "$REPO" --arg d "$REPO_DESC" --argjson p "$priv" \
    '{name: $n, description: $d, private: ($p > 0), has_issues: false, has_wiki: false, auto_init: true}'
}

release_payload() {
  jq -n --arg t "$TAG" --arg nm "$REL_NAME" --arg bd "$RELEASE_BODY" \
    '{tag_name: $t, name: $nm, body: $bd, draft: false, prerelease: false}'
}

ensure_repo() {
  if api GET "/repos/$OWNER/$REPO"; then
    ok "复用仓库: $OWNER/$REPO"
    return 0
  fi
  if [ "$HTTP_CODE" != "404" ]; then
    warn "读取仓库失败 (HTTP $HTTP_CODE): $(api_msg)"
    return 1
  fi
  local payload
  payload=$(repo_payload)
  if api POST "/user/repos" -H "Content-Type: application/json" --data-binary "$payload"; then
    ok "已创建仓库: $OWNER/$REPO ($VISIBILITY)"
  else
    warn "创建仓库失败 (HTTP $HTTP_CODE): $(api_msg)"
    case "$HTTP_BODY" in *already_exists*) warn "同名仓库已存在但当前 token 看不到, 用 -o/-r 指定正确仓库" ;; esac
    return 1
  fi
}

build_release_body() {
  local bf name size sha
  bf="$WORKDIR/body.md"
  {
    echo "## $BRAND $MODEL ($DEVICE)"
    echo ""
    echo "| 项目 | 值 |"
    echo "| --- | --- |"
    echo "| Android | $ANDROID_VER |"
    echo "| 版本号 | $BUILD_ID |"
    echo "| 安全补丁 | $PATCH_LEVEL |"
    echo "| 槽位 | ${SLOT:-单槽} |"
    echo "| 指纹 | $FINGERPRINT |"
    echo "| 抓取时间 | $TS |"
    echo ""
    echo "### 镜像"
    echo ""
    echo "| 文件 | 大小 | SHA256 |"
    echo "| --- | --- | --- |"
  } > "$bf"
  for name in "${DONE_NAMES[@]}"; do
    size=$(human "$(fsize "$OUTDIR/$name.img")")
    sha=$(sha256_of "$OUTDIR/$name.img")
    echo "| $name.img | $size | $sha |" >> "$bf"
  done
  {
    echo ""
    echo "### 校验与刷写"
    echo ""
    echo "    sha256sum -c SHA256SUMS"
    echo "    fastboot flash boot boot.img"
    echo ""
    echo "vbmeta 刷写会关闭校验, 只在明确知道后果时使用:"
    echo ""
    echo "    fastboot --disable-verity --disable-verification flash vbmeta vbmeta.img"
  } >> "$bf"
  RELEASE_BODY=$(cat "$bf")
}

ensure_release() {
  if api GET "/repos/$OWNER/$REPO/releases/tags/$TAG"; then
    RELEASE_ID=$(echo "$HTTP_BODY" | jq -r ".id")
    RELEASE_HTML=$(echo "$HTTP_BODY" | jq -r ".html_url")
    ok "复用已有 Release: $TAG (id=$RELEASE_ID)"
    return 0
  fi
  if [ "$HTTP_CODE" != "404" ]; then
    warn "查询 Release 失败 (HTTP $HTTP_CODE): $(api_msg)"
    return 1
  fi
  local payload
  payload=$(release_payload)
  if api POST "/repos/$OWNER/$REPO/releases" -H "Content-Type: application/json" --data-binary "$payload"; then
    RELEASE_ID=$(echo "$HTTP_BODY" | jq -r ".id")
    RELEASE_HTML=$(echo "$HTTP_BODY" | jq -r ".html_url")
    ok "已创建 Release: $TAG (id=$RELEASE_ID)"
  else
    warn "创建 Release 失败 (HTTP $HTTP_CODE): $(api_msg)"
    return 1
  fi
}

asset_size() {
  local name="$1"
  api GET "/repos/$OWNER/$REPO/releases/$RELEASE_ID/assets?per_page=100" || return 1
  echo "$HTTP_BODY" | jq -r --arg n "$name" '.assets[] | select(.name == $n) | .size' | head -n 1
}

upload_one() {
  local name="$1" file="$2" size exist attempt

  size=$(fsize "$file")
  if [ "$size" -le 0 ]; then warn "$file 为空, 跳过"; return 1; fi
  if [ "$size" -gt "$MAX_ASSET_BYTES" ]; then
    warn "$name 超过 2 GiB, 超出 Release 单文件上限, 跳过"
    return 1
  fi
  exist=$(asset_size "$name" || true)
  if [ "$exist" = "$size" ]; then
    ok "$name 已在 Release 中且大小一致, 跳过上传"
    return 0
  fi
  local url="$UPLOAD_HOST/repos/$OWNER/$REPO/releases/$RELEASE_ID/assets?name=$name"
  local -a cargs=(-X POST -o "$WORKDIR/up.body" -w "%{http_code}" -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/octet-stream" -H "Accept: application/vnd.github+json")
  if [ -t 1 ]; then cargs+=(-#); else cargs+=(-sS); fi
  attempt=1
  while [ "$attempt" -le 3 ]; do
    log "上传 $name ($(human "$size")) 第 $attempt 次"
    local code
    code=$(curl "${cargs[@]}" --data-binary "@$file" "$url" || true)
    case "$code" in
      201)
        if [ "$(asset_size "$name" || true)" = "$size" ]; then ok "$name 上传完成"; return 0; fi
        warn "$name 上传后尺寸不一致, 重试" ;;
      422)
        if [ "$(asset_size "$name" || true)" = "$size" ]; then ok "$name 已存在, 视为成功"; return 0; fi
        warn "422: $(jq -r ".message // empty" "$WORKDIR/up.body" 2>/dev/null)" ;;
      *)
        warn "上传失败 HTTP ${code:-无响应}: $(jq -r ".message // empty" "$WORKDIR/up.body" 2>/dev/null)" ;;
    esac
    attempt=$((attempt + 1))
    if [ "$attempt" -le 3 ]; then sleep $((attempt * 5)); fi
  done
  return 1
}

write_sums() {
  local name
  : > "$OUTDIR/SHA256SUMS"
  for name in "${DONE_NAMES[@]}"; do
    ( cd "$OUTDIR" && sha256sum "$name.img" >> SHA256SUMS )
  done
}

write_manifest() {
  local parts="[]" name size sha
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
}

upload_all() {
  local name rc=0
  for name in "${DONE_NAMES[@]}"; do
    upload_one "$name.img" "$OUTDIR/$name.img" || rc=1
  done
  upload_one "SHA256SUMS" "$OUTDIR/SHA256SUMS" || rc=1
  upload_one "MANIFEST.json" "$OUTDIR/MANIFEST.json" || rc=1
  return "$rc"
}

#------------------------------------------------------------------ 主流程
main() {
  parse_args "$@"
  preflight
  WORKDIR=$(mktemp -d)
  detect_device
  if [ -z "$OUTDIR" ]; then
    if [ -d /data/local/tmp ] && [ -w /data/local/tmp ]; then
      OUTDIR="/data/local/tmp/android-images-$TS"
    else
      OUTDIR="$PWD/android-images-$TS"
    fi
  fi
  BYNAME=$(find_byname) || die "找不到 by-name 目录, 这不像 Android 设备"
  build_targets

  if [ "$DO_LIST" -eq 1 ]; then list_only; exit 0; fi
  if [ "${#TARGETS[@]}" -eq 0 ]; then die "没有可提取的分区, 用 -p 指定或检查 root"; fi

  need_root
  if [ "$DO_UPLOAD" -eq 1 ]; then auth_check; fi
  mkdir -p "$OUTDIR"

  echo ""
  echo "设备 : $BRAND $MODEL ($DEVICE) / Android $ANDROID_VER / $BUILD_ID"
  echo "槽位 : ${SLOT:-单槽}"
  echo "分区 : ${TARGETS[*]}"
  echo "目录 : $OUTDIR"
  if [ "$DO_UPLOAD" -eq 1 ]; then
    echo "仓库 : $OWNER/$REPO ($VISIBILITY)"
    echo "Tag  : $TAG"
  else
    echo "上传 : 已关闭 (--no-upload / --dry-run)"
  fi
  echo ""
  if [ "$ASSUME_YES" -eq 0 ] && [ -t 0 ]; then
    printf "继续? [y/N] "
    read -r ans || ans=""
    case "$ans" in y|Y|yes|YES) : ;; *) die "已取消" ;; esac
  fi

  if [ "$DRY_RUN" -eq 1 ]; then ok "dry-run: 只做检查, 不提取也不上传"; return 0; fi

  extract_all
  if [ "${#DONE_NAMES[@]}" -eq 0 ]; then die "所有分区都提取失败"; fi
  write_sums
  write_manifest
  ok "提取完成: ${#DONE_NAMES[@]} 个分区 -> $OUTDIR"

  if [ "$DO_UPLOAD" -eq 0 ]; then
    echo ""
    ok "未上传 (--no-upload / --dry-run), 产物在 $OUTDIR"
    return 0
  fi

  build_release_body
  ensure_repo || exit 4
  ensure_release || exit 4
  echo ""
  if upload_all; then ok "全部上传完成"; else warn "有资产上传失败, 重跑同一 tag 会续传"; fi

  echo ""
  echo "Release: $RELEASE_HTML"
  echo "本地   : $OUTDIR"
  if [ "$DO_KEEP" -eq 0 ]; then
    rm -rf "$OUTDIR"
    ok "已按 --clean 删除本地镜像"
  fi
  if [ "${#FAILED_NAMES[@]}" -gt 0 ]; then
    warn "以下分区提取失败: ${FAILED_NAMES[*]}"
    exit 5
  fi
}

if [ "${DU_SOURCE_ONLY:-0}" != "1" ]; then main "$@"; fi
