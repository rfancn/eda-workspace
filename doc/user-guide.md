# EDA Workspace 用户指南

本指南面向使用 LSF 集群运行 Cadence / Synopsys EDA 软件的工程师。

## 1. 环境准备

LSF 环境变量由登录环境初始化（管理员可用 `install.sh` 或 `install.sh environment` 生成包含 EDA 与 LSF 初始化的 `/etc/profile.d/eda.sh|csh`）。加载软件前先确认：

```sh
command -v bsub
```

如果 `module avail` 看不到 cadence / synopsys，确认登录环境是否已加载 `/etc/profile.d/eda.sh`（Bash）或 `eda.csh`（C Shell），或联系管理员检查 `/etc/profile.d/` 配置。

登录后加载项目所需的软件版本：

```sh
module load cadence/spectre/20.10.073-isr1
```

也可以不手动加载：`eda-run` / `eda-interactive --` 发现命令不在 `PATH` 时，会自动加载 `etc/apps.d/<app>.conf` 里的 `EDA_DEFAULT_MODULE`。已手动加载的版本优先；需要指定其他版本时用 `--module`。

确认当前 EDA 环境：

```sh
eda-info
```

`eda-info` 会显示当前 EDA 应用、该应用的默认 module、LSF Application Profile、默认 CPU、内存策略指针、日志目录，以及 LSF 和 Module 的加载状态。

## 2. 命令一览

### 2.1 核心命令

| 命令 | 功能 | 对应 LSF |
| --- | --- | --- |
| `eda-run` | 提交批处理作业；GUI 应用自动在本地 ETX/X11 桌面启动 | `bsub` / 本地进程 |
| `eda-interactive` | 申请交互式计算资源 | `bsub -Is` |
| `eda-jobs` | 查看自己的作业 | `bjobs` |
| `eda-log` | 查看作业日志 | `bpeek` / 日志文件 |
| `eda-cancel` | 取消作业 | `bkill` |
| `eda-history` | 查看历史作业 | `bhist` |
| `eda-queue` | 查看可用队列 | `bqueues` |
| `eda-hosts` | 查看计算节点 | `bhosts` |
| `eda-info` | 查看当前 EDA 环境（含默认 module） | 自定义 |
| `eda-help` | 查看使用帮助 | 自定义 |

### 2.2 扩展命令

| 命令 | 功能 |
| --- | --- |
| `eda-resources` | 查看 CPU、内存等资源策略（含默认 module） |
| `eda-apps` | 查看可用 EDA 软件、默认 module 与当前加载状态 |
| `eda-top` | 实时查看作业资源使用情况 |
| `eda-submit` | 提交自定义作业脚本 |

## 3. 提交批处理作业

```sh
eda-run [options] command [arguments...]
```

| 参数 | 含义 | 默认值 |
| --- | --- | --- |
| `--cpu` | CPU 数量 | `etc/apps.d` 中的默认值 |
| `--queue` | 队列 | Application Profile |
| `--job-name` | 作业名称 | 自动识别 |
| `--log-dir` | 日志目录 | `EDA_LOG_DIR`（默认 `logs`） |
| `--profile` | 覆盖 Application Profile | 命令对应应用的默认 Profile |
| `--memory` | 内存大小，单位 G（只填数字，如 `8`；内部换算为 `bsub -R "rusage[mem=8000]"`） | Application Profile 的 `RES_REQ` |
| `--module` | 本次提交使用的 module（总是加载） | 命令缺失时用 `EDA_DEFAULT_MODULE` |
| `--dry-run` | 只显示提交命令 | 关闭 |
| `--help` | 帮助 | — |

### 需要 wrapper 未覆盖的 bsub 参数时

`--dry-run` 末行输出完整、引号安全、可直接复制执行的 bsub 命令。
复制该行、**在最后一个词（命令）之前插入**所需 bsub 选项（如 `-W 24:00`、
`-R "rusage[mem=8000]"`）后直接执行，profile、日志命名、工作目录等约定全部保留。
bsub 语法为 `bsub [options] command [args...]`，在行尾追加选项会被并入命令串：

```sh
eda-run --dry-run --cpu 16 spectre input.scs
# 复制末行 bsub ... 在命令词之前插入选项后执行
```

含空格/引号的命令参数会被安全转义，dry-run 显示与实际提交一致。
末行命令部分以单个 shell 词输出（视觉上为二次转义），仅保证 sh/bash 粘贴执行。

