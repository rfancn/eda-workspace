# EDA Workspace 管理员指南

本指南说明 `/shared/eda` 的目录布局、部署步骤、Modulefiles 与 LSF 策略配置。

## 1. 目录布局

仓库根目录对应部署后的 `/shared/eda`：

```text
/shared/eda/
├── bin/                 # 用户可直接执行的命令
├── lib/                 # 公共 Shell 函数与配置读取
├── etc/                 # 全局及应用策略配置
│   ├── apps.d/
│   ├── lsf/             # 内置 LSF Application Profile（lsb.applications.eda）
│   └── profile.d/       # 登录环境初始化（eda.sh / eda.csh）
├── modulefiles/         # EDA 软件环境模块
├── site/                # 站点定制层（env.sh / env.csh / modulefiles/）
├── doc/                 # 用户和管理员文档
└── tests/               # 自动化测试
```

实际 EDA 软件安装在 `/shared/cad`（Cadence、Synopsys 及其他 EDA 软件共用根目录）：

```text
/shared/cad/
├── cadence/
│   ├── spectre/23.1/
│   └── ICADVM20.1/
└── synopsys/
    ├── vcs/2024.09/
    └── verdi/2024.09/
```

`EDA_SOFTWARE_ROOT` 默认值为 `/shared/cad`，Modulefiles 中的 `CADENCE_HOME`、`SYNOPSYS_HOME` 与 `PATH` 均基于该变量。

站点级迁移推荐写入 `site/env.sh`，它会在登录时由 `profile.d` 在 `module load` 之前 source：

```sh
# /shared/eda/site/env.sh
export EDA_SOFTWARE_ROOT=/opt/eda/software
```

C Shell 对应 `site/env.csh`：

```csh
setenv EDA_SOFTWARE_ROOT /opt/eda/software
```

注意：这里请**直接赋值**，不要写 `${EDA_SOFTWARE_ROOT:-...}`。`profile.d` 已经先填入默认值，`:-` 分支不会生效。临时覆盖可在当前 shell 直接 `export`。

软件 Modulefile 的回退为：`EDA_SOFTWARE_ROOT` → `/shared/cad`。

## 2. 部署步骤

推荐使用安装脚本：

```sh
sudo ./install.sh --prefix /shared/eda
```

默认会生成 `/etc/profile.d` 登录脚本并接入 LSF Application Profile，两项均幂等。也可以只用子命令执行单个步骤：

| 子命令 | 作用 |
| --- | --- |
| `full`（默认） | 安装/升级包 + 生成登录脚本 + 接入 LSF profiles |
| `package` | 仅安装/升级包文件（非 root、无 LSF 的开发机） |
| `environment` | 仅生成登录环境（`/etc/profile.d/eda.sh\|csh` 及本地快照；客户机、只读共享安装） |
| `lsf-apps` | 仅接入 LSF Application Profile（LSF 管理节点） |
| `add-firewall-rules` | 在当前节点按节点角色添加 LSF firewalld 规则（交互式选择节点类型） |
| `remove-firewall-rules` | 在当前节点按节点角色移除本工具添加的 LSF firewalld 规则 |

常用选项：

| 选项 | 作用 |
| --- | --- |
| `--prefix DIR` | 安装目录，默认 `/shared/eda` |
| `--dry-run` | 只显示操作，不实际写入 |
| `--eda-root DIR` | 生成脚本中的 `EDA_ROOT`，默认等于 `--prefix` |
| `--lsf-root DIR` | LSF 安装根目录，默认从 `LSF_ENVDIR` 推导，否则 `/opt/lsf` |
| `--force` | 覆盖已有的 `etc/eda.conf` 和 `apps.d` 配置 |

`--prefix`、`--eda-root`、`--lsf-root` 必须为绝对路径；安装脚本会折叠重复斜杠，并拒绝包含 `.` 或 `..` 的路径分量。生成脚本中使用的路径还限制为 `[A-Za-z0-9._/-]`，避免引号或命令替换注入。`environment` 模式固定写入 `/etc/profile.d`（RHEL 系默认位置），目录不存在时直接报错。`lsf-apps` 模式需要 LSF conf 写权限，详见 §5。

默认在安装完成后依次交互提示 `LSF_ROOT` 和 `EDA_ROOT`（回车沿用默认值）；stdin 非 TTY 时直接使用默认值，适合自动化。生成成功后，若存在 `/etc/profile.d/lsf.sh`、`lsf.csh`，会改名为 `.bak.<时间戳>` 停用，避免 LSF profile 被重复 source。

默认会保留已有的 `etc/eda.conf` 和 `etc/apps.d/*.conf`，避免升级时覆盖站点配置。`etc/lsf` 和 `etc/profile.d` 随包更新；`site/` 只创建骨架，不覆盖站点内容。

### 2.1 防火墙规则（add-firewall-rules / remove-firewall-rules）

`install.sh add-firewall-rules` 和 `install.sh remove-firewall-rules` 在当前节点本机维护 LSF 所需的 firewalld rich rules（需要 root 和运行中的 firewalld；可先用 `--dry-run` 预览）。

