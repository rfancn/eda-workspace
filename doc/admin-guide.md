# EDA Workspace 管理员指南

本指南说明 `/shared/eda` 的目录布局、部署步骤、Modulefiles 与 LSF 策略配置。

## 1. 目录布局

仓库根目录对应部署后的 `/shared/eda`：

```text
/shared/eda/
├── bin/                 # 用户可直接执行的命令
├── lib/eda/             # 公共 Shell 函数与配置读取
├── etc/                 # 全局及应用策略配置
│   └── apps.d/
├── modulefiles/         # EDA 软件环境模块
└── doc/                 # 用户和管理员文档
```

实际 EDA 软件安装在 `/shared/eda/software`：

```text
/shared/eda/software/
├── cadence/
│   ├── spectre/23.1/
│   └── ICADVM20.1/
└── synopsys/
    ├── vcs/2024.09/
    └── verdi/2024.09/
```

`EDA_SOFTWARE_ROOT` 默认值为 `/shared/eda/software`，Modulefiles 中的 `CADENCE_HOME`、`SYNOPSYS_HOME` 与 `PATH` 均基于该变量。如需迁移软件目录，可在加载 Modulefile 前设置：

```sh
export EDA_SOFTWARE_ROOT=/shared/eda/software
```

## 2. 部署步骤

将仓库内容同步到 `/shared/eda`：

```sh
cp -a bin lib etc modulefiles doc /shared/eda/
chmod 755 /shared/eda/bin/*
```

确认目录权限：

```sh
ls -l /shared/eda/bin
```

## 3. 全局初始化

在用户登录环境中加入 EDA 命令和 Modulefiles：

```sh
export PATH=/shared/eda/bin:$PATH
export MODULEPATH=/shared/eda/modulefiles:$MODULEPATH
```

LSF 环境由站点的登录环境初始化；`eda/base` 只负责 EDA 命令和全局变量，不加载 LSF。

部署后先确认：

```sh
command -v bsub
```

如果没有任何输出，说明 LSF 环境变量尚未加载，请按站点规定初始化 LSF 环境。

### 3.1 Bash

在 Bash 登录脚本中初始化 Environment Modules 并设置 EDA Modulefiles 路径。LSF 环境变量按站点规定初始化：

```sh
export MODULEPATH=/shared/eda/modulefiles:$MODULEPATH
```

### 3.2 C Shell

在 C Shell 登录脚本中设置 EDA Modulefiles 路径。LSF 环境变量按站点规定初始化：

```csh
setenv MODULEPATH /shared/eda/modulefiles:$MODULEPATH
```

### 3.3 ETX 登录环境

在 ETX 用户初始化脚本中统一配置。确认 LSF 环境已由站点的 ETX 初始化脚本加载：

```csh
setenv MODULEPATH /shared/eda/modulefiles:$MODULEPATH
module load eda/base
```

不要在 ETX 全局初始化脚本中加载特定 Cadence 或 Synopsys 版本，让工程师按项目加载：

```sh
module load cadence/virtuoso/ICADVM20.1
# 或
module load cadence/spectre/23.1
```

## 4. Modulefiles

| Modulefile | 用途 |
| --- | --- |
| `eda/base` | 设置 EDA 全局变量和命令 PATH，不加载 LSF |
| `cadence/spectre/23.1` | Cadence Spectre 批处理仿真 |
| `cadence/virtuoso/ICADVM20.1` | Cadence Virtuoso GUI |
| `synopsys/vcs/2024.09` | Synopsys VCS 数字仿真 |
| `synopsys/verdi/2024.09` | Synopsys Verdi 调试 |

`eda/base` 只设置 EDA 环境，不加载 LSF。LSF 环境变量由站点的登录环境初始化，必须在使用 `eda-run`、`eda-jobtop` 等命令前完成。

每个软件 Modulefile 会设置以下变量：

| 变量 | 含义 |
| --- | --- |
| `EDA_APP` | 当前 EDA 应用名 |
| `EDA_LSF_APP` | 默认 LSF Application Profile |
| `EDA_DEFAULT_NCPU` | 默认 CPU 数量（用户界面提示） |
| `EDA_DEFAULT_MEM` | 默认内存（用户界面提示） |
| `EDA_JOB_TYPE` | `batch` 或 `gui` |

