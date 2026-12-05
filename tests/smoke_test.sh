#!/usr/bin/env bash
# 离线自检: 不需要 Android 设备, 不需要 adb, 也不访问网络.
set -Eeuo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
DUMP="$ROOT/scripts/dump_images.sh"
PULL="$ROOT/scripts/pull_images.sh"

fail=0
eq() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$3] got [$2]"; fail=1; fi; }
yes() { if [ "$2" = "0" ]; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }

# ================= 设备端脚本 =================
export DU_SOURCE_ONLY=1
# shellcheck disable=SC1090
source "$DUMP"

eq version "$VERSION" "2.0.0"
eq human64 "$(human 67108864)" "64 MiB"
eq human1k "$(human 1024)" "1 KiB"
eq human0 "$(human 0)" "0 B"

WORKDIR=$(mktemp -d)
OUTDIR=$(mktemp -d)
printf "abc" > "$OUTDIR/boot.img"

# 这些变量由被 source 的脚本消费, shellcheck 看不到使用点
# shellcheck disable=SC2034
{
  DONE_NAMES=(boot)
  BRAND="Google"; MODEL="Pixel 7"; DEVICE="panther"; ANDROID_VER="14"
  BUILD_ID="UQ1A"; PATCH_LEVEL="2024-01"; FINGERPRINT="fp"; SLOT="_a"
}

write_sums
eq sum_hash "$(cut -d " " -f 1 "$OUTDIR/SHA256SUMS")" "$(sha256_of "$OUTDIR/boot.img")"
eq sum_name "$(cut -d " " -f 3 "$OUTDIR/SHA256SUMS")" "boot.img"

# shellcheck disable=SC2034
HAS_JQ=1
write_manifest
eq man_json_name "$(jq -r ".partitions[0].name" "$OUTDIR/MANIFEST.json")" "boot"
eq man_json_size "$(jq -r ".partitions[0].size" "$OUTDIR/MANIFEST.json")" "3"
eq man_json_slot "$(jq -r ".device.active_slot" "$OUTDIR/MANIFEST.json")" "_a"
# shellcheck disable=SC2034
HAS_JQ=0
write_manifest
yes man_txt_exists "$([ -f "$OUTDIR/MANIFEST.txt" ] && echo 0 || echo 1)"
yes man_txt_field "$(grep -q "sha256: $(sha256_of "$OUTDIR/boot.img")" "$OUTDIR/MANIFEST.txt" && echo 0 || echo 1)"
eq man_name_var "$MANIFEST_NAME" "MANIFEST.txt"

OUTDIR=""; choose_outdir
yes outdir_fallback "$(case "$OUTDIR" in */android-images-*) echo 0 ;; *) echo 1 ;; esac)"
OUTDIR="/tmp/x"; choose_outdir
eq outdir_respect "$OUTDIR" "/tmp/x"

# ---- 命令行行为(子进程) ----
run() { DU_SOURCE_ONLY=0 bash "$DUMP" "$@" >/dev/null 2>"$WORKDIR/err.txt"; echo $?; }
errhas()   { grep -q "$1" "$WORKDIR/err.txt" && echo 0 || echo 1; }
errlacks() { grep -q "$1" "$WORKDIR/err.txt" && echo 1 || echo 0; }

yes help "$(DU_SOURCE_ONLY=0 bash "$DUMP" --help | grep -q "用法" && echo 0 || echo 1)"
yes help_no_token "$(DU_SOURCE_ONLY=0 bash "$DUMP" --help | grep -q "GH_TOKEN" && echo 1 || echo 0)"
yes help_local "$(DU_SOURCE_ONLY=0 bash "$DUMP" --help | grep -q "不联网" && echo 0 || echo 1)"

rc=$(run --bogus || true); eq bogus_rejected "$rc" "1"
for f in --public --clean --tag -t -o -r; do
  rc=$(run "$f" x || true)
  eq "removed_$f" "$rc" "1"
  yes "removed_msg_$f" "$(errhas "已移除的上传功能")"
done

# --no-upload 是无操作兼容旗标: 不该报未知参数, 应走到 by-name 检测
rc=$(run --no-upload -p boot || true)
yes no_upload_not_unknown "$(errlacks "未知参数")"
yes no_upload_byname "$(errhas "by-name")"

# 不给 token 也必须能跑: 失败原因应是 by-name, 而不是缺 token
env -u GH_TOKEN DU_SOURCE_ONLY=0 bash "$DUMP" --list >/dev/null 2>"$WORKDIR/err.txt" || true
yes no_token_needed "$(errlacks "没有 token")"
yes list_byname "$(errhas "by-name")"

# ================= 防复活守卫 =================
if grep -rqE "uploads\.github\.com|api\.github\.com|GH_TOKEN|curl" "$ROOT/scripts/"; then
  echo "FAIL guard_no_upload_code"; fail=1
else
  echo "ok   guard_no_upload_code"
fi

# ================= PC 端脚本 =================
eq pull_version "$(sed -n 's/^VERSION="\([^"]*\)"/\1/p' "$PULL" | head -n1)" "2.0.0"
yes pull_help "$(DU_SOURCE_ONLY=0 bash "$PULL" --help | grep -q "\-\-adb" && echo 0 || echo 1)"
rc=$(DU_SOURCE_ONLY=0 ADB=/nonexistent/adb bash "$PULL" >/dev/null 2>&1 || echo $?)
eq pull_missing_adb "$rc" "3"
rc=$(DU_SOURCE_ONLY=0 bash "$PULL" --adb /nonexistent/adb >/dev/null 2>&1 || echo $?)
eq pull_missing_adb_flag "$rc" "3"

# shellcheck disable=SC1090
source "$PULL"
VDIR=$(mktemp -d)
printf "image-bytes" > "$VDIR/boot.img"
( cd "$VDIR" && sha256sum boot.img > SHA256SUMS )
if verify "$VDIR" >/dev/null 2>&1; then echo "ok   verify_good"; else echo "FAIL verify_good"; fail=1; fi
printf "corrupted" > "$VDIR/boot.img"
if verify "$VDIR" >/dev/null 2>&1; then echo "FAIL verify_corrupt"; fail=1; else echo "ok   verify_corrupt"; fi
rm -f "$VDIR/SHA256SUMS"
if verify "$VDIR" >/dev/null 2>&1; then echo "FAIL verify_nosums"; fail=1; else echo "ok   verify_nosums"; fi

rm -rf "$OUTDIR" "$VDIR"
echo ""
if [ "$fail" -eq 0 ]; then echo "ALL PASS"; else echo "SOME FAILED"; fi
exit "$fail"