注意：复制末行直接执行会绕过 wrapper 的命令 / profile 预检与提交审计；需要这些保障时仍应通过 `eda-run` 提交。

常用示例：

```sh
# 使用默认资源提交 Spectre 仿真（未加载时自动使用 apps.d 默认 module）
eda-run spectre input.scs

# 增加 CPU 数量
eda-run --cpu 16 spectre input.scs

# 指定有意义的作业名称
eda-run --job-name chip_top_corner_ss spectre input.scs

# 本次使用指定版本的 module
eda-run --module cadence/spectre/20.10.073-isr1 spectre input.scs

# 只检查最终的 bsub 参数，不实际提交（同时显示 Module 与 Command 路径）
eda-run --dry-run spectre input.scs
```

需要特殊资源档位时，可用 `--profile` 临时覆盖 Application Profile（默认值由命令对应的 `apps.d` 策略决定；`--queue` 同理）：

```sh
# 用高内存 profile 提交 Spectre
eda-run --profile spectre_highmem spectre input.scs

# 临时指定内存大小，单位 G（8 表示 8G，写入 bsub -R "rusage[mem=8000]"）
eda-run --memory 8 spectre input.scs
```

`bapp -l` 可查看集群可用的 Application Profile。

说明：

- `--cpu` 控制 CPU 插槽数量，与应用 Profile 中的资源需求是不同维度。
- 内存、License、节点约束默认由 Application Profile 统一管理；需要覆盖内存时使用 `--memory N`，单位为 G，只填数字（如 `--memory 8` 表示 8G，内部按 1G = 1000MB 换算为 `-R "rusage[mem=8000]"`），不建议手写复杂 `-R` 表达式。
- 未指定作业名时，使用命令的 basename 作为作业名。
- 默认 CPU、LSF Profile、日志目录等来自 `etc/eda.conf` 和 `etc/apps.d`，修改后对下一次命令生效，不需要重新 `module load`。
- 策略按提交的命令名解析（`etc/apps.d/*.conf` 中的 `EDA_APP_COMMANDS`），例如 `spectre`、`vcs`、`simv`、`verdi`、`virtuoso`、`innovus`、`dc_shell`、`calibre` 等；完整列表可用 `eda-apps` 查看。解析不到时回退到当前 module 的 `EDA_APP`，再回退到 `generic`。对 `eda-run` 和 `eda-interactive --` 命令模式，不同 module 混载不会再误拦或错用策略。
- 命令不在 `PATH` 时，`eda-run` / `eda-interactive --` 会先尝试加载应用的 `EDA_DEFAULT_MODULE`；加载后再次校验命令，失败则不提交。用户已加载的版本优先；`--module` 指定时总是加载。
- 提交前会预检（`bapp` 可用时）：命令仍不可用，或 Application Profile 未定义时，当场报错并给出 `module load` / `--module` / 管理员部署提示，不会把错误留到计算节点。`--dry-run` 仅跳过 profile 预检（无需 `bapp`）；仍会在 wrapper 子进程内加载 module 以便显示真实 `Command` 路径。
- 提交成功且从 bsub 输出中提取到 jobid 时，回显 `Next steps`（`eda-log -f` / `eda-top` / `eda-cancel`），退出码透传。LSF 的 `-o`/`-e` 日志在作业结束后才拷回共享目录；作业运行中请用 `eda-log -f`（底层 `bpeek`）查看实时输出。
- `eda-run` / `eda-submit` 捕获 bsub 的 stdout 和 stderr 后统一回显到 **stdout**，`Next steps` 也在 stdout；脚本若解析 stdout 需知悉这一流语义。
- 本期不支持作业数组；需要回归数组时请直接使用 `bsub -J "name[1-100]"`。
- Virtuoso、Verdi 等 GUI 应用（`EDA_JOB_TYPE=gui`）直接使用 `eda-run <command>` 在本地 ETX/X11 桌面启动（参见 §4.1）；`eda-submit` 会拒绝 GUI 应用上下文，`eda-interactive --` 会拦截 GUI 命令。
- 内存请求默认由 Application Profile 的 `RES_REQ` 管理；`--memory N` 会按 G 为单位（只填数字，1G = 1000MB）换算后追加 `-R "rusage[mem=...]"` 覆盖该默认值（例：`--memory 8` → `rusage[mem=8000]`）。`--module` 用于加载软件 module，与内存无关。
- 交互式 Bash 登录后自动启用 Tab 补全：命令位置补齐 `etc/apps.d` 声明的命令（如 `spectre`、`simv`）及 PATH 命令，选项名与 `--profile` / `--queue` 取值分别从 `bapp -l` / `bqueues` 补齐；`install.sh` 的子命令（`full`、`package`、`environment`、`lsf-apps`、`add-firewall-rules`、`remove-firewall-rules`）与选项也支持补齐。非登录 shell 可手动 `. "$EDA_ROOT/etc/completions/eda.bash"`。
- C Shell 用户需使用 tcsh（原生 bsd-csh 不支持可编程补全）：交互式 tcsh 登录后自动加载 `etc/completions/eda.tcsh`，补全行为与 Bash 一致；非登录 shell 可手动 `source "$EDA_ROOT/etc/completions/eda.tcsh"`。

