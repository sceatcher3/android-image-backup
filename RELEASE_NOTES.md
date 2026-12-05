## v2.0.0 — 镜像只留本地

**破坏性变更**：工具不再上传任何东西。镜像提取后只保存在设备本地，GitHub Release 只分发工具本身。

### 变了什么

- `dump_and_upload.sh` 改名为 **`dump_images.sh`**，删除全部上传代码：不联网、不需要 token、不需要 curl。
- 新增 **`pull_images.sh`**（PC 端）：把设备上的镜像批次拉到电脑并立刻校验 SHA256。
- 默认落地目录改为 `/sdcard/Download/android-images-<时间>`，文件管理器可见、方便 pull。
- `jq` 降为可选：没有 jq 时清单写成 `MANIFEST.txt`，核心依赖只剩 `dd` + `sha256sum`。
- 修复：部分分区提取失败现在一定非零退出（旧版在不上传路径下会静默报成功）。
- 修复：`--list` / `--dry-run` 不再强制要求 GH_TOKEN。

### 移除的参数

`-t/--token`、`-o/--owner`、`-r/--repo`、`--tag`、`--public`、`--clean` 一律报错退出。
`--no-upload` 保留为无操作兼容旗标（本版从不上传）。

### 用法

```sh
# 设备端
adb push dump_images.sh /data/local/tmp/
adb root
adb shell sh /data/local/tmp/dump_images.sh

# PC 端(adb 不在 PATH 时用 ADB 指定)
ADB=/c/platform-tools/adb.exe ./pull_images.sh
```

### 校验

```sh
sha256sum -c SHA256SUMS
```

本 Release 的三个资产都是工具与校验和，**不含任何设备镜像**。
