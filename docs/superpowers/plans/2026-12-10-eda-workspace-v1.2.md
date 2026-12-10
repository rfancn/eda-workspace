# EDA Workspace v1.2 实现计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 按已批准规格 `docs/superpowers/specs/2026-12-10-eda-workspace-v1.2-design.md` 实现 v1.2：配置优先级修复、策略跟命令走、提交预检/反馈/审计、dry-run 命令桥、安全转义、site 站点层、LSF profile #INCLUDE 接入、内存显示改读运行时，以及 code-review 十项修复。

**Architecture:** POSIX Shell 命令层（bin/）+ 公共函数库（lib/eda/common.sh）+ 策略配置（etc/）+ Environment Modules（modulefiles/ + site/modulefiles/）。强制力在 LSF，wrapper 只做便利层。所有改动 TDD：先在 tests/run.sh 写失败断言，再实现。

**Tech Stack:** POSIX sh、Tcl（modulefiles）、awk/sed、LSF 10.1（bsub/bapp）、Environment Modules 3.2/4.5。测试沿用 tests/run.sh 自有断言框架 + fake bsub/bapp 模式。

**约定：**
- 提交信息用 conventional commits（feat/fix/test/docs/chore），**不加任何署名行**（用户全局禁用 attribution）。
- 每个任务结束跑 `sh tests/run.sh` 全量 + `shellcheck -S error bin/* lib/eda/*.sh etc/profile.d/eda.sh install.sh tests/run.sh`（shellcheck 缺失则跳过并说明）。
- 校验类错误 exit 2，环境/资源类错误 exit 1（与现状一致）。
- 实测依据：`bapp -l <未定义>` 返回 **exit 0** 且输出 "No application profiles found."（2026-12-10 于 Rocky VM 核实），预检必须查输出内容。

---

### Task 1: 测试环境清理 + 配置优先级修复（B1 / REVIEW-6）

**Files:**
- Modify: `tests/run.sh`（顶部加环境清理；新增第 13 节）
- Modify: `lib/eda/config.sh`（对调 source 顺序）

- [ ] **Step 1: 测试顶部加 EDA_* 环境清理**

在 `tests/run.sh` 的 `ROOT=...` 行之前插入：

```sh
# 清理继承的 EDA_* 环境变量，避免开发者已 load module 时污染测试
for _v in $(env | sed -n 's/^\(EDA_[A-Za-z0-9_]*\)=.*/\1/p'); do
    unset "$_v"
done
unset _v
```

- [ ] **Step 2: 写失败测试（apps.d 应覆盖 eda.conf 同名变量）**

在 `tests/run.sh` 末尾统计输出之前新增：

```sh
# 13. 配置优先级：apps.d > eda.conf，用户 env > 两者
PRIO_ROOT="$TMP_ROOT/prio-root"
mkdir -p "$PRIO_ROOT/etc/apps.d"
cat > "$PRIO_ROOT/etc/eda.conf" <<'EOF'
EDA_LOG_DIR=${EDA_LOG_DIR:-global-logs}
EDA_DEFAULT_NCPU=${EDA_DEFAULT_NCPU:-2}
EOF
cat > "$PRIO_ROOT/etc/apps.d/spectre.conf" <<'EOF'
EDA_LSF_APP=${EDA_LSF_APP:-spectre}
EDA_LOG_DIR=${EDA_LOG_DIR:-spectre-logs}
EDA_DEFAULT_NCPU=${EDA_DEFAULT_NCPU:-8}
EOF
prio_val() {
    (
        EDA_ROOT="$PRIO_ROOT"
        EDA_APP=spectre
        export EDA_ROOT EDA_APP
        if [ $# -gt 0 ]; then export "$@"; fi
        sh -c '. "$1/lib/eda/config.sh"; printf "%s|%s" "${EDA_LOG_DIR:-}" "${EDA_DEFAULT_NCPU:-}"' sh "$ROOT"
    )
}
assert_eq "spectre-logs|8" "$(prio_val)" "priority: apps.d overrides eda.conf"
assert_eq "user-logs|32" "$(prio_val EDA_LOG_DIR=user-logs EDA_DEFAULT_NCPU=32)" "priority: user env overrides both"
```

- [ ] **Step 3: 运行验证失败**

Run: `sh tests/run.sh 2>&1 | grep -A1 "priority:"`
Expected: 「apps.d overrides eda.conf」FAIL（got `global-logs|2`）；用户 env 用例在旧实现下也通过（属回归保护，非缺陷）。

- [ ] **Step 4: 修复 config.sh（对调顺序）**

`lib/eda/config.sh` 全文替换为：

```sh
#!/bin/sh
# EDA 全局配置读取逻辑
# 在命令脚本中 source 本文件后，可使用 EDA_* 变量。
# 优先级：用户环境变量 > etc/apps.d > etc/eda.conf > 脚本内置默认值。
# 实现：先 source apps.d 再 source eda.conf，两层均用 ${VAR:-default}，
# 已设值（用户 env 或 apps.d）不会被后加载层覆盖。

EDA_ROOT=${EDA_ROOT:-/shared/eda}
EDA_CONFIG=${EDA_CONFIG:-$EDA_ROOT/etc/eda.conf}

# 先读取当前应用的配置；EDA_APP 由软件 Modulefile 或命令映射设置
case "${EDA_APP:-}" in
    ''|*[!A-Za-z0-9_-]*)
        ;;
    *)
        if [ -r "$EDA_ROOT/etc/apps.d/$EDA_APP.conf" ]; then
            . "$EDA_ROOT/etc/apps.d/$EDA_APP.conf"
        fi
        ;;
esac

# 再读取全局配置（不覆盖上面已设的值）
if [ -r "$EDA_CONFIG" ]; then
    . "$EDA_CONFIG"
fi
```

- [ ] **Step 5: 全量测试通过**

Run: `sh tests/run.sh`
Expected: `Failed: 0`（原有 config 用例不受影响：eda.conf 未定义 NCPU/MEM）。

- [ ] **Step 6: Commit**

```bash
git add tests/run.sh lib/eda/config.sh
git commit -m "fix: 配置优先级改为 apps.d 覆盖 eda.conf，测试清理 EDA_* 环境泄漏"
```

---

### Task 2: common.sh 基础函数（REVIEW-7/8 + A3 转义）

**Files:**
- Modify: `lib/eda/common.sh`
- Modify: `tests/run.sh`（新增第 14 节）

- [ ] **Step 1: 写失败测试**

在 tests/run.sh 统计输出前新增：

```sh
# 14. common.sh 基础函数
common_out=$(EDA_ROOT="$ROOT" sh -c '
    . "$EDA_ROOT/lib/eda/common.sh"
    printf "%s\n" "$(eda_quote "a b")"
    printf "%s\n" "$(eda_quote "it'\''s")"
    printf "%s\n" "$(eda_quote "\$HOME")"
    q=$(eda_quote "x y'\''z")
    eval "set -- $q"
    printf "argc=%s arg1=%s\n" "$#" "$1"
')
assert_contains "'a b'" "$common_out" "quote: space arg"
assert_contains "'it'\\''s'" "$common_out" "quote: single quote"
assert_contains "'\$HOME'" "$common_out" "quote: dollar literal"
assert_contains "argc=1 arg1=x y'z" "$common_out" "quote: eval roundtrip"

# 缺库明确报错（用空目录模拟不完整安装）
mkdir -p "$TMP_ROOT/broken-install"
broken_out=$(EDA_ROOT="$TMP_ROOT/broken-install" "$ROOT/bin/eda-cancel" 123 2>&1)
broken_rc=$?
assert_eq "1" "$broken_rc" "missing lib: exit code"
assert_contains "Incomplete installation" "$broken_out" "missing lib: message"
```

- [ ] **Step 2: 运行验证失败**

Run: `sh tests/run.sh 2>&1 | grep -E "quote:|missing lib:"`
Expected: FAIL（eda_quote 不存在；缺库时现输出误导性的 Invalid JOBID）。

- [ ] **Step 3: 扩充 common.sh**

在 `lib/eda/common.sh` 末尾追加（保留原有函数；`eda_validate_cpu` 整体替换为下面的 exit 2 版本）：

```sh
# 校验 CPU 数量必须为正整数（校验类错误 exit 2）
eda_validate_cpu() {
    eda_is_uint "$1" || { eda_error "Invalid CPU count: $1"; exit 2; }
    [ "$1" -ge 1 ] || { eda_error "CPU must be >= 1"; exit 2; }
}

# 校验 Application Profile 名
eda_validate_profile() {
    case "$1" in
        ''|*[!A-Za-z0-9._-]*)
            eda_error "Invalid application profile: $1"
            exit 2
            ;;
    esac
}

# 校验队列名（调用方保证非空）
eda_validate_queue() {
    case "$1" in
        *[!A-Za-z0-9._-]*)
            eda_error "Invalid queue name: $1"
            exit 2
            ;;
    esac
}

# 单引号安全转义：供 bsub 命令拼接与 dry-run 展示使用
eda_quote() {
    printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
}

# GUI 应用批处理保护
eda_guard_gui() {
    if [ "${EDA_JOB_TYPE:-}" = "gui" ]; then
        eda_error "${EDA_APP:-This application} is a GUI application (EDA_JOB_TYPE=gui)."
        echo "Use an ETX session instead, or set EDA_JOB_TYPE=batch to override." >&2
        exit 1
    fi
}

# 日志目录创建与可写检查
eda_prepare_logdir() {
    if [ ! -d "$1" ]; then
        mkdir -p "$1" || eda_die "Cannot create log directory: $1"
    fi
    if [ ! -w "$1" ]; then
        eda_die "Log directory is not writable: $1"
    fi
}
```

- [ ] **Step 4: 全部 bin/ 命令改为缺库即报错**

每个 `bin/eda-*` 脚本顶部的加载块，从：

```sh
EDA_ROOT=${EDA_ROOT:-/shared/eda}
if [ -r "$EDA_ROOT/lib/eda/common.sh" ]; then
    . "$EDA_ROOT/lib/eda/common.sh"
fi
```

改为：

```sh
EDA_ROOT=${EDA_ROOT:-/shared/eda}
if [ ! -r "$EDA_ROOT/lib/eda/common.sh" ]; then
    echo "ERROR: Incomplete installation: $EDA_ROOT/lib/eda/common.sh not found" >&2
    exit 1
fi
. "$EDA_ROOT/lib/eda/common.sh"
```

对 source config.sh 的脚本（eda-run/eda-submit/eda-interactive/eda-resources/eda-info），config.sh 加载块同样改为：

```sh
if [ ! -r "$EDA_ROOT/lib/eda/config.sh" ]; then
    eda_die "Incomplete installation: $EDA_ROOT/lib/eda/config.sh not found"
fi
. "$EDA_ROOT/lib/eda/config.sh"
```

（eda-run/eda-interactive 的 config 加载位置在 Task 4/7 重构时移动，此处先就地改。）

- [ ] **Step 5: 全量测试 + shellcheck**

Run: `sh tests/run.sh && shellcheck -S error bin/* lib/eda/*.sh etc/profile.d/eda.sh install.sh tests/run.sh`
Expected: Failed: 0；shellcheck 无输出。

- [ ] **Step 6: Commit**

```bash
git add lib/eda/common.sh bin/ tests/run.sh
git commit -m "feat: common.sh 增加转义/校验/保护公共函数，缺库明确报错"
```

---

### Task 3: 策略跟命令走（A4-②）+ Task 2 审查加固

**Files:**
- Modify: `etc/apps.d/spectre.conf` `etc/apps.d/vcs.conf` `etc/apps.d/verdi.conf` `etc/apps.d/virtuoso.conf`
- Modify: `lib/eda/common.sh`（eda_resolve_app + 加固）
- Modify: `bin/eda-jobtop`（加载块移至脚本顶部）
- Modify: `tests/run.sh`（第 15 节）

- [ ] **Step 1: 写失败测试**

