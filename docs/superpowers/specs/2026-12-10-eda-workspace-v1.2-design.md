# EDA Workspace v1.2 优化设计

日期：2026-12-10
状态：已与需求方逐项讨论确认，待实现
版本目标：1.2.0

## 1. 背景与目标

本项目是基于 LSF 的标准化 EDA 作业工作区，两个核心目标：

1. 降低工程师从命令行直接执行 EDA 命令迁移到 LSF 提交的心智负担；
2. 简化运维人员维护难度，做到灵活且高效。

**总定位（已确认）**：wrapper 只做便利层，强制力在 LSF（队列权限、资源上限、license 预留由 LSF 配置强制执行）。站点策略是「可被用户环境变量覆盖的默认值」，不是硬上限。高级工程师始终保留裸 `bsub` 等原生命令的使用权。

设计讨论中已在两台真实虚拟机（CentOS 7.9 + Modules 3.2.10、Rocky 8.10+Modules 4.5.2，LSF 10.1）完成只读验证与 `/tmp` 临时实测，关键结论见 §9。

## 2. 决策总账

| 编号     | 决策                                                                                                                                                  |
| -------- | ----------------------------------------------------------------------------------------------------------------------------------------------------- |
| B1       | config.sh 对调 source 顺序（先 apps.d 后 eda.conf），修复优先级与文档矛盾                                                                             |
| A2/A3    | eda-run 保持薄，不加参数透传；`--dry-run` 升级为引号安全、可复制执行的完整 bsub 命令；真实提交路径同样做安全转义；eda-submit 用户自带 `-J/-o/-e` 优先 |
| A1       | 提交后捕获 jobid，回显下一步引导命令；退出码透传                                                                                                      |
| A4       | 提交前 `command -v` 预检硬报错；apps.d 增加 `EDA_APP_COMMANDS`，策略跟命令走；不加 module conflict                                                    |
| A5       | shell 选择维持现状；eda-interactive 增加 `-- <cmd>` 命令模式                                                                                          |
| A6       | 作业数组本期不做，文档指路裸 bsub                                                                                                                     |
| B2       | 删除 `EDA_DEFAULT_MEM`；eda-resources 显示 `bapp -l` 真实内存值，LSF 不可用时指路                                                                     |
| PRECHECK | eda-run 提交前预检 application profile 是否已定义                                                                                                     |
| INCLUDE  | 项目内置 `etc/lsf/lsb.applications.eda`；`install.sh --with-lsf-apps` 幂等插入 `#INCLUDE`                                                             |
| B3       | eda/base 前缀 bug 修复；所有权边界 + 包属目录整体替换；`site/` 站点定制层；回滚机制不做；license 变量条件设置规则                                     |
| B4       | license 能力（eda-license、提交侧 license 预留）整体移入后续迭代                                                                                      |
| B5       | 最小提交审计：`logs/.eda-submit.log` 追加一行，best-effort                                                                                            |
| REVIEW   | code-review 发现的 10 项问题全部并入本期修复（§8）                                                                                                    |

## 3. 配置与策略层

### 3.1 优先级修复（B1）

`lib/eda/config.sh` 当前先 source `eda.conf` 再 source `apps.d/<app>.conf`，
两层都用 `${VAR:-default}`，导致同名变量 eda.conf 永远压过 apps.d，与文档声明的
`命令行 > 用户环境变量 > apps.d > eda.conf > 内置默认` 相反。

**修复**：对调 source 顺序——先 apps.d，后 eda.conf，两层保持 `:-` 写法。
用户已 export 的变量两层都不覆盖；apps.d 先设值，eda.conf 不覆盖。
同步更新 config.sh 注释。

### 3.2 策略跟命令走（A4-②）

问题：`EDA_APP` 是单值环境变量，后 load 的 module 覆盖先 load 的。
`vcs + verdi` 混载后提交 vcs 作业会被 verdi 的 GUI 策略误拦；
`spectre + vcs` 混载则静默拿错 profile/CPU 默认值。`--app` 只改 profile，
改不了 `EDA_JOB_TYPE`，救不了 GUI 误拦。

**设计**：

- 每份 `etc/apps.d/<app>.conf` 新增字段 `EDA_APP_COMMANDS`（空格分隔的命令名）：
  - spectre.conf：`EDA_APP_COMMANDS="spectre"`
  - vcs.conf：`EDA_APP_COMMANDS="vcs simv"`
  - verdi.conf：`EDA_APP_COMMANDS="verdi"`
  - virtuoso.conf：`EDA_APP_COMMANDS="virtuoso"`
