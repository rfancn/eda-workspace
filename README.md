# eda-workspace

基于 LSF 的标准化 EDA 作业工作区，提供统一的命令入口、Environment Modules 环境、站点策略配置，以及用户和管理员文档。

## 特性

- 统一命令：`eda-run`、`eda-interactive`、`eda-jobs`、`eda-log`、`eda-top` 等
- POSIX Shell 实现，兼容 Bash、C Shell 和 ETX 会话
- Modulefile 只负责软件环境，默认策略集中在 `etc/eda.conf` 和 `etc/apps.d`
- 策略按提交命令名解析（`EDA_APP_COMMANDS`），`eda-run` / `eda-interactive --` 混载 module 不再误拦 GUI 或错用策略
- 提交前预检命令与 LSF profile，命令缺失时自动加载 `apps.d` 默认 module（用户已加载版本优先，`--module` 可覆盖）；`eda-apps` / `eda-info` 可查看默认 module 与加载状态
- 提交后回显 jobid 和下一步引导
- `--dry-run` 命令桥：输出引号安全、可直接复制执行的完整 bsub 命令
- 命令参数安全转义，含空格/引号的参数不会被二次拆分
- 提交审计：`$EDA_LOG_DIR/.eda-submit.log`（best-effort，不阻塞提交）
- `site/` 站点定制层：全局环境变量 + 同名 modulefile 遮蔽/扩展
- 内置全部应用的 LSF Application Profile，`install.sh` 默认幂等接入 `#INCLUDE`（也可 `install.sh lsf-apps` 单独执行）
- 默认生成 `/etc/profile.d` 登录脚本（含 LSF 初始化与本地快照，登录阶段不访问 NFS，root 登录跳过；root 可 `. /etc/profile.d/eda.d/load.sh` 手动初始化），用户不需要手动 `module use`（也可 `install.sh environment` 单独执行）
- GUI 应用（Virtuoso、Verdi、vManager（含 IMC）、WaveView、SimVision）直接通过 `eda-run` 在本地 ETX/X11 桌面启动（按 `EDA_JOB_TYPE` 自动分派，不经过 LSF），`eda-submit` / `eda-interactive --` 默认阻止批处理提交
- 内置安装脚本、测试和完整的用户/管理员文档

## 环境要求

- Linux 登录节点和计算节点
- IBM Spectrum LSF 10.1 或兼容版本
- Environment Modules（Tcl Modules 或 Lmod）
- POSIX Shell（`/bin/sh`）
- EDA 软件安装在 `EDA_SOFTWARE_ROOT`，默认 `/shared/cad`（Cadence、Synopsys 及其他 EDA 共用）
- LSF 环境由 `install.sh` 默认生成的登录脚本初始化，也可由站点登录环境自行初始化

## 目录结构

```text
bin/                 # eda-* 命令
lib/                 # 公共函数、配置读取、版本
etc/
├── eda.conf         # 全局默认策略
├── apps.d/          # 各应用默认策略
├── lsf/             # 内置 LSF Application Profile
└── profile.d/       # 登录环境初始化（eda.sh / eda.csh）
modulefiles/         # EDA 软件环境模块
site/                # 站点定制层（安装时创建骨架）
doc/                 # 用户指南和管理员指南
tests/               # 自动化测试
install.sh           # 安装脚本
```

## 快速开始

### 1. 安装

```sh
sudo ./install.sh --prefix /shared/eda
```

不带选项时默认执行两步（均幂等）：

- 生成 `/etc/profile.d/eda.sh`、`eda.csh`：安装完成后依次提示输入 `LSF_ROOT`（默认从 `LSF_ENVDIR` 推导，否则 `/opt/lsf`）和 `EDA_ROOT`（默认等于 `--prefix`）；安装时把 LSF profile、包内 profile、`site/env` 与补全复制到本地 `/etc/profile.d/eda.d/`，并生成供手动加载的 `load.sh`、`load.csh`，登录脚本只读取本地快照（登录阶段不访问 NFS/autofs），且 root 登录直接跳过（需要时 `. /etc/profile.d/eda.d/load.sh` 或 `source /etc/profile.d/eda.d/load.csh`）。原有的 `/etc/profile.d/lsf.sh`、`lsf.csh` 会备份为 `.bak.<时间戳>` 后停用。非交互安装直接用默认值；自动化可用 `--lsf-root`、`--eda-root` 覆盖。生成目录固定为 `/etc/profile.d`（RHEL 系默认位置），目录不存在时安装直接报错。
- 在集群 `lsb.applications` 顶部幂等插入内置 profile 的 `#INCLUDE`（需要 LSF conf 写权限，接入后由 LSF 管理员执行 `badmin reconfig`）。

也可以只用子命令执行单个步骤：

| 命令 | 作用 |
| --- | --- |
| `install.sh` | 安装/升级包 + 生成登录脚本 + 接入 LSF profiles（默认，均幂等） |
| `install.sh environment` | 仅生成登录环境（`/etc/profile.d/eda.sh\|csh` 及本地快照） |
| `install.sh lsf-apps` | 仅接入 LSF Application Profile |
| `install.sh package` | 仅安装/升级包文件（非 root、无 LSF 的开发机） |
| `install.sh add-firewall-rules` | 在当前节点按角色添加 LSF firewalld 规则（交互式选择 master / client / compute） |
| `install.sh remove-firewall-rules` | 在当前节点按角色移除本工具添加的 LSF firewalld 规则 |