## 4. 交互式计算

```sh
eda-interactive [options]
```

| 参数 | 含义 | 默认值 |
| --- | --- | --- |
| `--cpu` | CPU 数量 | `etc/eda.conf`（默认 2） |
| `--queue` | 队列 | `etc/eda.conf`（默认 `interactive`） |
| `--profile` | 覆盖 Application Profile | 命令模式：解析后应用的 `EDA_LSF_APP`；Shell 模式：交互默认（`generic`） |
| `--memory` | 内存大小，单位 G（只填数字，如 `8`） | Application Profile 的 `RES_REQ` |
| `--module` | 启动前加载的 module | 命令模式：命令缺失时用 `EDA_DEFAULT_MODULE`；Shell 模式：默认不加载 |

示例：

```sh
eda-interactive
eda-interactive --cpu 8

# 申请资源后直接运行命令（命令模式，未加载时自动使用默认 module）
eda-interactive --cpu 8 -- ./simv +args

# Shell 模式启动前加载指定 module
eda-interactive --module cadence/spectre/20.10.073-isr1
```

默认 Application Profile：命令模式取解析后应用的 `EDA_LSF_APP`（如 `simv`→`vcs`），Shell 模式取 `etc/eda.conf` 的交互默认（默认 `generic`）。可用 `--profile` 临时覆盖，与 `eda-run --profile` 语义相同。

不带 `--` 时申请一个交互式 Shell；`--` 后的命令会在分配到的资源上执行，输出直接回到终端，退出码透传。命令缺失时按命令名解析应用并自动加载默认 module；Shell 模式没有命令可推断应用，只在显式 `--module` 时加载。

直接跟位置参数而不使用 `--` 会报 `Unexpected argument` 并提示改用 `--`。

`eda-interactive` 只是申请交互式资源，不等于 ETX 图形桌面。Virtuoso、Verdi、vManager（含 IMC）、WaveView、SimVision 等 GUI 应用应使用 `eda-run` 在 ETX 桌面中启动（见 §4.1）。交互式作业不写提交审计，也不回显 `Next steps`。

### 4.1 本地 GUI 应用（eda-run）

`eda-run` 按应用配置（`etc/apps.d/<app>.conf` 的默认 `EDA_JOB_TYPE`）自动分派：`gui` 应用在本地 ETX/X11 图形桌面启动，**不经过 LSF**，其余应用走 LSF 批处理：

```sh
eda-run virtuoso
eda-run verdi &
eda-run vmanager -gui
eda-run imc
eda-run simvision
eda-run --module synopsys/verdi/n-2017.12-sp2 verdi
eda-run --dry-run virtuoso
```

GUI 路径参数：

| 参数 | 含义 | 默认值 |
| --- | --- | --- |
| `--module` | 启动前加载的 module（总是加载并优先） | 命令缺失时使用 `etc/apps.d/<app>.conf` 的 `EDA_DEFAULT_MODULE` |
| `--dry-run` | 打印本地启动计划（应用、module、命令、DISPLAY、exec 行），不实际启动 | — |
| `--help` | 帮助 | — |

行为说明：

