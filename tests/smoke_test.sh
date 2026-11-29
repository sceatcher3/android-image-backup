#!/usr/bin/env bash
# 离线自检: 不需要 Android 设备, 也不访问网络.
set -Eeuo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
export DU_SOURCE_ONLY=1
# shellcheck disable=SC1091
source "$ROOT/scripts/dump_and_upload.sh"

fail=0
eq() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$3] got [$2]"; fail=1; fi; }

# ---- 基础工具
eq human64 "$(human 67108864)" "64 MiB"
eq human1k "$(human 1024)" "1 KiB"
eq human0 "$(human 0)" "0 B"
eq sanitize "$(sanitize "SM-G991B 5G")" "sm-g991b-5g"
eq sanitize2 "$(sanitize "  Pixel/7 Pro ")" "pixel-7-pro"

# ---- JSON 载荷
REPO="android-images-test"; REPO_DESC="desc"; VISIBILITY="private"
eq repo_priv "$(repo_payload | jq -r ".private")" "true"
VISIBILITY="public"
eq repo_pub "$(repo_payload | jq -r ".private")" "false"
TAG="backup-1"; REL_NAME="n"; RELEASE_BODY="body"
eq rel_tag "$(release_payload | jq -r ".tag_name")" "backup-1"
eq rel_name "$(release_payload | jq -r ".name")" "n"
got=$(echo '{"assets":[{"name":"a.img","size":5}]}' | jq -r --arg n "a.img" '.assets[] | select(.name == $n) | .size')
eq asset_filter "$got" "5"

# ---- 校验和与清单
WORKDIR=$(mktemp -d)
OUTDIR=$(mktemp -d)
printf "abc" > "$OUTDIR/boot.img"
DONE_NAMES=(boot)
write_sums
write_manifest
eq sum_hash "$(cut -d " " -f 1 "$OUTDIR/SHA256SUMS")" "$(sha256_of "$OUTDIR/boot.img")"
eq sum_name "$(cut -d " " -f 3 "$OUTDIR/SHA256SUMS")" "boot.img"
eq man_name "$(jq -r ".partitions[0].name" "$OUTDIR/MANIFEST.json")" "boot"
eq man_size "$(jq -r ".partitions[0].size" "$OUTDIR/MANIFEST.json")" "3"
eq man_slot "$(jq -r ".device.active_slot" "$OUTDIR/MANIFEST.json")" ""

# ---- Release 说明正文
# shellcheck disable=SC2034
BRAND="Google"; MODEL="Pixel 7"; DEVICE="panther"; ANDROID_VER="14"; BUILD_ID="UQ1A"; PATCH_LEVEL="2024-01"; FINGERPRINT="fp"; SLOT="_a"
build_release_body
if echo "$RELEASE_BODY" | grep -q "boot.img"; then echo "ok   body_row"; else echo "FAIL body_row"; fail=1; fi
if echo "$RELEASE_BODY" | grep -q "fastboot flash boot boot.img"; then echo "ok   body_flash"; else echo "FAIL body_flash"; fail=1; fi

# ---- 命令行行为
if DU_SOURCE_ONLY=0 bash "$ROOT/scripts/dump_and_upload.sh" --help | grep -q "用法"; then echo "ok   help"; else echo "FAIL help"; fail=1; fi
if DU_SOURCE_ONLY=0 bash "$ROOT/scripts/dump_and_upload.sh" --help | grep -q "GH_TOKEN"; then echo "ok   help_token"; else echo "FAIL help_token"; fail=1; fi
if DU_SOURCE_ONLY=0 bash "$ROOT/scripts/dump_and_upload.sh" --bogus >/dev/null 2>&1; then echo "FAIL bogus accepted"; fail=1; else echo "ok   bogus rejected"; fi
if DU_SOURCE_ONLY=0 bash "$ROOT/scripts/dump_and_upload.sh" --no-upload -p boot >/dev/null 2>&1; then echo "FAIL non-android not detected"; fail=1; else echo "ok   non-android rejected"; fi
DU_SOURCE_ONLY=0 GH_TOKEN=x bash "$ROOT/scripts/dump_and_upload.sh" --no-upload -p boot >/dev/null 2>"$WORKDIR/na.txt" || true
if grep -q "by-name" "$WORKDIR/na.txt"; then echo "ok   by-name msg"; else echo "FAIL by-name msg"; fail=1; fi

# ---- 仓库卫生: 不允许任何凭据字面量
if grep -qE "ghp_|github_pat_" "$ROOT/scripts/dump_and_upload.sh"; then echo "FAIL secret_literal"; fail=1; else echo "ok   secret_literal"; fi

rm -rf "$OUTDIR"
exit "$fail"
