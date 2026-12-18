# 合并 eda-gui 到 eda-run 设计

日期：2026-12-18
状态：已与需求方确认，待实现

## 1. 背景与目标

当前 GUI 应用（`EDA_JOB_TYPE=gui`，如 virtuoso、verdi、vmanager、wv、simvision）需要通过独立的 `eda-gui` 命令在本地 ETX/X11 桌面启动，批处理应用使用 `eda-run` 提交 LSF。用户需要记住两条命令及其适用范围。

目标：把 `eda-gui` 合并进 `eda-run`，由 `eda-run` 根据解析出的应用配置自动分派本地 GUI 启动或 LSF 批处理提交，对用户透明，减少一条命令和用户心智负担。

## 2. 决策

| 编号 | 决策 |
|------|------|
| D1 | 直接删除 `bin/eda-gui`，不保留兼容别名 |
| D2 | 分派只看 `etc/apps.d/<app>.conf` 的默认 `EDA_JOB_TYPE`：`gui` 走本地启动，其余走 LSF 批处理，忽略 `EDA_JOB_TYPE` 环境变量覆盖 |
| D3 | GUI 路径下显式传入的 LSF 专有选项（`--cpu`、`--queue`、`--job-name`、`--log-dir`、`--profile`、`--memory`）静默忽略，也不对其值做校验；`--module` 仍生效 |
| D4 | GUI 路径下 `--dry-run` 打印本地启动计划但不执行 GUI |
| D5 | 新增 `lib/gui.sh` 封装 GUI 启动逻辑，`bin/eda-run` 只负责解析、分派与批处理 |

## 3. 行为设计

### 3.1 eda-run 分派流程

1. 解析命令行选项（保持现有选项集与 `--help`）。
2. 按命令 basename 调用 `eda_resolve_app` 解析应用；解析不到时保持现有批处理行为（沿用 module 上下文的 `EDA_APP`）。
3. 若解析到应用，用 `eda_app_job_type`（读取应用配置默认值，忽略环境变量覆盖）判断类型：
   - `gui` → 进入 GUI 路径（§3.2）。
   - `batch` / 未配置 → 进入现有批处理路径：校验选项值、自动加载默认 module、校验命令、组装并提交 `bsub`。
4. 若未解析到应用 → 进入现有批处理路径。

批处理选项的值校验（`--cpu`、`--profile`、`--queue`、`--memory`）移到确定走批处理路径之后执行。

### 3.2 GUI 启动路径

复用原 `eda-gui` 的全部行为：

- 校验 `--module` 值（如提供）。
- 命令不在 PATH 且未指定 `--module` 时，自动加载应用默认 module；`--module` 显式指定时总是加载。
- 校验 module 设置的 `EDA_APP` 与解析出的应用一致。
- 校验命令可执行；缺失时给出 module 相关提示。
- `DISPLAY` 未设置时探测当前用户的 ETX 会话显示（`:N`），探测失败报错退出。
- `--dry-run`：打印本地启动计划（应用、module 及来源、命令、工作目录、DISPLAY 及自动探测标记、最终 `exec` 命令行），退出 0。打印前完成应用解析、module 选择与值校验、DISPLAY 解析；不实际加载 module、不校验命令已在 PATH、不执行目标命令。若命令已在 PATH 则显示解析后的绝对路径，否则显示命令名。
- 非 dry-run：打印 Module / Command / DISPLAY 提示到 stderr，`exec` 目标命令并透传参数。

### 3.3 GUI 保护逻辑

`eda_guard_gui` 仍供 `eda-submit` 与 `eda-interactive --` 使用：

- 判断依据改为应用配置的默认类型（忽略 `EDA_JOB_TYPE` 环境变量覆盖），不再允许 `EDA_JOB_TYPE=batch` 环境变量绕过。
- 错误提示更新为引导使用 `eda-run` 在 ETX/X11 桌面启动 GUI 应用，删除 `eda-gui` 与 `EDA_JOB_TYPE=batch` 覆盖说明。

## 4. 代码结构

- `bin/eda-run`：选项解析、应用解析与分派、现有批处理流程；`--help` 增加 GUI 应用说明与示例。
- `lib/gui.sh`：新增，提供 `eda_launch_gui`，包含 module 加载、命令校验、DISPLAY 探测、启动信息输出、dry-run 计划与 exec。
- `lib/common.sh`：更新 `eda_guard_gui` 判断与提示文案。
- 删除 `bin/eda-gui`。

## 5. 配套更新

- 补全：
  - `etc/completions/eda.bash`：`eda-run` 补全不再按 `EDA_JOB_TYPE` 过滤，补全所有应用命令；选项补全包含 `--module` 与批处理选项；移除 `eda-gui` 补全注册及 `_eda_gui` 函数。
  - `etc/completions/eda.tcsh`：移除 `eda-gui` 补全，`eda-run` 使用通用命令补全。
  - `etc/profile.d/eda.sh`、`etc/profile.d/eda.csh`：移除 `eda-gui` 相关注册（如有）。
- 文档：`bin/eda-help`、`README.md`、`doc/user-guide.md`、`doc/admin-guide.md`、`CHANGELOG.md` 更新命令表、示例、GUI 应用说明和 `EDA_JOB_TYPE` 语义。
- 测试 `tests/run.sh`：
  - 将 4.4 的 `eda-gui` 用例迁移为 `eda-run` GUI 分派用例：本地启动、自动加载 module、`--module` 覆盖、DISPLAY 探测、参数透传、`--` 分隔符、批处理应用走批处理、GUI 应用静默忽略批处理选项、`--dry-run` 打印计划、`EDA_JOB_TYPE` 环境覆盖不再生效。
  - 更新 `eda-submit` / `eda-interactive` GUI 拦截提示断言。
  - 更新 bash/tcsh 补全测试，移除 `eda-gui` 相关断言，补充 `eda-run` 补全同时包含 GUI 与批处理命令的断言。

## 6. 非目标

- 不改变批处理提交流程与 `bsub` 选项组装。
- 不改变 `eda-submit`、`eda-interactive` 的功能范围。
- 不保留 `eda-gui` 兼容别名或弃用过渡期。