- GUI 应用（当前为 `virtuoso`、`verdi`、`vmanager`、`wv`、`simvision`，其中 `vmanager` 模块同时提供 `imc` 命令）由应用配置自动识别并本地启动；分派不受 `EDA_JOB_TYPE` 环境变量覆盖影响，无需用户区分命令。
- LSF 专有选项（`--cpu`、`--queue`、`--job-name`、`--log-dir`、`--profile`、`--memory`）在 GUI 路径下静默忽略。
- 命令不在 `PATH` 时自动加载 `apps.d` 的默认 module；已加载版本优先，`--module` 可覆盖。
- `DISPLAY` 已设置时直接使用；未设置时自动探测当前用户正在运行的 ETX 会话显示（如 `:2`）并导出 `DISPLAY`；两者都没有时报错并提示在 ETX 桌面终端中运行或使用 SSH X11 转发。
- 直接 `exec` 目标命令，参数原样透传；需要终端立即返回时在命令后加 `&`。
- 输出 `Module:` / `Command:` / 自动探测的 `DISPLAY:` 到 stderr，不污染应用标准输出。
- Bash 与 tcsh 补全：`eda-run` 同时补全批处理与 GUI 应用命令。

### 4.2 Virtuoso ADE 仿真自动提交到计算节点

Virtuoso GUI 本身仍运行在登录节点的 ETX/X11 桌面；ADE 中触发的仿真默认通过 Cadence 分布式处理（DP）调用 LSF 提交到计算节点，用户点击 Run 即可，无需在 ADE 界面手动切换 Host Mode 或填写 Job Submit 表单。

#### 站点配置文件

| 文件 | 作用 |
| --- | --- |
| `site/cadence/cdssetup/.cdsenv` | ADE（`asimenv`）站点默认环境值 |
| `site/cadence/cdssetup/csfLookupConfig` | 告诉 Cadence 通过 CSF 机制查找 `.cdsenv`（内容为 `INCLUDE .cdsenv`） |

`site/cadence/cdssetup/.cdsenv` 默认内容（格式为 `tool[.section] varName type value`，4 列）：

```text
asimenv.startup hostMode string "distributed"
asimenv.distributed autoJobSubmit boolean t
asimenv.distributed queueName string "normal"
asimenv.distributed lsfNoOfProcessors string "4"
asimenv.distributed selectLsfNoOfProcessors boolean t
asimenv.distributed remoteShell string "ssh"
asimenv.distributed logsDir string "."
asimenv.distributed logsInPsf boolean t
```

| 配置项 | 含义 |
| --- | --- |
| `hostMode=distributed` | ADE 默认进入分布式处理模式，不在登录节点本地仿真 |
| `autoJobSubmit=t` | 点击 Run 时自动提交，不弹出 Job Submit 表单 |
| `queueName=normal` | 提交到 LSF `normal` 队列（当前集群没有 `eda_virtuoso` 队列） |
| `lsfNoOfProcessors=4` + `selectLsfNoOfProcessors=t` | 默认申请 4 个并行处理器 |
| `remoteShell=ssh` | 远程连接使用 SSH（节点未安装 `rsh`） |
| `logsDir=.` | ADE DP 作业日志写到共享的当前工程目录（`adp_*.stdout/.stderr`） |
| `logsInPsf=t` | 同时把 stdout/stderr 日志保存到仿真结果 psf 目录 |

如果站点新建了专用 LSF 队列（例如 `eda_virtuoso`），只需修改 `queueName` 的值并同步到 `/shared/eda/site/cadence/cdssetup/.cdsenv`，无需修改 modulefile。

#### 环境变量与加载流程

Virtuoso module（`cadence/virtuoso/ic06.18.140`）自动设置：

| 环境变量 | 值 | 作用 |
| --- | --- | --- |
| `LBS_BASE_SYSTEM` | `LBS_LSF` | 指定 ADE 分布式处理使用 LSF 后端 |
| `CDS_SITE` | `$EDA_ROOT/site/cadence` | Cadence 站点配置根目录 |
| `CDS_LOAD_ENV` | `CSF` | 通过 CSF 机制查找 `.cdsenv` |

加载顺序：

```text
启动 Virtuoso
  → CDS_SITE 指向 /shared/eda/site/cadence
  → CDS_LOAD_ENV=CSF 启用 CSF 查找
  → 找到 $CDS_SITE/cdssetup/csfLookupConfig（INCLUDE .cdsenv）
  → 加载 $CDS_SITE/cdssetup/.cdsenv 的站点默认值
  → LBS_BASE_SYSTEM=LBS_LSF 使 ADE DP 使用 LSF
  → 点击 Run 时通过 bsub 提交到计算节点
```