```sh
# 15. 命令名 → 应用策略映射
resolve_out=$(EDA_ROOT="$ROOT" sh -c '
    . "$EDA_ROOT/lib/eda/common.sh"
    printf "%s\n" "$(eda_resolve_app vcs)"
    printf "%s\n" "$(eda_resolve_app simv)"
    printf "%s\n" "$(eda_resolve_app spectre)"
    printf "%s\n" "$(eda_resolve_app verdi)"
    printf "[%s]\n" "$(eda_resolve_app unknown_cmd)"
')
assert_eq "vcs
vcs
spectre
verdi
[]" "$resolve_out" "resolve: command names map to app policies"

# vcs+verdi 混载上下文：EDA_APP=verdi 时按命令仍解析出 vcs
mixed_out=$(EDA_ROOT="$ROOT" EDA_APP=verdi sh -c '
    . "$EDA_ROOT/lib/eda/common.sh"
    r=$(eda_resolve_app vcs)
    [ -n "$r" ] && EDA_APP=$r
    . "$EDA_ROOT/lib/eda/config.sh"
    printf "%s|%s" "$EDA_APP" "${EDA_JOB_TYPE:-}"
')
assert_eq "vcs|batch" "$mixed_out" "resolve: vcs job under verdi context"

# 命令名跨应用唯一性
dup_out=$(EDA_ROOT="$ROOT" sh -c '
    for f in "$EDA_ROOT"/etc/apps.d/*.conf; do
        ( . "$f"; for c in ${EDA_APP_COMMANDS:-}; do echo "$c"; done )
    done | sort | uniq -d')
assert_eq "" "$dup_out" "resolve: command names unique across apps"
```

- [ ] **Step 2: 运行验证失败**

Run: `sh tests/run.sh 2>&1 | grep "resolve:"`
Expected: FAIL（函数不存在 / conf 无字段）。

- [ ] **Step 3: apps.d 四个 conf 追加字段（纯赋值，不用 :- ）**

`spectre.conf` 末尾加 `EDA_APP_COMMANDS="spectre"`；
`vcs.conf` 末尾加 `EDA_APP_COMMANDS="vcs simv"`；
`verdi.conf` 末尾加 `EDA_APP_COMMANDS="verdi"`；
`virtuoso.conf` 末尾加 `EDA_APP_COMMANDS="virtuoso"`。

- [ ] **Step 4: common.sh 追加解析函数**

```sh
# 按命令名解析应用策略：匹配 apps.d 各配置的 EDA_APP_COMMANDS。
# 返回首个匹配的 app 名；无匹配输出空。命令名不得跨应用重复。
eda_resolve_app() {
    _eda_cmd_name=$1
    for _eda_conf in "$EDA_ROOT"/etc/apps.d/*.conf; do
        [ -r "$_eda_conf" ] || continue
        _eda_match=$(
            . "$_eda_conf" >/dev/null 2>&1
            case " ${EDA_APP_COMMANDS:-} " in
                *" $_eda_cmd_name "*) basename "$_eda_conf" .conf ;;
            esac
        )
        if [ -n "$_eda_match" ]; then
            printf '%s' "$_eda_match"
            return 0
        fi
    done
    return 0
}
```

- [ ] **Step 5: Task 2 审查加固（common.sh + eda-jobtop）**

5a. `eda_quote` 哨兵法保留末尾换行（替换现有实现）：

```sh
# 单引号安全转义：供 bsub 命令拼接与 dry-run 展示使用
# 哨兵点号防止命令替换剥离参数末尾换行
eda_quote() {
    _eda_q=$(printf '%s.' "$1" | sed "s/'/'\\\\''/g")
    _eda_q=${_eda_q%.}
    printf "'%s'" "$_eda_q"
}
```

5b. `eda_validate_profile` / `eda_validate_queue` 拒绝 `-` 开头（与 JOB_NAME 规则一致，纵深防御）：

```sh
eda_validate_profile() {
    case "$1" in
        ''|-*|*[!A-Za-z0-9._-]*)
            eda_error "Invalid application profile: $1"
            exit 2
            ;;
    esac
}

eda_validate_queue() {
    case "$1" in
        -*|*[!A-Za-z0-9._-]*)
            eda_error "Invalid queue name: $1"
            exit 2
            ;;
    esac
}
```

5c. `bin/eda-jobtop`：把 EDA_ROOT + common.sh 必需加载块从参数解析之后移到脚本顶部（shebang/头注释之后、INTERVAL= 之前），内容不变。

5d. `lib/eda/common.sh` 文件末尾补换行。

5e. tests/run.sh 第 15 节追加加固断言：

```sh
# 转义保真：内嵌/末尾换行
nl_out=$(EDA_ROOT="$ROOT" sh -c '
    . "$EDA_ROOT/lib/eda/common.sh"
    q=$(eda_quote "a
b")
    eval "set -- $q"
    printf "argc=%s" "$#"
    [ "$1" = "a
b" ] && printf " preserved"
')
assert_contains "argc=1 preserved" "$nl_out" "quote: embedded newline preserved"

# 校验器拒绝 - 开头
EDA_ROOT="$ROOT" sh -c '. "$EDA_ROOT/lib/eda/common.sh"; eda_validate_profile "-J"' >/dev/null 2>&1
assert_eq "2" "$?" "validate: profile leading dash rejected"
EDA_ROOT="$ROOT" sh -c '. "$EDA_ROOT/lib/eda/common.sh"; eda_validate_queue "-q"' >/dev/null 2>&1
assert_eq "2" "$?" "validate: queue leading dash rejected"

# 缺库回归保护：全部命令（eda-help 除外），含 jobtop 带非法参数场景
for _f in "$ROOT"/bin/eda-*; do
    case "$_f" in */eda-help) continue ;; esac
    _out=$(EDA_ROOT="$TMP_ROOT/broken-install" "$_f" </dev/null 2>&1)
    _rc=$?
    if [ "$_rc" -eq 1 ]; then
        case "$_out" in
            *"Incomplete installation"*) pass "missing lib: $(basename "$_f")" ;;
            *) fail "missing lib: $(basename "$_f") message" ;;
        esac
    else
        fail "missing lib: $(basename "$_f") exit code (got $_rc)"
    fi
done
_out=$(EDA_ROOT="$TMP_ROOT/broken-install" "$ROOT/bin/eda-jobtop" --bogus </dev/null 2>&1)
assert_eq "1" "$?" "missing lib: jobtop reports install error before usage"
```

- [ ] **Step 6: 全量测试通过**

Run: `sh tests/run.sh`
Expected: Failed: 0。

- [ ] **Step 7: Commit**

```bash
git add etc/apps.d/ lib/eda/common.sh bin/eda-jobtop tests/run.sh
git commit -m "feat: 应用策略按命令名解析（EDA_APP_COMMANDS）；转义保真与校验加固"
```

---

### Task 4: eda-run 重构（A4-① 预检 + PRECHECK + A2/A3 转义与 dry-run 桥）

**Files:**
- Modify: `bin/eda-run`（整体重写）
- Modify: `lib/eda/common.sh`（eda_require_profile）
- Modify: `tests/run.sh`（第 16 节 + 更新第 5 节既有断言）

- [ ] **Step 1: 写失败测试（fake bapp + 新 dry-run 格式 + 预检）**

```sh
# 16. eda-run 预检 / 转义 / dry-run 命令桥
cat > "$FAKEBIN/bapp" <<'EOF'
#!/bin/sh
if [ "$1" = "-l" ] && [ "$2" = "spectre" ]; then
    echo "Application Name: spectre"
    echo "RES_REQ: rusage[mem=2000]"
    exit 0
fi
echo "No application profiles found."
exit 0
EOF
chmod +x "$FAKEBIN/bsub" "$FAKEBIN/bapp" 2>/dev/null
cat > "$FAKEBIN/bsub" <<'EOF'
#!/bin/sh
echo "FAKE_BSUB: $*"
echo "Job <12345> is submitted to queue <normal>."
EOF
chmod +x "$FAKEBIN/bsub"

# 命令不存在 → 硬报错
notfound_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" "$ROOT/bin/eda-run" definitely_missing_cmd arg 2>&1)
notfound_rc=$?
assert_eq "1" "$notfound_rc" "precheck: missing command exit"
assert_contains "Command not found in PATH" "$notfound_out" "precheck: missing command message"

# profile 未定义 → 报错指路（fake bapp 对 generic 返回 No application profiles）
noprof_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" "$ROOT/bin/eda-run" -J t1 -o "$TMP_ROOT/logs" /bin/echo hi 2>&1)
noprof_rc=$?
assert_eq "1" "$noprof_rc" "precheck: undefined profile exit"
assert_contains "not defined in LSF" "$noprof_out" "precheck: undefined profile message"

# dry-run 跳过 bapp 预检（PATH 无 bapp 也可用），输出引号安全完整命令
bridge_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=spectre "$ROOT/bin/eda-run" --dry-run -n 16 -J testjob -o "$TMP_ROOT/logs" /bin/echo "a b" "it's" 2>&1)
assert_contains "-app 'spectre'" "$bridge_out" "bridge: quoted app"
assert_contains "-n '16'" "$bridge_out" "bridge: quoted cpu"
assert_contains "'a b'" "$bridge_out" "bridge: space arg quoted"
assert_contains "'it'\\''s'" "$bridge_out" "bridge: single quote escaped"
# 末行可被 sh 解析
printf '%s\n' "$bridge_out" | tail -n 1 > "$TMP_ROOT/bridge_cmd.sh"
if sh -n "$TMP_ROOT/bridge_cmd.sh" 2>/dev/null; then pass "bridge: last line parseable"; else fail "bridge: last line parseable"; fi

# 真实提交：fake bsub 收到的命令参数转义正确（eval 还原）
cat > "$FAKEBIN/bsub" <<'EOF'
#!/bin/sh
# 最后一个参数是转义后的命令串（含命令本身），eval 还原后打印 argc
last=""
for a in "$@"; do last=$a; done
eval "set -- $last"
echo "ARGC=$# ARG1=$1 ARG2=$2 ARG3=$3"
echo "Job <12345> is submitted to queue <normal>."
EOF
chmod +x "$FAKEBIN/bsub"
quote_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=spectre "$ROOT/bin/eda-run" -J tq -o "$TMP_ROOT/logs" /bin/echo "a b" "it's" 2>&1)
assert_contains "ARGC=3 ARG1=/bin/echo ARG2=a b ARG3=it's" "$quote_out" "quote: bsub argv roundtrip"
```

同时**更新第 5 节既有断言**为新格式：`"-app spectre"` → `"-app 'spectre'"`；`"-n 16"` → `"-n '16'"`；`"-J testjob"` → `"-J 'testjob'"`（日志路径断言不变，引号内仍含原路径子串）。第 5 节 fake bsub 会被本节覆盖，注意第 5 节需自带 fake bsub 定义或调整顺序：将第 5 节的 fake bsub 创建保留原样，第 16 节重新覆盖即可（第 5 节先执行）。

**既有用例兼容（必做）**：新命令预检要求提交的命令存在于 PATH。第 5 节创建 FAKEBIN 后追加假可执行文件：

```sh
for c in spectre virtuoso vcs; do
    printf '#!/bin/sh\nexit 0\n' > "$FAKEBIN/$c"
    chmod +x "$FAKEBIN/$c"
done
```

并给第 7 节 GUI 用例的调用加 `PATH="$FAKEBIN:$PATH"`（该节原本未含 FAKEBIN）。否则第 5/7 节会被命令预检拦截而失败。

- [ ] **Step 2: 运行验证失败**

Run: `sh tests/run.sh 2>&1 | grep -E "precheck:|bridge:|quote:"`
Expected: 多条 FAIL。

- [ ] **Step 3: common.sh 追加 profile 预检**

