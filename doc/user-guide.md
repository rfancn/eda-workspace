# EDA Workspace 用户指南

本指南面向使用 LSF 集群运行 Cadence / Synopsys EDA 软件的工程师。

## 1. 环境准备

LSF 环境变量应由站点的登录环境初始化。加载软件前先确认：

```sh
command -v bsub
```

如果 `module avail` 看不到 cadence / synopsys，确认登录环境是否已加载 `/shared/eda/etc/profile.d/eda.sh`（Bash）或 `eda.csh`（C Shell），或联系管理员检查 `/etc/profile.d/` 配置。

登录后加载项目所需的软件版本：

```sh
module load cadence/spectre/23.1
```

确认当前 EDA 环境：

```sh
eda-info
```

`eda-info` 会显示当前 EDA 应用、LSF Application Profile、默认 CPU / 内存、日志目录，以及 LSF 和 Module 的加载状态。

## 2. 命令一览

### 2.1 核心命令

| 命令 | 功能 | 对应 LSF |
| --- | --- | --- |
| `eda-run` | 提交批处理作业 | `bsub` |
| `eda-interactive` | 申请交互式计算资源 | `bsub -Is` |
| `eda-jobs` | 查看自己的作业 | `bjobs` |
| `eda-log` | 查看作业日志 | `bpeek` / 日志文件 |
| `eda-cancel` | 取消作业 | `bkill` |
| `eda-history` | 查看历史作业 | `bhist` |
| `eda-queue` | 查看可用队列 | `bqueues` |
| `eda-hosts` | 查看计算节点 | `bhosts` |
| `eda-info` | 查看当前 EDA 环境 | 自定义 |
| `eda-help` | 查看使用帮助 | 自定义 |

### 2.2 扩展命令

| 命令 | 功能 |
| --- | --- |
| `eda-resources` | 查看 CPU、内存等资源策略 |
| `eda-apps` | 查看可用 EDA 软件 |
| `eda-jobtop` | 实时查看作业资源使用情况 |
| `eda-submit` | 提交自定义作业脚本 |

## 3. 提交批处理作业

```sh
eda-run [options] command [arguments...]
```

| 参数 | 含义 | 默认值 |
| --- | --- | --- |
| `-n, --cpu` | CPU 数量 | `etc/apps.d` 中的默认值 |
| `-q, --queue` | 队列 | Application Profile |
| `-J, --name` | 作业名称 | 自动识别 |
| `-o, --log` | 日志目录 | `EDA_LOG_DIR`（默认 `logs`） |
| `--app` | 指定应用 Profile | `etc/apps.d` 中的默认值 |
| `--dry-run` | 只显示提交命令 | 关闭 |
| `-h, --help` | 帮助 | — |

常用示例：

```sh
# 使用默认资源提交 Spectre 仿真
eda-run spectre input.scs

# 增加 CPU 数量
eda-run -n 16 spectre input.scs

# 指定有意义的作业名称
eda-run -J chip_top_corner_ss spectre input.scs

# 只检查最终的 bsub 参数，不实际提交
eda-run --dry-run spectre input.scs
```

说明：

- `-n` 控制 CPU 插槽数量，与应用 Profile 中的资源需求是不同维度。
- 内存、License、节点约束由管理员的 LSF Application Profile 统一管理，v1 不建议用户直接指定复杂 `-R` 表达式。
- 未指定作业名时，使用命令的 basename 作为作业名。
- 默认 CPU、LSF Profile、日志目录等来自 `etc/eda.conf` 和 `etc/apps.d`，修改后对下一次命令生效，不需要重新 `module load`。
- Virtuoso、Verdi 等 GUI 应用（`EDA_JOB_TYPE=gui`）不能通过 `eda-run` / `eda-submit` 提交；请使用 ETX 会话。确需批处理时，可显式设置 `EDA_JOB_TYPE=batch` 覆盖。
- `eda-run` 不提供 `-m/--mem` 参数。内存需求由 LSF Application Profile 的 `RES_REQ` 统一管理；如需一次性调整，请直接使用 `bsub -R "rusage[mem=...]"` 或联系管理员增加 Profile。