- **节点信息来源**：优先读取 `--lsf-root`/`LSF_ENVDIR` 下的 `lsf.conf`（`LSF_MASTER_LIST`、`LSF_LIM_PORT`、`LSF_RES_PORT`、`LSB_MBD_PORT`、`LSB_SBD_PORT`、`LSB_QUERY_PORT`、`LSF_NIOS_PORT_RANGE`）和 `lsf.cluster.*` 的 `Host` 段（`server=1` 与排除 master 后为计算节点，`server=0` 为 client 节点），主机名解析为 IPv4。未能获取到某类节点时，脚本会交互式提示输入（空格或逗号分隔的主机名/IP，`-` 表示该类节点为空）。
- **节点类型**：执行时总是提示选择当前节点类型：`1) master`、`2) client`、`3) compute`；若本机 IP 命中解析出的某类节点会作为默认值（回车采用）。
- **规则范围**：仅对解析出的 LSF 节点 IP 所在 `/24` 网段（`source address="<ip>/24"`）放行，不使用 trusted zone：
  - `master`：来自其他节点（client/compute）的 LIM 7869/TCP+UDP、mbatchd 6881/TCP、query 端口（若配置）TCP；
  - `client`：来自其他节点的 NIOS 端口段 TCP（用于 `bsub -Is` / `eda-interactive`）；
  - `compute`：来自其他节点的 LIM 7869/TCP+UDP、RES 6878/TCP；来自 master 的 sbatchd 6882/TCP；来自 client/master 的 RES 动态端口段（读取本机 `/proc/sys/net/ipv4/ip_local_port_range`）；以及 NIOS 端口段 TCP。
- **NIOS**：若 `lsf.conf` 未配置 `LSF_NIOS_PORT_RANGE`，脚本会跳过 NIOS 规则并给出 WARNING（不会自动修改 LSF 配置）；需先配置该范围（格式规范化为 `起始-结束`），交互式作业的回调端口才能被匹配。
- 规则使用 `firewall-cmd --permanent --add-rich-rule/--remove-rich-rule` 幂等增删，变更后执行 `firewall-cmd --reload`。重复执行时已存在/不存在的规则会跳过。

也可以手动部署。**手工部署仅适用于首次部署；升级必须使用 `install.sh`**（它按 §10 的所有权边界整体替换包属目录）。如果目标已有 `etc/`，不要直接覆盖，至少先备份 `etc/eda.conf` 与 `etc/apps.d/`；`site/modulefiles` 骨架仅由 `install.sh` 创建，手工部署需自行创建：

```sh
mkdir -p /shared/eda
cp -a bin lib modulefiles doc /shared/eda/
cp -a etc /shared/eda/    # 目标已有 etc/ 时不要执行：先备份 eda.conf 与 apps.d/
mkdir -p /shared/eda/site/modulefiles
chmod 755 /shared/eda/bin/*
```

确认目录权限：

```sh
ls -l /shared/eda/bin
```

## 3. 全局初始化

包内的 `etc/profile.d/eda.sh|csh` 只设置 `PATH`、`MODULEPATH`、`EDA_ROOT`、`EDA_CONFIG`、`EDA_SOFTWARE_ROOT`，不加载 LSF，也不加载具体 EDA 软件。

`install.sh` 默认生成的 `/etc/profile.d/eda.sh|csh` 负责站点绑定：设置 `EDA_ROOT`，先 source LSF profile，再 source 包内 profile。安装时会把这些登录阶段需要读取的文件复制到本地快照 `/etc/profile.d/eda.d/`（`profile.lsf`、`cshrc.lsf`、`etc/profile.d/eda.sh|csh`、`site/env.sh|csh`、`etc/completions/eda.bash|tcsh`），并生成手动加载脚本 `load.sh`、`load.csh`，登录脚本只读取本地快照，避免 NFS/autofs 不可用时阻塞登录。root 登录直接返回，不初始化 EDA/LSF；需要时执行 `. /etc/profile.d/eda.d/load.sh`（C Shell 为 `source /etc/profile.d/eda.d/load.csh`）手动加载本地快照。默认生成内容等价于：

```sh
# /etc/profile.d/eda.sh（由 install.sh 生成）
if [ "$(id -u)" -eq 0 ]; then
    return 0
fi
_EDA_LOCAL_ENV_DIR='/etc/profile.d/eda.d'
if [ -r "$_EDA_LOCAL_ENV_DIR/load.sh" ]; then
    . "$_EDA_LOCAL_ENV_DIR/load.sh"
fi
unset _EDA_LOCAL_ENV_DIR
```

```sh
# /etc/profile.d/eda.d/load.sh（由 install.sh 生成）
if [ -z "${EDA_ROOT:-}" ]; then
    EDA_ROOT='/shared/eda'
fi
export EDA_ROOT

# 以下文件为安装时复制的本地快照，不访问 NFS
_EDA_LOCAL_ENV_DIR='/etc/profile.d/eda.d'

# LSF 环境（本地快照）
if [ -r "$_EDA_LOCAL_ENV_DIR/profile.lsf" ]; then
    . "$_EDA_LOCAL_ENV_DIR/profile.lsf"
fi

# EDA 环境（本地快照）
if [ -r "$_EDA_LOCAL_ENV_DIR/etc/profile.d/eda.sh" ]; then
    . "$_EDA_LOCAL_ENV_DIR/etc/profile.d/eda.sh"
fi
unset _EDA_LOCAL_ENV_DIR
```