```sh
# 预检 application profile 已在 LSF 定义。
# 实测 bapp 对未定义 profile 也返回 0，必须检查输出内容。
# bapp 不可用时跳过（LSF 环境缺失由 eda_require_lsf 负责报错）。
eda_require_profile() {
    command -v bapp >/dev/null 2>&1 || return 0
    _eda_bapp_out=$(bapp -l "$1" 2>/dev/null)
    case "$_eda_bapp_out" in
        *"No application profiles"*|*"not found"*|*"No such application"*|*"not defined"*|*"does not exist"*|*"unknown application"*)
            _eda_bapp_out=""
            ;;
    esac
    if [ -z "$_eda_bapp_out" ] || ! printf '%s\n' "$_eda_bapp_out" | grep -Fqw -- "$1"; then
        eda_error "Application profile '$1' is not defined in LSF."
        echo "Ask your LSF admin to add it (doc/admin-guide.md section 5)," >&2
        echo "or deploy with: install.sh --with-lsf-apps" >&2
        exit 1
    fi
}
```

- [ ] **Step 3b: Task 3 审查跟进（小项）**

1. `eda_resolve_app` 注释补两句契约：「调用方需传入命令的 basename」「无匹配也返回 0（输出空），调用方以输出是否为空判断」。
2. tests/run.sh 第 1 节 `sh -n` 语法检查循环加入 `"$ROOT"/etc/apps.d/*.conf`（conf 写坏时不再静默丢失映射；resolver 的 stderr 抑制由此兜底）。

- [ ] **Step 4: 整体重写 bin/eda-run**

```sh
#!/bin/sh

# EDA 作业提交
# 兼容 Bash / C Shell 用户

EDA_ROOT=${EDA_ROOT:-/shared/eda}
if [ ! -r "$EDA_ROOT/lib/eda/common.sh" ]; then
    echo "ERROR: Incomplete installation: $EDA_ROOT/lib/eda/common.sh not found" >&2
    exit 1
fi
. "$EDA_ROOT/lib/eda/common.sh"

NCPU_OVERRIDE=""
QUEUE=""
JOB_NAME=""
LOG_OVERRIDE=""
APP_OVERRIDE=""
DRY_RUN=0

usage() {
    cat <<EOF
Usage:
  eda-run [options] command [arguments...]

Options:
  -n, --cpu N       CPU cores
  -q, --queue NAME  LSF queue
  -J, --name NAME   Job name
  -o, --log DIR     Log directory
      --app NAME    LSF application profile
      --dry-run     Print copy-pasteable bsub command
  -h, --help        Show help

Examples:
  eda-run spectre input.scs
  eda-run -n 16 spectre input.scs
  eda-run -J test01 spectre input.scs
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        -n|--cpu)
            [ $# -ge 2 ] || { usage; exit 2; }
            NCPU_OVERRIDE=$2; shift 2 ;;
        -q|--queue)
            [ $# -ge 2 ] || { usage; exit 2; }
            QUEUE=$2; shift 2 ;;
        -J|--name)
            [ $# -ge 2 ] || { usage; exit 2; }
            JOB_NAME=$2; shift 2 ;;
        -o|--log)
            [ $# -ge 2 ] || { usage; exit 2; }
            LOG_OVERRIDE=$2; shift 2 ;;
        --app)
            [ $# -ge 2 ] || { usage; exit 2; }
            APP_OVERRIDE=$2; shift 2 ;;
        --dry-run)
            DRY_RUN=1; shift ;;
        -h|--help)
            usage; exit 0 ;;
        --)
            shift; break ;;
        -*)
            eda_error "Unknown option: $1"; usage; exit 2 ;;
        *)
            break ;;
    esac
done

if [ $# -eq 0 ]; then
    usage
    exit 2
fi

# 命令预检：bsub 继承提交环境，本地 PATH 没有的命令在节点上也会失败
if ! command -v "$1" >/dev/null 2>&1; then
    eda_error "Command not found in PATH: $1"
    echo "Did you forget to load the software module? Try:" >&2
    echo "  eda-apps    # list available software" >&2
    echo "  module load <vendor>/<app>/<version>" >&2
    echo "If the command only exists on compute nodes, use bsub directly." >&2
    exit 1
fi

# 策略跟命令走：按命令名解析应用，解析不到回退 EDA_APP（module 上下文）
EDA_RESOLVED_APP=$(eda_resolve_app "$(basename "$1")")
if [ -n "$EDA_RESOLVED_APP" ]; then
    EDA_APP=$EDA_RESOLVED_APP
fi

# 读取站点策略配置（必须在应用解析之后）
if [ ! -r "$EDA_ROOT/lib/eda/config.sh" ]; then
    eda_die "Incomplete installation: $EDA_ROOT/lib/eda/config.sh not found"
fi
. "$EDA_ROOT/lib/eda/config.sh"

APP=${APP_OVERRIDE:-${EDA_LSF_APP:-generic}}
NCPU=${NCPU_OVERRIDE:-${EDA_DEFAULT_NCPU:-4}}
LOG_DIR=${LOG_OVERRIDE:-${EDA_LOG_DIR:-logs}}

eda_validate_cpu "$NCPU"
eda_validate_profile "$APP"
if [ -n "$QUEUE" ]; then
    eda_validate_queue "$QUEUE"
fi

if [ -z "$JOB_NAME" ]; then
    JOB_NAME=$(basename "$1")
fi
case "$JOB_NAME" in
    ''|*[!A-Za-z0-9._-]*|-*)
        eda_error "Invalid job name: $JOB_NAME"
        echo "Use only letters, digits, dot, underscore, and hyphen; must not start with '-'." >&2
        exit 2
        ;;
esac

eda_guard_gui
eda_require_lsf bsub

# profile 预检（dry-run 跳过，保持离线可用）
if [ "$DRY_RUN" -eq 0 ]; then
    eda_require_profile "$APP"
fi

eda_prepare_logdir "$LOG_DIR"

# 命令参数安全转义：bsub 拼接后经 sh -c 解析还原为原始 argv
CMD_QUOTED=""
for _arg in "$@"; do
    if [ -n "$CMD_QUOTED" ]; then
        CMD_QUOTED="$CMD_QUOTED $(eda_quote "$_arg")"
    else
        CMD_QUOTED=$(eda_quote "$_arg")
    fi
done
unset _arg

# 组装 bsub 选项（选项值以 argv 传递，不经 shell 二次解析，无需转义）
set -- \
    -app "$APP" \
    -n "$NCPU" \
    -cwd "$PWD" \
    -J "$JOB_NAME" \
    -o "$LOG_DIR/$JOB_NAME.%J.out" \
    -e "$LOG_DIR/$JOB_NAME.%J.err"
if [ -n "$QUEUE" ]; then
    set -- -q "$QUEUE" "$@"
fi

if [ "$DRY_RUN" -eq 1 ]; then
    echo "LSF Application : $APP"
    echo "Queue           : ${QUEUE:-Profile default}"
    echo "CPU             : $NCPU"
    echo "Working dir     : $PWD"
    echo "Log directory   : $LOG_DIR"
    echo
    # 完整命令行：全部参数 shell 转义，可直接复制、追加 bsub 参数后执行
    BSUB_LINE="bsub -app $(eda_quote "$APP") -n $(eda_quote "$NCPU") -cwd $(eda_quote "$PWD") -J $(eda_quote "$JOB_NAME") -o $(eda_quote "$LOG_DIR/$JOB_NAME.%J.out") -e $(eda_quote "$LOG_DIR/$JOB_NAME.%J.err")"
    if [ -n "$QUEUE" ]; then
        BSUB_LINE="$BSUB_LINE -q $(eda_quote "$QUEUE")"
    fi
    echo "$BSUB_LINE $CMD_QUOTED"
    exit 0
fi

echo "Submitting EDA job..."
echo "Application: $APP"
echo "CPU: $NCPU"

exec bsub "$@" "$CMD_QUOTED"
```

（Task 5 会把最后的 `exec bsub` 换成反馈函数。）

- [ ] **Step 4b: 质量审查修正（必做，覆盖 Step 4 基础代码的对应部分）**

1. dry-run 输出全部改 `printf '%s\n'`（POSIX echo 在 dash 下解释反斜杠，`\c` 会截断末行）；末行由已组装的 bsub argv 派生，消除选项表重复，`-q` 位置与真实路径一致：

```sh
if [ "$DRY_RUN" -eq 1 ]; then
    printf '%s\n' "LSF Application : $APP"
    printf '%s\n' "Queue           : ${QUEUE:-Profile default}"
    printf '%s\n' "CPU             : $NCPU"
    printf '%s\n' "Working dir     : $PWD"
    printf '%s\n' "Log directory   : $LOG_DIR"
    printf '\n'
    # 完整命令行：命令为最后一个词；追加 bsub 选项须插入命令词之前
    BSUB_LINE="bsub"
    for _opt in "$@"; do
        BSUB_LINE="$BSUB_LINE $(eda_quote "$_opt")"
    done
    unset _opt
    printf '%s\n' "$BSUB_LINE $(eda_quote "$CMD_QUOTED")"
    exit 0
fi
```

2. 空选项值快速失败：`-n/-q/-J/-o/--app` 各分支在 `[ $# -ge 2 ]` 检查后加
   `[ -n "$2" ] || { eda_error "Option $1 requires a non-empty value"; exit 2; }`；
   空命令（`eda-run ""`）在预检前加 `[ -z "$1" ] && { usage; exit 2; }`。
3. 第 16 节测试扩展：反斜杠（`a\cb`、`\n`）/`$HOME`/双引号参数的双路径 argv 保真；
   PATH 不含 FAKEBIN 的 dry-run（真跳过 bapp）rc 0；空选项值/空命令 rc 2；
   eda-run 级 simv→vcs 集成（EDA_APP=verdi + 假 simv → `-app vcs`）；`--` 处理；
   点号 profile 反例（bapp 仅输出 spectre_highmem 时拒绝 spectre.highmem）。

- [ ] **Step 5: 全量测试 + shellcheck**

Run: `sh tests/run.sh && shellcheck -S error bin/eda-run lib/eda/common.sh tests/run.sh`
Expected: Failed: 0。

- [ ] **Step 6: Commit**

```bash
git add bin/eda-run lib/eda/common.sh tests/run.sh
git commit -m "feat: eda-run 命令/profile 预检、安全转义与可复制 dry-run 命令桥"
```

---

### Task 5: 提交反馈与审计（A1 + B5）

**Files:**
- Modify: `lib/eda/common.sh`（eda_run_bsub）
- Modify: `bin/eda-run`（末尾 exec 替换）
- Modify: `tests/run.sh`（第 17 节）

- [ ] **Step 1: 写失败测试**

```sh
# 17. 提交反馈与审计
cat > "$FAKEBIN/bsub" <<'EOF'
#!/bin/sh
echo "Job <777> is submitted to queue <normal>."
EOF
chmod +x "$FAKEBIN/bsub"
fb_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=spectre "$ROOT/bin/eda-run" -J fb -o "$TMP_ROOT/fb-logs" /bin/echo hi 2>&1)
fb_rc=$?
assert_eq "0" "$fb_rc" "feedback: exit code passthrough"
assert_contains "Job <777>" "$fb_out" "feedback: bsub output preserved"
assert_contains "eda-log -f 777" "$fb_out" "feedback: log hint"
assert_contains "eda-jobtop 777" "$fb_out" "feedback: jobtop hint"
assert_contains "eda-cancel 777" "$fb_out" "feedback: cancel hint"
assert_contains "|spectre|8|" "$(cat "$TMP_ROOT/fb-logs/.eda-submit.log")" "audit: fields recorded"
assert_contains "777" "$(cat "$TMP_ROOT/fb-logs/.eda-submit.log")" "audit: jobid recorded"

# bsub 失败：退出码透传、无引导
cat > "$FAKEBIN/bsub" <<'EOF'
#!/bin/sh
echo "some LSF error" >&2
exit 3
EOF
chmod +x "$FAKEBIN/bsub"
fail_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=spectre "$ROOT/bin/eda-run" -J ff -o "$TMP_ROOT/fb-logs" /bin/echo hi 2>&1)
fail_rc=$?
assert_eq "3" "$fail_rc" "feedback: failure exit passthrough"
case "$fail_out" in *"Next steps"*) fail "feedback: no hints on failure" ;; *) pass "feedback: no hints on failure" ;; esac

# 审计 best-effort：审计文件本身不可写时提交仍成功
# （把 .eda-submit.log 预先做成目录，追加写必然失败；root/非 root 行为一致）
mkdir -p "$TMP_ROOT/audit-logs/.eda-submit.log"
cat > "$FAKEBIN/bsub" <<'EOF'
#!/bin/sh
echo "Job <888> is submitted to queue <normal>."
EOF
chmod +x "$FAKEBIN/bsub"
ro_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=spectre "$ROOT/bin/eda-run" -J ro -o "$TMP_ROOT/audit-logs" /bin/echo hi 2>&1)
ro_rc=$?
assert_eq "0" "$ro_rc" "audit: unwritable audit file does not block submission"
assert_contains "eda-log -f 888" "$ro_out" "audit: hints still printed"
```