- 新增辅助函数 `eda_resolve_app <command>`（放 `lib/eda/common.sh`）：
  取命令 basename，在子 shell 中逐个 source apps.d 配置并匹配
  `EDA_APP_COMMANDS`，返回首个匹配的 app 名；无匹配返回空。
  约定：命令名不得跨应用重复（文档写明，测试断言）。
- `eda-run` 流程重构为：解析参数 → `eda_resolve_app "$1"` →
  以解析结果设置 `EDA_APP` → source config.sh → 校验与提交。
  解析不到时回退现有行为（跟随 module 设置的 `EDA_APP`，再回退 generic）。
- `eda-interactive` 命令模式同样走解析；shell 模式不涉及。
- `eda-submit` 提交的是脚本，无命令名可解析，维持 `EDA_APP` 上下文（文档写明）。
- 不新增 module conflict：混载是合法工作流（vcs+verdi、virtuoso+spectre）。

最终优先级：`--app`（仅 profile）> 命令名映射（整份应用策略）>
`EDA_APP`（module 上下文）> generic。用户环境变量对具体值的覆盖（`:-`）不变。

### 3.3 提交前预检（A4-① + PRECHECK）

在 eda-run 校验阶段新增两道快速失败检查：

1. **命令存在性**：`command -v "$1"` 失败即报错退出（exit 1），提示
   `eda-apps` / `module load`，并注明「命令仅存在于计算节点时请直接用 bsub」。
   依据：bsub 默认继承提交环境，本地 PATH 没有的命令作业里也不会有。
   `--dry-run` 同样执行此检查。
2. **profile 已定义**：调用 `bapp` 检查 `$APP` 是否已在集群定义，未定义即报错
   指路 admin-guide §5。`--dry-run` 跳过此检查（保持离线可用）。
   `bapp` 对未定义 profile 的确切输出/退出码在实现阶段于测试集群核实。

### 3.4 内存显示（B2）

- 删除 `EDA_DEFAULT_MEM`：apps.d 各配置、eda-resources、eda-info、文档、测试。
- `eda-resources`：LSF 可用（`bapp` 在 PATH）时执行 `bapp -l "$EDA_LSF_APP"`，
  解析 `RES_REQ` 中的 `rusage[mem=...]` 显示真实值，标注来源为 LSF 运行时；
  不可用时显示指路文案 `Memory: managed by LSF profile '<app>' (bapp -l <app>)`。
  输出格式在实现阶段于测试集群核实。
- `eda-info`：内存行改为指路文案（不重复实现在线查询）。
- 每槽/整作业语义取决于 `RESOURCE_RESERVE_PER_SLOT` 的既有文档说明保留。

## 4. 提交体验

### 4.1 安全转义与 dry-run 命令桥（A2/A3）

问题：bsub 把尾部命令参数拼接为字符串交 `sh -c` 执行，含空格/引号/`$` 的参数
被二次拆分；现有 `--dry-run` 显示 `"$*"` 不反映真实拼接。

**设计**：

- 新增 `eda_quote <arg>`（common.sh）：单引号安全转义（`'` → `'\''`）。
- eda-run 组装命令时对每个命令参数做 `eda_quote`，bsub 拼接后经 `sh -c`
  解析还原为原始 argv。eda-submit 透传段与 eda-interactive 命令模式同样处理。
  注意区分两条路径：真实提交时只有**命令参数**需要转义（bsub 选项值以 argv
  传递，不经 shell 二次解析）；dry-run 展示行是一条 shell 命令，**全部参数**
  （含选项值）都要做 shell 转义才能安全复制执行。
- `--dry-run` 输出保留人类可读摘要，末行输出**完整、引号安全、可直接复制执行**
  的 bsub 命令行（含 `-app/-n/-cwd/-J/-o/-e/-q` 与转义后的命令）。
- 定位：高级工程师需要 wrapper 未覆盖的参数时，复制 dry-run 输出、**在命令词
  之前插入**所需 bsub 选项后直接执行——约定（profile、日志命名、cwd）全部保留
  在生成命令里。不在 eda-run 内做参数透传。
- 注意：bsub 语法为 `bsub [options] command [args...]`，行尾追加选项会被并入
  命令串；末行的命令部分以单个 shell 词输出（与真实提交 argv 一致，视觉上为
  二次转义），仅保证 sh/bash 粘贴执行（csh 引号语法不同）。

### 4.2 提交反馈与审计（A1 + B5）

`exec bsub` 改为「运行 → 透传输出 → 提取 jobid → 引导 → 透传退出码」：

