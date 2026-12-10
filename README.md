# eda-workspace

基于 LSF 的标准化 EDA 作业工作区，提供统一的命令入口、Environment Modules 环境、站点策略配置，以及用户和管理员文档。

## 特性

- 统一命令：`eda-run`、`eda-interactive`、`eda-jobs`、`eda-log`、`eda-jobtop` 等
- POSIX Shell 实现，兼容 Bash、C Shell 和 ETX 会话
- Modulefile 只负责软件环境，默认策略集中在 `etc/eda.conf` 和 `etc/apps.d`
- 策略按提交命令名解析（`EDA_APP_COMMANDS`），`eda-run` / `eda-interactive --` 混载 module 不再误拦 GUI 或错用策略
- 提交前预检命令与 LSF profile，提交后回显 jobid 和下一步引导
- `--dry-run` 命令桥：输出引号安全、可直接复制执行的完整 bsub 命令
- 命令参数安全转义，含空格/引号的参数不会被二次拆分
- 提交审计：`$EDA_LOG_DIR/.eda-submit.log`（best-effort，不阻塞提交）
- `site/` 站点定制层：全局环境变量 + 同名 modulefile 遮蔽/扩展
- 内置 6 个 LSF Application Profile，`install.sh --with-lsf-apps` 幂等接入 `#INCLUDE`
- 支持 `/etc/profile.d` 全局初始化，用户不需要手动 `module use`
- GUI 应用（Virtuoso、Verdi）默认阻止通过批处理提交
- 内置安装脚本、测试和完整的用户/管理员文档

## 环境要求

- Linux 登录节点和计算节点
- IBM Spectrum LSF 10.1 或兼容版本
- Environment Modules（Tcl Modules 或 Lmod）
- POSIX Shell（`/bin/sh`）
- EDA 软件安装在 `EDA_SOFTWARE_ROOT`，默认 `/shared/eda/software`
- LSF 环境变量由站点的登录环境初始化，本项目不负责启动 LSF

## 目录结构

```text
bin/                 # eda-* 命令
lib/eda/             # 公共函数、配置读取、版本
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
sudo ./install.sh --prefix /shared/eda --with-profile
```

需要把内置 LSF Application Profile 接入集群时，追加 `--with-lsf-apps`（需要 LSF conf 写权限，接入后由 LSF 管理员执行 `badmin reconfig`）：

```sh
sudo ./install.sh --prefix /shared/eda --with-profile --with-lsf-apps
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

Bash / POSIX Shell 推荐在 `/etc/profile.d/eda.sh` 放一个 loader：

```sh
if [ -r /shared/eda/etc/profile.d/eda.sh ]; then
    . /shared/eda/etc/profile.d/eda.sh
fi
```

C Shell 在 `/etc/csh.cshrc` 或 `/etc/csh.login` 中 source：

```csh
if ( -r /shared/eda/etc/profile.d/eda.csh ) then
    source /shared/eda/etc/profile.d/eda.csh
endif
```

初始化文件会设置 `PATH`、`MODULEPATH`、`EDA_ROOT`、`EDA_CONFIG` 和 `EDA_SOFTWARE_ROOT`。

### 3. 用户使用

```sh
module load cadence/spectre/23.1
eda-run spectre input.scs
eda-jobs
eda-log 12345
```

交互式资源：

```sh
eda-interactive -n 8
```

实时查看作业资源：

```sh
eda-jobtop
eda-jobtop -f
```

## 命令一览

| 命令 | 功能 |
| --- | --- |
| `eda-run` | 提交批处理作业 |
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
| `eda-jobtop` | 实时查看作业资源使用情况 |
| `eda-submit` | 提交自定义作业脚本 |
| `eda-help` | 查看使用帮助 |

## 配置

- `modulefiles/`：软件安装路径、版本和 Module 环境
- `etc/eda.conf`：全局默认策略，例如日志目录和交互式作业默认资源
- `etc/apps.d/<app>.conf`：各应用默认策略，例如 LSF Profile、默认 CPU 和作业类型
- `etc/lsf/lsb.applications.eda`：内置 LSF Application Profile
- `etc/profile.d/`：登录环境初始化
- `site/`：站点定制层（`env.sh|csh` 全局环境、`modulefiles/` 同名遮蔽）
- `lib/eda/`：公共 Shell 函数和配置读取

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
shellcheck bin/* lib/eda/*.sh etc/profile.d/eda.sh install.sh tests/run.sh
```

可选：安装 pre-commit 后运行 `pre-commit install`，提交时自动执行 shellcheck 和测试。

## 许可证

[MIT](LICENSE)