- [ ] **Step 2: 运行验证失败**

Run: `sh tests/run.sh 2>&1 | grep -E "feedback:|audit:"`
Expected: FAIL（无引导、无审计文件）。

- [ ] **Step 3: common.sh 追加 eda_run_bsub**

```sh
# 运行 bsub：透传输出与退出码，提取 jobid 打印引导，写提交审计。
# 用法: eda_run_bsub LOG_DIR APP NCPU QUEUE CMD_DISPLAY bsub [bsub选项...]
# 调用方负责 stdin 重定向（如 eda-submit 的 < 脚本）。
eda_run_bsub() {
    _eda_logdir=$1 _eda_app=$2 _eda_ncpu=$3 _eda_queue=$4 _eda_cmd=$5
    shift 5
    _eda_out=$("$@" 2>&1)
    _eda_rc=$?
    printf '%s\n' "$_eda_out"
    _eda_jobid=$(printf '%s\n' "$_eda_out" | sed -n 's/^Job <\([0-9][0-9]*\)>.*/\1/p' | head -n 1)
    if [ "$_eda_rc" -eq 0 ]; then
        # 审计 best-effort：写失败绝不阻塞提交
        # 组重定向先于内部 >> 生效，避免 dash 下 >> 失败噪声漏到 stderr
        {
            printf '%s|%s|%s|%s|%s|%s|%s|%s\n' \
                "$(date '+%Y-%m-%d %H:%M:%S')" "${USER:-unknown}" "$PWD" \
                "$_eda_app" "$_eda_ncpu" "${_eda_queue:-default}" \
                "${_eda_jobid:-unknown}" "$_eda_cmd" \
                >> "$_eda_logdir/.eda-submit.log"
        } 2>/dev/null || true
    fi
    # 双门控：提交成功且提取到 jobid 才引导（失败提交不误导用户）
    if [ "$_eda_rc" -eq 0 ] && [ -n "$_eda_jobid" ]; then
        echo
        echo "Next steps:"
        echo "  eda-log -f $_eda_jobid     # view output in real time"
        echo "  eda-jobtop $_eda_jobid     # view CPU / memory usage"
        echo "  eda-cancel $_eda_jobid     # cancel job"
    fi
    return "$_eda_rc"
}
```

- [ ] **Step 4: eda-run 末尾替换**

把 `exec bsub "$@" "$CMD_QUOTED"` 替换为：

```sh
eda_run_bsub "$LOG_DIR" "$APP" "$NCPU" "$QUEUE" "$CMD_QUOTED" bsub "$@" "$CMD_QUOTED"
exit $?
```

- [ ] **Step 5: 全量测试 + shellcheck**

Run: `sh tests/run.sh && shellcheck -S error bin/eda-run lib/eda/common.sh tests/run.sh`
Expected: Failed: 0。

- [ ] **Step 6: Commit**

```bash
git add lib/eda/common.sh bin/eda-run tests/run.sh
git commit -m "feat: 提交后回显 jobid 引导命令，追加 best-effort 提交审计"
```

---

### Task 6: eda-submit 冲突优先 + 公共函数 + 反馈（REVIEW-4/8）+ Task 5 审查加固

**Files:**
- Modify: `bin/eda-submit`（整体重写）
- Modify: `lib/eda/common.sh`（eda_run_bsub 防御加固）
- Modify: `tests/run.sh`（第 18 节）

- [ ] **Step 1: 写失败测试**

```sh
# 18. eda-submit 用户选项优先
cat > "$FAKEBIN/bsub" <<'EOF'
#!/bin/sh
echo "FAKE_BSUB: $*"
echo "Job <999> is submitted to queue <normal>."
EOF
chmod +x "$FAKEBIN/bsub"
cat > "$TMP_ROOT/job2.sh" <<'EOF'
#!/bin/sh
echo hi
EOF
sub2_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=spectre EDA_LOG_DIR="$TMP_ROOT/sub2-logs" "$ROOT/bin/eda-submit" "$TMP_ROOT/job2.sh" -o "$TMP_ROOT/custom.out" -J myjob 2>&1)
# 用户 -o/-J 生效：统计出现次数（注入项应被跳过）
o_count=$(printf '%s\n' "$sub2_out" | grep -o -- "-o " | wc -l | tr -d ' ')
j_count=$(printf '%s\n' "$sub2_out" | grep -o -- "-J " | wc -l | tr -d ' ')
assert_eq "1" "$o_count" "submit: user -o wins (no duplicate)"
assert_eq "1" "$j_count" "submit: user -J wins (no duplicate)"
assert_contains "$TMP_ROOT/custom.out" "$sub2_out" "submit: user -o value used"
assert_contains "myjob" "$sub2_out" "submit: user -J value used"
assert_contains "eda-log -f 999" "$sub2_out" "submit: feedback hints"
```

- [ ] **Step 2: 运行验证失败**

Run: `sh tests/run.sh 2>&1 | grep "submit:"`
Expected: FAIL（-o/-J 各出现两次）。

- [ ] **Step 3: 整体重写 bin/eda-submit**

```sh
#!/bin/sh

# 提交自定义作业脚本；用户透传的 bsub 选项优先于 wrapper 注入项

EDA_ROOT=${EDA_ROOT:-/shared/eda}
if [ ! -r "$EDA_ROOT/lib/eda/common.sh" ]; then
    echo "ERROR: Incomplete installation: $EDA_ROOT/lib/eda/common.sh not found" >&2
    exit 1
fi
. "$EDA_ROOT/lib/eda/common.sh"
if [ ! -r "$EDA_ROOT/lib/eda/config.sh" ]; then
    eda_die "Incomplete installation: $EDA_ROOT/lib/eda/config.sh not found"
fi
. "$EDA_ROOT/lib/eda/config.sh"

APP=${EDA_LSF_APP:-generic}
eda_validate_profile "$APP"
eda_guard_gui

if [ $# -lt 1 ]; then
    echo "Usage: eda-submit JOB_SCRIPT [bsub options...]"
    exit 2
fi

SCRIPT=$1
shift

if [ ! -f "$SCRIPT" ]; then
    eda_die "Script not found: $SCRIPT"
fi

eda_require_lsf bsub

LOG_DIR=${EDA_LOG_DIR:-logs}
JOB_NAME=$(basename "$SCRIPT")
case "$JOB_NAME" in
    ''|*[!A-Za-z0-9._-]*|-*)
        JOB_NAME=eda_submit
        ;;
esac

eda_prepare_logdir "$LOG_DIR"

# 用户透传选项优先：扫描已注入选项，冲突则不注入默认项
INJECT_APP=1 INJECT_CWD=1 INJECT_J=1 INJECT_O=1 INJECT_E=1
for _a in "$@"; do
    case "$_a" in
        -app) INJECT_APP=0 ;;
        -cwd) INJECT_CWD=0 ;;
        -J)   INJECT_J=0 ;;
        -o)   INJECT_O=0 ;;
        -e)   INJECT_E=0 ;;
    esac
done
unset _a

# 组装：注入项在前，用户透传参数原样追加在后
BSUB_ARGS=""
[ "$INJECT_APP" -eq 1 ] && BSUB_ARGS="$BSUB_ARGS -app $(eda_quote "$APP")"
[ "$INJECT_CWD" -eq 1 ] && BSUB_ARGS="$BSUB_ARGS -cwd $(eda_quote "$PWD")"
[ "$INJECT_J" -eq 1 ] && BSUB_ARGS="$BSUB_ARGS -J $(eda_quote "$JOB_NAME")"
[ "$INJECT_O" -eq 1 ] && BSUB_ARGS="$BSUB_ARGS -o $(eda_quote "$LOG_DIR/$JOB_NAME.%J.out")"
[ "$INJECT_E" -eq 1 ] && BSUB_ARGS="$BSUB_ARGS -e $(eda_quote "$LOG_DIR/$JOB_NAME.%J.err")"

# 用 eval 安全还原注入项 argv（内容全部经 eda_quote），再追加用户参数
eval "set -- $BSUB_ARGS \"\$@\""

eda_run_bsub "$LOG_DIR" "$APP" "-" "-" "$SCRIPT $*" bsub "$@" < "$SCRIPT"
exit $?
```

- [ ] **Step 3b: Task 5 审查加固（eda_run_bsub，复用前必做）**

1. 参数守卫（dash 下 shift 越界会终止调用方 shell）：函数体首行加
   `[ $# -ge 6 ] || { eda_error "eda_run_bsub: insufficient arguments"; return 2; }`。
2. 空 logdir 保护：审计条件改为 `if [ "$_eda_rc" -eq 0 ] && [ -n "$_eda_logdir" ]; then`。
3. 审计字段清洗与身份：`_eda_cmd=$(printf '%s' "$_eda_cmd" | tr '\n\r' '  ')`；
   cwd 用 `${PWD:-$(pwd)}`（同样 tr 清洗）；用户用 `$(id -un 2>/dev/null || printf unknown)`。
4. 注释「首行形如」改「某行形如」（实现扫描任意行）。
5. 测试补强：审计断言加 `awk -F'|' 'NF==8 && $4=="spectre" && $5=="8" && $6=="default" && $7=="777"'`；
   新增函数级用例：rc=0 但无 Job 行 → 审计 jobid=unknown、无引导；
   Job 行前后有噪声行 → 正确提取、引导一次。

- [ ] **Step 3c: 质量审查修正（必做）**

1. **审计保真**：冲突扫描时同步提取用户 `-app/-cwd` 的相邻值用于审计
   （`_prev` 跟踪法：`case "$_prev" in -app) AUDIT_APP=$_a ;; -cwd) AUDIT_CWD=$_a ;; esac`，
   初值 `AUDIT_APP=$APP`、`AUDIT_CWD=${PWD:-$(pwd)}`）。
   `eda_run_bsub` 签名增加第 6 参 CWD_DISPLAY：
   `LOG_DIR APP NCPU QUEUE CMD_DISPLAY CWD_DISPLAY bsub [...]`（守卫改 `$# -ge 7`），
   审计 cwd 用该参数（清洗后）；eda-submit 传 `"$AUDIT_APP"`/`"$AUDIT_CWD"`，
   eda-run 调用行同步传 `"${PWD:-$(pwd)}"`（仅允许改这一行）。
   ncpu/queue 恒为 `-` 占位（文档定义）。
2. **日志目录绝对化**（eda-submit）：`LOG_DIR` 赋值后加
   `case "$LOG_DIR" in /*) ;; *) LOG_DIR="${PWD:-$(pwd)}/$LOG_DIR" ;; esac`
   ——用户覆盖 `-cwd` 时相对 `-o` 会按作业 cwd 解析导致 eda-log 找不到日志，绝对化免疫。