- 捕获 bsub 输出并原样打印；用 `sed -n 's/^Job <\([0-9][0-9]*\)>.*/\1/p'`
  提取首个 jobid；仅在 rc=0 且提取成功时打印引导（失败或畸形输出不误导用户，
  行为退化到与现状一致）。

- 引导输出：

  ```text
  Next steps:
    eda-log -f <id>     # 实时查看输出（无需等作业结束）
    eda-jobtop <id>     # 查看 CPU / 内存使用
    eda-cancel <id>     # 取消作业
  ```

- 逻辑封装为 common.sh 函数，eda-run 与 eda-submit 共用。

- **审计（B5）**：提交成功后向 `$LOG_DIR/.eda-submit.log` 追加一行：
  `时间|用户|cwd|app|ncpu|queue|jobid|转义后的完整命令`。
  best-effort：写入失败（`2>/dev/null || true`）绝不阻塞提交，jobid 提取失败也照记。

- eda-submit 的 stdin 重定向（`< "$SCRIPT"`）保持不变。

### 4.3 eda-submit 选项冲突（REVIEW-4）

用户透传参数中出现 wrapper 已注入的选项（`-app/-cwd/-J/-o/-e`）时
**用户值优先**：wrapper 检测到冲突则不注入对应默认项（扫描透传 argv 中的
选项名即可），避免重复选项与日志脱离 `eda-log` 搜索目录。文档写明该规则。

### 4.4 eda-interactive 命令模式（A5-②）

- 新增 `--` 分隔：`eda-interactive -n 8 -- ./simv +args`。
  `--` 后有参数：走命令解析（§3.2）与 GUI 保护，`bsub -Is ... -- 转义命令`，
  输出实时回终端，退出码透传；无参数：维持现有 shell 行为。
- shell 选择维持 `"${SHELL:-/bin/bash}" -l` 不变（站点两种 shell 的登录初始化
  已实测完备；tcsh 的 `-l` 作为唯一标志合法）。
- GUI 保护对命令本身生效（`-- verdi` 拒绝并指路 ETX），复用命令映射。

## 5. 部署与站点定制（B3 + INCLUDE）

### 5.1 所有权边界与升级行为

| 路径                                 | 所有权 | 升级行为                             |
| ------------------------------------ | ------ | ------------------------------------ |
| `bin/ lib/ modulefiles/ doc/ tests/` | 项目包 | 整体替换（先清后装），无废弃文件残留 |
| `etc/eda.conf etc/apps.d/*.conf`     | 站点   | 保留已有文件（现状不变）             |
| `etc/lsf/lsb.applications.eda`       | 项目包 | 随包更新                             |
| `etc/profile.d/`                     | 项目包 | 随包更新（现状不变）                 |
| `site/`                              | 站点   | install.sh 只创建骨架，永不覆盖内容  |

整体替换仅针对上表包属目录，`etc/`、`site/` 绝不 rm。`--dry-run` 如实预览。
回滚机制不做；文档写明「升级前备份包属目录」。

### 5.2 eda/base 前缀修复（REVIEW-2）

`modulefiles/eda/base` 改用与软件 modulefiles 一致的条件模式：
`::env(EDA_ROOT)` 存在则用之，否则回退 `/shared/eda`；
`EDA_CONFIG`、`PATH` 前置均基于该值。`--prefix` 安装不再被 module load 破坏。

### 5.3 site/ 站点定制层

```text
/shared/eda/site/
├── env.sh / env.csh        # 站点全局环境变量（license 服务器等）
└── modulefiles/            # 与包内路径镜像，同名遮蔽
```

- profile.d（sh/csh 两版）：MODULEPATH 前置 `$EDA_ROOT/site/modulefiles`
  （排在包 modulefiles 之前）；守卫 source `$EDA_ROOT/site/env.sh|csh`
  （`-r` 可读才加载，未创建零影响）。幂等性保持。
- install.sh：创建 `site/modulefiles` 骨架（已存在则不动）。
- 三种定制模式（admin-guide 新增「站点定制」一节）：
  1. 全站常量（license 服务器）→ `site/env.sh|csh`；
  2. 扩展模式 → 站点同名 modulefile 首行
     `source <包文件绝对路径>` 再叠加 setenv（已双平台实测，§9）；
  3. 完全替换 → 站点同名文件自包含全部定义（升级需人工同步，文档明示权衡）。
- **醒目警告**：站点同名文件内绝不能 `module load` 同名模块——实测 Rocky
  Modules 4.5.2 会静默跳过内层 load 给出残缺环境，el7 3.2.10 报 Tcl 错误。
  继承只能用绝对路径 `source`。
- 软件路径差异继续用 `EDA_SOFTWARE_ROOT` 环境变量，无需改文件。