#### 使用与检查

启动方式保持不变：

```sh
eda-run virtuoso
# 或
module load cadence/virtuoso/ic06.18.140
virtuoso &
```

- 已经打开的 Virtuoso 需重启，新的 module 环境变量和 `.cdsenv` 才会生效。
- 提交后在终端可用 `eda-jobs` 或 `bjobs` 查看 LSF 作业；作业输出和仿真结果位于共享工作目录（如 `/shared/workspace` 或用户的 NFS 主目录），计算节点需可访问同一目录。
- ADE DP 作业日志为工程目录下的 `adp_*.stdout` / `adp_*.stderr`，可用 `eda-log <JOBID>` 查看 stdout（自动通过 LSF 作业名匹配），`eda-log -e <JOBID>` 查看 stderr；`eda-log -f <JOBID>` 跟踪日志，`--job-name NAME` 可在 LSF 历史已清理时显式指定 ADE 作业名。
- 可在 CIW 中执行 `envGetVal("asimenv.startup" "hostMode")` 确认值为 `distributed`，执行 `envGetVal("asimenv.distributed" "autoJobSubmit")` 确认值为 `t`。
- 个人 `~/.cdsenv` 按 Cadence 原生优先级覆盖站点默认值；需要临时调整时也可在 Virtuoso 的 Options – Cdsenv Editor 中修改。

`eda-interactive` 同样支持 `--memory N`（单位 G，只填数字，如 `--memory 8` 表示 8G）覆盖 Application Profile 的默认内存请求。`--module` 用于加载软件 module，与内存无关。

## 5. 查看与管理作业

```sh
# 查看自己的作业
eda-jobs

# 查看作业详情
eda-jobs -l 12345

# 持续查看运行中作业的输出
eda-log -f 12345

# 查看已结束作业的日志文件
eda-log 12345

# 查看错误日志
eda-log -e 12345

# 指定日志目录
eda-log -d /path/to/logs 12345

# Virtuoso/ADE 分布式作业：按 ADE 作业名匹配 adp_*.stdout/.stderr
eda-log --job-name job001 12345

# 取消一个或多个作业
eda-cancel 12345
eda-cancel 12345 12346 12347

# 查看历史作业
eda-history
eda-history -l 12345

# 查看队列和节点
eda-queue
eda-queue -l normal
eda-hosts
eda-hosts -l
```

`eda-log` 在本地日志已命中且未指定 `-f` 时，直接读取文件快照，不访问 LSF，速度快且不依赖 `bjobs`。查看运行中作业的实时输出请用 `eda-log -f`（底层 `bpeek -f`）。LSF 的 `-o`/`-e` 日志只在作业结束后拷回，运行期间以 `bpeek` 为准。

对于 Virtuoso/ADE 分布式处理提交的作业，`eda-log` 找不到 `$LOG_DIR/*.<JOBID>.out` 时会优先读取 `~/.adpState` 中该 LSF 作业（`lbsId`）记录的 `outFile` / `errFile` 精确路径；未命中时继续在 `$LOG_DIR` 和当前目录查找 Cadence 生成的 `adp_*.stdout` / `adp_*.stderr`，并通过 `bjobs -o job_name <JOBID>` 的作业名匹配对应文件。`-e` 选择 stderr，`-f` 使用 `tail -f` 跟踪，`--job-name NAME` 可显式指定 ADE 作业名。站点 `.cdsenv` 已把 `logsDir` 设为 `"."`，因此新提交的 ADE 日志位于启动 Virtuoso 的工程目录。

`eda-cancel` 必须显式指定作业 ID，不提供不带参数的全量取消，避免误操作。

### 5.1 实时查看作业资源

`eda-top` 使用 LSF 自带的作业资源统计，无需登录计算节点：

```sh
# 查看当前用户所有未完成作业
eda-top

# 只查看指定作业
eda-top 12345

# 每 2 秒刷新，类似 top
eda-top -f

# 每 5 秒采样，共刷新 3 次
eda-top -i 5 -n 3
```

输出示例：

