# AGENTS.md

Android 分区镜像备份工具：设备端单脚本提取，镜像直接落在脚本所在目录。**镜像只保存本地，脚本不联网。**

## 命令

```sh
bash -n scripts/dump_images.sh
shellcheck -x -s bash scripts/dump_images.sh tests/smoke_test.sh
bash tests/smoke_test.sh
```

三条都过才算改完。

## 结构

- `scripts/dump_images.sh`：全部逻辑，单文件，不拆分。
- `tests/smoke_test.sh`：source 设备端脚本测其内部函数；CLI 行为用子进程测。
- `.github/workflows/release.yml`：打 tag 发布，先校验 tag == `VERSION`。

## 约束

- **不上传、不联网**：`scripts/` 下不得出现 `curl` / `api.github.com` / `uploads.github.com` / `GH_TOKEN`。
- 不提交镜像：`*.img` 已被 `.gitignore` 挡住。
- 产物只有 `*.img`：落在脚本所在目录（`-d` 可覆盖），不生成清单、校验和或批次子目录。
- 设备端跑在 Android toybox 上：只用 `dd` / `stat` / `cut` / `tr` / `od` 这类两边都有的命令，不依赖 GNU 专有选项。
- 部分分区失败必须非零退出（exit 5），不要在任何提前 return 前漏掉这个检查。
- 改版本号要同时改脚本的 `VERSION` 与 `RELEASE_NOTES.md`，否则 release workflow 会拒绝发布。
- 中文注释与输出是刻意的，保持。
