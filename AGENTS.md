# AGENTS.md

Android 分区镜像备份工具：设备端提取 + PC 端拉取校验。**镜像只保存本地，脚本不联网。**

## 命令

```sh
bash -n scripts/dump_images.sh && bash -n scripts/pull_images.sh
shellcheck -x -s bash scripts/dump_images.sh scripts/pull_images.sh tests/smoke_test.sh
bash tests/smoke_test.sh
```

三条都过才算改完。

## 结构

- `scripts/dump_images.sh`：设备端全部逻辑，单文件，不拆分。
- `scripts/pull_images.sh`：PC 端 adb pull + 校验，单文件。
- `tests/smoke_test.sh`：先 source 设备端脚本测其内部函数，再 source PC 端脚本测 `verify`；两者函数同名，顺序不能颠倒。CLI 行为用子进程测。
- `.github/workflows/release.yml`：打 tag 发布，先校验 tag == `VERSION`。

## 约束

- **不上传、不联网**：`scripts/` 下不得出现 `curl` / `api.github.com` / `uploads.github.com` / `GH_TOKEN`，测试里有守卫断言会拦。
- 不提交凭据，也不提交镜像：`*.img` 与 `android-images-*/` 已被 `.gitignore` 挡住。
- `jq` 是可选依赖：缺 jq 必须回退 `MANIFEST.txt`，不得让核心提取路径依赖 jq。
- 设备端跑在 Android toybox 上：只用 `dd` / `stat` / `cut` / `tr` / `od` 这类两边都有的命令，不依赖 GNU 专有选项。
- PC 端不得裸调 `adb`：走 `ADB_BIN`（`ADB` 环境变量 / `--adb`），因为很多机器 adb 不在 PATH。
- 部分分区失败必须非零退出（exit 5），不要在任何提前 return 前漏掉这个检查。
- 改版本号要同时改两个脚本的 `VERSION` 与 `RELEASE_NOTES.md`，否则 release workflow 会拒绝发布。
- 中文注释与输出是刻意的，保持。