```text
EDA Job Resource Monitor
User: fanyu

JOBID   JOB_NAME             USER       STAT   HOST               CPU_REQ  CPU_USED  MEM_REQ   MEM_USED   ELAPSED
12345   spectre_ss           fanyu      RUN    cn01                      8      785%      16GB      11.2GB  01:23:45
12346   spectre_ff           fanyu      RUN    cn02                      8      320%      16GB       5.6GB  00:45:12
12347   vcs_compile          fanyu      RUN    cn03                      4       95%       8GB       2.1GB  00:12:03

Total Running Jobs: 3
Total Requested CPU: 20
Total Requested MEM: 40GB
```

说明：

- `CPU_USED` 是两次采样之间 `cpu_used` 的增量除以实际经过时间得到的百分比。`785%` 表示约使用了 7.85 个 CPU 核心。
  注意：`cpu_used` 由 LSF 按资源上报周期更新（基础版 LSF 10.1.0.0 约 30 秒，已在真实集群验证），
  采样间隔小于上报周期时会显示 `0%` 或 `-`；观察基础版集群建议 `eda-top -f -i 30`。
- `CPU_REQ` 取自作业请求的 slot 数量；基础版 LSF 10.1.0.0 自动回退 LEGACY 格式时取已分配槽位（`nalloc_slot`）。
- `MEM_REQ` 取自 LSF 的 `memlimit` 或 `rusage[mem=...]`。其含义是每槽还是整作业，取决于集群的 `RESOURCE_RESERVE_PER_SLOT` 配置。
- `MEM_USED` 是作业当前常驻内存使用量。
- 只显示当前用户的未完成作业；`PEND` 作业的 `CPU_USED` / `MEM_USED` 显示为 `-`。
- 当前版本不显示 I/O。LSF 的 `bjobs` 不提供单作业 I/O 统计；如需 I/O，需要在执行节点上用 `pidstat -d` 或 `/proc/<pid>/io` 采集，并要求提交节点能 SSH 到执行节点。该扩展当前未实现。

## 6. 工程目录与日志

建议将作业日志放在工程目录内，而不是 `/tmp` 或计算节点本地磁盘：

```text
/shared/workspace/zhangsan/project01/
├── input/
│   └── input.scs
├── scripts/
│   └── run.sh
├── logs/
│   ├── spectre.12345.out
│   └── spectre.12345.err
└── results/
```

使用流程：

```sh
cd /shared/workspace/zhangsan/project01
module load cadence/spectre/20.10.073-isr1
eda-run spectre input/input.scs
eda-jobs
eda-log 12345
```

优点：

- 日志与工程文件在一起，作业结束后仍可查看。
- 计算节点故障不会导致共享存储上的日志丢失。
- 工程师不需要知道作业实际运行在哪台计算节点。

使用有意义的 Job Name 可以让日志更清晰：

```sh
eda-run --job-name chip_top_corner_ss spectre input.scs
# logs/chip_top_corner_ss.12345.out
# logs/chip_top_corner_ss.12345.err
```

## 7. 查看可用软件与资源

```sh
# 查看默认 module、当前加载状态与 cadence / synopsys 可用版本
eda-apps

# 查看当前默认资源配置
eda-resources
```

`eda-apps` 示例输出：

```text
EDA applications and default modules:
  APP        COMMANDS         DEFAULT MODULE                   STATUS
  spectre    spectre          cadence/spectre/23.1             /shared/.../bin/spectre
  vcs        vcs simv         synopsys/vcs/2024.09             not in PATH (auto-load)
  ...

Available modules:
...
```

`STATUS` 显示当前应用命令在本机的路径；`not in PATH (auto-load)` 表示提交时会自动加载默认 module。已加载的 module 名称可用 `module list` 或 `eda-info` 查看。

`eda-resources` 示例输出：

```text
EDA Application : spectre
Default Module  : cadence/spectre/23.1
LSF Profile     : spectre
Default CPU     : 8
Job Type        : batch
Memory Policy   : rusage[mem=2000] (live from bapp)
```

`EDA Application` 来自 module 或用户环境的 `EDA_APP`；`Default Module` 来自该应用的 `etc/apps.d` 配置；`LSF Profile` 与 `Job Type` 来自 `etc/apps.d` / `etc/eda.conf`；`Default CPU` 来自两层配置或脚本内置默认值。用户可以用环境变量或命令行参数覆盖。