C Shell 对应 `source "$EDA_ROOT/etc/profile.d/eda.csh"` 和 `/opt/lsf/conf/cshrc.lsf`。修改 `site/env.sh|csh`、LSF profile 或升级包后，需重新执行 `install.sh environment` 刷新本地快照。

部署后确认：

```sh
command -v bsub
echo "$MODULEPATH"
module avail cadence synopsys
```

如果 `bsub` 不存在，检查生成脚本里的 `LSF_ROOT` 是否正确，或按站点规定初始化 LSF 环境。

### 3.1 Bash / POSIX Shell

使用 `install.sh` 默认生成，或 `install.sh environment` 单独执行。手工部署时，需要自行创建本地快照目录（示例按 `/shared/eda`、`/opt/lsf` 替换）：

```sh
mkdir -p /etc/profile.d/eda.d/etc/profile.d /etc/profile.d/eda.d/etc/completions /etc/profile.d/eda.d/site
cp /opt/lsf/conf/profile.lsf /etc/profile.d/eda.d/
cp /shared/eda/etc/profile.d/eda.sh /etc/profile.d/eda.d/etc/profile.d/
cp /shared/eda/etc/completions/eda.bash /etc/profile.d/eda.d/etc/completions/
[ -r /shared/eda/site/env.sh ] && cp /shared/eda/site/env.sh /etc/profile.d/eda.d/site/
```

写入本地加载脚本 `/etc/profile.d/eda.d/load.sh`，内容同上文“登录环境初始化”中生成的 `load.sh`（仅按站点替换 `EDA_ROOT`）。

再在 `/etc/profile.d/eda.sh` 写入：

```sh
# /etc/profile.d/eda.sh
if [ "$(id -u)" -eq 0 ]; then
    return 0
fi
_EDA_LOCAL_ENV_DIR='/etc/profile.d/eda.d'
if [ -r "$_EDA_LOCAL_ENV_DIR/load.sh" ]; then
    . "$_EDA_LOCAL_ENV_DIR/load.sh"
fi
unset _EDA_LOCAL_ENV_DIR
```

root 需要时执行 `. /etc/profile.d/eda.d/load.sh` 手动初始化。登录后确认：

```sh
echo "$MODULEPATH"
module avail cadence synopsys
```

用户不再需要每次手动执行 `module use /shared/eda/modulefiles`。

### 3.2 C Shell

在 `/etc/csh.cshrc` 或 `/etc/csh.login` 中加入（或使用 `install.sh` 默认生成的 `/etc/profile.d/eda.csh`）。手工部署时同样需要把 `cshrc.lsf`、`eda.csh`、`env.csh`（存在时）和 `eda.tcsh` 复制到 `/etc/profile.d/eda.d/` 对应位置，并创建本地加载脚本 `/etc/profile.d/eda.d/load.csh`：

```csh
# /etc/profile.d/eda.d/load.csh
if ( ! $?EDA_ROOT ) setenv EDA_ROOT '/shared/eda'
set _EDA_LOCAL_ENV_DIR = '/etc/profile.d/eda.d'

if ( -r "$_EDA_LOCAL_ENV_DIR/cshrc.lsf" ) then
    source "$_EDA_LOCAL_ENV_DIR/cshrc.lsf"
endif

if ( -r "$_EDA_LOCAL_ENV_DIR/etc/profile.d/eda.csh" ) then
    source "$_EDA_LOCAL_ENV_DIR/etc/profile.d/eda.csh"
endif
unset _EDA_LOCAL_ENV_DIR
```

登录脚本 `/etc/profile.d/eda.csh` 委托给本地加载脚本：

```csh
# /etc/profile.d/eda.csh
if ( `id -u` != 0 ) then
set _EDA_LOCAL_ENV_DIR = '/etc/profile.d/eda.d'
if ( -r "$_EDA_LOCAL_ENV_DIR/load.csh" ) then
    source "$_EDA_LOCAL_ENV_DIR/load.csh"
endif
unset _EDA_LOCAL_ENV_DIR
endif
```

root 需要时执行 `source /etc/profile.d/eda.d/load.csh` 手动初始化。

注意：`/etc/profile.d/eda.d/` 由 `install.sh environment` 整体替换，手工修改其中的 `load.sh|csh` 或快照文件会在下次执行安装时丢失；站点定制请修改 `site/env.sh|csh` 后重新执行安装。

### 3.3 ETX 登录环境

在 ETX 用户初始化脚本中 source 生成的登录脚本（已包含 EDA 与 LSF 初始化）：