```sh
./install.sh --prefix "$HOME/eda" package
```

如果不需要自动安装 `/etc/profile.d` loader，可以手动部署。**手工部署仅适用于首次部署；升级必须使用 `install.sh`**（它按所有权边界整体替换包属目录）。如果目标已有 `etc/`，不要直接覆盖，至少先备份 `etc/eda.conf` 与 `etc/apps.d/`；`site/modulefiles` 骨架仅由 `install.sh` 创建，手工部署需自行创建：

```sh
mkdir -p /shared/eda
cp -a bin lib modulefiles doc /shared/eda/
cp -a etc /shared/eda/    # 目标已有 etc/ 时不要执行：先备份 eda.conf 与 apps.d/
mkdir -p /shared/eda/site/modulefiles
chmod 755 /shared/eda/bin/*
```

### 2. 登录环境初始化

`install.sh` 默认生成 `/etc/profile.d/eda.sh` 和 `eda.csh`（也可 `install.sh environment` 单独执行），并生成本地快照目录 `/etc/profile.d/eda.d/`（包含 `profile.lsf`、`cshrc.lsf`、`etc/profile.d/eda.sh|csh`、`site/env.sh|csh`、`etc/completions/eda.bash|tcsh` 及手动加载脚本 `load.sh`、`load.csh`）。生成的登录脚本只读取本地快照，登录阶段不访问 NFS/autofs；且 root 登录直接返回，不初始化 EDA/LSF，避免 NFS 故障阻塞排障登录。内容等价于：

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
# /etc/profile.d/eda.d/load.sh（由 install.sh 生成，root 可手动 . /etc/profile.d/eda.d/load.sh）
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

root 需要临时使用 EDA/LSF 环境时，执行 `. /etc/profile.d/eda.d/load.sh`（C Shell 为 `source /etc/profile.d/eda.d/load.csh`）即可。C Shell 对应 `source "$EDA_ROOT/etc/profile.d/eda.csh"` 和 `/opt/lsf/conf/cshrc.lsf`。包内 `$EDA_ROOT/etc/profile.d/eda.sh|csh` 只负责 `PATH`、`MODULEPATH`、`EDA_ROOT`、`EDA_CONFIG` 和 `EDA_SOFTWARE_ROOT`；LSF 初始化位于生成的加载脚本中。修改 `site/env.sh|csh`、LSF profile 或升级包后，需重新执行 `install.sh environment` 刷新本地快照。

### 3. 用户使用

```sh
# 未加载软件时，eda-run 自动使用 apps.d 默认 module
eda-run spectre input.scs

# 指定本次使用的版本
eda-run --module cadence/spectre/20.10.073-isr1 spectre input.scs

eda-jobs
eda-log 12345
```

也可以先手动 `module load cadence/spectre/20.10.073-isr1`；已加载的版本优先于默认值。

交互式资源：

```sh
eda-interactive --cpu 8
```

实时查看作业资源：

```sh
eda-top
eda-top -f
```

## 命令一览

| 命令 | 功能 |
| --- | --- |
| `eda-run` | 提交批处理作业；GUI 应用自动在本地 ETX/X11 桌面启动 |
| `eda-interactive` | 申请交互式计算资源 |
| `eda-jobs` | 查看自己的作业 |
| `eda-log` | 查看作业日志 |
| `eda-cancel` | 取消作业 |
| `eda-history` | 查看历史作业 |
| `eda-queue` | 查看可用队列 |
| `eda-hosts` | 查看计算节点 |
| `eda-info` | 查看当前 EDA 环境 |
| `eda-resources` | 查看默认资源策略 |
| `eda-apps` | 查看可用 EDA 软件 |
| `eda-top` | 实时查看作业资源使用情况 |
| `eda-submit` | 提交自定义作业脚本 |
| `eda-help` | 查看使用帮助 |

## 配置

- `modulefiles/`：软件安装路径、版本和 Module 环境
- `etc/eda.conf`：全局默认策略，例如日志目录和交互式作业默认资源
- `etc/apps.d/<app>.conf`：各应用默认策略，例如 LSF Profile、默认 CPU 和作业类型
- `etc/lsf/lsb.applications.eda`：内置 LSF Application Profile
- `etc/profile.d/`：登录环境初始化
- `site/`：站点定制层（`env.sh|csh` 全局环境、`modulefiles/` 同名遮蔽）
- `lib/`：公共 Shell 函数和配置读取

优先级：

```text
命令行参数 > 用户环境变量 > etc/apps.d > etc/eda.conf > 脚本内置默认值
```

修改 `etc/eda.conf` 或 `etc/apps.d/*.conf` 后，下一次执行命令即生效，不需要重新 `module load`。

## 文档

- 用户指南：[doc/user-guide.md](doc/user-guide.md)
- 管理员指南：[doc/admin-guide.md](doc/admin-guide.md)
- 变更记录：[CHANGELOG.md](CHANGELOG.md)
- 贡献指南：[CONTRIBUTING.md](CONTRIBUTING.md)

## 测试

```sh
sh tests/run.sh
```

推荐同时运行：

```sh
shellcheck bin/* lib/*.sh etc/profile.d/eda.sh install.sh tests/run.sh
```

可选：安装 pre-commit 后运行 `pre-commit install`，提交时自动执行 shellcheck 和测试。

## 许可证

[MIT](LICENSE)
