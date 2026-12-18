# Changelog

本文件记录 EDA Workspace 的重要变更。

## [Unreleased]

### Added

- root 手动初始化环境：`install.sh environment` 在本地快照目录生成 `/etc/profile.d/eda.d/load.sh` 与 `load.csh`，root 执行 `. /etc/profile.d/eda.d/load.sh`（C Shell 为 `source /etc/profile.d/eda.d/load.csh`）即可从本地快照加载 LSF + EDA 环境，root 登录仍默认跳过
- `eda-run` 按应用配置自动分派 GUI 应用：`EDA_JOB_TYPE=gui` 时在本地 ETX/X11 桌面启动（原 `eda-gui` 已合并并删除），自动解析应用/默认 module，`DISPLAY` 未设置时自动探测当前用户的 ETX 会话显示，`--dry-run` 打印本地启动计划；GUI 路径静默忽略 LSF 专有选项
- 新增 SimVision GUI 应用：`etc/apps.d/simvision.conf`（`EDA_JOB_TYPE=gui`）、`modulefiles/cadence/simvision/20.09.004` 与 LSF Application Profile `simvision`，可通过 `eda-run simvision` 启动
- IMC 纳入 vManager GUI 应用：`etc/apps.d/vmanager.conf` 的 `EDA_APP_COMMANDS` 增加 `imc`，`eda-run imc` 自动加载 `cadence/vmanager/22.09.001` 并在本地 ETX/X11 启动
- 站点 license 配置抽取到 `site/env.sh|csh`（Cadence / Synopsys / Mentor 厂商变量）
- 新增厂商级模块 `eda/vendor/{cadence,mentor,synopsys}`（合并 license 默认值与厂商通用环境），替代原 `eda/license/*`；Cadence 通用 `CDS_*` 变量从 `eda/base` 移入厂商模块，Virtuoso 专属 LSF 变量（`CDS_LSF_MODE`、`CDS_DEFAULT_QUEUE`、`CDS_DEFAULT_NCPUS`）移入 virtuoso modulefile
- Virtuoso ADE 仿真默认通过 Cadence 分布式处理 + LSF 提交到计算节点：新增 `site/cadence/cdssetup/.cdsenv` 与 `csfLookupConfig`（`hostMode=distributed`、`autoJobSubmit=t`、队列 `normal`、4 处理器、`remoteShell=ssh`），Virtuoso 模块设置 `LBS_BASE_SYSTEM=LBS_LSF`、`CDS_SITE`、`CDS_LOAD_ENV=CSF`
- `eda-log` 支持查看 Virtuoso/ADE 分布式作业日志：优先读取 `~/.adpState` 中 `lbsId` 对应的 `outFile`/`errFile`，未命中时查找 `adp_*.stdout` / `adp_*.stderr` 并通过 LSF job name 匹配，新增 `-e`（stderr）与 `--job-name` 选项；站点 `.cdsenv` 将 ADE `logsDir` 指向共享工程目录并启用 `logsInPsf`
- 基于最新 `modulefiles/` 补齐全部 EDA 应用：同步 Cadence/Synopsys/Mentor/ATEC 各版本 Modulefile，新增全部 29 个应用的 `etc/apps.d/<app>.conf`（默认 CPU=2、默认 module 与命令映射）及对应 LSF Application Profile
- 测试覆盖全部应用与 `EDA_APP_COMMANDS`：逐个验证 `eda-apps` / `eda-info` / `eda-resources` / `eda-run` / `eda-interactive`（含 GUI 拦截、自动加载 module、--module 覆盖）及 modulefile 软件根目录回退
- `install.sh add-firewall-rules` / `remove-firewall-rules`：按当前节点角色（master / client / compute，交互式选择）配置或移除 firewalld rich rules；优先从 `lsf.conf` 与 `lsf.cluster.*` 解析节点和端口信息，缺失时交互式提示输入；支持 `--dry-run`，幂等增删并按需放行 LIM/RES/sbatchd/查询端口、RES 动态端口及 NIOS 端口
- Bash Tab 补全（`etc/completions/eda.bash`）：`eda-run` 第一个位置参数补齐 `etc/apps.d` 声明的命令（如 `spectre`、`simv`）与 PATH 命令，选项名及 `--profile`、`--queue`（分别来自 `bapp -l`、`bqueues`）取值补全；`install.sh` 随包部署，交互 Bash 登录后自动加载
- C Shell（tcsh）Tab 补全（`etc/completions/eda.tcsh` + `eda-complete.bash`）：复用 Bash 补全逻辑，支持 `eda-run` 命令位、选项名、`--profile` / `--queue` 取值与命令后文件名回退；交互 tcsh 登录后自动加载，原生 bsd-csh 不支持 `complete` 时自动跳过
- `eda-run` / `eda-interactive` 新增 `--memory N`（单位为 G，只填数字如 `8`；按 1G = 1000MB 换算为 `bsub -R "rusage[mem=8000]"`）覆盖 Application Profile 默认内存请求