### 5.4 license 变量条件设置规则（将来约束）

后续往包 modulefiles 加 license 变量时必须用条件模式：

```tcl
if { ![info exists ::env(SNPSLMD_LICENSE_FILE)] } {
    setenv SNPSLMD_LICENSE_FILE 27000@default-lic.example.test
}
```

保证优先级：用户环境变量 > site/env（登录层）> 包 modulefile 默认值。
写入 admin-guide「新增软件版本」checklist。

### 5.5 LSF profile 内置与 #INCLUDE 接入

- 新增 `etc/lsf/lsb.applications.eda`：admin-guide §5 的 6 个 profile
  （spectre、spectre_highmem、vcs、vcs_parallel、verdi、generic）原样落盘。
- 依据：LSF 10.1 `lsb.applications` 原生支持 `#INCLUDE "path"`
  （已从 VM 上 LSF 自带 man 手册核实）。
- `install.sh --with-lsf-apps`：
  - 定位 `$LSF_ENVDIR/lsbatch/<cluster>/configdir/lsb.applications`；
    `LSF_ENVDIR` 未设置时报错指路初始化 LSF 环境；
    恰有一个集群目录时自动处理，多个时报错要求手工选择；
  - 幂等：目标行已存在则跳过；
  - 插入前备份（`cp -p` 加时间戳后缀），`#INCLUDE` 行插入文件**顶部**
    （man 手册示例即 include 在前、本地段在后）；
  - 不自动执行 `badmin reconfig`，打印提示由 LSF 管理员执行；
  - 需要 LSF conf 目录写权限（通常 root），`--dry-run` 支持。
- 站点定制写本地 `lsb.applications` 自有段（避免与内置同名），
  或复制内置文件自维护后 include 自己的副本（文档说明两种模式）。
- `#INCLUDE` 路径必须是 LSF master 可读的绝对路径（/shared/eda 为 NFS，满足）。

## 6. 日志与查询

### 6.1 eda-log 查询顺序（REVIEW-10）

本地日志文件已命中且非 `-f` 时直接读文件，跳过 `bjobs` RPC；
未命中或 `-f` 时维持现有 bjobs 状态 → bpeek → 文件回退逻辑。

### 6.2 公共库缺失明确报错（REVIEW-7）

所有命令对 `lib/eda/common.sh`（及 config.sh）的加载从「可读才 source」
改为「缺失即明确报错退出」：`Incomplete installation: <path> not found`。
避免库缺失时出现 `eda_is_uint: not found` → `Invalid JOBID` 的误导链。

### 6.3 校验逻辑去重（REVIEW-8）

GUI 保护、profile 名校验、日志目录创建/可写检查收敛为 common.sh 函数
（`eda_guard_gui`、`eda_validate_profile`、`eda_prepare_logdir`），
eda-run / eda-submit / eda-interactive 命令模式共用。

## 7. 文档与版本

- user-guide：新命令模式、提交引导、dry-run 命令桥用法、内存显示说明、
  作业数组指路裸 bsub、eda-submit 冲突规则。
- admin-guide：站点定制一节（三模式 + 循环引用警告 + 决策表）、#INCLUDE
  部署一节、所有权/升级一节、license 条件设置规则、RHEL 系 profile.d
  桥接假设说明、`EDA_DEFAULT_NCPU`/`EDA_INTERACTIVE_NCPU` 变量表修正
  （REVIEW-6：interactive 实际读 `EDA_INTERACTIVE_NCPU`）。
- README：特性与命令表同步。
- CHANGELOG 增加 1.2.0；`lib/eda/version` 升为 1.2.0。

## 8. Review 修复清单（code-review 已确认，全部并入）

1. install.sh `run()` 失败检测：mkdir/cp 失败立即报错退出非零，
   末尾语法检查在 bin 目录缺失时同样判失败，杜绝「安装完成」假成功。
2. eda/base 硬编码前缀 → §5.2。
3. config 优先级 → §3.1。
4. eda-submit 选项冲突 → §4.3。
5. admin-guide 变量名错误 → §7。
6. tests/run.sh 环境泄漏：测试开头清理继承的 `EDA_*` 变量，
   保证开发者已 load module 的环境下测试结果与 CI 一致。
7. common.sh 缺失报错 → §6.2。
8. 校验去重 → §6.3。
9. install.sh 权限覆盖补全：doc/、tests/ 文件 644（目录 755）。
10. eda-log 查询顺序 → §6.1。

## 9. 已完成的实测验证（2026-12-10）

