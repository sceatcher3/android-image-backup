#!/usr/bin/env bash
# 离线自检: 不需要 Android 设备, 不需要 adb, 也不访问网络.
set -Eeuo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
DUMP="$ROOT/scripts/dump_images.sh"

fail=0
eq() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$3] got [$2]"; fail=1; fi; }
yes() { if [ "$2" = "0" ]; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }

# ================= 设备端脚本 =================
export DU_SOURCE_ONLY=1
# shellcheck disable=SC1090
source "$DUMP"

eq version "$VERSION" "3.0.0"
eq human64 "$(human 67108864)" "64 MiB"
eq human1k "$(human 1024)" "1 KiB"
eq human0 "$(human 0)" "0 B"

WORKDIR=$(mktemp -d)
eq script_dir "$SCRIPT_DIR" "$(cd "$(dirname "$DUMP")" && pwd)"
OUTDIR=""; choose_outdir
eq outdir_default "$OUTDIR" "$SCRIPT_DIR"
OUTDIR="/tmp/x"; choose_outdir
eq outdir_respect "$OUTDIR" "/tmp/x"

# ---- 命令行行为(子进程) ----
run() { DU_SOURCE_ONLY=0 bash "$DUMP" "$@" >/dev/null 2>"$WORKDIR/err.txt"; echo $?; }
errhas() { grep -q "$1" "$WORKDIR/err.txt" && echo 0 || echo 1; }

help_out=$(DU_SOURCE_ONLY=0 bash "$DUMP" --help)
yes help "$(grep -q "用法" <<< "$help_out" && echo 0 || echo 1)"
yes help_local "$(grep -q "不联网" <<< "$help_out" && echo 0 || echo 1)"

rc=$(run --bogus || true); eq bogus_rejected "$rc" "1"
yes bogus_msg "$(errhas "未知参数")"
for f in --no-upload --public --clean --tag -t -o -r; do
  rc=$(run "$f" x || true)
  eq "unknown_$f" "$rc" "1"
  yes "unknown_msg_$f" "$(errhas "未知参数")"
done

# 没有设备时必须因 by-name 失败, 而不是别的
DU_SOURCE_ONLY=0 bash "$DUMP" --list >/dev/null 2>"$WORKDIR/err.txt" || true
yes list_byname "$(errhas "by-name")"

rm -rf "$WORKDIR"
echo ""
if [ "$fail" -eq 0 ]; then echo "ALL PASS"; else echo "SOME FAILED"; fi
exit "$fail"