3. **统一 PWD**：注入 `-cwd` 用 `${PWD:-$(pwd)}`；common.sh 审计 cwd 清洗扩展为
   `tr '\n\r|' '   '`（竖线替换为空格，保 8 字段；cmd 字段保留 `|`，按余下全部解析）。
4. **eval 安全纪律注释**：BSUB_ARGS 组装处注明「任何新增注入值必须先经 eda_quote」。
5. **测试补强**：用户覆盖 `-app/-cwd` 后审计第 4/3 字段为用户值（awk 断言）；
   脏注入值用例（EDA_LOG_DIR 含空格+单引号、cwd 含空格/引号的子 shell cd）argv 保真；
   相对 EDA_LOG_DIR → fake bsub 收到绝对 `-o` 路径。

- [ ] **Step 4: 全量测试 + shellcheck**

Run: `sh tests/run.sh && shellcheck -S error bin/eda-submit lib/eda/common.sh tests/run.sh`
Expected: Failed: 0（第 6 节既有 eda-submit 断言仍通过：无用户 -o/-J 时注入项照常）。

- [ ] **Step 5: Commit**

```bash
git add bin/eda-submit lib/eda/common.sh tests/run.sh
git commit -m "feat: eda-submit 用户透传选项优先；eda_run_bsub 防御加固"
```

---

### Task 7: eda-interactive 命令模式（A5-②）+ Task 6 复审跟进

**Files:**
- Modify: `bin/eda-interactive`（整体重写）
- Modify: `lib/eda/common.sh`（审计 app 字段清洗）
- Modify: `tests/run.sh`（第 19 节）

- [ ] **Step 1: 写失败测试**

```sh
# 19. eda-interactive 命令模式
cat > "$FAKEBIN/bsub" <<'EOF'
#!/bin/sh
echo "FAKE_BSUB: $*"
EOF
chmod +x "$FAKEBIN/bsub"
int_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" "$ROOT/bin/eda-interactive" -n 8 -- /bin/echo "a b" 2>&1)
assert_contains "-Is" "$int_out" "interactive: -Is preserved"
assert_contains "-n 8" "$int_out" "interactive: cpu"
assert_contains "'a b'" "$int_out" "interactive: command quoted"
# GUI 上下文拦截：命令本身真实存在（/bin/echo），EDA_APP=verdi 触发 gui 策略
int_gui_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=verdi "$ROOT/bin/eda-interactive" -- /bin/echo hi 2>&1)
int_gui_rc=$?
assert_eq "1" "$int_gui_rc" "interactive: GUI command blocked"
assert_contains "GUI application" "$int_gui_out" "interactive: GUI message"
# 无 -- 时行为不变（shell 模式）
int_shell_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" "$ROOT/bin/eda-interactive" 2>&1)
assert_contains "-Is" "$int_shell_out" "interactive: shell mode unchanged"
case "$int_shell_out" in *"/bin/echo"*) fail "interactive: shell mode has no command" ;; *) pass "interactive: shell mode has no command" ;; esac
```

- [ ] **Step 2: 运行验证失败**

Run: `sh tests/run.sh 2>&1 | grep "interactive:"`
Expected: FAIL（现版本拒绝 `--` 与位置参数）。

- [ ] **Step 3: 整体重写 bin/eda-interactive**

```sh
#!/bin/sh

# 申请交互式计算资源；-- 后可直接指定命令（命令模式）

EDA_ROOT=${EDA_ROOT:-/shared/eda}
if [ ! -r "$EDA_ROOT/lib/eda/common.sh" ]; then
    echo "ERROR: Incomplete installation: $EDA_ROOT/lib/eda/common.sh not found" >&2
    exit 1
fi
. "$EDA_ROOT/lib/eda/common.sh"

NCPU_OVERRIDE=""
QUEUE_OVERRIDE=""
APP_OVERRIDE=""

usage() {
    cat <<EOF
Usage:
  eda-interactive [-n CPU] [-q QUEUE] [--app PROFILE] [-- command [args...]]

Without --: request an interactive shell.
With --:    run the command interactively on the allocated resource.
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        -n|--cpu)
            [ $# -ge 2 ] || { usage >&2; exit 2; }
            NCPU_OVERRIDE=$2; shift 2 ;;
        -q|--queue)
            [ $# -ge 2 ] || { usage >&2; exit 2; }
            QUEUE_OVERRIDE=$2; shift 2 ;;
        --app)
            [ $# -ge 2 ] || { usage >&2; exit 2; }
            APP_OVERRIDE=$2; shift 2 ;;
        -h|--help)
            usage; exit 0 ;;
        --)
            shift; break ;;
        *)
            echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
done

# 命令模式：命令存在性预检，策略跟命令走
if [ $# -gt 0 ]; then
    if ! command -v "$1" >/dev/null 2>&1; then
        eda_error "Command not found in PATH: $1"
        echo "Load the software module first, or use bsub -Is directly." >&2
        exit 1
    fi
    EDA_RESOLVED_APP=$(eda_resolve_app "$(basename "$1")")
    if [ -n "$EDA_RESOLVED_APP" ]; then
        EDA_APP=$EDA_RESOLVED_APP
    fi
fi

# 读取站点策略配置（命令模式必须在应用解析之后）
if [ ! -r "$EDA_ROOT/lib/eda/config.sh" ]; then
    eda_die "Incomplete installation: $EDA_ROOT/lib/eda/config.sh not found"
fi
. "$EDA_ROOT/lib/eda/config.sh"

NCPU=${NCPU_OVERRIDE:-${EDA_INTERACTIVE_NCPU:-4}}
eda_validate_cpu "$NCPU"
QUEUE=${QUEUE_OVERRIDE:-${EDA_LSF_INTERACTIVE_QUEUE:-interactive}}
eda_validate_queue "$QUEUE"

if [ $# -gt 0 ]; then
    eda_guard_gui
    APP=${APP_OVERRIDE:-${EDA_LSF_APP:-${EDA_LSF_INTERACTIVE_APP:-generic}}}
else
    APP=${APP_OVERRIDE:-${EDA_LSF_INTERACTIVE_APP:-generic}}
fi
eda_validate_profile "$APP"
eda_require_lsf bsub

if [ $# -gt 0 ]; then
    CMD_QUOTED=""
    for _arg in "$@"; do
        if [ -n "$CMD_QUOTED" ]; then
            CMD_QUOTED="$CMD_QUOTED $(eda_quote "$_arg")"
        else
            CMD_QUOTED=$(eda_quote "$_arg")
        fi
    done
    unset _arg
    exec bsub -Is -app "$APP" -q "$QUEUE" -n "$NCPU" -cwd "$PWD" "$CMD_QUOTED"
fi

# shell 模式：维持现状
exec bsub \
    -Is \
    -app "$APP" \
    -q "$QUEUE" \
    -n "$NCPU" \
    -cwd "$PWD" \
    "${SHELL:-/bin/bash}" -l
```

- [ ] **Step 3b: Task 6 复审跟进（小项）**

1. common.sh 审计 app 字段清洗（与 cwd 一致）：
   `_eda_app=$(printf '%s' "$_eda_app" | tr '\n\r|' '   ')`；
   测试：eda_run_bsub 传 APP='x|y' → 审计 NF==8 且 $4='x y'。
2. eda-interactive 两处 `-cwd` 统一用 `${PWD:-$(pwd)}`。

- [ ] **Step 4: 全量测试 + shellcheck**

Run: `sh tests/run.sh && shellcheck -S error bin/eda-interactive lib/eda/common.sh tests/run.sh`
Expected: Failed: 0。

- [ ] **Step 5: Commit**

```bash
git add bin/eda-interactive lib/eda/common.sh tests/run.sh
git commit -m "feat: eda-interactive 支持 -- 命令模式；审计 app 字段清洗"
```

---

### Task 8: eda-log 本地优先（REVIEW-10）

**Files:**
- Modify: `bin/eda-log:71-104`
- Modify: `tests/run.sh`（第 20 节）

- [ ] **Step 1: 写失败测试**

```sh
# 20. eda-log 本地命中时不查 LSF
mkdir -p "$TMP_ROOT/logtest2"
printf 'local-hit\n' > "$TMP_ROOT/logtest2/job.54321.out"
cat > "$FAKEBIN/bjobs" <<'EOF'
#!/bin/sh
echo CALLED > "$TMP_ROOT_MARKER/bjobs_called"
echo "DONE"
EOF
chmod +x "$FAKEBIN/bjobs"
TMP_ROOT_MARKER="$TMP_ROOT"
export TMP_ROOT_MARKER
local_out=$(EDA_ROOT="$ROOT" PATH="$FAKEBIN:/usr/bin:/bin" "$ROOT/bin/eda-log" -d "$TMP_ROOT/logtest2" 54321 2>&1)
assert_eq "local-hit" "$local_out" "eda-log: local hit content"
if [ -e "$TMP_ROOT/bjobs_called" ]; then
    fail "eda-log: local hit skips bjobs RPC"
else
    pass "eda-log: local hit skips bjobs RPC"
fi
rm -f "$TMP_ROOT/bjobs_called"
```

- [ ] **Step 2: 运行验证失败**

Run: `sh tests/run.sh 2>&1 | grep "eda-log:"`
Expected: 「skips bjobs RPC」FAIL（现实现先查 bjobs）。

- [ ] **Step 3: 调整 eda-log 顺序**

把「查找日志文件」块（`OUT=""` 到 `done`）之后、「查询作业状态」之前插入：

```sh
# 本地日志已命中且非 follow：直接读文件，跳过 LSF 查询
if [ -n "$OUT" ] && [ "$FOLLOW" -eq 0 ]; then
    exec cat "$OUT"
fi
```

其余逻辑不动。

- [ ] **Step 4: 全量测试通过**

Run: `sh tests/run.sh`
Expected: Failed: 0（第 9 节既有用例不受影响）。

- [ ] **Step 5: Commit**

```bash
git add bin/eda-log tests/run.sh
git commit -m "perf: eda-log 本地日志命中时跳过 bjobs 查询"
```

---

### Task 9: 内存显示改读 LSF 运行时（B2）

**Files:**
- Modify: `etc/apps.d/spectre.conf` `etc/apps.d/vcs.conf`（删 EDA_DEFAULT_MEM 行）
- Modify: `bin/eda-resources`（整体重写）
- Modify: `bin/eda-info`（内存行）
- Modify: `tests/run.sh`（第 3/4 节断言更新 + 第 21 节）

- [ ] **Step 1: 更新既有断言 + 写失败测试**

第 3 节 `config_values` 的 printf 去掉 MEM 字段：
`printf "%s|%s|%s|%s" "${EDA_LSF_APP:-}" "${EDA_DEFAULT_NCPU:-}" "${EDA_JOB_TYPE:-}" "${EDA_LOG_DIR:-}"`
对应断言改为：`"spectre|8|batch|logs"`、`"vcs|8|batch|logs"`、`"verdi||gui|logs"`、`"||gui|logs"`、`"spectre|32|batch|logs"`、`"|||logs"`。

第 4 节 eda-resources 断言保留 profile/cpu 两条。新增：

```sh
# 21. 内存显示：bapp 可用读真实值，不可用指路
cat > "$FAKEBIN/bapp" <<'EOF'
#!/bin/sh
if [ "$1" = "-l" ] && [ "$2" = "spectre" ]; then
    echo "Application Name: spectre"
    echo "RES_REQ: rusage[mem=2000]"
    exit 0
fi
echo "No application profiles found."
exit 0
EOF
chmod +x "$FAKEBIN/bapp"
res_live=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=spectre "$ROOT/bin/eda-resources")
assert_contains "rusage[mem=2000]" "$res_live" "memory: live value from bapp"
res_off=$(EDA_ROOT="$ROOT" EDA_APP=spectre PATH=/usr/bin:/bin "$ROOT/bin/eda-resources")
assert_contains "bapp -l spectre" "$res_off" "memory: pointer when LSF unavailable"
case "$res_off" in *"16G"*) fail "memory: hint value removed" ;; *) pass "memory: hint value removed" ;; esac
```