| 验证项                                | 平台                                | 结论                                                                                        |
| ------------------------------------- | ----------------------------------- | ------------------------------------------------------------------------------------------- |
| RHEL 系 csh/tcsh 加载 profile.d/*.csh | el7 setup-2.8.71 / el8 setup-2.12.2 | csh.login（登录）与 csh.cshrc 的 `!$?loginsh` 分支（非登录）均遍历 source；lsf.csh 实测生效 |
| tcsh `-l` 唯一标志合法                | el7 tcsh 6.18 / el8 tcsh 6.20       | `tcsh -l` 单独使用 loginsh=1 且 LSF 环境完整；`-l -c` 组合才被拒（手册：-l 须为唯一标志）   |
| site 同名遮蔽 + source 扩展           | Modules 3.2.10 / 4.5.2              | 包变量 + 站点变量全部就位；嵌套 module load 正常；unload 干净；撤 site 目录回退包定义       |
| 循环引用坑                            | 同上                                | 4.5.2 静默残缺环境；3.2.10 报 ERROR:161 但仍部分导出 → 文档明令禁止                         |
| LSF #INCLUDE 支持                     | LSF 10.1 man（VM 自带）             | lsb.applications.5 明确支持 `#INCLUDE "path"`，badmin reconfig 生效                         |
| 集群 profile 现状                     | 两套测试集群                        | lsb.applications 均为空模板（bapp 无 profile）→ 部署时需 §5.5 接入                          |
| el7 Modules 缺口                      | CentOS 7.9 VM                       | 讨论期间已由需求方补装 environment-modules 3.2.10                                           |

## 10. 测试计划

tests/run.sh 扩展（沿用现有 fake bsub 模式，新增 fake bapp）：

1. 配置优先级：apps.d 覆盖 eda.conf 同名变量；用户 env 覆盖两者。
2. 命令映射：vcs+verdi 混载上下文（EDA_APP=verdi）下提交 vcs 命令 →
   取 vcs 策略、不被 GUI 拦截；未知命令回退 EDA_APP；命令名跨应用唯一性断言。
3. 预检：命令不存在 → 报错退出；fake bapp 报未定义 → 报错指路；
   dry-run 跳过 bapp 检查但保留命令检查。
4. 转义：含空格/单引号/`$` 的参数经 fake bsub 收到的 argv 与原始一致；
   dry-run 末行输出可被 `sh -n` 解析且含转义。
5. 提交反馈：fake bsub 输出 `Job <123> ...` → 引导含 123；bsub 非零退出 →
   退出码透传、无引导；输出格式异常 → 无引导不报错。
6. 审计：提交后 `.eda-submit.log` 含预期字段；日志目录不可写时提交仍成功。
7. eda-submit：用户 `-o/-J` 优先，无重复选项。
8. eda-interactive：`-- cmd` 走 fake bsub 收到 `-Is` 与转义命令；
   `-- verdi` 被 GUI 拦截；无 `--` 行为不变。
9. eda-resources：fake bapp 输出 RES_REQ → 显示真实值；无 bapp → 指路文案。
10. install.sh：不可写 prefix → 非零退出且无「安装完成」；
    --with-lsf-apps 在临时 LSF confdir 上幂等（两次运行仅一行 INCLUDE、有备份）；
    包属目录残留文件被清除、etc/site 保留。
11. profile.d：site MODULEPATH 前置 + 双 source 幂等（sh/csh）。
12. eda-log：本地命中且无 bjobs 的环境直接读文件。
13. 环境清理：测试在预置 EDA_* 污染环境下结果不变。

CI：shellcheck 阈值与现状一致；modulecmd 相关测试沿用「工具缺失则 SKIP」模式。
验收：`sh tests/run.sh` 全过 + shellcheck 无 error + 上述场景在测试集群抽查。

## 11. 范围外（本期不做）

- 作业数组（-J name[1-N]、%I 日志、数组取消/查询）→ 裸 bsub。
- license 能力（eda-license、提交侧 license 资源预留）。
- eda-run 参数透传（--bsub 之类）与 -m/-R 选项。
- 版本化安装/回滚机制。
- 内存显示的离线文件解析 hybrid 模式。

## 12. 实现顺序建议（供实现计划参考）

1. 基础层：config.sh 顺序、common.sh（报错/去重/转义/反馈/审计/解析函数）、测试环境清理。
2. eda-run：重构解析→映射→配置流程、预检、转义、dry-run 桥、反馈。
3. eda-submit / eda-interactive / eda-log / eda-resources / eda-info 同步。
4. 部署侧：eda/base 修复、site 层、install.sh（失败检测/整体替换/权限/--with-lsf-apps）、etc/lsf 文件。
5. 文档、CHANGELOG、版本号、CI 核对。