```csh
if ( -r /etc/profile.d/eda.csh ) then
    source /etc/profile.d/eda.csh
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
| `eda/base` | 设置跨厂商 EDA 全局环境变量和命令 PATH，不加载 LSF |
| `eda/vendor/{cadence,mentor,synopsys}` | 各厂商 license 默认值与厂商通用环境变量（如 Cadence `CDS_*`） |
| `cadence/*` | Spectre、Virtuoso、Innovus、QRC、Quantus、Xcelium、vManager |
| `synopsys/*` | VCS/VCS-MX、Verdi、DC、Formality、FPGA、HSPICE、ICC/ICC2、IDQ、LC、PrimeTime、PrimePower、SiliconSmart、SpyGlass、StarRC、TXS、WV、XA |
| `mentor/*` / `atec/*` | AFS、Calibre、Tessent / ATEC |

所有应用的默认版本见 `etc/apps.d/<app>.conf` 的 `EDA_DEFAULT_MODULE`，可用 `eda-apps` 查看当前默认 module 与命令。

Modulefile 只负责环境和软件路径，不设置默认策略：

| 变量 | 设置位置 | 含义 |
| --- | --- | --- |
| `PATH` | Modulefile | EDA 命令和软件可执行文件路径 |
| `EDA_ROOT` | `eda/base` | EDA 根目录 |
| `EDA_CONFIG` | `eda/base` | 全局配置文件路径 |
| `EDA_SOFTWARE_ROOT` | `eda/base` | 实际软件安装根目录 |
| `CADENCE_HOME` / `SYNOPSYS_HOME` | 软件 Modulefile | 软件安装目录 |
| `EDA_APP` | 软件 Modulefile | 当前应用标识，用于选择 `etc/apps.d` 配置 |

`eda/base` 只设置 EDA 环境，不加载 LSF。LSF 环境由站点登录环境初始化；`install.sh` 默认生成的 `/etc/profile.d/eda.sh|csh` 会完成这一步。必须在使用 `eda-run`、`eda-top` 等命令前完成。

### 4.1 策略配置层

默认策略不放在 Modulefile 中，而是由以下文件提供：

| 文件 | 作用 |
| --- | --- |
| `etc/eda.conf` | 全局默认策略：日志目录、交互式作业默认资源等 |
| `etc/apps.d/<app>.conf` | 各应用默认策略：LSF Profile、默认 CPU、作业类型 |
| `lib/config.sh` | 命令启动时读取上述配置 |

优先级：

```text
命令行参数 > 用户环境变量 > etc/apps.d > etc/eda.conf > 脚本内置默认值
```

实现上先 source `etc/apps.d/<app>.conf`，再 source `etc/eda.conf`，两层都使用 `${VAR:-default}` 写法，因此已设值不会被后加载层覆盖。由此有两条约束：

- `apps.d` 配置必须自包含，不得引用仅由 `eda.conf` 定义的变量（`apps.d` 先求值）。
- `apps.d` 直接赋值会覆盖用户环境变量；`eda.conf` 直接赋值会覆盖 `apps.d` 与用户值。两层都必须用 `${VAR:-default}`。

示例：调整 Spectre 默认 CPU：

```sh
# etc/apps.d/spectre.conf
EDA_DEFAULT_NCPU=${EDA_DEFAULT_NCPU:-16}
```

修改后下一次执行 `eda-run` 即生效，不需要重新 `module load`。用户仍可通过 `--cpu` 覆盖：

```sh
eda-run --cpu 32 spectre input.scs
```

应用策略变量的语义：

| 变量 | 作用 | 是否直接参与提交 |
| --- | --- | --- |
| `EDA_LSF_APP` | 默认 LSF Application Profile | 是，`eda-run` / `eda-submit` / `eda-interactive --` 命令模式使用 |
| `EDA_DEFAULT_NCPU` | 默认批处理 CPU 数量 | 是，`eda-run` 使用 |
| `EDA_INTERACTIVE_NCPU` | 交互式 CPU 数量（来自 `etc/eda.conf`） | 是，`eda-interactive` 使用 |
| `EDA_APP_COMMANDS` | 命令名到应用的映射（空格分隔；命令名不得跨应用重复） | 是，`eda-run` / `eda-interactive` 命令模式用于解析策略 |
| `EDA_DEFAULT_MODULE` | 命令不在 `PATH` 时自动加载的默认 module | 是，`eda-run` / `eda-interactive --` 命令模式 |
| `EDA_JOB_TYPE` | `batch` 或 `gui` | 是，`gui` 时 `eda-run` 自动本地启动 GUI（不提交 LSF），`eda-submit` 拒绝提交，`eda-interactive --` 命令模式拦截；分派只看应用配置，忽略环境变量覆盖 |

`EDA_APP_COMMANDS` 让策略跟随提交的命令名，而不是当前加载了哪个 module。对 `eda-run` 和 `eda-interactive --` 命令模式，不同 module 混载是合法的，不会再因 `EDA_APP` 而误拦 GUI 或错用策略；`--profile` 只覆盖 profile，不改变命令解析结果。`eda-submit` 没有命令名可解析，仍使用当前 module 的 `EDA_APP` 上下文。

### module 自动加载

`eda-run` 和 `eda-interactive --` 命令模式支持自动加载：

- 命令已在 `PATH`：直接提交，尊重用户当前加载的 module。
- 命令缺失：加载 `etc/apps.d/<app>.conf` 的 `EDA_DEFAULT_MODULE`；`--module` 显式指定时总是加载并优先。
- 加载后再次 `command -v` 校验；module 加载失败、命令仍缺失、或 modulefile 设置的 `EDA_APP` 与命令解析出的应用不一致时，拒绝提交。
- 提交与 `--dry-run` 输出 `Module` / `Command`（绝对路径），便于确认实际执行版本。
- 非登录 Shell 没有 `MODULEPATH` 时，wrapper 会自动补入 `$EDA_ROOT/site/modulefiles` 和 `$EDA_ROOT/modulefiles`，与 `profile.d` 的顺序一致。
- `eda-apps` 列出每个应用的默认 module 与命令是否已在 `PATH`；`eda-info` / `eda-resources` 显示当前应用的默认 module。

默认值随仓库提供（与内置 Modulefile 版本一致）：

```sh
# etc/apps.d/spectre.conf
EDA_DEFAULT_MODULE=${EDA_DEFAULT_MODULE:-cadence/spectre/20.10.073-isr1}
```

站点升级软件版本时同步修改这一行；用户环境变量可临时覆盖，或使用 `--module` 只影响一次提交。`eda-submit` 和 `eda-interactive` 无 `--` 的 Shell 模式不自动加载（没有命令名可推断应用）；Shell 模式仅支持 `--module` 设置启动环境。

`eda-top` 的 `MEM_REQ` 是 LSF 报告的内存请求值，不是实际使用量；其每槽/整作业语义取决于 `RESOURCE_RESERVE_PER_SLOT`。

Virtuoso、Verdi、vManager（含 IMC）、WaveView、SimVision 属于 GUI 应用，`EDA_JOB_TYPE=gui` 由对应 `etc/apps.d/<app>.conf` 提供。`eda-run` 在解析到 GUI 应用时自动在本地 ETX/X11 桌面启动（自动加载默认 module 与探测 ETX 显示），不走 LSF；`eda-submit` 会拒绝 GUI 应用上下文，`eda-interactive --` 会拦截 GUI 命令，`EDA_JOB_TYPE=batch` 环境变量不再能覆盖该行为。不要通过 `bsub` 自动包装 GUI 启动命令，避免破坏 EDA 软件之间的调用关系。

Virtuoso ADE 的仿真任务可通过 Cadence 分布式处理（DP）自动提交到 LSF 计算节点，GUI 本身仍在登录节点 ETX/X11 桌面运行：Virtuoso 模块设置 `LBS_BASE_SYSTEM=LBS_LSF`、`CDS_SITE=$EDA_ROOT/site/cadence`、`CDS_LOAD_ENV=CSF`，站点默认值在 `site/cadence/cdssetup/.cdsenv`（通过同目录 `csfLookupConfig` 的 `INCLUDE .cdsenv` 加载）：`hostMode=distributed`、`autoJobSubmit=t`、`queueName=normal`、`lsfNoOfProcessors=4`、`remoteShell=ssh`。用户点击 ADE Run 即自动提交，无需更改操作习惯；有个人 `~/.cdsenv` 的用户按 Cadence 原生顺序以个人文件覆盖站点默认值。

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
   - 如果新应用需要不同默认值，创建 `etc/apps.d/<app>.conf`，并让 Modulefile 的 `EDA_APP` 指向它；同时在配置中使用 `EDA_APP_COMMANDS` 登记该应用的命令名。

4. 如果新应用需要新的 LSF Application Profile，**不要加进包属的 `etc/lsf/lsb.applications.eda`**（升级时会被覆盖）。应写集群本地 `lsb.applications` 的自有段（避免与内置 profile 同名），或把内置文件复制为站点自维护副本后 include 自己的副本；随后在 `etc/apps.d/<app>.conf` 中设置 `EDA_LSF_APP`。接入方式见 §5。

5. 如果 Modulefile 需要设置 license 变量，必须使用条件写法，避免覆盖用户环境或站点 `site/env`：

   ```tcl
   if { ![info exists ::env(SNPSLMD_LICENSE_FILE)] } {
       setenv SNPSLMD_LICENSE_FILE 27000@default-lic.example.test
   }
   ```

   优先级链为：用户环境变量 > `site/env.sh|csh` > 包 Modulefile 默认值。

6. 验证：

   ```sh
   module avail <vendor> <app>
   module load <vendor>/<app>/<version>
   eda-resources
   eda-run --dry-run --job-name test <command> <args>
   ```

注意：不要把默认 CPU、队列等策略写进 Modulefile；它们属于 `etc/apps.d`。内存需求默认由 LSF Application Profile 的 `RES_REQ` 管理，用户可用 `--memory` 临时覆盖。

## 5. LSF Application Profile 部署

项目已将全部应用及通用 profile 内置在 `etc/lsf/lsb.applications.eda`，由项目维护、随包更新。推荐由 LSF 管理员通过 `lsb.applications` 的 `#INCLUDE` 接入集群，而不是让 Wrapper 维护所有参数。

### 5.1 接入集群 lsb.applications

默认自动接入（需要 LSF conf 目录写权限，通常为 root）；也可单独执行：

```sh
sudo ./install.sh --prefix /shared/eda lsf-apps
```

该命令会：

- 定位 `$LSF_ENVDIR/lsbatch/<cluster>/configdir/lsb.applications`；`LSF_ENVDIR` 未设置、找不到唯一集群目录或无写权限时报错。
- 幂等插入 `#INCLUDE "<prefix>/etc/lsf/lsb.applications.eda"` 到文件**顶部**；已存在同一行时跳过。
- 目标文件存在时，写入前用 `cp -p` 生成带时间戳的备份；通过 `mktemp` 创建同目录临时文件，避免符号链接攻击和陈旧临时文件阻塞。
- 以 root 运行时保留目标文件的权限与属主（只读目标临时放开写位后恢复原模式）；新建文件为 `644`。
- 不自动执行 `badmin reconfig`，只打印提示，由 LSF 管理员执行。

如果 `lsb.applications` 已 include 了**其他路径**的 `lsb.applications.eda`，命令会报错并以 exit 1 退出，要求人工确认，避免同名 profile 重复定义。

注意：LSF Application Profile 接入（默认执行，也可 `install.sh lsf-apps` 单独执行）的校验与写入发生在文件复制与权限设置完成之后（最终语法校验之前）。该步骤失败（rc 1）不代表主安装失败，主安装产物会保留；修正 LSF 侧问题后可重新执行。

手工接入时，在集群 `lsb.applications` 顶部加入：

```text
#INCLUDE "/shared/eda/etc/lsf/lsb.applications.eda"
```

`#INCLUDE` 路径必须是 LSF master 可读的绝对路径；`/shared/eda` 位于共享存储时满足要求。

站点定制可以写在本地 `lsb.applications` 的自有段（避免与内置 profile 同名），或复制内置文件自行维护后 include 自己的副本。

部署前检查清单：

- 集群 `lsb.applications` 是否已有同名 `Begin Application`，尤其 `generic`（很多站点已在本地定义）。
- LSF 10.1 的 Application 段不支持 `QUEUE` 关键字，内置 profile 仅设置 `RES_REQ`，队列由提交命令 `-q` 或站点队列策略控制。
- 接入后执行 `badmin reconfig`，再用 `bapp -l` 与 `bapp -l <profile>` 验证 profile 已生效。

### 5.2 内置 profile 内容

`etc/lsf/lsb.applications.eda` 为全部 29 个应用各提供一个同名 profile（`NAME` 即 `EDA_LSF_APP`，默认 `RES_REQ = rusage[mem=2000]`），并保留 `spectre_highmem`（8000）、`vcs_parallel`（4000）与 `generic`。示例：

```text
Begin Application
NAME = spectre
DESCRIPTION = Cadence Spectre Simulation
RES_REQ = rusage[mem=2000]
End Application

Begin Application
NAME = spectre_highmem
DESCRIPTION = Cadence Spectre High Memory
RES_REQ = rusage[mem=8000]
End Application

Begin Application
NAME = generic
DESCRIPTION = Generic EDA Batch Job
End Application
```

完整 profile 列表可用 `bapp -l` 查看；LSF 10.1 不支持 `QUEUE` 关键字，因此文件中不包含 `QUEUE` 行。

### 5.3 生效与验证

由 LSF 管理员重新加载并检查：

```sh
badmin reconfig
bapp -l
bapp -l spectre
```

注意：

- `mem=2000` 只是示例，实际语义取决于 `RESOURCE_RESERVE_PER_SLOT`、资源单位和队列配置。
- `-app` 不会自动分配 CPU，CPU 数量仍需通过 `-n` 或集群默认策略控制。
- `eda-run` / `eda-interactive` 的 `--memory N` 以 G 为单位（只填数字，1G = 1000MB），换算后追加 `bsub -R "rusage[mem=<N*1000>]"`，覆盖 Application Profile 的默认 `RES_REQ`；长期资源管理仍建议通过固定 Profile 与队列策略完成。
- `eda-run` 在非 dry-run 提交前会检查 profile 是否已定义（`bapp` 可用时）；未定义时提示管理员按本节部署，或重新运行 `install.sh`（默认接入）。

### 5.4 eda-top 的资源字段

`eda-top` 通过 `bjobs -o` 读取以下字段，不需要 SSH 到执行节点：

```text
jobid job_name user stat exec_host nreq_slot cpu_used mem memlimit run_time eresreq
```

- `CPU_USED` 由两次 `cpu_used` 采样计算，采样间隔由 `-i` 控制。
- `MEM_REQ` 优先取 `memlimit`，否则从 `eresreq` 的 `rusage[mem=...]` 提取。
- `MEM_REQ` 的语义（每槽或整作业）取决于 `RESOURCE_RESERVE_PER_SLOT`。
- 如果当前 LSF 版本不支持 `eresreq` 字段，脚本会自动回退到基础字段，此时 `MEM_REQ` 可能显示为 `-`。
- 基础版 LSF 10.1.0.0（无 fix pack）不支持 `nreq_slot` 与 `mem:12:G`，脚本会自动回退到 LEGACY 格式（`nalloc_slot`、宽度-only `mem`）；此时 `CPU_REQ` 为已分配槽位，而非请求槽位。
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
| `lib/`、`etc/`、`modulefiles/`、`doc/`、`tests/` | `644` | 普通用户只读 |
| `etc/profile.d/` | `644` | 登录时被 source |

`install.sh` 只设置文件权限，不主动修改 ownership/group；但 `cp -a` 会保留源文件属主，以 root 从普通用户 checkout 安装时会继承该属主。部署后须按站点策略执行 `chown`/`chgrp`，例如：

```sh
# 组名按站点实际调整
# 包属目录：管理员所有，普通用户只读
chown -R root:eda /shared/eda/bin /shared/eda/lib /shared/eda/modulefiles /shared/eda/doc /shared/eda/tests /shared/eda/etc/lsf /shared/eda/etc/profile.d
chmod -R g-w,o-w /shared/eda/bin /shared/eda/lib /shared/eda/modulefiles /shared/eda/doc /shared/eda/tests /shared/eda/etc/lsf /shared/eda/etc/profile.d

# 站点配置与 site/：保留管理员组写权限
chown -R edaadmin:eda /shared/eda/etc/eda.conf /shared/eda/etc/apps.d /shared/eda/site
chmod -R g+w,o-w /shared/eda/etc/eda.conf /shared/eda/etc/apps.d /shared/eda/site
```

`install.sh` 本身也应由管理员所有并保持 `755`，避免被替换。

建议：

- `etc/eda.conf` 和 `etc/apps.d/*.conf` 只允许 EDA 管理员组写入，普通用户只读。
- `bin/`、`lib/`、`modulefiles/` 不要让普通用户写入，避免命令或模块被替换。
- 如果由 EDA 管理员而非 root 维护，可把所有包属目录设为 `edaadmin:eda`，并保持组写权限仅限管理员组；普通用户组不要有写权限。
- `/shared/cad` 是软件安装目录，普通用户只读、只执行。
- 日志目录属于用户工程目录，由项目所有者在 `/shared/workspace/<user>/.../logs` 下写入。
- 对 `eda-run` 的 `--profile`、`--memory`、队列和日志路径增加白名单校验后再用于生产。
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

注意：不要在没有确认的情况下对 `/shared/workspace` 全量执行 `-delete`；不同项目可能有不同的保留要求。`eda-log` 和 `eda-top` 只负责查看，不负责清理日志。

## 9. 站点定制（site/ 层）

`site/` 是站点自有层，安装脚本只创建骨架，升级时永不覆盖内容：

```text
/shared/eda/site/
├── env.sh / env.csh        # 站点全局环境变量（license 服务器等）
├── cadence/                # Cadence 站点配置（cdssetup/csfLookupConfig、.cdsenv）
└── modulefiles/            # 与包内 modulefiles 路径镜像，同名遮蔽
```

### 9.1 定制方式决策表

| 需求 | 推荐方式 |
| --- | --- |
| 全站软件安装根目录不同 | 设置 `EDA_SOFTWARE_ROOT` 环境变量，无需改文件 |
| 全站常量（license 服务器、站点变量） | `site/env.sh` 和 `site/env.csh` |
| 单个工具叠加路径或变量，保留包定义 | 扩展模式：站点同名 modulefile 先 `source` 包文件绝对路径，再追加定义 |
| 与包内定义根本不同 | 完全替换：站点同名文件自包含全部定义（升级需人工同步，自行承担维护成本） |

### 9.2 扩展模式示例

```tcl
# /shared/eda/site/modulefiles/cadence/spectre/23.1
source /shared/eda/modulefiles/cadence/spectre/23.1
setenv MY_SITE_OPT $env(EDA_SOFTWARE_ROOT)/cadence/site-extra
```

该写法已在 Environment Modules 3.2.10（el7）和 4.5.2（Rocky）实测通过。

> **警告：站点同名 modulefile 内禁止 `module load` 同名模块。**
> Modules 4.5.2 会静默跳过内层 load，得到残缺环境；3.2.10 会报 `ERROR:161`（但仍部分导出变量）。
> 继承包内定义只能使用绝对路径 `source`。

### 9.3 license 变量条件设置

license 与厂商通用环境变量按**厂商**划分（`eda/vendor/{cadence,mentor,synopsys}`），各应用 Modulefile 只需 `module load eda/vendor/<vendor>`。`modulefiles/eda/vendor/` 中的文件属于包属内容，只保留可被覆盖的默认值；站点实际的 license 服务器地址与 license 文件路径应写入 `site/env.sh` 和 `site/env.csh`（登录时在 `module load` 之前加载，且同属 `site/` 层，升级不会被覆盖）。

后续在包 Modulefile 中新增 license 变量时，必须使用条件写法：

```tcl
if { ![info exists ::env(SNPSLMD_LICENSE_FILE)] } {
    setenv SNPSLMD_LICENSE_FILE 27000@default-lic.example.test
}
```

这样可保证优先级为：用户环境变量 > `site/env.sh|csh`（登录层）> 包 Modulefile 默认值。

### 9.4 加载时序与边界约束

`etc/profile.d/eda.sh|csh` 的加载顺序是：设置 `MODULEPATH`（站点目录在包目录之前）→ source `site/env.sh|csh` → 设置 `PATH`。因此：

- `site/env.sh|csh` 中**不得修改 `EDA_ROOT`**，否则后续命令会指向错误根目录。
- `site/env.sh|csh` 中不能调用 `eda-*` 命令，因为此时 `PATH` 尚未加入 `$EDA_ROOT/bin`。
- profile.d 的守卫只检查路径是否存在，不纠正顺序。如果管理员在登录脚本中手工预置 `MODULEPATH`，必须自行保证 `$EDA_ROOT/site/modulefiles` 位于包 `modulefiles` 之前。
- `EDA_CONFIG` 在 `eda/base` 中为条件设置（已存在则保留），`site/env` 可以覆盖它。
- 非默认 `--prefix` 部署时，默认生成的脚本仅在 `EDA_ROOT` 未设置时将其设为安装前缀（已设置则保留）；手工部署或手工写 loader 时需自行 `export EDA_ROOT`。
- 生成的脚本先 source `$LSF_ROOT/conf/profile.lsf|cshrc.lsf` 的本地快照，再 source 包内 EDA profile 的本地快照，因此 `site/env.sh|csh` 执行时 LSF 环境变量已就绪；`LSF_ROOT` 在生成快照时写入，站点无法通过 `site/env` 重定向，需使用 `--lsf-root`。
- 生成的登录脚本从 `/etc/profile.d/eda.d/` 本地快照读取 LSF profile、包内 profile、`site/env` 与补全，登录阶段不访问 NFS/autofs；`site/env.sh|csh` 或其依赖的补全/LSF profile 变更后需重新执行 `install.sh environment` 同步快照。root 登录直接跳过初始化；需要时由 root 手动执行 `. /etc/profile.d/eda.d/load.sh`（C Shell 为 `source /etc/profile.d/eda.d/load.csh`）。

### 9.5 RHEL 系 C Shell 假设

在 RHEL 系发行版上，`/etc/profile.d/*.csh` 由 setup 包的 `csh.login` / `csh.cshrc` 桥接。非 RHEL 系发行版需要自行保证 C Shell 登录时 source `/etc/profile.d/eda.csh`（默认生成，已包含 EDA 与 LSF 初始化）。

## 10. 升级与所有权

### 10.1 所有权边界

| 路径 | 所有权 | 升级行为 |
| --- | --- | --- |
| `bin/`、`lib/`、`modulefiles/`、`doc/`、`tests/` | 项目包 | 整体替换（先清理后安装），无废弃文件残留 |
| `etc/eda.conf`、`etc/apps.d/*.conf` | 站点 | 保留已有文件，除非使用 `--force` |
| `etc/lsf/lsb.applications.eda` | 项目包 | 随包更新 |
| `etc/profile.d/` | 项目包 | 随包更新 |
| `site/` | 站点 | 只创建骨架，永不覆盖内容 |

整体替换只针对上表中的包属目录；`etc/` 与 `site/` 不会被整体 `rm`。

`/etc/profile.d/eda.sh|csh`、`/etc/profile.d/eda.d/`（默认生成的本地快照目录）和 `/etc/profile.d/lsf.sh*.bak.*` 属于系统文件，不在包属目录内；升级时重新执行 `install.sh`（默认生成）即可覆盖登录脚本并刷新本地快照。

### 10.2 升级注意事项

- 升级前备份包属目录（至少 `bin/ lib/ modulefiles/ doc/ tests/`、`etc/lsf/`、`etc/profile.d/`），本项目不提供自动回滚机制。
- `etc/lsf` 与 `etc/profile.d` 随包更新：如果上游重命名或删除了文件，目标端旧文件不会自动清理，需要手工删除。
- 默认生成的脚本仅在 `EDA_ROOT` 未设置时将其设为安装前缀；非默认前缀部署时不要手工改回 `/shared/eda`。
- 每次执行 `install.sh` 或 `install.sh environment` 都会重新生成 `/etc/profile.d/eda.sh|csh` 并刷新 `/etc/profile.d/eda.d/` 本地快照；修改 `site/env.sh|csh`、LSF profile 或补全脚本后也需重新执行以同步登录环境。如需修改 `LSF_ROOT`，重新运行并传入 `--lsf-root`（或交互输入）即可。
- LSF Application Profile 接入（默认启用）的校验与写入发生在文件复制与权限设置完成之后（最终语法校验之前）；其失败（rc 1）不代表主安装失败，主安装产物保留。
- `lsb.applications` 的权限与属主在以 root 运行安装程序时被保留；新建文件权限为 `644`。
- 安装脚本失败即报错退出，不会出现「安装完成」的假成功；`--dry-run` 会如实预览整体替换动作。