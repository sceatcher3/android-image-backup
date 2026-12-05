# android-image-backup

[![ci](https://github.com/sceatcher3/android-image-backup/actions/workflows/ci.yml/badge.svg)](https://github.com/sceatcher3/android-image-backup/actions/workflows/ci.yml)

把 Android 设备的关键镜像分区（`boot` / `init_boot` / `vendor_boot` / `recovery` / `dtbo` / `vbmeta` …）提取出来，**保存在本地**。

**镜像不上传。** 本仓库的 GitHub Release 只分发工具本身，从不存放任何设备镜像。

## 两个脚本，各管一段

| 脚本 | 跑在哪 | 干什么 |
| --- | --- | --- |
| `scripts/dump_images.sh` | 设备上（需 root） | 提取分区镜像到设备本地目录，生成校验和与清单 |
| `scripts/pull_images.sh` | 电脑上（需 adb） | 把那批镜像拉到电脑，立刻校验 SHA256 |

设备端不联网、不需要 token、不需要 curl；核心依赖只有 `dd` 和 `sha256sum`。

## 目录结构

```
android-image-backup/
├── .github/workflows/
│   ├── ci.yml              push/PR: 语法 + shellcheck + 离线自检
│   └── release.yml         打 tag: 校验版本号后发布工具 Release
├── scripts/
│   ├── dump_images.sh      设备端提取
│   └── pull_images.sh      PC 端拉取 + 校验
├── tests/smoke_test.sh     离线自检，不需要设备也不需要 adb
├── RELEASE_NOTES.md        发布说明（release workflow 用作 Release 正文）
├── AGENTS.md               给 AI agent 的改动须知
└── README.md
```

## 快速开始

```sh
# 1. 设备端提取
adb push scripts/dump_images.sh /data/local/tmp/
adb shell sh /data/local/tmp/dump_images.sh --list   # 先看分区表
adb root
adb shell sh /data/local/tmp/dump_images.sh

# 2. 拉到电脑并校验
./scripts/pull_images.sh
```

adb 不在 PATH 时（本机常见）：

```sh
ADB=/c/platform-tools/adb.exe ./scripts/pull_images.sh
# 或 ./scripts/pull_images.sh --adb /c/platform-tools/adb.exe
```

Termux 里直接在手机上跑：

```sh
pkg install coreutils        # jq 可选，装了才出 JSON 清单
su -c "sh /sdcard/dump_images.sh"
```

## 参数

### dump_images.sh（设备端）

| 参数 | 说明 |
| --- | --- |
| `-d, --outdir DIR` | 落地目录，默认 `/sdcard/Download/android-images-<时间>`，不可写时逐级回退 |
| `-p, --partitions LIST` | 逗号分隔，或 `all`（额外含 `misc`、`dtb`） |
| `--both-slots` | A/B 设备同时提取 `_a` 与 `_b` |
| `--list` | 只列分区和大小 |
| `--dry-run` | 只检查环境并打印计划，不提取 |
| `--no-upload` | 兼容旧版的无操作旗标 |
| `-y, --yes` | 跳过交互确认 |

退出码：`0` 成功 · `1` 参数或运行错误 · `3` 环境不满足 · `5` 部分分区提取失败

### pull_images.sh（PC 端）

| 参数 | 说明 |
| --- | --- |
| `-d, --remote DIR` | 设备上的批次目录，默认取最新一个 |
| `-o, --out DIR` | 本地存放位置，默认当前目录 |
| `-s, --serial SN` | 指定 adb 设备序列号 |
| `--adb PATH` | adb 可执行文件路径，也可用 `ADB` 环境变量 |
| `--list` | 只列设备上有哪些批次 |

退出码：`0` 成功 · `1` 参数或运行错误 · `3` 环境不满足 · `6` 校验失败

## 产物

```
boot.img  init_boot.img  vendor_boot.img  recovery.img  dtbo.img  vbmeta.img
SHA256SUMS  MANIFEST.json   (无 jq 时为 MANIFEST.txt)
```

校验与刷写：

```sh
sha256sum -c SHA256SUMS
fastboot flash boot boot.img
fastboot --disable-verity --disable-verification flash vbmeta vbmeta.img
```

镜像是 sparse 格式时 fastboot 可直接刷；要 raw 用 `simg2img boot.img boot.raw.img`。

## 安全

- **镜像不会离开你的设备/电脑**：脚本里没有任何网络调用，`tests/smoke_test.sh` 有守卫断言，`scripts/` 下一旦出现 `curl` / `api.github.com` / `uploads.github.com` / `GH_TOKEN` 就 CI 红。
- 不需要任何凭据。发布 Release 用的是仓库自带的 `GITHUB_TOKEN`，与你的 PAT 无关。
- 默认白名单不含 `persist` / `efs` / `modem` / `userdata`：这些含 IMEI、基带校准与用户数据。
- `pull_images.sh` 不覆盖已存在的本地目录，校验不过就非零退出并提示不要拿去刷机。

## 开发与发布

```sh
bash tests/smoke_test.sh
shellcheck -x -s bash scripts/dump_images.sh scripts/pull_images.sh tests/smoke_test.sh
```

发布新版本：改两个脚本里的 `VERSION`、更新 `RELEASE_NOTES.md`、提交推送，然后

```sh
git tag v2.0.1 && git push origin v2.0.1
```

`release.yml` 会先校验 tag 与 `VERSION` 一致，再跑检查、生成 `SHA256SUMS`、发布只含工具的 Release。

## License

MIT