## 4. 交互式计算

```sh
eda-interactive [options]
```

| 参数 | 含义 | 默认值 |
| --- | --- | --- |
| `-n, --cpu` | CPU 数量 | `etc/eda.conf`（默认 4） |
| `-q, --queue` | 队列 | `etc/eda.conf`（默认 `interactive`） |
| `--app` | Application Profile | `etc/eda.conf`（默认 `generic`） |

示例：

```sh
eda-interactive
eda-interactive -n 8
```

`eda-interactive` 只是申请一个交互式 Shell，不等于 ETX 图形桌面。Virtuoso、Verdi 等 GUI 应用应继续通过 ETX 会话机制启动。

`eda-interactive` 不提供 `-m/--mem` 参数。交互式作业的内存需求由 LSF Application Profile 和交互式队列策略管理。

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

# 指定日志目录
eda-log -d /path/to/logs 12345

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

`eda-cancel` 必须显式指定作业 ID，不提供不带参数的全量取消，避免误操作。

### 5.1 实时查看作业资源

`eda-jobtop` 使用 LSF 自带的作业资源统计，无需登录计算节点：

```sh
# 查看当前用户所有未完成作业
eda-jobtop

# 只查看指定作业
eda-jobtop 12345

# 每 2 秒刷新，类似 top
eda-jobtop -f

# 每 5 秒采样，共刷新 3 次
eda-jobtop -i 5 -n 3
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
- `CPU_REQ` 取自作业请求的 slot 数量。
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
module load cadence/spectre/23.1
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
eda-run -J chip_top_corner_ss spectre input.scs
# logs/chip_top_corner_ss.12345.out
# logs/chip_top_corner_ss.12345.err
```

## 7. 查看可用软件与资源

```sh
# 查看 cadence / synopsys 可用版本
eda-apps

# 查看当前默认资源配置
eda-resources
```

`eda-resources` 示例输出：

```text
EDA Application : spectre
LSF Profile     : spectre
Default CPU     : 8
Default Memory  : 16G
Job Type        : batch
```

这些默认值来自 `etc/eda.conf` 和 `etc/apps.d`；用户可以用环境变量或命令行参数覆盖。

`Default Memory` 只是提示值，不参与提交；实际内存由 LSF Application Profile 管理。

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

提交后日志写入 `$EDA_LOG_DIR/<脚本名>.<JOBID>.out/err`，可直接用 `eda-log JOBID` 查看。

脚本内部应使用计算节点可访问的绝对路径，不能依赖提交终端的临时目录。

## 9. Shell 兼容性

所有 `eda-*` 命令都是 POSIX Shell 可执行文件，不依赖 `.bashrc` 或 Bash 函数，因此 Bash、C Shell 与 ETX 会话中均可直接使用：

```sh
module load cadence/spectre/23.1
eda-run spectre input.scs
```

C Shell 中同样执行：

```csh
module load cadence/spectre/23.1
eda-run spectre input.scs
```

## 10. 常见问题

### LSF 环境变量未加载

请按站点规定初始化 LSF 环境，再确认 `bsub` 可用：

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

应包含 `/shared/eda/modulefiles`。如果没有，确认登录脚本是否加载了 `/shared/eda/etc/profile.d/eda.sh`（Bash）或 `eda.csh`（C Shell），或联系管理员检查 `/etc/profile.d/` 配置。

### 找不到日志

`eda-log` 默认在当前目录的 `logs/` 下查找 `*.<JOBID>.out`。如果提交时使用了 `-o`，请进入对应目录，或用 `eda-log -d DIR JOBID` 指定日志目录，或设置相同的 `EDA_LOG_DIR`。

### 想确认实际提交参数

使用 `--dry-run`：

```sh
eda-run --dry-run -n 16 spectre input.scs
```