`Memory Policy` 直接读取 `bapp -l <profile>` 的 `RES_REQ` 实时值。LSF 未加载或 `bapp` 不可用时，显示 profile 指针（`Managed by LSF profile ...`），不会猜测默认内存；实际内存始终由 LSF Application Profile 管理。

## 8. 提交已有作业脚本

如果任务需要提前准备 Shell 脚本，可以使用：

```sh
eda-submit JOB_SCRIPT [bsub options...]
```

示例：

```sh
eda-submit run_simulation.sh
eda-submit run_simulation.sh -n 16
```

提交后日志写入 `$EDA_LOG_DIR/<脚本名>.<JOBID>.out/err`，可直接用 `eda-log JOBID` 查看。相对的日志目录会在提交前解析为绝对路径，因此即使用户透传 `-cwd` 覆盖工作目录，日志也不会脱离 `eda-log` 的搜索范围。

用户透传的 `-app`、`-cwd`、`-J`、`-o`、`-e` 优先于 wrapper 自动注入的对应选项（检测到冲突时不注入默认项）。

`eda-submit` 提交的是脚本文件，没有命令名可供解析，仍使用当前 module 上下文的 `EDA_APP`。混载 module 导致 GUI 误拦时，先 `module unload` 无关 module，或设置 `EDA_JOB_TYPE=batch` 覆盖；透传 `-app` 不会解除 GUI 保护。

脚本内部应使用计算节点可访问的绝对路径，不能依赖提交终端的临时目录。

### 8.1 提交审计

`eda-run` 和 `eda-submit` 在提交成功后向 `$EDA_LOG_DIR/.eda-submit.log`（默认 `logs/.eda-submit.log`）追加一行。审计是 best-effort：写入失败不会阻塞或改变提交结果。

```text
时间|用户|cwd|app|ncpu|queue|jobid|命令
```

- 仅记录成功提交，失败提交不写。
- 命令中的换行/回车清洗为空格；命令本身可以包含 `|`，解析时把第 8 字段起的余下全部内容作为命令。
- `cwd`、`app` 中的换行/回车/竖线清洗为空格；`app` 字段是 LSF Application Profile，不是 `EDA_APP` 应用名。
- `eda-submit` 的 `ncpu`/`queue` 恒为 `-` 占位，因为脚本透传的 bsub 参数无法可靠解析。
- 用户透传 `-app`/`-cwd` 时，审计记录用户实际生效的值。
- `eda-run` 的命令字段是单个引号化命令串；`eda-submit` 的命令字段是脚本路径加实际 bsub 参数。

## 9. Shell 兼容性

所有 `eda-*` 命令都是 POSIX Shell 可执行文件，不依赖 `.bashrc` 或 Bash 函数，因此 Bash、C Shell 与 ETX 会话中均可直接使用：

```sh
module load cadence/spectre/20.10.073-isr1
eda-run spectre input.scs
```

C Shell 中同样执行：

```csh
module load cadence/spectre/20.10.073-isr1
eda-run spectre input.scs
```

## 10. 常见问题

### LSF 环境变量未加载

请确认登录脚本已初始化 LSF（管理员可用 `install.sh` 或 `install.sh environment` 生成合并脚本），再确认 `bsub` 可用：

```sh
command -v bsub
```

确认后查看当前 EDA 环境：

```sh
eda-info
```

### module avail 看不到 cadence / synopsys

检查 `MODULEPATH`：

```sh
echo "$MODULEPATH"
```

应包含 `/shared/eda/modulefiles`。如果没有，确认登录脚本是否加载了 `/etc/profile.d/eda.sh`（Bash）或 `eda.csh`（C Shell），或联系管理员检查 `/etc/profile.d/` 配置。

### 找不到日志

`eda-log` 默认在当前目录的 `logs/` 下查找 `*.<JOBID>.out`，并会在 `$LOG_DIR` 和当前目录查找 `adp_*.stdout` / `adp_*.stderr`。如果提交时使用了 `-o`，请进入对应目录，或用 `eda-log -d DIR JOBID` 指定日志目录，或设置相同的 `EDA_LOG_DIR`。Virtuoso ADE 作业若无法通过 LSF 作业名匹配，可用 `eda-log --job-name <ADE作业名> JOBID` 或进入启动 Virtuoso 的工程目录执行；需要查看 stderr 时加 `-e`。

### 想确认实际提交参数

使用 `--dry-run`：

```sh
eda-run --dry-run --cpu 16 spectre input.scs
```