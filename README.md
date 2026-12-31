# android-image-backup

[![ci](https://github.com/sceatcher3/android-image-backup/actions/workflows/ci.yml/badge.svg)](https://github.com/sceatcher3/android-image-backup/actions/workflows/ci.yml)

把 Android 设备的关键镜像分区（`boot` / `init_boot` / `vendor_boot` / `recovery` / `dtbo` / `vbmeta` …）提取出来，**保存在本地**。

**镜像不上传。** 本仓库的 GitHub Release 只分发工具本身，从不存放任何设备镜像。

一个脚本：`scripts/dump_images.sh`，在设备上（需 root）跑，跑完镜像就出现在**脚本所在目录**。

## 目录结构

```
android-image-backup/
├── .github/workflows/
│   ├── ci.yml              push/PR: 语法 + shellcheck + 离线自检
│   └── release.yml         打 tag: 校验版本号后发布工具 Release
├── scripts/
│   └── dump_images.sh      设备端提取
├── tests/smoke_test.sh     离线自检，不需要设备也不需要 adb
├── RELEASE_NOTES.md        发布说明（release workflow 用作 Release 正文）
├── GLOSSARY.md             领域词汇
├── AGENTS.md               给 AI agent 的改动须知
└── README.md
```

## 快速开始

```sh
# 1. 推到设备
adb push scripts/dump_images.sh /data/local/tmp/

# 2. 先看分区表
adb shell sh /data/local/tmp/dump_images.sh --list

# 3. 提取：镜像落在 /data/local/tmp/*.img
adb root
adb shell sh /data/local/tmp/dump_images.sh

# 4. 按需拉回电脑
adb pull /data/local/tmp/boot.img .
```

Termux 里直接在手机上跑（镜像落在 `/sdcard/*.img`）：

```sh
su -c "sh /sdcard/dump_images.sh"
```

## 参数

| 参数 | 说明 |
| --- | --- |
| `-d, --outdir DIR` | 落地目录，默认脚本所在目录 |
| `-p, --partitions LIST` | 逗号分隔，或 `all`（额外含 `misc`、`dtb`） |
| `--both-slots` | A/B 设备同时提取 `_a` 与 `_b` |
| `--list` | 只列分区和大小 |
| `--dry-run` | 只检查环境并打印计划，不提取 |
| `-y, --yes` | 跳过交互确认 |

退出码：`0` 成功 · `1` 参数或运行错误 · `3` 环境不满足 · `5` 部分分区提取失败

## 产物

```
boot.img  init_boot.img  vendor_boot.img  recovery.img  dtbo.img  vbmeta.img
```

只有 `*.img`，没有清单、校验和或批次子目录。

刷写：

```sh
fastboot flash boot boot.img
fastboot --disable-verity --disable-verification flash vbmeta vbmeta.img
```

镜像是 sparse 格式时 fastboot 可直接刷；要 raw 用 `simg2img boot.img boot.raw.img`。

## 安全

- **镜像不会离开你的设备**：脚本里没有任何网络调用。
- 不需要任何凭据。
- 默认白名单不含 `persist` / `efs` / `modem` / `userdata`：这些含 IMEI、基带校准与用户数据。

## 开发与发布

```sh
bash -n scripts/dump_images.sh
shellcheck -x -s bash scripts/dump_images.sh tests/smoke_test.sh
bash tests/smoke_test.sh
```

发布新版本：改脚本里的 `VERSION`、更新 `RELEASE_NOTES.md`、提交推送，然后

```sh
git tag v3.0.1 && git push origin v3.0.1
```

`release.yml` 会先校验 tag 与 `VERSION` 一致，再跑检查、生成 `SHA256SUMS`、发布只含工具的 Release。

## License

MIT