- [ ] **Step 2: 运行验证失败**

Run: `sh tests/run.sh 2>&1 | grep "memory:"`
Expected: FAIL。

- [ ] **Step 3: 删 conf 中 EDA_DEFAULT_MEM 行；重写 eda-resources**

```sh
#!/bin/sh

# 读取站点策略配置
EDA_ROOT=${EDA_ROOT:-/shared/eda}
if [ ! -r "$EDA_ROOT/lib/eda/common.sh" ]; then
    echo "ERROR: Incomplete installation: $EDA_ROOT/lib/eda/common.sh not found" >&2
    exit 1
fi
. "$EDA_ROOT/lib/eda/common.sh"
if [ ! -r "$EDA_ROOT/lib/eda/config.sh" ]; then
    eda_die "Incomplete installation: $EDA_ROOT/lib/eda/config.sh not found"
fi
. "$EDA_ROOT/lib/eda/config.sh"

echo "EDA Application : ${EDA_APP:-Not loaded}"
echo "LSF Profile     : ${EDA_LSF_APP:-Not configured}"
echo "Default CPU     : ${EDA_DEFAULT_NCPU:-Not configured}"
echo "Job Type        : ${EDA_JOB_TYPE:-Not configured}"

# 内存真相在 LSF 运行时：bapp 可用时显示真实 RES_REQ，否则指路
MEM_LINE="Managed by LSF profile '${EDA_LSF_APP:-<none>}' (bapp -l ${EDA_LSF_APP:-<profile>})"
if command -v bapp >/dev/null 2>&1 && [ -n "${EDA_LSF_APP:-}" ]; then
    _res_req=$(bapp -l "$EDA_LSF_APP" 2>/dev/null | sed -n 's/^[[:space:]]*RES_REQ[[:space:]]*[:=][[:space:]]*//p' | head -n 1)
    if [ -n "$_res_req" ]; then
        MEM_LINE="$_res_req (live from bapp)"
    fi
fi
echo "Memory Policy   : $MEM_LINE"
```

- [ ] **Step 4: eda-info 内存行替换**

`echo "DEFAULT_MEMORY : ${EDA_DEFAULT_MEM:-Not set}"` 改为：

```sh
echo "MEMORY_POLICY  : see bapp -l ${EDA_LSF_APP:-<profile>}"
```

- [ ] **Step 5: 全量测试 + shellcheck**

Run: `sh tests/run.sh && shellcheck -S error bin/eda-resources bin/eda-info tests/run.sh`
Expected: Failed: 0。

- [ ] **Step 6: Commit**

```bash
git add etc/apps.d/spectre.conf etc/apps.d/vcs.conf bin/eda-resources bin/eda-info tests/run.sh
git commit -m "feat: 内存策略显示改读 bapp 运行时值，删除误导性提示变量"
```

---

### Task 10: eda/base 前缀修复 + profile.d site 层（B3 / REVIEW-2）

**Files:**
- Modify: `modulefiles/eda/base`（整体重写）
- Modify: `etc/profile.d/eda.sh` `etc/profile.d/eda.csh`
- Modify: `tests/run.sh`（第 11 节期望值更新 + 第 22 节）

- [ ] **Step 1: 更新幂等测试期望 + 写失败测试**

第 11 节 sh/csh 期望值改为：
`"/shared/eda/site/modulefiles:/shared/eda/modulefiles:/existing/modulefiles|/shared/eda/bin:/usr/bin:/bin"`

新增：

```sh
# 22. site 层：env 守卫 source + eda/base 尊重 EDA_ROOT
mkdir -p "$TMP_ROOT/site-root/site"
printf 'export SITE_TEST_VAR=site-ok\n' > "$TMP_ROOT/site-root/site/env.sh"
site_out=$(EDA_ROOT="$TMP_ROOT/site-root" sh -c '. "$1/etc/profile.d/eda.sh"; printf "%s" "${SITE_TEST_VAR:-}"' sh "$ROOT")
assert_eq "site-ok" "$site_out" "site: env.sh sourced when present"
no_site_out=$(EDA_ROOT="$TMP_ROOT/empty-root" sh -c '. "$1/etc/profile.d/eda.sh" 2>/dev/null; echo rc=$?' sh "$ROOT")
assert_contains "rc=0" "$no_site_out" "site: absent env.sh is harmless"

# eda/base Tcl：EDA_ROOT 条件模式存在
if command -v tclsh >/dev/null 2>&1; then
    base_src=$(cat "$ROOT/modulefiles/eda/base")
    assert_contains "info exists ::env(EDA_ROOT)" "$base_src" "eda/base: respects EDA_ROOT env"
else
    echo "SKIP: tclsh not found (eda/base check)"
fi
```

- [ ] **Step 2: 运行验证失败**

Run: `sh tests/run.sh 2>&1 | grep -E "site:|eda/base:|idempotent"`
Expected: FAIL。

- [ ] **Step 3: 重写 modulefiles/eda/base**

```tcl
#%Module1.0

proc ModulesHelp { } {
    puts stderr "EDA Base Environment"
}

module-whatis "EDA Base Environment"

# LSF 环境由站点的登录环境初始化，本模块不加载 LSF。

# 安装根目录：尊重 profile.d 已设置的 EDA_ROOT（支持 install.sh --prefix）
if { [info exists ::env(EDA_ROOT)] } {
    set eda_root $::env(EDA_ROOT)
} else {
    set eda_root /shared/eda
}

prepend-path PATH $eda_root/bin
setenv EDA_ROOT $eda_root
setenv EDA_CONFIG $eda_root/etc/eda.conf

if { ![info exists ::env(EDA_SOFTWARE_ROOT)] } {
    set eda_sw_default $eda_root/software
    setenv EDA_SOFTWARE_ROOT $eda_sw_default
}
```

- [ ] **Step 4: profile.d/eda.sh 追加 site 层**

在现有 MODULEPATH 块之后、PATH 块之前插入：

```sh
# 站点定制 modulefiles（前置，同名遮蔽包定义）
case ":${MODULEPATH:-}:" in
    *":$EDA_ROOT/site/modulefiles:"*) ;;
    *) MODULEPATH="$EDA_ROOT/site/modulefiles${MODULEPATH:+:$MODULEPATH}" ;;
esac
export MODULEPATH

# 站点全局环境（license 服务器等），未创建时零影响
if [ -r "$EDA_ROOT/site/env.sh" ]; then
    . "$EDA_ROOT/site/env.sh"
fi
```

- [ ] **Step 5: profile.d/eda.csh 追加 site 层**

在现有 MODULEPATH 块之后、PATH 块之前插入：

```csh
if ( "$MODULEPATH" !~ *"$EDA_ROOT/site/modulefiles"* ) then
    setenv MODULEPATH "$EDA_ROOT/site/modulefiles:$MODULEPATH"
endif

if ( -r "$EDA_ROOT/site/env.csh" ) then
    source "$EDA_ROOT/site/env.csh"
endif
```

- [ ] **Step 6: 全量测试通过**

Run: `sh tests/run.sh`
Expected: Failed: 0。

- [ ] **Step 7: Commit**

```bash
git add modulefiles/eda/base etc/profile.d/eda.sh etc/profile.d/eda.csh tests/run.sh
git commit -m "fix: eda/base 尊重 EDA_ROOT 前缀；profile.d 增加 site 站点定制层"
```

---

### Task 11: install.sh 加固 + etc/lsf 内置 profile（REVIEW-1/9 + B3 + INCLUDE 文件）

**Files:**
- Modify: `install.sh`
- Create: `etc/lsf/lsb.applications.eda`
- Modify: `tests/run.sh`（第 23 节）

- [ ] **Step 1: 写失败测试**

```sh
# 23. install.sh 失败检测 / 整体替换 / site 骨架 / etc/lsf
# 不可写 prefix → 非零退出且无「安装完成」
mkdir -p "$TMP_ROOT/ro-prefix"
chmod 555 "$TMP_ROOT/ro-prefix"
inst_fail_out=$("$ROOT/install.sh" --prefix "$TMP_ROOT/ro-prefix/sub" 2>&1)
inst_fail_rc=$?
chmod 755 "$TMP_ROOT/ro-prefix"
if [ "$(id -u)" -eq 0 ]; then
    echo "SKIP: root 下不可写目录用例无意义"
else
    assert_eq "1" "$inst_fail_rc" "install: failure exit code"
    case "$inst_fail_out" in *"安装完成"*) fail "install: no false success" ;; *) pass "install: no false success" ;; esac
fi

# 整体替换清除残留 + site 骨架 + etc/lsf 落盘
INST_PREFIX="$TMP_ROOT/inst-full"
mkdir -p "$INST_PREFIX/bin"
touch "$INST_PREFIX/bin/eda-obsolete"
"$ROOT/install.sh" --prefix "$INST_PREFIX" >/dev/null 2>&1
if [ -e "$INST_PREFIX/bin/eda-obsolete" ]; then
    fail "install: stale package file removed"
else
    pass "install: stale package file removed"
fi
if [ -d "$INST_PREFIX/site/modulefiles" ]; then pass "install: site skeleton created"; else fail "install: site skeleton created"; fi
if [ -f "$INST_PREFIX/etc/lsf/lsb.applications.eda" ]; then pass "install: lsf profiles shipped"; else fail "install: lsf profiles shipped"; fi
# site 内容不被升级触碰
echo keep > "$INST_PREFIX/site/modulefiles/keepfile"
"$ROOT/install.sh" --prefix "$INST_PREFIX" >/dev/null 2>&1
if [ -f "$INST_PREFIX/site/modulefiles/keepfile" ]; then pass "install: site content preserved"; else fail "install: site content preserved"; fi
```

- [ ] **Step 2: 运行验证失败**

Run: `sh tests/run.sh 2>&1 | grep "install:"`
Expected: FAIL（残留不清、无 site/lsf）。

- [ ] **Step 3: 创建 etc/lsf/lsb.applications.eda**

```text
# EDA Workspace 内置 LSF Application Profile（项目维护，随版本更新）
# 站点接入：在集群 lsb.applications 顶部加一行（install.sh --with-lsf-apps 可自动完成）：
#   #INCLUDE "/shared/eda/etc/lsf/lsb.applications.eda"
# 然后 badmin reconfig 生效。站点定制请写本地 lsb.applications 自有段（避免同名），
# 或复制本文件自维护后 include 自己的副本。mem 数值语义取决于
# RESOURCE_RESERVE_PER_SLOT、资源单位与队列配置。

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

- [ ] **Step 4: install.sh 修改**

4a. `run()` 失败即退出：

```sh
run() {
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "DRY-RUN: $*"
    else
        "$@" || { echo "ERROR: Command failed: $*" >&2; exit 1; }
    fi
}
```

4b. 包属目录整体替换（替换现有 `for dir in bin lib modulefiles doc` 循环及 tests 块）：

```sh
    for dir in bin lib modulefiles doc tests; do
        if [ ! -d "$SCRIPT_DIR/$dir" ]; then
            if [ "$dir" = "tests" ]; then
                continue
            fi
            echo "ERROR: Missing source directory: $SCRIPT_DIR/$dir" >&2
            exit 1
        fi
        echo "安装目录: $PREFIX/$dir（整体替换）"
        if [ -e "$PREFIX/$dir" ]; then
            run rm -rf "$PREFIX/$dir"
        fi
        run cp -a "$SCRIPT_DIR/$dir" "$PREFIX/"
    done
