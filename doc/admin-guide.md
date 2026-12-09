# EDA Workspace 管理员指南

本指南说明 `/shared/eda` 的目录布局、部署步骤、Modulefiles 与 LSF 策略配置。

## 1. 目录布局

仓库根目录对应部署后的 `/shared/eda`：

```text
/shared/eda/
├── bin/                 # 用户可直接执行的命令
├── lib/eda/             # 公共 Shell 函数与配置读取
├── etc/                 # 全局及应用策略配置
│   ├── apps.d/
│   └── profile.d/       # 登录环境初始化（eda.sh / eda.csh）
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

推荐使用安装脚本：

```sh
sudo ./install.sh --prefix /shared/eda --with-profile
```

常用选项：

| 选项 | 作用 |
| --- | --- |
| `--prefix DIR` | 安装目录，默认 `/shared/eda` |
| `--dry-run` | 只显示操作，不实际写入 |
| `--with-profile` | 安装 `/etc/profile.d/eda.sh` 和 `eda.csh` loader（需要 root） |
| `--force` | 覆盖已有的 `etc/eda.conf` 和 `apps.d` 配置 |

默认会保留已有的 `etc/eda.conf` 和 `etc/apps.d/*.conf`，避免升级时覆盖站点配置。

也可以手动部署：

```sh
cp -a bin lib etc modulefiles doc /shared/eda/
chmod 755 /shared/eda/bin/*
```

确认目录权限：

```sh
ls -l /shared/eda/bin
```

## 3. 全局初始化

仓库提供两个初始化文件：

| 文件 | Shell |
| --- | --- |
| `etc/profile.d/eda.sh` | Bash / POSIX Shell |
| `etc/profile.d/eda.csh` | C Shell |

它们只设置 `PATH`、`MODULEPATH`、`EDA_ROOT`、`EDA_CONFIG`、`EDA_SOFTWARE_ROOT`，不加载 LSF，也不加载具体 EDA 软件。

LSF 环境仍由站点的登录环境初始化；部署后先确认：

```sh
command -v bsub
```

如果没有任何输出，说明 LSF 环境变量尚未加载，请按站点规定初始化 LSF 环境。

### 3.1 Bash / POSIX Shell

推荐在 `/etc/profile.d/eda.sh` 放一个 loader，这样实际配置仍保留在 `/shared/eda` 下，更新时不需要修改系统文件：

```sh
# /etc/profile.d/eda.sh
if [ -r /shared/eda/etc/profile.d/eda.sh ]; then
    . /shared/eda/etc/profile.d/eda.sh
fi
```

也可以直接软链接：

```sh
ln -s /shared/eda/etc/profile.d/eda.sh /etc/profile.d/eda.sh
```

登录后确认：

```sh
echo "$MODULEPATH"
module avail cadence synopsys
```

用户不再需要每次手动执行 `module use /shared/eda/modulefiles`。

### 3.2 C Shell

在 `/etc/csh.cshrc` 或 `/etc/csh.login` 中加入：

```csh
if ( -r /shared/eda/etc/profile.d/eda.csh ) then
    source /shared/eda/etc/profile.d/eda.csh
endif
```

如果发行版的 C Shell 初始化会 source `/etc/profile.d/*.csh`，也可以创建 `/etc/profile.d/eda.csh` loader：

```csh
if ( -r /shared/eda/etc/profile.d/eda.csh ) then
    source /shared/eda/etc/profile.d/eda.csh
endif
```

### 3.3 ETX 登录环境

在 ETX 用户初始化脚本中确认已 source：

```csh
if ( -r /shared/eda/etc/profile.d/eda.csh ) then
    source /shared/eda/etc/profile.d/eda.csh
endif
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
| `eda/base` | 设置 EDA 全局环境变量和命令 PATH，不加载 LSF |
| `cadence/spectre/23.1` | Cadence Spectre 软件环境 |
| `cadence/virtuoso/ICADVM20.1` | Cadence Virtuoso GUI 软件环境 |
| `synopsys/vcs/2024.09` | Synopsys VCS 软件环境 |
| `synopsys/verdi/2024.09` | Synopsys Verdi 软件环境 |

Modulefile 只负责环境和软件路径，不设置默认策略：

| 变量 | 设置位置 | 含义 |
| --- | --- | --- |
| `PATH` | Modulefile | EDA 命令和软件可执行文件路径 |
| `EDA_ROOT` | `eda/base` | EDA 根目录 |
| `EDA_CONFIG` | `eda/base` | 全局配置文件路径 |
| `EDA_SOFTWARE_ROOT` | `eda/base` | 实际软件安装根目录 |
| `CADENCE_HOME` / `SYNOPSYS_HOME` | 软件 Modulefile | 软件安装目录 |
| `EDA_APP` | 软件 Modulefile | 当前应用标识，用于选择 `etc/apps.d` 配置 |

`eda/base` 只设置 EDA 环境，不加载 LSF。LSF 环境变量由站点的登录环境初始化，必须在使用 `eda-run`、`eda-jobtop` 等命令前完成。

### 4.1 策略配置层

默认策略不放在 Modulefile 中，而是由以下文件提供：

| 文件 | 作用 |
| --- | --- |
| `etc/eda.conf` | 全局默认策略：日志目录、交互式作业默认资源等 |
| `etc/apps.d/<app>.conf` | 各应用默认策略：LSF Profile、默认 CPU/内存、作业类型 |
| `lib/eda/config.sh` | 命令启动时读取上述配置 |

优先级：

```text
命令行参数 > 用户环境变量 > etc/apps.d > etc/eda.conf > 脚本内置默认值
```

示例：调整 Spectre 默认 CPU：

```sh
# etc/apps.d/spectre.conf
EDA_DEFAULT_NCPU=${EDA_DEFAULT_NCPU:-16}
```

修改后下一次执行 `eda-run` 即生效，不需要重新 `module load`。用户仍可通过 `-n` 覆盖：

```sh
eda-run -n 32 spectre input.scs
```

应用策略变量的语义：

| 变量 | 作用 | 是否直接参与提交 |
| --- | --- | --- |
| `EDA_LSF_APP` | 默认 LSF Application Profile | 是，`eda-run` / `eda-submit` 使用 |
| `EDA_DEFAULT_NCPU` | 默认 CPU 数量 | 是，`eda-run` / `eda-interactive` 使用 |
| `EDA_DEFAULT_MEM` | 默认内存提示 | 否，仅用于 `eda-resources` / `eda-info` 显示；实际内存由 LSF Application Profile 管理 |
| `EDA_JOB_TYPE` | `batch` 或 `gui` | 是，`gui` 时 `eda-run` / `eda-submit` 拒绝提交 |

`eda-jobtop` 的 `MEM_REQ` 是 LSF 报告的内存请求值，不是实际使用量；其每槽/整作业语义取决于 `RESOURCE_RESERVE_PER_SLOT`。

Virtuoso 和 Verdi 属于 GUI 应用，`EDA_JOB_TYPE=gui` 由 `etc/apps.d/virtuoso.conf` 和 `etc/apps.d/verdi.conf` 提供。`eda-run` 和 `eda-submit` 会在 `EDA_JOB_TYPE=gui` 时拒绝提交，避免误把 GUI 应用送进批处理队列；确需覆盖时可设置 `EDA_JOB_TYPE=batch`。不要因为加载了 Modulefile 就把所有软件启动命令自动改成 `bsub`。

### 4.2 新增软件版本或应用

新增一个 EDA 软件版本时，按以下步骤操作：

1. 创建 Modulefile：

   ```text
   modulefiles/<vendor>/<app>/<version>
   ```

   例如 `modulefiles/cadence/spectre/24.1`。

2. Modulefile 只设置环境和软件路径：

   ```tcl
   #%Module1.0
   module load eda/base

   setenv CADENCE_HOME $env(EDA_SOFTWARE_ROOT)/cadence
   prepend-path PATH $env(EDA_SOFTWARE_ROOT)/cadence/spectre/24.1/bin

   # 应用标识，用于选择 etc/apps.d 配置
   setenv EDA_APP spectre
   ```

3. 配置应用策略：

   - 如果沿用现有应用（例如都是 Spectre），复用 `etc/apps.d/spectre.conf`。
   - 如果新应用需要不同默认值，创建 `etc/apps.d/<app>.conf`，并让 Modulefile 的 `EDA_APP` 指向它。

4. 如果新应用需要新的 LSF Application Profile，在 `lsb.applications` 中增加，并在 `etc/apps.d/<app>.conf` 中设置 `EDA_LSF_APP`。

5. 验证：

   ```sh
   module avail <vendor> <app>
   module load <vendor>/<app>/<version>
   eda-resources
   eda-run --dry-run -J test <command> <args>
   ```

注意：不要把默认 CPU、内存、队列等策略写进 Modulefile；它们属于 `etc/apps.d`。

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
- `eda-run` / `eda-interactive` 不直接接受 `-m/--mem`；内存需求统一由 Application Profile 的 `RES_REQ` 和队列策略管理。

### 5.1 eda-jobtop 的资源字段

`eda-jobtop` 通过 `bjobs -o` 读取以下字段，不需要 SSH 到执行节点：

```text
jobid job_name user stat exec_host nreq_slot cpu_used mem memlimit run_time eresreq
```

- `CPU_USED` 由两次 `cpu_used` 采样计算，采样间隔由 `-i` 控制。
- `MEM_REQ` 优先取 `memlimit`，否则从 `eresreq` 的 `rusage[mem=...]` 提取。
- `MEM_REQ` 的语义（每槽或整作业）取决于 `RESOURCE_RESERVE_PER_SLOT`。
- 如果当前 LSF 版本不支持 `eresreq` 字段，脚本会自动回退到基础字段，此时 `MEM_REQ` 可能显示为 `-`。
- 当前版本不显示 I/O。LSF 的 `bjobs` 不提供单作业 I/O 统计；如需 I/O，需要在执行节点上用 `pidstat -d` 或 `/proc/<pid>/io` 采集，并要求提交节点能 SSH 到执行节点。该扩展当前未实现。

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

安装脚本会设置基本权限：

| 路径 | 权限 | 说明 |
| --- | --- | --- |
| `bin/` | `755` | 命令可执行，普通用户只读 |
| `install.sh` | `755` | 管理员执行 |
| `lib/`、`etc/`、`modulefiles/`、`doc/` | `644` | 普通用户只读 |
| `etc/profile.d/` | `644` | 登录时被 source |

`install.sh` 只设置文件权限，不修改 ownership/group。部署后请按站点策略执行 `chown`/`chgrp`，例如：

```sh
# 组名按站点实际调整
chown -R root:eda /shared/eda
chmod -R g-w /shared/eda
```

建议：

- `etc/eda.conf` 和 `etc/apps.d/*.conf` 只允许 EDA 管理员组写入，普通用户只读。
- `bin/`、`lib/`、`modulefiles/` 不要让普通用户写入，避免命令或模块被替换。
- 如果由 EDA 管理员而非 root 维护，可把 `/shared/eda` 的属主设为 `edaadmin:eda`，并保持组写权限仅限管理员组。
- `/shared/eda/software` 是软件安装目录，普通用户只读、只执行。
- 日志目录属于用户工程目录，由项目所有者在 `/shared/workspace/<user>/.../logs` 下写入。
- 对 `eda-run` 的 `--app`、队列和日志路径增加白名单校验后再用于生产。
- 不要把 `/shared/eda/bin` 或 `modulefiles` 放在用户可写的路径中。

## 8. 生产环境注意事项

- 资源档位（Small / Medium / Large / XLarge）应由管理员映射到固定 Profile，避免用户直接计算内存预留和 CPU Slot。
- 普通用户默认使用 `normal`，大内存任务使用 `highmem`，交互式计算使用 `interactive`。
- 交互式队列应限制运行时间、并发数和资源，防止长期占用。
- 队列权限、License 数量和最大资源限制最终由 LSF Queue / Resource Limits 控制。
- 不要将 Virtuoso、Verdi 等 GUI 启动命令自动包装成 `bsub`，避免破坏 EDA 软件之间的调用关系。
- 用户环境与管理员策略保持分离：软件路径和版本由 Modulefiles 管理，内存和 License 由 LSF 策略管理。

### 8.1 日志保留与清理

项目日志默认写在工程目录的 `logs/` 下，本项目不自动轮转或删除日志。建议由管理员制定保留策略，例如：

- 保留最近 30 天的日志，超期归档或删除。
- 先在工程目录内用 `find` 检查，确认后再删除：

  ```sh
  find /shared/workspace/<user>/<project>/logs -type f -mtime +30 -print
  find /shared/workspace/<user>/<project>/logs -type f -mtime +30 -delete
  ```

- 归档示例：

  ```sh
  tar -czf logs-$(date +%Y%m%d).tar.gz logs/
  ```

注意：不要在没有确认的情况下对 `/shared/workspace` 全量执行 `-delete`；不同项目可能有不同的保留要求。`eda-log` 和 `eda-jobtop` 只负责查看，不负责清理日志。