# AGENTS.md

Android 分区备份工具: 一个 bash 脚本负责提取与上传, 测试离线可跑.

## 命令

```sh
bash -n scripts/dump_and_upload.sh
shellcheck -x -s bash scripts/dump_and_upload.sh tests/smoke_test.sh
bash tests/smoke_test.sh
```

三条都过才算改完.

## 结构

- `scripts/dump_and_upload.sh`: 全部逻辑, 单文件, 不拆分.
- `tests/smoke_test.sh`: 以 `DU_SOURCE_ONLY=1` source 主脚本后直接调内部函数, 所以新增函数要在这里补断言.

## 约束

- 不提交凭据: token 只从 `GH_TOKEN` 读, 脚本里绝不出现 `ghp_` / `github_pat_` 字面量.
- 不提交镜像: `*.img` 与 `android-images-*` 属于 Release 资产, 已被 `.gitignore` 挡住.
- JSON 一律用 `jq` 构造, 不手拼字符串.
- 脚本跑在 Android toybox 上: 只用 `dd` / `stat` / `cut` / `tr` / `od` 这类两边都有的命令, 不依赖 GNU 专有选项.
- 中文注释与输出是刻意的, 保持.
