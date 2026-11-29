# android-image-backup

[![ci](https://github.com/sceatcher3/android-image-backup/actions/workflows/ci.yml/badge.svg)](https://github.com/sceatcher3/android-image-backup/actions/workflows/ci.yml)

一条命令把 Android 设备的关键镜像分区 (`boot` / `init_boot` / `vendor_boot` / `recovery` / `dtbo` / `vbmeta` ...) 提取出来, 作为资产上传到 GitHub Release.

## 目录结构

```
android-image-backup/
├── .github/workflows/ci.yml    push 时跑语法检查 + shellcheck + 离线自检
├── scripts/dump_and_upload.sh  主脚本, 唯一实现
├── tests/smoke_test.sh         离线自检, 不需要设备也不联网
├── AGENTS.md                   给 AI agent 的改动须知
└── README.md
```

## 为什么用 Release 资产

| | contents API | Release 资产 |
| --- | --- | --- |
| 单文件上限 | 100 MiB | 2 GiB |
| 传输方式 | JSON + base64 | 纯二进制 |
| 64 MiB 的 boot.img | 勉强 | 正常 |
| 仓库历史 | 每次提交留一份 | 不占历史 |

上传走 `POST https://uploads.github.com/repos/{owner}/{repo}/releases/{id}/assets?name=...`, 这是 GitHub 官方推荐的大文件发布方式.

## 快速开始

```sh
git clone https://github.com/sceatcher3/android-image-backup.git
export GH_TOKEN=<你的-token>   # 需要 repo 作用域

adb push scripts/dump_and_upload.sh /data/local/tmp/
adb shell sh /data/local/tmp/dump_and_upload.sh --list   # 先看分区表
adb root
adb shell sh /data/local/tmp/dump_and_upload.sh --public # 正式跑
```

Termux:

```sh
pkg install curl jq coreutils
su -c "sh /sdcard/dump_and_upload.sh -o 你的账号 -r phone-images"
```

## 参数

| 参数 | 说明 |
| --- | --- |
| `-t, --token TOKEN` | PAT, 默认读 `GH_TOKEN` |
| `-o, --owner` / `-r, --repo` | 目标仓库, 已存在则复用 |
| `-d, --outdir DIR` | 镜像落地目录, 默认 `/data/local/tmp/android-images-<时间>` |
| `-p, --partitions LIST` | 逗号分隔, 或 `all` (额外含 `misc`、`dtb`) |
| `--both-slots` | A/B 设备同时提取 `_a` 与 `_b` |
| `--tag TAG` | 固定 Release, 便于失败重跑续传 |
| `--no-upload` / `--dry-run` | 只提取或只检查, 不联网 |
| `--clean` | 上传成功后删本地镜像 |
| `--list` | 只列分区和大小 |

## 产物

```
boot.img  init_boot.img  vendor_boot.img  recovery.img  dtbo.img
vbmeta.img  SHA256SUMS  MANIFEST.json
```

校验与刷写:

```sh
sha256sum -c SHA256SUMS
fastboot flash boot boot.img
fastboot --disable-verity --disable-verification flash vbmeta vbmeta.img
```

镜像是 sparse 格式时 fastboot 可直接刷; 要 raw 用 `simg2img boot.img boot.raw.img`.

## 安全

- token 只从 `GH_TOKEN` 或 `-t` 读取, 仓库里不保存任何凭据; `tests/smoke_test.sh` 会断言脚本中不出现 `ghp_` / `github_pat_` 字面量.
- 默认创建私有仓库, 只有显式 `--public` 才公开.
- 默认白名单不含 `persist` / `efs` / `modem` / `userdata`: 这些含 IMEI、基带校准与用户数据.

## 开发

```sh
bash tests/smoke_test.sh
shellcheck -x -s bash scripts/dump_and_upload.sh tests/smoke_test.sh
```

## License

MIT