Virtuoso 和 Verdi 属于 GUI 应用，`EDA_JOB_TYPE=gui`。不要因为加载了 LSF Modulefile 就把所有软件启动命令自动改成 `bsub`。

## 5. LSF Application Profile

建议由 LSF 管理员在 `lsb.applications` 中统一定义资源策略，而不是让 Wrapper 维护所有参数。

```text
Begin Application
NAME = spectre
DESCRIPTION = Cadence Spectre Simulation
QUEUE = normal
RES_REQ = rusage[mem=2000]
End Application

Begin Application
NAME = spectre_highmem
DESCRIPTION = Cadence Spectre High Memory
QUEUE = highmem
RES_REQ = rusage[mem=8000]
End Application

Begin Application
NAME = vcs
DESCRIPTION = Synopsys VCS Simulation
QUEUE = normal
RES_REQ = rusage[mem=2000]
End Application

Begin Application
NAME = vcs_parallel
DESCRIPTION = Synopsys VCS Parallel Simulation
QUEUE = normal
RES_REQ = rusage[mem=4000]
End Application

Begin Application
NAME = verdi
DESCRIPTION = Synopsys Verdi
QUEUE = interactive
RES_REQ = rusage[mem=2000]
End Application

Begin Application
NAME = generic
DESCRIPTION = Generic EDA Batch Job
QUEUE = normal
End Application
```

重新加载并检查：

```sh
badmin reconfig
bapp -l
bapp -l spectre
```

注意：

- `mem=2000` 只是示例，实际语义取决于 `RESOURCE_RESERVE_PER_SLOT`、资源单位和队列配置。
- `-app` 不会自动分配 CPU，CPU 数量仍需通过 `-n` 或集群默认策略控制。

### 5.1 eda-jobtop 的资源字段

`eda-jobtop` 通过 `bjobs -o` 读取以下字段，不需要 SSH 到执行节点：

```text
jobid job_name user stat exec_host nreq_slot cpu_used mem memlimit run_time eresreq
```

- `CPU_USED` 由两次 `cpu_used` 采样计算，采样间隔由 `-i` 控制。
- `MEM_REQ` 优先取 `memlimit`，否则从 `eresreq` 的 `rusage[mem=...]` 提取。
- `MEM_REQ` 的语义（每槽或整作业）取决于 `RESOURCE_RESERVE_PER_SLOT`。
- 如果当前 LSF 版本不支持 `eresreq` 字段，脚本会自动回退到基础字段，此时 `MEM_REQ` 可能显示为 `-`。

## 6. License 资源

建议在 LSF 层统一声明 License 资源，并在 Application Profile 或队列策略中预留：

```text
Begin Resource
RESOURCENAME = spectre_lic
TYPE = Numeric
INTERVAL = 60
DESCRIPTION = Cadence Spectre License
End Resource
```

该配置需要与 FlexNet License Server 和 LSF 资源采集方式配合。只声明资源名称并不代表 LSF 已知许可证服务器的实际可用数量。

## 7. 权限与安全

最低权限要求：

```sh
chmod 755 /shared/eda/bin/*
```

建议：

- `bin/`、`modulefiles/` 对普通用户只读。
- `etc/`、`lib/` 由管理员维护。
- 日志目录位于共享存储，确保计算节点和登录节点均可访问。
- 对 `eda-run` 的 `--app`、队列和日志路径增加白名单校验后再用于生产。

## 8. 生产环境注意事项

- 资源档位（Small / Medium / Large / XLarge）应由管理员映射到固定 Profile，避免用户直接计算内存预留和 CPU Slot。
- 普通用户默认使用 `normal`，大内存任务使用 `highmem`，交互式计算使用 `interactive`。
- 交互式队列应限制运行时间、并发数和资源，防止长期占用。
- 队列权限、License 数量和最大资源限制最终由 LSF Queue / Resource Limits 控制。
- 不要将 Virtuoso、Verdi 等 GUI 启动命令自动包装成 `bsub`，避免破坏 EDA 软件之间的调用关系。
- 用户环境与管理员策略保持分离：软件路径和版本由 Modulefiles 管理，内存和 License 由 LSF 策略管理。