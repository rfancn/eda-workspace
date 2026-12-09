# Changelog

本文件记录 EDA Workspace 的重要变更。

## [1.1.0] - 2026-12-09

### Added

- 新增策略配置层：`etc/eda.conf` 和 `etc/apps.d/*.conf`
- 新增 `lib/eda/config.sh`，命令启动时读取站点和应用策略
- 新增 `etc/profile.d/eda.sh` 和 `eda.csh`，统一设置 `PATH`、`MODULEPATH` 和 EDA 环境变量
- 新增 `eda-jobtop`，实时查看作业 CPU 和内存使用情况
- 新增 `install.sh`，支持 `--prefix`、`--dry-run`、`--with-profile`、`--force`
- 新增 `tests/run.sh` 和 GitHub Actions CI
- 新增 GUI 作业保护：`EDA_JOB_TYPE=gui` 时拒绝批处理提交
- 新增 `eda-log -d` 指定日志目录
- 新增 `eda-run` 输入校验：应用、队列、作业名、日志目录
- 新增 `eda-info` 版本、配置路径和软件根目录信息
- 新增 `eda-help` 中缺失的命令
- 新增权限、ownership、日志保留和 I/O 限制文档

### Changed

- Modulefile 只设置软件环境，默认策略移到 `etc/eda.conf` 和 `etc/apps.d`
- `modulefiles/lsf/10.1` 重命名为 `modulefiles/eda/base`
- 移除 Modulefile 中的 `module load lsf`，LSF 环境由站点登录环境初始化
- `eda-submit` 使用与 `eda-run` 一致的日志路径
- `eda-*` 统一 source `lib/eda/common.sh`
- `eda-info` 显示版本号

### Fixed

- 非法 `EDA_APP` 不会导致配置文件路径穿越
- C Shell 初始化文件重复 source 时不会产生重复路径

## [1.0.0] - 2026-12-09

### Added

- 初始版本：`eda-run`、`eda-interactive`、`eda-jobs`、`eda-log`、`eda-cancel`、`eda-history`、`eda-queue`、`eda-hosts`、`eda-info`、`eda-resources`、`eda-apps`、`eda-submit`、`eda-help`
- Modulefiles、用户指南和管理员指南