```

4c. etc/lsf 落盘（在 apps.d 循环后追加）：

```sh
    # LSF profile 内置文件：项目包属，随包更新
    if [ -d "$SCRIPT_DIR/etc/lsf" ]; then
        for f in "$SCRIPT_DIR"/etc/lsf/*; do
            [ -e "$f" ] || continue
            copy_file "$f" "$PREFIX/etc/lsf/$(basename "$f")" 1
        done
    fi

    # site 站点层骨架：只创建，永不覆盖内容
    run mkdir -p "$PREFIX/site/modulefiles"
```

4d. 权限补全（现有 chmod 段追加）：

```sh
    for f in "$PREFIX"/doc/* "$PREFIX"/tests/*; do
        [ -e "$f" ] && chmod 644 "$f"
    done
```

4e. 末尾语法检查前加目录存在性断言：

```sh
    if [ ! -d "$PREFIX/bin" ]; then
        echo "ERROR: Install target bin/ missing; installation failed." >&2
        exit 1
    fi
```

4f. **--with-profile loader 支持非默认前缀（Task 10 审查发现的部署缺口）**：
生成的 `/etc/profile.d/eda.sh` loader 在 source 之前加 `: "${EDA_ROOT:=$PREFIX}"` 与
`export EDA_ROOT`；`eda.csh` loader 在 source 之前加
`if ( ! $?EDA_ROOT ) setenv EDA_ROOT $PREFIX`。否则 --prefix /opt/eda 安装后
profile.d 仍默认 /shared/eda。此项需 root，CI 不可测，列入 Task 14 Step 1 验证
（source 生成的 loader 断言 EDA_ROOT=$PREFIX）。

- [ ] **Step 4g: 质量审查修正（Critical，必做）**

1. **PREFIX 规范化（rm -rf 安全前提）**：参数解析后要求绝对路径（`/*` 否则 exit 2）；
   `sed 's|//*|/|g'` 折叠重复斜杠；去单个尾斜杠；拒绝 `/` 与任何 `.`/`..` 分量
   （`/|*/.|*/..|*/./*|*/../*` → exit 2）；`rm -rf -- "$PREFIX/$dir"`。
2. **SCRIPT_DIR 比较规范化**：两侧 `cd && pwd -P` 规范形比较（PREFIX 存在时），
   杜绝 `--prefix "$PWD/."` 误入复制分支删除仓库自身 bin。
3. **loader 写入失败检测**：两处 `cat > /etc/profile.d/...` heredoc 与 chmod 加
   `|| { echo "ERROR: ..." >&2; exit 1; }`（dry-run 分支不变）。
4. **chmod 守卫**：doc/tests 循环 `[ -e ]` 改 `[ -f ]`。
5. **tests 源缺失时清理目标残留**：continue 前对已存在的 `$PREFIX/tests` 执行
   `run rm -rf --`（仍在五目录边界内）。
6. **拒绝用例**：`--prefix //`、`/./`、`/tmp/..`、相对路径、`-rf`、`"$PWD/."` 均 rc 2；
   规范形相等时就地安装仍走跳过分支且仓库 bin 完好。

- [ ] **Step 5: 全量测试 + shellcheck**

Run: `sh tests/run.sh && shellcheck -S error install.sh tests/run.sh`
Expected: Failed: 0（第 12 节 dry-run 断言仍通过）。

- [ ] **Step 6: Commit**

```bash
git add install.sh etc/lsf/ tests/run.sh
git commit -m "feat: install.sh 失败检测/整体替换/site 骨架，内置 LSF profile 文件"
```

---

### Task 12: install.sh --with-lsf-apps（INCLUDE 接入）

**Files:**
- Modify: `install.sh`
- Modify: `tests/run.sh`（第 24 节）

- [ ] **Step 1: 写失败测试**

```sh
# 24. --with-lsf-apps 幂等接入
LSF_FAKE="$TMP_ROOT/lsf-conf"
mkdir -p "$LSF_FAKE/lsbatch/cluster1/configdir"
printf '# stock template\n' > "$LSF_FAKE/lsbatch/cluster1/configdir/lsb.applications"
INC_LINE="#INCLUDE \"$INST_PREFIX/etc/lsf/lsb.applications.eda\""
LSF_ENVDIR="$LSF_FAKE" "$ROOT/install.sh" --prefix "$INST_PREFIX" --with-lsf-apps >/dev/null 2>&1
inc_rc=$?
assert_eq "0" "$inc_rc" "lsf-apps: first run succeeds"
inc_count=$(grep -cF "$INC_LINE" "$LSF_FAKE/lsbatch/cluster1/configdir/lsb.applications")
assert_eq "1" "$inc_count" "lsf-apps: include inserted once"
LSF_ENVDIR="$LSF_FAKE" "$ROOT/install.sh" --prefix "$INST_PREFIX" --with-lsf-apps >/dev/null 2>&1
inc_count2=$(grep -cF "$INC_LINE" "$LSF_FAKE/lsbatch/cluster1/configdir/lsb.applications")
assert_eq "1" "$inc_count2" "lsf-apps: idempotent second run"
bak_count=$(ls "$LSF_FAKE/lsbatch/cluster1/configdir/" | grep -c "lsb.applications.bak")
if [ "$bak_count" -ge 1 ]; then pass "lsf-apps: backup created"; else fail "lsf-apps: backup created"; fi
# LSF_ENVDIR 缺失 → 报错
noenv_out=$(env -u LSF_ENVDIR "$ROOT/install.sh" --prefix "$INST_PREFIX" --with-lsf-apps 2>&1)
noenv_rc=$?
assert_eq "1" "$noenv_rc" "lsf-apps: missing LSF_ENVDIR fails"
assert_contains "LSF_ENVDIR" "$noenv_out" "lsf-apps: missing LSF_ENVDIR message"
```

- [ ] **Step 2: 运行验证失败**

Run: `sh tests/run.sh 2>&1 | grep "lsf-apps:"`
Expected: FAIL（选项不存在）。

- [ ] **Step 3: install.sh 增加选项与处理块**

usage 增加一行 `  --with-lsf-apps   在集群 lsb.applications 幂等插入 #INCLUDE（需 LSF conf 写权限）`；
变量区加 `WITH_LSF_APPS=0`；参数循环加：

```sh
        --with-lsf-apps)
            WITH_LSF_APPS=1
            shift
            ;;
```

在 `if [ "$WITH_PROFILE" ... ]` 块之后追加：

```sh
if [ "$WITH_LSF_APPS" -eq 1 ]; then
    if [ -z "${LSF_ENVDIR:-}" ]; then
        echo "ERROR: LSF_ENVDIR is not set. Initialize the LSF environment first." >&2
        exit 1
    fi
    # 定位唯一集群 configdir
    set -- "$LSF_ENVDIR"/lsbatch/*/configdir
    if [ $# -ne 1 ] || [ ! -d "$1" ]; then
        echo "ERROR: Expected exactly one cluster configdir under $LSF_ENVDIR/lsbatch/." >&2
        echo "Handle multiple clusters manually." >&2
        exit 1
    fi
    if [ ! -w "$1" ]; then
        echo "ERROR: LSF configdir not writable: $1 (need LSF admin/root)." >&2
        exit 1
    fi
    LSB_APP_FILE="$1/lsb.applications"
    INCLUDE_LINE="#INCLUDE \"$PREFIX/etc/lsf/lsb.applications.eda\""
    if [ -f "$LSB_APP_FILE" ] && grep -qF "$INCLUDE_LINE" "$LSB_APP_FILE"; then
        echo "已存在，跳过: $INCLUDE_LINE"
    elif [ "$DRY_RUN" -eq 1 ]; then
        echo "DRY-RUN: backup and prepend INCLUDE to $LSB_APP_FILE"
    else
        if [ -f "$LSB_APP_FILE" ]; then
            cp -p "$LSB_APP_FILE" "$LSB_APP_FILE.bak.$(date +%Y%m%d%H%M%S)" || exit 1
            printf '%s\n' "$INCLUDE_LINE" > "$LSB_APP_FILE.new"
            cat "$LSB_APP_FILE" >> "$LSB_APP_FILE.new"
        else
            printf '%s\n' "$INCLUDE_LINE" > "$LSB_APP_FILE.new"
        fi
        mv "$LSB_APP_FILE.new" "$LSB_APP_FILE" || exit 1
        echo "已插入: $INCLUDE_LINE"
        echo "下一步: 由 LSF 管理员执行 badmin reconfig，然后用 bapp -l 验证。"
    fi
fi
```

- [ ] **Step 3b: 质量审查修正（必做，覆盖 Step 3 处理块的写入部分）**

1. **mktemp 同目录临时文件**取代固定 `.new`（独占创建防符号链接攻击；失败分支
   `rm -f` 清理；mv 同目录原子）：`TMP_NEW=$(mktemp "$1/.lsb.applications.XXXXXX")`。
2. **权限/属主保留**：目标存在时先 `cp -p "$LSB_APP_FILE" "$TMP_NEW"` 再
   `printf > "$TMP_NEW"`（截断内容、保留 mode/owner）+ `cat 原文件 >>`；
   目标不存在时写入后 `chmod 644`。杜绝 root+umask 077 把配置变成 600。
3. **异路径 include 策略**：已有 `#INCLUDE .*lsb\.applications\.eda` 但路径不同
   → 醒目报错 exit 1 要求人工处理（避免重复定义 6 个 application）。
4. **内置文件存在性校验**（非 dry-run）：`$PREFIX/etc/lsf/lsb.applications.eda`
   缺失 → exit 1。
5. **零/多集群文案区分**；备份名加 `.$$` 防同秒覆盖。
6. 测试更新：权限保留（664+umask 077 子 shell）、新建 644、陈旧/符号链接 `.new`
   不再影响安装（mktemp 独占名，旧 stale-.new 用例语义更新为「忽略且目标正确」）、
   异路径 include rc 1、零集群 rc 1、内置文件缺失 rc 1、备份计数 ==1。
7. **复审第三轮（安全闭环）**：备份亦经 mktemp 创建后 mv 到日期名（cp -p 直写
   可预测名会跟随预置符号链接）；444 只读目标兼容（cp -p 后 chmod u+w，写完
   stat 恢复原 mode）；异路径检测 `grep -qi '#include[[:space:]].*lsb\.applications\.eda'`
   （覆盖小写/tab）；配套回归测试。

- [ ] **Step 4: 全量测试 + shellcheck**

Run: `sh tests/run.sh && shellcheck -S error install.sh tests/run.sh`
Expected: Failed: 0。

- [ ] **Step 5: Commit**

```bash
git add install.sh tests/run.sh
git commit -m "feat: install.sh --with-lsf-apps 幂等接入 LSF profile #INCLUDE"
```

---

### Task 13: 文档 + CHANGELOG + 版本号

**Files:**
- Modify: `doc/user-guide.md` `doc/admin-guide.md` `README.md` `CHANGELOG.md` `lib/eda/version`

- [ ] **Step 1: user-guide 更新**

- §eda-run 选项表后追加「dry-run 命令桥」小节：

````markdown
### 需要 wrapper 未覆盖的 bsub 参数时

`--dry-run` 末行输出完整、引号安全、可直接复制执行的 bsub 命令。
复制该行、**在最后一个词（命令）之前插入**所需 bsub 选项（如 `-W 24:00`、
`-R "rusage[mem=8000]"`）后直接执行，profile、日志命名、工作目录等约定全部保留。
bsub 语法为 `bsub [options] command [args...]`，在行尾追加选项会被并入命令串：

```sh
eda-run --dry-run -n 16 spectre input.scs
# 复制末行 bsub ... 在命令词之前插入选项后执行
```

含空格/引号的命令参数会被安全转义，dry-run 显示与实际提交一致。
末行命令部分以单个 shell 词输出（视觉上为二次转义），仅保证 sh/bash 粘贴执行。
````

- 提交反馈说明：提交成功后回显 `Next steps`（eda-log -f / eda-jobtop / eda-cancel）；
  LSF 的 `-o` 日志在作业结束后才拷回，运行中请用 `eda-log -f`（bpeek 实时）。
- 预检说明：命令不在 PATH 或 profile 未定义时当场报错；策略按提交的命令名选择
  （`EDA_APP_COMMANDS`），混载 module 不再误拦；`eda-submit` 透传 `-app/-cwd/-J/-o/-e` 时用户值优先。
- eda-interactive 增加命令模式用法：`eda-interactive -n 8 -- ./simv +args`。
- 内存说明改为：`eda-resources` 显示 `bapp -l` 的实时 RES_REQ；LSF 未加载时指路。
  **易漏点（Task 9 审查）**：user-guide 约 253 行的示例输出块仍写 `Default Memory : 16G`、
  约 259 行「只是提示值」说明，必须一并更新；admin-guide 约 209 行变量表行删除。
- eda-log 行为说明（Task 8 审查建议）：本地日志命中且非 `-f` 时不访问 LSF，
  直接读文件快照；运行中作业的实时输出请用 `eda-log -f`（bpeek）。
- 作业数组：本期不支持，回归数组请直接用 `bsub -J "name[1-100]"`。
- 提交审计说明（Task 5/6 审查建议）：`logs/.eda-submit.log` 每行 8 字段
  `时间|用户|cwd|app|ncpu|queue|jobid|命令`，命令中的换行/回车清洗为空格，
  命令本身含 `|` 时以「第 8 字段起余下全部」解析；仅成功提交记录。
  cwd/app 中的换行/回车/竖线清洗为空格；eda-submit 的 ncpu/queue 恒为 `-` 占位
  （脚本透传无法解析）；用户覆盖 `-app/-cwd` 时审计记录用户值；
  eda-run 命令字段为单个引号化命令串，eda-submit 为脚本路径+实际 bsub 参数。
  eda-submit 的相对日志目录在提交前解析为绝对路径（免疫用户 `-cwd` 覆盖）。
- 流语义说明：`eda-run`/`eda-submit` 捕获 bsub 输出后统一回显到 stdout
  （stderr 已合并），引导亦在 stdout；脚本若解析 stdout 需知悉。

- [ ] **Step 2: admin-guide 更新**

- 变量表修正：`EDA_DEFAULT_NCPU` 行「是否直接参与提交」改为「是，`eda-run` 使用」；
  新增 `EDA_INTERACTIVE_NCPU` 行（eda-interactive 使用，来自 eda.conf）；
  删除 `EDA_DEFAULT_MEM` 行；新增 `EDA_APP_COMMANDS` 行（命令名→应用映射，空格分隔，跨应用不得重复）。
- §5 改为「LSF Application Profile 部署」：profile 已内置于 `etc/lsf/lsb.applications.eda`，
  用 `install.sh --with-lsf-apps` 幂等插入 `#INCLUDE`（自动备份、提示 badmin reconfig），
  或手工在集群 lsb.applications 顶部加 `#INCLUDE "/shared/eda/etc/lsf/lsb.applications.eda"`。
  保留原 6 profile 示例作为文件内容说明。
- 新增「站点定制（site/ 层）」一节，内容要点（成文）：
  - 目录结构 site/env.sh|csh + site/modulefiles（与包内镜像）；
  - 决策表：软件路径→EDA_SOFTWARE_ROOT；全站 license→site/env；单工具叠加→扩展模式；根本不同→完全替换；
  - 扩展模式示例（source 包文件绝对路径 + setenv），注明已在 Modules 3.2.10/4.5.2 实测；
  - **醒目警告**：站点同名文件内禁止 `module load` 同名模块（4.5.2 静默残缺环境、3.2.10 报 ERROR:161），继承只能用绝对路径 source；
  - license 变量条件设置规则（`if { ![info exists ::env(...)] }` 模板）与优先级链；
  - RHEL 系假设：profile.d/*.csh 由 setup 包的 csh.login/csh.cshrc 桥接，非 RHEL 系需自行保证 csh 初始化。
  - 时序与边界约束（Task 10 审查要求写明）：site/env.sh|csh 在 MODULEPATH 之后、
    PATH 之前加载——不得在其中修改 EDA_ROOT，不能调用尚未入 PATH 的 eda-* 命令；
    profile.d 守卫只判存在不纠正顺序，管理员手工预置 MODULEPATH 时须自行保证
    site 目录在包目录之前；EDA_CONFIG 为条件设置，site/env 可覆盖；
    非默认 --prefix 部署由 loader 自动设置 EDA_ROOT（Task 11 4f），手工部署需自行 export。
- 新增「升级与所有权」一节：所有权边界表（同规格 §5.1）、包属目录整体替换、
  site/etc 站点文件保留、升级前备份包属目录、回滚机制不提供。
  注明：etc/lsf 上游改名/删除 profile 文件时目标端旧文件需手工清理（etc 绝不 rm 的折中）；
  --with-lsf-apps 的校验/写入发生在主安装完成之后，其失败（rc 1）不代表主安装失败，
  主安装产物保留；lsb.applications 的权限/属主由安装程序保留（新建为 644）。
- 权限表补 doc/、tests/ 644。
- 配置层约束说明（Task 1 审查建议）：apps.d 配置必须自包含，不得引用仅由
  eda.conf 定义的变量（apps.d 先求值）；两层都必须用 `${VAR:-default}` 写法，
  否则后加载的 eda.conf 会覆盖 apps.d。同步更新 `etc/eda.conf` 与
  `etc/apps.d/*.conf` 头注释为完整跨文件优先级「用户 env > apps.d > eda.conf > 内置默认」
  （仅注释改动，随本任务提交）。

- [ ] **Step 3: README 更新**

特性列表补：策略按命令解析、提交预检与引导、dry-run 命令桥、site 站点定制层、
LSF profile #INCLUDE 接入、提交审计。配置优先级段落不变（修复后与实现一致）。

- [ ] **Step 4: CHANGELOG + 版本**

`lib/eda/version` 内容改为 `1.2.0`。CHANGELOG.md 顶部追加：

```markdown
## [1.2.0] - 2026-12-10

### Added

- 策略按提交命令名解析（`EDA_APP_COMMANDS`），修复混载 module 的 GUI 误拦与策略错位
- `eda-run` 提交前预检：命令存在性、LSF profile 已定义
- 提交后回显 jobid 与下一步引导（eda-log -f / eda-jobtop / eda-cancel）
- `--dry-run` 输出引号安全、可复制执行的完整 bsub 命令（命令桥）
- 命令参数单引号安全转义，含空格/引号参数不再被二次拆分
- `eda-interactive -- <cmd>` 命令模式，GUI 保护对命令生效
- 提交审计：`logs/.eda-submit.log`（best-effort，不阻塞提交）
- `site/` 站点定制层：env.sh|csh 全局环境 + site/modulefiles 同名遮蔽/扩展
- `etc/lsf/lsb.applications.eda` 内置 6 个 LSF profile；`install.sh --with-lsf-apps` 幂等 #INCLUDE 接入
- `eda-resources` 内存显示改读 `bapp -l` 运行时值

### Changed

- 配置优先级修复：apps.d 正确覆盖 eda.conf（先 apps.d 后 eda.conf）
- `eda-submit` 用户透传 `-app/-cwd/-J/-o/-e` 优先于注入项
- `eda-log` 本地日志命中时跳过 bjobs 查询
- install.sh：失败即报错退出、包属目录整体替换无残留、doc/tests 权限补全、site 骨架
- `eda/base` 尊重 `EDA_ROOT` 环境变量（--prefix 安装不再被破坏）
- 公共库缺失明确报错；GUI/校验/日志目录逻辑收敛至 common.sh

### Removed

- `EDA_DEFAULT_MEM` 提示变量（内存真相在 LSF profile）

### Fixed

- 测试清理继承的 EDA_* 环境，开发者环境结果与 CI 一致
- admin-guide 交互式 CPU 变量名错误（EDA_INTERACTIVE_NCPU）
```

- [ ] **Step 5: 全量验证**

Run: `sh tests/run.sh && shellcheck -S error bin/* lib/eda/*.sh etc/profile.d/eda.sh install.sh tests/run.sh`
Expected: Failed: 0；shellcheck 无输出。

- [ ] **Step 6: Commit**

```bash
git add doc/ README.md CHANGELOG.md lib/eda/version
git commit -m "docs: v1.2 用户/管理员指南、CHANGELOG 与版本号"
```

---

### Task 14: 测试集群端到端验证（需用户批准后执行）

**Files:** 无代码改动；在 192.168.2.4（Rocky）与 192.168.2.5（CentOS）验证。
**前置：本任务会写入集群 LSF 配置并提交真实作业，执行前必须获得用户明确批准。**
SSH 用会话已有的 SSH_ASKPASS 机制（/tmp/eda-askpass.sh，密码经 SSHPASS 环境变量注入，不落盘）。

- [ ] **Step 1: 部署到 Rocky VM**

```bash
tar czf /tmp/eda-ws.tgz --exclude .git --exclude docs .
# scp 到 VM /tmp 后解包到 /tmp/eda-ws-src，再：
# bash -lc 'cd /tmp/eda-ws-src && ./install.sh --prefix /shared/eda --with-lsf-apps'
```

Expected: 安装成功输出；`已插入: #INCLUDE ...`；提示 badmin reconfig。

- [ ] **Step 2: reconfig 并核实 bapp 输出格式**

```bash
# bash -lc 'badmin reconfig && bapp -l spectre && bapp -l no_such_profile; echo rc=$?'
```

Expected: spectre 显示 RES_REQ；未定义 profile 输出 "No application profiles..." 类信息。
**必查清单（Task 9 审查要求）**：
- 前缀冲突：`bapp -l spectre` 在同时存在 spectre_highmem 时的实际输出（是否只含 spectre）；
  若站点使用连字符/点号命名（spectre-highmem、spectre.v2），grep -Fqw 词边界会放行
  外来值——届时改为锚定 Application Name 行精确比较（Task 9 复审观察）；
- RES_REQ 行形态：`:` / `=`、大小写、行尾 CR/尾随空格；
- 未定义 profile 的确切消息与退出码。
**若实际输出格式与 Task 4/9 的解析模式不符，按实际输出修正 eda_require_profile /
eda-resources 的解析并补测试，重新走 Task 4/9 的测试步骤。**

- [ ] **Step 3: 冒烟提交（真实作业）**

```bash
# bash -lc 'cd /tmp && eda-run -J smoke -o /tmp/smoke-logs /bin/echo eda-smoke-ok'
# 等待数秒后: eda-log <jobid> 应含 eda-smoke-ok；/tmp/smoke-logs/.eda-submit.log 有记录
# eda-run --dry-run /bin/echo "a b" 末行复制执行应成功
# EDA_APP=verdi 上下文提交 /bin/echo 应被 GUI 拦截；eda-run vcs 上下文（load vcs+verdi）应放行
```

- [ ] **Step 4: CentOS VM 重复 Step 1-3（el7 + Modules 3.2.10 回归）**

- [ ] **Step 5: 清理与汇报**

删除 VM 上 /tmp 的部署临时目录与冒烟日志；向用户汇报端到端结果（含 bapp 实际格式）。
集群 lsb.applications 的 #INCLUDE 与备份保留（这是部署成果，不清理）。

---

## 自审记录

- 规格覆盖：§3.1→T1；§3.2→T3/T4/T7；§3.3→T4；§3.4→T9；§4.1→T4；§4.2→T5；§4.3→T6；§4.4→T7；§5.1→T11；§5.2→T10；§5.3→T10/T11；§5.4→T13（文档规则）；§5.5→T11/T12；§6.1→T8；§6.2→T2；§6.3→T2/T4/T6/T7；§7→T13；§8 十项→T1/T2/T4/T6/T8/T9/T10/T11；§10 测试计划→各任务 Step 1；§12 顺序→任务编号。
- 已知实现期核实点（非占位）：bapp 已定义 profile 的输出格式（T14 Step 2 给出核实命令与修正路径）；root 下只读目录用例的 SKIP 处理已写明。
- 命名一致性：eda_quote / eda_resolve_app / eda_guard_gui / eda_validate_profile / eda_validate_queue / eda_validate_cpu / eda_prepare_logdir / eda_require_profile / eda_run_bsub 全文统一。