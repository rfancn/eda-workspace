# Changelog

本文件记录 EDA Workspace 的重要变更。

## [Unreleased]

### Added

- Bash Tab 补全（`etc/completions/eda.bash`）：`eda-run` 第一个位置参数补齐 `etc/apps.d` 声明的命令（如 `spectre`、`simv`）与 PATH 命令，选项名及 `--profile`、`-q`（分别来自 `bapp -l`、`bqueues`）取值补全；`install.sh` 随包部署，交互 Bash 登录后自动加载

### Changed

- `eda-run` / `eda-interactive` 的 `--app` 选项更名为 `--profile`，明确其语义为覆盖 LSF application profile；不再接受旧名 `--app`
- `--profile` 未在 LSF 定义时，错误提示补充 `bapp -l` 查询可用 profile

## [1.2.0] - 2026-12-10

### Added

- 策略按提交命令名解析（`EDA_APP_COMMANDS`），修复混载 module 的 GUI 误拦与策略错位（`eda-run` / `eda-interactive` 命令模式；`eda-submit` 仍按 `EDA_APP` 上下文，见用户指南）
- `eda-run` 提交前预检：命令存在性、LSF profile 已定义
- 提交后回显 jobid 与下一步引导（`eda-log -f` / `eda-top` / `eda-cancel`）
- `--dry-run` 输出引号安全、可复制执行的完整 bsub 命令（命令桥）
- 命令参数单引号安全转义，含空格/引号参数不再被二次拆分
- `eda-interactive -- <cmd>` 命令模式，GUI 保护对命令生效
- 提交审计：`$EDA_LOG_DIR/.eda-submit.log`（best-effort，不阻塞提交）
- `site/` 站点定制层：`env.sh|csh` 全局环境 + `site/modulefiles` 同名遮蔽/扩展
- `etc/lsf/lsb.applications.eda` 内置 6 个 LSF profile；`install.sh` 默认幂等接入 `#INCLUDE`，也可 `install.sh lsf-apps` 单独执行
- `install.sh` 默认生成含 LSF 初始化的 `/etc/profile.d/eda.sh|csh`：提示输入 `LSF_ROOT` / `EDA_ROOT`，旧 `lsf.sh|csh` 备份停用；新增 `full|package|profile|lsf-apps` 子命令和 `--eda-root`、`--lsf-root`
- `eda-run` / `eda-interactive` 支持 module 自动加载：命令不在 `PATH` 时使用 `apps.d` 的 `EDA_DEFAULT_MODULE`；`--module` 显式覆盖，加载失败或应用不匹配时不提交
- `eda-apps` 显示每个应用的默认 module 与当前命令状态；`eda-info` / `eda-resources` 显示当前应用的默认 module
- `eda-resources` 内存显示改读 `bapp -l` 运行时值

### Changed

- 生成的 `/etc/profile.d/eda.sh|csh` 调整为先初始化 LSF 再 source 包内 EDA profile，`install.sh` 交互提示顺序同步为 `LSF_ROOT` → `EDA_ROOT`（`site/env` 可读取 LSF 变量）
- `eda-jobtop` 更名为 `eda-top`
- 配置优先级修复：apps.d 正确覆盖 eda.conf（先 apps.d 后 eda.conf）
- `eda-submit` 用户透传 `-app/-cwd/-J/-o/-e` 优先于注入项
- `eda-log` 本地日志命中时跳过 bjobs 查询
- install.sh：失败即报错退出、包属目录整体替换无残留、doc/tests 权限补全、site 骨架
- install.sh：`--prefix` 必须为绝对路径并规范化（折叠重复斜杠、拒绝 `.`/`..` 分量），`rm -rf` 仅作用于包属子目录
- LSF Application Profile 接入安全加固：异路径 `#INCLUDE` 报错交人工处理，`mktemp` 临时文件防符号链接，备份保留目标权限与属主（新建 644）
- `eda/base` 尊重 `EDA_ROOT` 环境变量（`--prefix` 安装不再被破坏）
- 公共库缺失明确报错；GUI/校验/日志目录逻辑收敛至 `common.sh`
- 公共库目录扁平化：`lib/eda/*` → `lib/*`（`common.sh`、`config.sh`、`profile.sh`、`version`）

### Removed

- `EDA_DEFAULT_MEM` 提示变量（内存真相在 LSF profile）

### Fixed

- 测试清理继承的 `EDA_*` 环境，开发者环境结果与 CI 一致
- admin-guide 交互式 CPU 变量名错误（`EDA_INTERACTIVE_NCPU`）
- `module` 是 shell 函数，脚本子进程不继承：`eda-apps` 在 `MODULESHOME` 可用时 source 官方 init 重建；`install.sh` 不再误报 module 未找到
- 软件 Modulefile 在 `EDA_SOFTWARE_ROOT` 未设置时回退 `/shared/cad`（Cadence/Synopsys 共用），不再依赖 `EDA_ROOT`

## [1.1.0] - 2026-12-09

### Added

- 新增策略配置层：`etc/eda.conf` 和 `etc/apps.d/*.conf`
- 新增 `lib/config.sh`，命令启动时读取站点和应用策略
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
- `eda-*` 统一 source `lib/common.sh`
- `eda-info` 显示版本号

### Fixed

- 非法 `EDA_APP` 不会导致配置文件路径穿越
- C Shell 初始化文件重复 source 时不会产生重复路径

## [1.0.0] - 2026-12-09

### Added

- 初始版本：`eda-run`、`eda-interactive`、`eda-jobs`、`eda-log`、`eda-cancel`、`eda-history`、`eda-queue`、`eda-hosts`、`eda-info`、`eda-resources`、`eda-apps`、`eda-submit`、`eda-help`
- Modulefiles、用户指南和管理员指南