### Changed

- `eda-interactive --` 命令模式对命令映射到的 GUI 应用在自动加载 module 前提前拦截，错误提示引导使用 `eda-run`；`eda-submit` 同样拦截 GUI 应用上下文
- `EDA_JOB_TYPE` 环境变量不再覆盖应用配置的作业类型：`eda-run` 始终按解析应用的配置分派 GUI 本地启动或 LSF 批处理
- Bash/tcsh 补全：`eda-run` 同时补全批处理与 GUI 应用命令；移除 `eda-gui` 补全
- `eda-run` / `eda-interactive` 选项统一为自解释长选项，去掉 bsub 风格短选项 `-n` / `-q` / `-J` / `-o` / `-m`；`--name` 改为 `--job-name`、`--log` 改为 `--log-dir`、`--app` 改为 `--profile`（对用户统一使用 profile 概念，不暴露 LSF 命名）
- `--profile` 未定义时，错误提示补充 `bapp -l` 查询可用 profile

### Fixed

- Virtuoso 模块在未加载 MMSIM/Spectre 时自动加载默认 Spectre（`cadence/spectre/20.10.073-isr1`），修复 ADE 仿真报 `spectre executable is not found in PATH`
- 防火墙 rich rule 源地址网段由 `/32` 改为 `/24`（覆盖同网段节点）
- `etc/apps.d` 默认 module 统一指向实际存在的版本（Spectre 20.10.073-isr1、VCS T-2022.06、Verdi N-2017.12-SP2、Virtuoso IC06.18.140），修复自动加载与 `eda-apps` 默认版本失效
- `modulefiles/eda/base` 软件根目录回退改为 `/shared/cad`，所有软件 Modulefile 同步修正，避免指向不存在的 `/shared/eda/software`
- `synopsys/vcs-mx/n-2017.12-sp2` 的 `EDA_APP` 改为 `vcs`，与 vcs/simv 命令策略一致，避免 `--module` 加载时应用不匹配
- LSF Application Profile 移除 LSF 10.1 不支持的 `QUEUE` 关键字，`badmin reconfig` 不再产生 bad keyword 告警
- `eda-apps` 的 `module avail` 覆盖 cadence/synopsys/mentor/atec 全部软件类别
- `install.sh add/remove-firewall-rules` 在显式 `LSF_ENVDIR` 指向不存在目录时不再回退 `/opt/lsf/conf`，避免误用宿主机 LSF 配置
- 测试用例隔离登录环境（`env -i`），避免真实集群导出的 `module` 函数与继承的 `MODULEPATH` 影响结果
- `eda-run` / `eda-interactive` 改为在 module 加载后按最终 `EDA_APP` 加载应用配置，`--module` 显式指定的 module 策略不再被忽略
- `eda-run --dry-run` 不再创建日志目录；末行命令词使用解析后的绝对路径，可直接复制到未加载 module 的 shell 执行
- profile 预检与 `eda-resources` 改为完整名称精确匹配，`spectre` 不再误命中 `spectre.highmem` / `spectre-old`
- `eda-run` / `eda-interactive` 在命令查找与 module 加载前校验用户传入的 `--cpu` / `--queue` / `--profile` / `--memory`
- `eda-info` 在 `MODULESHOME` 可用时重建 `module` 函数以显示已加载模块
- `install.sh lsf-apps` 不再把被注释的 `##INCLUDE` / `# #INCLUDE` 视为已安装
- C Shell profile 的 PATH 判断锚定分隔符，避免后缀路径误判；含空格 PATH 不再触发表达式错误
- 修正 CI ShellCheck 路径（`lib/eda/*.sh` → `lib/*.sh`）与过时的 `install.sh --with-lsf-apps` / `--with-profile` 提示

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
