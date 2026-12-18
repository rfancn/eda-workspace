# 合并 eda-gui 到 eda-run 实现计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 删除 `eda-gui`，让 `eda-run` 按应用配置的 `EDA_JOB_TYPE` 自动分派本地 GUI 启动或 LSF 批处理提交，对用户透明。

**Architecture:** `bin/eda-run` 解析命令名到应用后，若应用配置默认 `EDA_JOB_TYPE=gui`（忽略环境变量覆盖）则 source 新增的 `lib/gui.sh` 并调用 `eda_launch_gui` 本地启动；否则走现有 LSF 批处理流程。`eda_guard_gui` 改为按应用配置类型判断，继续保护 `eda-submit` 与 `eda-interactive --`。

**Tech Stack:** POSIX Shell（`/bin/sh`）、Bash/tcsh 补全、`tests/run.sh` 测试脚本。

**说明：** 所有任务完成后由用户决定是否提交 git；本计划不包含自动 `git commit` 步骤。

---

## 文件结构

- `lib/gui.sh`（新建）：GUI 本地启动逻辑，导出 `eda_launch_gui MODULE_OVERRIDE DRY_RUN command [args...]`。
- `bin/eda-run`（修改）：应用解析后按类型分派；批处理选项校验后移到分派之后；`--help` 增加 GUI 说明。
- `lib/common.sh`（修改）：`eda_guard_gui` 按 `eda_app_job_type "$EDA_APP"` 判断并更新提示。
- `bin/eda-interactive`（修改）：GUI 提前拦截不再受 `EDA_JOB_TYPE` 环境变量影响。
- `bin/eda-gui`（删除）。
- `etc/completions/eda.bash`、`etc/completions/eda-complete.bash`、`etc/completions/eda.tcsh`（修改）：移除 `eda-gui` 补全，`eda-run` 补全所有应用命令。
- `tests/run.sh`（修改）：迁移并扩充测试。
- `bin/eda-help`、`README.md`、`doc/user-guide.md`、`doc/admin-guide.md`、`CHANGELOG.md`（修改）：文档同步。

---

### Task 1: 合并补全逻辑

**Files:**
- Modify: `etc/completions/eda.bash`
- Modify: `etc/completions/eda-complete.bash`
- Modify: `etc/completions/eda.tcsh`
- Test: `tests/run.sh`（第 25 节补全测试）

- [ ] **Step 1: 修改测试断言（先让测试失败）**

在 `tests/run.sh` 中删除 `comp_gui_reply()` 整个函数：

```sh
    comp_gui_reply() {
        _EDA_CWORD=$1
        shift
        PATH="$comp_bin:$PATH" EDA_ROOT="$ROOT" _EDA_CWORD="$_EDA_CWORD" bash -c '
            . "$1"
            shift
            COMP_WORDS=("$@")
            COMP_CWORD=$_EDA_CWORD
            _eda_gui
            if [ "${#COMPREPLY[@]}" -gt 0 ]; then
                printf "%s\n" "${COMPREPLY[@]}"
            fi
        ' bash "$COMP_FILE" "$@"
    }
```

将以下断言块：

```sh
    comp_out=$(comp_reply 1 eda-run virt)
    case "$comp_out" in *virtuoso*) fail "completion: eda-run excludes gui command" ;; *) pass "completion: eda-run excludes gui command" ;; esac
    comp_out=$(comp_gui_reply 1 eda-gui virt)
    assert_contains "virtuoso" "$comp_out" "completion: eda-gui suggests gui command"
    comp_out=$(comp_gui_reply 1 eda-gui spec)
    case "$comp_out" in *spectre*) fail "completion: eda-gui excludes batch command" ;; *) pass "completion: eda-gui excludes batch command" ;; esac
    comp_out=$(comp_gui_reply 1 eda-gui --)
    assert_contains "--module" "$comp_out" "completion: eda-gui option prefix"
```

替换为：

```sh
    comp_out=$(comp_reply 1 eda-run virt)
    assert_contains "virtuoso" "$comp_out" "completion: eda-run includes gui command"
    comp_out=$(comp_reply 1 eda-run --mod)
    assert_contains "--module" "$comp_out" "completion: eda-run module option"
```

将 profile.d 注册检查：

```sh
    comp_load=$(EDA_ROOT="$ROOT" bash --norc -i -c '. "$1/etc/profile.d/eda.sh"; complete -p eda-gui' bash "$ROOT" 2>/dev/null)
    assert_contains "_eda_gui" "$comp_load" "completion: eda-gui registered by profile.d"
```

替换为：

```sh
    comp_gone=$(EDA_ROOT="$ROOT" bash --norc -i -c '. "$1/etc/profile.d/eda.sh"; complete -p eda-gui' bash "$ROOT" 2>/dev/null)
    assert_eq "" "$comp_gone" "completion: eda-gui not registered by profile.d"
```

将 tcsh 补全测试：

```sh
    comp_out=$(comp_tcsh_reply "eda-gui virt" gui)
    assert_contains "virtuoso" "$comp_out" "completion-tcsh: eda-gui command"
    comp_out=$(comp_tcsh_reply "eda-gui spec" gui)
    case "$comp_out" in *spectre*) fail "completion-tcsh: eda-gui excludes batch command" ;; *) pass "completion-tcsh: eda-gui excludes batch command" ;; esac
```

替换为：

```sh
    comp_out=$(comp_tcsh_reply "eda-run virt")
    assert_contains "virtuoso" "$comp_out" "completion-tcsh: eda-run gui command"
    comp_out=$(comp_tcsh_reply "eda-run spec")
    assert_contains "spectre" "$comp_out" "completion-tcsh: eda-run batch command"
```

- [ ] **Step 2: 运行测试确认失败**

Run: `sh tests/run.sh 2>&1 | grep 'FAIL: completion'`
Expected: 出现 `FAIL: completion: eda-run includes gui command` 与 `FAIL: completion: eda-run module option`。

- [ ] **Step 3: 修改 `etc/completions/eda.bash`**

将 `_eda_comp_app_commands` 改成不再按类型过滤：

```bash
# 输出 apps.d 中声明的命令（EDA_APP_COMMANDS）
_eda_comp_app_commands() {
    local root=$1 conf line
    for conf in "$root"/etc/apps.d/*.conf; do
        [ -r "$conf" ] || continue
        while IFS= read -r line; do
            # 去掉 EDA_APP_COMMANDS= 与成对引号，按空白拆分为多个命令名
            line=${line#*=}
            line=${line#\"}
            line=${line%\"}
            line=${line#\'}
            line=${line%\'}
            # shellcheck disable=SC2086
            printf '%s\n' $line
        done < <(sed -n 's/^[[:space:]]*EDA_APP_COMMANDS=//p' "$conf")
    done
}
```

在 `_eda_run` 中将：

```bash
        words=$(_eda_comp_app_commands "${EDA_ROOT:-/shared/eda}" batch)
```

改为：

```bash
        words=$(_eda_comp_app_commands "${EDA_ROOT:-/shared/eda}")
```

删除整个 `_eda_gui()` 函数以及末尾的：

```bash
complete -o default -F _eda_gui eda-gui
```

- [ ] **Step 4: 修改 `etc/completions/eda-complete.bash` 和 `etc/completions/eda.tcsh`**

在 `etc/completions/eda-complete.bash` 中删除开头的 `mode=${1:-run}`，并将：

```bash
if [ "$mode" = "gui" ]; then
    _eda_gui
else
    _eda_run
fi
```

改为：

```bash
_eda_run
```

在 `etc/completions/eda.tcsh` 中删除：

```tcsh
complete eda-gui 'p/*/`bash "$_eda_comp_helper" gui`/'
```

并将：

```tcsh
complete eda-run 'p/*/`bash "$_eda_comp_helper" run`/'
```

改为：

```tcsh
complete eda-run 'p/*/`bash "$_eda_comp_helper"`/'
```

- [ ] **Step 5: 运行测试确认通过**

Run: `sh tests/run.sh 2>&1 | tail -5`
Expected: `Failed: 0`（无 FAIL 输出）。

---

### Task 2: 实现 eda-run GUI 分派并删除 eda-gui

**Files:**
- Create: `lib/gui.sh`
- Modify: `bin/eda-run`
- Modify: `lib/common.sh`
- Modify: `bin/eda-interactive`
- Delete: `bin/eda-gui`
- Test: `tests/run.sh`

- [ ] **Step 1: 更新 `tests/run.sh` 中的 4.3 GUI 分支、4.4、第 7 节及拦截提示断言**

将 4.3 全量应用中 `if [ "$_jobtype" = "gui" ]; then ... fi` 分支内内容替换为：

```sh
        if [ "$_jobtype" = "gui" ]; then
            _out=$(env -i PATH="$ALL_BIN:$ALL_CMD_BIN:/usr/bin:/bin" EDA_ROOT="$ROOT" DISPLAY=":99" "$ROOT/bin/eda-run" --dry-run "$_c" arg 2>&1)
            assert_eq "0" "$?" "allapps: eda-run gui local rc ($_c)"
            assert_contains "Launch          : local GUI (not LSF)" "$_out" "allapps: eda-run gui message ($_c)"
            assert_contains "Command         : $ALL_CMD_BIN/$_c" "$_out" "allapps: eda-run gui command ($_c)"
            _out=$(env -i PATH="$ALL_BIN:$ALL_CMD_BIN:/usr/bin:/bin" EDA_ROOT="$ROOT" DISPLAY=":99" EDA_JOB_TYPE=batch "$ROOT/bin/eda-run" --dry-run "$_c" arg 2>&1)
            assert_eq "0" "$?" "allapps: eda-run gui ignores env override rc ($_c)"
            assert_contains "Launch          : local GUI (not LSF)" "$_out" "allapps: eda-run gui ignores env override ($_c)"

            _int_out=$(env -i PATH="$ALL_BIN:$ALL_CMD_BIN:/usr/bin:/bin" EDA_ROOT="$ROOT" "$ROOT/bin/eda-interactive" -- "$_c" arg 2>&1)
            assert_eq "1" "$?" "allapps: eda-interactive gui block ($_c)"
            assert_contains "is a GUI application" "$_int_out" "allapps: eda-interactive gui message ($_c)"
            _int_out=$(env -i PATH="$ALL_BIN:$ALL_CMD_BIN:/usr/bin:/bin" EDA_ROOT="$ROOT" EDA_JOB_TYPE=batch "$ROOT/bin/eda-interactive" -- "$_c" arg 2>&1)
            assert_eq "1" "$?" "allapps: eda-interactive gui env override still blocked ($_c)"
            assert_contains "is a GUI application" "$_int_out" "allapps: eda-interactive gui env override message ($_c)"
        else
```

（`else` 后原有批处理分支内容保持不变。）

将“命令不在 PATH 时自动加载默认 module”的循环段：

```sh
        # 命令不在 PATH 时自动加载默认 module
        _auto_out=$(env -i PATH="$ALL_BIN:/usr/bin:/bin" MODULESHOME="$ALL_MODHOME" EDA_ROOT="$ROOT" EDA_LOG_DIR="$TMP_ROOT/all-logs" EDA_JOB_TYPE=batch "$ROOT/bin/eda-run" --dry-run "$_c" arg 2>&1)
        assert_eq "0" "$?" "allapps: eda-run auto-load rc ($_c)"
        assert_contains "$_mod (auto-loaded)" "$_auto_out" "allapps: eda-run auto-load module ($_c)"
        assert_contains "-app '$_lsf'" "$_auto_out" "allapps: eda-run auto-load profile ($_c)"

        _auto_int=$(env -i PATH="$ALL_BIN:/usr/bin:/bin" MODULESHOME="$ALL_MODHOME" EDA_ROOT="$ROOT" EDA_JOB_TYPE=batch "$ROOT/bin/eda-interactive" -- "$_c" arg 2>&1)
        assert_eq "0" "$?" "allapps: eda-interactive auto-load rc ($_c)"
        assert_contains "$_mod (auto-loaded)" "$_auto_int" "allapps: eda-interactive auto-load module ($_c)"
        assert_contains "-app $_lsf" "$_auto_int" "allapps: eda-interactive auto-load profile ($_c)"
```

替换为：

```sh
        # 命令不在 PATH 时自动加载默认 module
        if [ "$_jobtype" = "gui" ]; then
            _auto_out=$(env -i PATH="$ALL_BIN:/usr/bin:/bin" MODULESHOME="$ALL_MODHOME" EDA_ROOT="$ROOT" DISPLAY=":99" "$ROOT/bin/eda-run" --dry-run "$_c" arg 2>&1)
            assert_eq "0" "$?" "allapps: eda-run gui auto-load rc ($_c)"
            assert_contains "$_mod (auto-loaded)" "$_auto_out" "allapps: eda-run gui auto-load module ($_c)"

            _auto_int=$(env -i PATH="$ALL_BIN:/usr/bin:/bin" MODULESHOME="$ALL_MODHOME" EDA_ROOT="$ROOT" EDA_JOB_TYPE=batch "$ROOT/bin/eda-interactive" -- "$_c" arg 2>&1)
            assert_eq "1" "$?" "allapps: eda-interactive gui override blocked rc ($_c)"
            assert_contains "is a GUI application" "$_auto_int" "allapps: eda-interactive gui override blocked message ($_c)"
        else
            _auto_out=$(env -i PATH="$ALL_BIN:/usr/bin:/bin" MODULESHOME="$ALL_MODHOME" EDA_ROOT="$ROOT" EDA_LOG_DIR="$TMP_ROOT/all-logs" EDA_JOB_TYPE=batch "$ROOT/bin/eda-run" --dry-run "$_c" arg 2>&1)
            assert_eq "0" "$?" "allapps: eda-run auto-load rc ($_c)"
            assert_contains "$_mod (auto-loaded)" "$_auto_out" "allapps: eda-run auto-load module ($_c)"
            assert_contains "-app '$_lsf'" "$_auto_out" "allapps: eda-run auto-load profile ($_c)"

            _auto_int=$(env -i PATH="$ALL_BIN:/usr/bin:/bin" MODULESHOME="$ALL_MODHOME" EDA_ROOT="$ROOT" EDA_JOB_TYPE=batch "$ROOT/bin/eda-interactive" -- "$_c" arg 2>&1)
            assert_eq "0" "$?" "allapps: eda-interactive auto-load rc ($_c)"
            assert_contains "$_mod (auto-loaded)" "$_auto_int" "allapps: eda-interactive auto-load module ($_c)"
            assert_contains "-app $_lsf" "$_auto_int" "allapps: eda-interactive auto-load profile ($_c)"
        fi
```

将整个 4.4 节（从 `# 4.4 eda-gui：...` 到 `# 5. eda-run --dry-run（假 bsub）` 之前）替换为：

```sh
# 4.4 eda-run GUI 分派：按应用类型本地启动、自动加载 module、DISPLAY 探测与参数透传
GUI_BIN="$TMP_ROOT/gui-bin"
GUI_ARGV="$TMP_ROOT/gui-argv"
mkdir -p "$GUI_BIN"
GUI_APP_COUNT=0
for _conf in "$ROOT"/etc/apps.d/*.conf; do
    _jt=$( . "$_conf" >/dev/null 2>&1; printf '%s' "${EDA_JOB_TYPE:-}" )
    [ "$_jt" = "gui" ] || continue
    GUI_APP_COUNT=$((GUI_APP_COUNT + 1))
    _cmds=$( . "$_conf" >/dev/null 2>&1; printf '%s' "${EDA_APP_COMMANDS:-}" )
    for _c in $_cmds; do
        cat > "$GUI_BIN/$_c" <<'EOF'
#!/bin/sh
{
    printf 'ARGC=%s\n' "$#"
    for _a in "$@"; do
        printf 'ARG=[%s]\n' "$_a"
    done
    printf 'DISPLAY=%s\n' "${DISPLAY:-}"
    printf 'EDA_APP=%s\n' "${EDA_APP:-}"
} > "$EDA_TEST_ARGFILE"
EOF
        chmod +x "$GUI_BIN/$_c"
    done
done
assert_eq "5" "$GUI_APP_COUNT" "eda-run gui: GUI app count"

for _conf in "$ROOT"/etc/apps.d/*.conf; do
    _jt=$( . "$_conf" >/dev/null 2>&1; printf '%s' "${EDA_JOB_TYPE:-}" )
    [ "$_jt" = "gui" ] || continue
    _app=$(basename "$_conf" .conf)
    _meta=$(
        . "$_conf" >/dev/null 2>&1
        printf '%s|%s' "${EDA_DEFAULT_MODULE:-}" "${EDA_APP_COMMANDS:-}"
    )
    _mod=${_meta%%|*}; _cmds=${_meta#*|}
    for _c in $_cmds; do
        rm -f "$GUI_ARGV"
        _gui_out=$(env -i PATH="$GUI_BIN:/usr/bin:/bin" EDA_ROOT="$ROOT" DISPLAY=":99" EDA_TEST_ARGFILE="$GUI_ARGV" "$ROOT/bin/eda-run" "$_c" "arg with space" '$HOME' 2>&1)
        assert_eq "0" "$?" "eda-run gui: local launch rc ($_c)"
        assert_contains "Command: $GUI_BIN/$_c" "$_gui_out" "eda-run gui: command path ($_c)"
        if grep -qx 'ARGC=2' "$GUI_ARGV" 2>/dev/null &&
           grep -qxF 'ARG=[arg with space]' "$GUI_ARGV" &&
           grep -qxF 'ARG=[$HOME]' "$GUI_ARGV" &&
           grep -qxF 'DISPLAY=:99' "$GUI_ARGV" &&
           grep -qxF "EDA_APP=$_app" "$GUI_ARGV"; then
            pass "eda-run gui: argv/display passthrough ($_c)"
        else
            fail "eda-run gui: argv/display passthrough ($_c)"
        fi

        rm -f "$GUI_ARGV"
        _gui_out=$(env -i PATH="$ALL_BIN:/usr/bin:/bin" MODULESHOME="$ALL_MODHOME" EDA_ROOT="$ROOT" DISPLAY=":99" EDA_TEST_ARGFILE="$GUI_ARGV" "$ROOT/bin/eda-run" "$_c" autoarg 2>&1)
        assert_eq "0" "$?" "eda-run gui: auto-load rc ($_c)"
        assert_contains "$_mod (auto-loaded)" "$_gui_out" "eda-run gui: auto-load module ($_c)"
        assert_contains "Command: $ALL_AUTO_BIN/$_c" "$_gui_out" "eda-run gui: auto-load command ($_c)"
    done
done

# GUI 应用静默忽略 LSF 专有选项
rm -f "$GUI_ARGV"
_gui_out=$(env -i PATH="$GUI_BIN:/usr/bin:/bin" EDA_ROOT="$ROOT" DISPLAY=":99" EDA_TEST_ARGFILE="$GUI_ARGV" "$ROOT/bin/eda-run" --cpu 0 --queue '../bad' --profile 'a b' --memory bad --job-name x --log-dir /nonexistent virtuoso --flag 2>&1)
assert_eq "0" "$?" "eda-run gui: batch options ignored rc"
assert_contains "ARG=[--flag]" "$(cat "$GUI_ARGV" 2>/dev/null)" "eda-run gui: batch options argv"

# --dry-run 打印本地启动计划且不执行 GUI
rm -f "$GUI_ARGV"
_gui_out=$(env -i PATH="$GUI_BIN:/usr/bin:/bin" EDA_ROOT="$ROOT" DISPLAY=":99" EDA_TEST_ARGFILE="$GUI_ARGV" "$ROOT/bin/eda-run" --dry-run --cpu 8 virtuoso --flag 2>&1)
assert_eq "0" "$?" "eda-run gui: dry-run rc"
assert_contains "Launch          : local GUI (not LSF)" "$_gui_out" "eda-run gui: dry-run launch"
assert_contains "Application     : virtuoso" "$_gui_out" "eda-run gui: dry-run app"
assert_contains "Command         : $GUI_BIN/virtuoso" "$_gui_out" "eda-run gui: dry-run command"
assert_contains "DISPLAY         : :99" "$_gui_out" "eda-run gui: dry-run display"
assert_contains "Exec            : '$GUI_BIN/virtuoso' '--flag'" "$_gui_out" "eda-run gui: dry-run exec"
[ ! -e "$GUI_ARGV" ] && pass "eda-run gui: dry-run does not launch" || fail "eda-run gui: dry-run does not launch"

# 未知命令按批处理路径处理
_gui_out=$(env -i PATH="$GUI_BIN:/usr/bin:/bin" EDA_ROOT="$ROOT" DISPLAY=":99" "$ROOT/bin/eda-run" --dry-run no_such_gui 2>&1)
assert_eq "1" "$?" "eda-run gui: unknown command rc"
assert_contains "Command not found in PATH" "$_gui_out" "eda-run gui: unknown command message"

# 参数错误
_gui_out=$(env -i PATH="$GUI_BIN:/usr/bin:/bin" EDA_ROOT="$ROOT" DISPLAY=":99" "$ROOT/bin/eda-run" --module '../x' virtuoso 2>&1)
assert_eq "2" "$?" "eda-run gui: invalid module rc"
assert_contains "Invalid module name" "$_gui_out" "eda-run gui: invalid module message"

# 未设置 DISPLAY 且无 ETX 会话 → 报错
GUI_NOPS="$TMP_ROOT/gui-nops"
mkdir -p "$GUI_NOPS"
printf '#!/bin/sh\nexit 0\n' > "$GUI_NOPS/ps"
chmod +x "$GUI_NOPS/ps"
_gui_out=$(env -i PATH="$GUI_BIN:$GUI_NOPS:/usr/bin:/bin" EDA_ROOT="$ROOT" "$ROOT/bin/eda-run" virtuoso 2>&1)
assert_eq "1" "$?" "eda-run gui: missing display rc"
assert_contains "DISPLAY is not set" "$_gui_out" "eda-run gui: missing display message"

# 未设置 DISPLAY 但检测到 ETX 会话 → 自动导出 DISPLAY
GUI_ETXPS="$TMP_ROOT/gui-etxps"
mkdir -p "$GUI_ETXPS"
printf '#!/bin/sh\necho "/opt/etxcn/runtime/packages/etxproxy a:7"\n' > "$GUI_ETXPS/ps"
chmod +x "$GUI_ETXPS/ps"
rm -f "$GUI_ARGV"
_gui_out=$(env -i PATH="$GUI_BIN:$GUI_ETXPS:/usr/bin:/bin" EDA_ROOT="$ROOT" EDA_TEST_ARGFILE="$GUI_ARGV" "$ROOT/bin/eda-run" verdi autoarg 2>&1)
assert_eq "0" "$?" "eda-run gui: ETX display auto-detect rc"
assert_contains "DISPLAY: :7 (auto-detected from ETX session)" "$_gui_out" "eda-run gui: ETX display notice"
assert_contains "DISPLAY=:7" "$(cat "$GUI_ARGV" 2>/dev/null)" "eda-run gui: ETX display exported"

# --module 显式覆盖；环境 EDA_JOB_TYPE=batch 不再改变 GUI 分派
rm -f "$GUI_ARGV"
_gui_out=$(env -i PATH="$ALL_BIN:/usr/bin:/bin" MODULESHOME="$ALL_MODHOME" EDA_ROOT="$ROOT" DISPLAY=":99" EDA_JOB_TYPE=batch EDA_TEST_ARGFILE="$GUI_ARGV" "$ROOT/bin/eda-run" --module synopsys/verdi/n-2017.12-sp2 verdi arg1 2>&1)
assert_eq "0" "$?" "eda-run gui: --module selected rc"
assert_contains "synopsys/verdi/n-2017.12-sp2 (selected)" "$_gui_out" "eda-run gui: --module selected message"
assert_contains "Command: $ALL_AUTO_BIN/verdi" "$_gui_out" "eda-run gui: --module command"
case "$_gui_out" in *"LSF Application"*) fail "eda-run gui: env override ignored" ;; *) pass "eda-run gui: env override ignored" ;; esac

# -- 结束选项解析
rm -f "$GUI_ARGV"
_gui_out=$(env -i PATH="$GUI_BIN:/usr/bin:/bin" EDA_ROOT="$ROOT" DISPLAY=":99" EDA_TEST_ARGFILE="$GUI_ARGV" "$ROOT/bin/eda-run" -- virtuoso --flag 2>&1)
assert_eq "0" "$?" "eda-run gui: -- separator rc"
assert_contains "ARG=[--flag]" "$(cat "$GUI_ARGV" 2>/dev/null)" "eda-run gui: -- separator argv"

# eda-gui 已删除
[ ! -e "$ROOT/bin/eda-gui" ] && pass "eda-run gui: eda-gui removed" || fail "eda-run gui: eda-gui removed"

# GUI 命令在 eda-interactive 命令模式中提前拦截，不自动加载 module
for _gc in virtuoso verdi vmanager wv simvision; do
    _early_out=$(env -i PATH="$ALL_BIN:/usr/bin:/bin" MODULESHOME="$ALL_MODHOME" EDA_ROOT="$ROOT" "$ROOT/bin/eda-interactive" -- "$_gc" arg 2>&1)
    assert_eq "1" "$?" "eda-interactive: GUI early block rc ($_gc)"
    assert_contains "eda-run" "$_early_out" "eda-interactive: GUI block hints eda-run ($_gc)"
    case "$_early_out" in
        *"(auto-loaded)"*|*"(selected)"*) fail "eda-interactive: GUI blocked before module load ($_gc)" ;;
        *) pass "eda-interactive: GUI blocked before module load ($_gc)" ;;
    esac
done
_early_out=$(env -i PATH="$ALL_BIN:/usr/bin:/bin" MODULESHOME="$ALL_MODHOME" EDA_ROOT="$ROOT" EDA_JOB_TYPE=batch "$ROOT/bin/eda-interactive" -- verdi arg 2>&1)
assert_eq "1" "$?" "eda-interactive: env override still blocks GUI"
assert_contains "is a GUI application" "$_early_out" "eda-interactive: env override block message"
```

将第 7 节：

```sh
# 7. GUI 作业保护
gui_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=virtuoso "$ROOT/bin/eda-run" --dry-run --job-name guidemo --log-dir "$TMP_ROOT/logs" virtuoso 2>&1)
gui_rc=$?
assert_eq "1" "$gui_rc" "eda-run: GUI guard exit code"
assert_contains "GUI application" "$gui_out" "eda-run: GUI guard message"
```

替换为：

```sh
# 7. GUI 上下文保护：未解析到 GUI 命令时，当前 EDA_APP 为 GUI 应用仍禁止提交
gui_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=virtuoso DISPLAY=":99" "$ROOT/bin/eda-run" --dry-run --job-name guidemo --log-dir "$TMP_ROOT/logs" /bin/echo hi 2>&1)
gui_rc=$?
assert_eq "1" "$gui_rc" "eda-run: GUI guard exit code"
assert_contains "GUI application" "$gui_out" "eda-run: GUI guard message"
assert_contains "eda-run" "$gui_out" "eda-run: GUI guard hints eda-run"
gui_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=virtuoso EDA_JOB_TYPE=batch DISPLAY=":99" "$ROOT/bin/eda-run" --dry-run /bin/echo hi 2>&1)
assert_eq "1" "$?" "eda-run: GUI guard ignores env override"
```

在 `eda-submit` 用例中，于 `assert_contains "GUI application" "$gui_sub_out" "submit: GUI guard message"` 后追加：

```sh
assert_contains "eda-run" "$gui_sub_out" "submit: GUI guard hints eda-run"
```

在 `eda-interactive` 用例中，于 `assert_contains "GUI application" "$int_gui_out" "interactive: GUI message"` 后追加：

```sh
assert_contains "eda-run" "$int_gui_out" "interactive: GUI hints eda-run"
```

- [ ] **Step 2: 运行测试确认失败**

Run: `sh tests/run.sh 2>&1 | grep -E 'FAIL: (eda-run gui|allapps:|eda-run: GUI|submit: GUI hints|interactive: GUI)' | head -20`
Expected: 多条 FAIL（GUI 分派尚未实现）。

- [ ] **Step 3: 新建 `lib/gui.sh`**

```sh
#!/bin/sh
# GUI 应用本地启动（ETX / X11 桌面）
# 由 bin/eda-run 解析出 EDA_JOB_TYPE=gui 的应用后 source 并调用 eda_launch_gui。

# 用法: eda_launch_gui MODULE_OVERRIDE DRY_RUN command [arguments...]
# 调用前 EDA_ROOT 与 EDA_APP（解析出的应用）已设置。
eda_launch_gui() {
    _gui_mod_override=$1
    _gui_dry_run=$2
    shift 2
    _gui_cmd=$1
    shift
    _gui_app=$EDA_APP

    if [ -n "$_gui_mod_override" ]; then
        eda_validate_module "$_gui_mod_override"
    fi

    # 命令缺失时自动加载应用默认 module；--module 显式指定时总是加载
    _gui_default_module=""
    if [ -z "$_gui_mod_override" ] && ! command -v "$_gui_cmd" >/dev/null 2>&1; then
        _gui_default_module=$(
            EDA_ROOT=$EDA_ROOT
            EDA_APP=$_gui_app
            export EDA_ROOT EDA_APP
            . "$EDA_ROOT/lib/config.sh"
            printf '%s' "${EDA_DEFAULT_MODULE:-}"
        )
    fi

    _gui_mod_selected=""
    _gui_mod_auto=0
    if [ -n "$_gui_mod_override" ]; then
        _gui_mod_selected=$_gui_mod_override
    elif [ -n "$_gui_default_module" ]; then
        eda_validate_module "$_gui_default_module"
        _gui_mod_selected=$_gui_default_module
        _gui_mod_auto=1
    fi

    if [ "$_gui_dry_run" -eq 0 ] && [ -n "$_gui_mod_selected" ]; then
        if ! eda_load_module "$_gui_mod_selected"; then
            eda_die "Failed to load module '$_gui_mod_selected' (app: $_gui_app)."
        fi
        if [ -n "${EDA_APP:-}" ] && [ "$EDA_APP" != "$_gui_app" ]; then
            eda_die "Module '$_gui_mod_selected' set EDA_APP=$EDA_APP, expected $_gui_app."
        fi
    fi
    EDA_APP=$_gui_app
    export EDA_APP

    _gui_cmd_path=""
    if command -v "$_gui_cmd" >/dev/null 2>&1; then
        _gui_cmd_path=$(command -v "$_gui_cmd")
    fi

    if [ "$_gui_dry_run" -eq 0 ] && [ -z "$_gui_cmd_path" ]; then
        eda_error "Command not found in PATH: $_gui_cmd"
        if [ -n "$_gui_mod_selected" ]; then
            echo "Module '$_gui_mod_selected' did not make '$_gui_cmd' available." >&2
            echo "Check EDA_DEFAULT_MODULE in $EDA_ROOT/etc/apps.d/$_gui_app.conf or the --module value." >&2
        else
            echo "Load the software module first, e.g.: module load <vendor>/<app>/<version>" >&2
        fi
        exit 1
    fi

    # 显示环境：优先已有 DISPLAY；未设置时自动探测当前用户的 ETX 会话显示
    _gui_auto_display=0
    if [ -z "${DISPLAY:-}" ]; then
        _eda_etx_disp=""
        if command -v ps >/dev/null 2>&1; then
            _eda_etx_disp=$(ps -u "${USER:-$(id -un 2>/dev/null)}" -o args= 2>/dev/null | awk '
                {
                    for (i = 1; i <= NF; i++) {
                        if ($i ~ /^a:[0-9]+$/) { print ":" substr($i, 3); exit }
                    }
                }')
        fi
        if [ -n "$_eda_etx_disp" ]; then
            DISPLAY=$_eda_etx_disp
            export DISPLAY
            _gui_auto_display=1
        else
            eda_error "DISPLAY is not set and no local ETX session display was detected."
            echo "Run inside an ETX desktop terminal, or use SSH X11 forwarding and set DISPLAY." >&2
            exit 1
        fi
    fi
    unset _eda_etx_disp

    _gui_mod_display=""
    if [ -n "$_gui_mod_selected" ]; then
        if [ "$_gui_mod_auto" -eq 1 ]; then
            _gui_mod_display="$_gui_mod_selected (auto-loaded)"
        else
            _gui_mod_display="$_gui_mod_selected (selected)"
        fi
    fi

    if [ "$_gui_dry_run" -eq 1 ]; then
        printf '%s\n' "Application     : $_gui_app"
        printf '%s\n' "Launch          : local GUI (not LSF)"
        if [ -n "$_gui_mod_display" ]; then
            printf '%s\n' "Module          : $_gui_mod_display"
        fi
        if [ -n "$_gui_cmd_path" ]; then
            printf '%s\n' "Command         : $_gui_cmd_path"
        else
            printf '%s\n' "Command         : $_gui_cmd"
        fi
        printf '%s\n' "Working dir     : ${PWD:-$(pwd)}"
        if [ "$_gui_auto_display" -eq 1 ]; then
            printf '%s\n' "DISPLAY         : $DISPLAY (auto-detected from ETX session)"
        else
            printf '%s\n' "DISPLAY         : $DISPLAY"
        fi
        _gui_exec_display=$_gui_cmd_path
        [ -n "$_gui_exec_display" ] || _gui_exec_display=$_gui_cmd
        _gui_exec_line=$(eda_quote "$_gui_exec_display")
        for _gui_arg in "$@"; do
            _gui_exec_line="$_gui_exec_line $(eda_quote "$_gui_arg")"
        done
        printf '%s\n' "Exec            : $_gui_exec_line"
        return 0
    fi

    if [ -n "$_gui_mod_display" ]; then
        echo "Module: $_gui_mod_display" >&2
    fi
    echo "Command: $_gui_cmd_path" >&2
    if [ "$_gui_auto_display" -eq 1 ]; then
        echo "DISPLAY: $DISPLAY (auto-detected from ETX session)" >&2
    fi

    exec "$_gui_cmd_path" "$@"
}
```

- [ ] **Step 4: 修改 `bin/eda-run`**

1. 更新 usage 示例与说明。将：

```sh
  --dry-run          Print the bsub command without submitting
  --help             Show help

Examples:
  eda-run spectre input.scs
  eda-run --cpu 16 --memory 8 spectre input.scs
  eda-run --module cadence/spectre/23.1 spectre input.scs
```

替换为：

```sh
  --dry-run          Print the bsub command (or local launch plan for GUI apps) without running
  --help             Show help

Examples:
  eda-run spectre input.scs
  eda-run --cpu 16 --memory 8 spectre input.scs
  eda-run --module cadence/spectre/23.1 spectre input.scs
  eda-run virtuoso
  eda-run --dry-run virtuoso

GUI applications (EDA_JOB_TYPE=gui, e.g. virtuoso, verdi, simvision) are launched
locally in the ETX/X11 desktop; batch-only options above are ignored for them.
```

2. 删除原有的选项预校验块：

```sh
# 用户显式传入的选项值先校验（失败不进入应用解析 / module 加载）
[ -z "$NCPU_OVERRIDE" ] || eda_validate_cpu "$NCPU_OVERRIDE"
[ -z "$APP_OVERRIDE" ] || eda_validate_profile "$APP_OVERRIDE"
[ -z "$QUEUE" ] || eda_validate_queue "$QUEUE"
MEMORY_MB=""
if [ -n "$MEMORY_OVERRIDE" ]; then
    MEMORY_MB=$(eda_memory_to_mb "$MEMORY_OVERRIDE") || exit 2
fi
```

3. 删除原有的提前 GUI 拦截块：

```sh
# 命令已映射到 GUI 应用时提前拦截，避免无意义地自动加载 module；EDA_JOB_TYPE=batch 仍可覆盖
if [ -n "$EDA_RESOLVED_APP" ] && [ -z "${EDA_JOB_TYPE:-}" ] && [ "$(eda_app_job_type "$EDA_RESOLVED_APP")" = "gui" ]; then
    EDA_APP=$EDA_RESOLVED_APP
    EDA_JOB_TYPE=gui
    eda_guard_gui
fi
```

4. 在 `if [ ! -r "$EDA_ROOT/lib/config.sh" ]` 检查块之后插入 GUI 分派与批处理选项校验：

```sh
# GUI 应用分派到本地启动路径；批处理专有选项在此路径下静默忽略
if [ -n "$EDA_RESOLVED_APP" ] && [ "$(eda_app_job_type "$EDA_RESOLVED_APP")" = "gui" ]; then
    EDA_APP=$EDA_RESOLVED_APP
    export EDA_APP
    if [ ! -r "$EDA_ROOT/lib/gui.sh" ]; then
        eda_die "Incomplete installation: $EDA_ROOT/lib/gui.sh not found"
    fi
    . "$EDA_ROOT/lib/gui.sh"
    eda_launch_gui "$MODULE_OVERRIDE" "$DRY_RUN" "$@"
    exit $?
fi

# 批处理路径：用户显式传入的选项值先校验（失败不进入 module 加载）
[ -z "$NCPU_OVERRIDE" ] || eda_validate_cpu "$NCPU_OVERRIDE"
[ -z "$APP_OVERRIDE" ] || eda_validate_profile "$APP_OVERRIDE"
[ -z "$QUEUE" ] || eda_validate_queue "$QUEUE"
MEMORY_MB=""
if [ -n "$MEMORY_OVERRIDE" ]; then
    MEMORY_MB=$(eda_memory_to_mb "$MEMORY_OVERRIDE") || exit 2
fi
```

- [ ] **Step 5: 修改 `lib/common.sh` 的 `eda_guard_gui`**

替换：

```sh
# GUI 应用批处理保护
eda_guard_gui() {
    if [ "${EDA_JOB_TYPE:-}" = "gui" ]; then
        eda_error "${EDA_APP:-This application} is a GUI application (EDA_JOB_TYPE=gui)."
        echo "Use 'eda-gui' in an ETX/X11 desktop session instead, or set EDA_JOB_TYPE=batch to override." >&2
        exit 1
    fi
}
```

为：

```sh
# GUI 应用批处理保护（按应用配置的默认类型判断，不受环境变量覆盖）
eda_guard_gui() {
    _eda_guard_type=""
    if [ -n "${EDA_APP:-}" ]; then
        _eda_guard_type=$(eda_app_job_type "$EDA_APP")
    fi
    if [ "$_eda_guard_type" = "gui" ]; then
        eda_error "${EDA_APP:-This application} is a GUI application (EDA_JOB_TYPE=gui)."
        echo "Use 'eda-run' in an ETX/X11 desktop session instead (it launches GUI apps locally)." >&2
        exit 1
    fi
}
```

- [ ] **Step 6: 修改 `bin/eda-interactive` 提前拦截条件**

替换：

```sh
# 命令模式映射到 GUI 应用时提前拦截，避免无意义地自动加载 module；EDA_JOB_TYPE=batch 仍可覆盖
if [ $# -gt 0 ] && [ -n "${EDA_RESOLVED_APP:-}" ] && [ -z "${EDA_JOB_TYPE:-}" ] && [ "$(eda_app_job_type "$EDA_RESOLVED_APP")" = "gui" ]; then
    EDA_APP=$EDA_RESOLVED_APP
    EDA_JOB_TYPE=gui
    eda_guard_gui
fi
```

为：

```sh
# 命令模式映射到 GUI 应用时提前拦截，避免无意义地自动加载 module（忽略环境变量覆盖）
if [ $# -gt 0 ] && [ -n "${EDA_RESOLVED_APP:-}" ] && [ "$(eda_app_job_type "$EDA_RESOLVED_APP")" = "gui" ]; then
    EDA_APP=$EDA_RESOLVED_APP
    eda_guard_gui
fi
```

- [ ] **Step 7: 删除 `bin/eda-gui`**

Run: `rm bin/eda-gui`

- [ ] **Step 8: 运行测试确认通过**

Run: `sh tests/run.sh 2>&1 | tail -5`
Expected: `Failed: 0`。

---

### Task 3: 更新帮助与文档

**Files:**
- Modify: `bin/eda-help`
- Modify: `README.md`
- Modify: `doc/user-guide.md`
- Modify: `doc/admin-guide.md`
- Modify: `CHANGELOG.md`

- [ ] **Step 1: 更新 `bin/eda-help`**

将：

```text
Local GUI (ETX / X11 desktop):
  eda-gui virtuoso
  eda-gui verdi &
  eda-gui vmanager -gui
  eda-gui --module synopsys/verdi/n-2017.12-sp2 verdi
```

替换为：

```text
Local GUI (ETX / X11 desktop, same eda-run command):
  eda-run virtuoso
  eda-run verdi &
  eda-run vmanager -gui
  eda-run --module synopsys/verdi/n-2017.12-sp2 verdi
```

- [ ] **Step 2: 更新 `README.md`**

将特性列表第 19 行：

```markdown
- GUI 应用（Virtuoso、Verdi、vManager、WaveView、SimVision）通过 `eda-gui` 在本地 ETX/X11 桌面启动，默认阻止通过批处理提交
```

替换为：

```markdown
- GUI 应用（Virtuoso、Verdi、vManager、WaveView、SimVision）直接通过 `eda-run` 在本地 ETX/X11 桌面启动（按 `EDA_JOB_TYPE` 自动分派，不经过 LSF），`eda-submit` / `eda-interactive --` 默认阻止批处理提交
```

在命令一览表中删除：

```markdown
| `eda-gui` | 在本地 ETX/X11 桌面启动 GUI 应用（不经过 LSF） |
```

并将 `eda-run` 行改为：

```markdown
| `eda-run` | 提交批处理作业；GUI 应用自动在本地 ETX/X11 桌面启动 |
```

- [ ] **Step 3: 更新 `doc/user-guide.md`**

2.1 命令表：删除 `eda-gui` 行，将 `eda-run` 行改为：

```markdown
| `eda-run` | 提交批处理作业；GUI 应用自动在本地 ETX/X11 桌面启动 | `bsub` / 本地进程 |
```

将第 136 行附近的：

```markdown
- Virtuoso、Verdi 等 GUI 应用（`EDA_JOB_TYPE=gui`）不能通过 `eda-run` / `eda-submit` 提交；请使用 ETX 会话。确需批处理时，可显式设置 `EDA_JOB_TYPE=batch` 覆盖。
```

替换为：

```markdown
- Virtuoso、Verdi 等 GUI 应用（`EDA_JOB_TYPE=gui`）直接使用 `eda-run <command>` 在本地 ETX/X11 桌面启动（参见 §4.1）；`eda-submit` 会拒绝 GUI 应用上下文，`eda-interactive --` 会拦截 GUI 命令。
```

将：

```markdown
`eda-interactive` 只是申请交互式资源，不等于 ETX 图形桌面。Virtuoso、Verdi、vManager、WaveView、SimVision 等 GUI 应用应使用 `eda-gui` 在 ETX 桌面中启动（见 §4.1）。交互式作业不写提交审计，也不回显 `Next steps`。

### 4.1 本地 GUI 应用（eda-gui）

`eda-gui` 专门用于在本地 ETX/X11 图形桌面启动 GUI 应用，**不经过 LSF**：

```sh
eda-gui virtuoso
eda-gui verdi &
eda-gui vmanager -gui
eda-gui simvision
eda-gui --module synopsys/verdi/n-2017.12-sp2 verdi
```

| 参数 | 含义 | 默认值 |
| --- | --- | --- |
| `--module` | 启动前加载的 module（总是加载并优先） | 命令缺失时使用 `etc/apps.d/<app>.conf` 的 `EDA_DEFAULT_MODULE` |
| `--help` | 帮助 | — |

行为说明：

- 只允许 `EDA_JOB_TYPE=gui` 的应用（当前为 `virtuoso`、`verdi`、`vmanager`、`wv`、`simvision`）；传入批处理应用（如 `spectre`）会报错并提示改用 `eda-run` / `eda-interactive`。
- 命令不在 `PATH` 时自动加载 `apps.d` 的默认 module；已加载版本优先，`--module` 可覆盖。
- `DISPLAY` 已设置时直接使用；未设置时自动探测当前用户正在运行的 ETX 会话显示（如 `:2`）并导出 `DISPLAY`；两者都没有时报错并提示在 ETX 桌面终端中运行或使用 SSH X11 转发。
- 直接 `exec` 目标命令，参数原样透传；需要终端立即返回时在命令后加 `&`。
- 输出 `Module:` / `Command:` / 自动探测的 `DISPLAY:` 到 stderr，不污染应用标准输出。
- Bash 与 tcsh 补全按 `EDA_JOB_TYPE` 过滤：`eda-run` 只补全批处理命令，`eda-gui` 只补全 GUI 命令。
```

替换为：

```markdown
`eda-interactive` 只是申请交互式资源，不等于 ETX 图形桌面。Virtuoso、Verdi、vManager、WaveView、SimVision 等 GUI 应用应使用 `eda-run` 在 ETX 桌面中启动（见 §4.1）。交互式作业不写提交审计，也不回显 `Next steps`。

### 4.1 本地 GUI 应用（eda-run）

`eda-run` 按应用配置（`etc/apps.d/<app>.conf` 的默认 `EDA_JOB_TYPE`）自动分派：`gui` 应用在本地 ETX/X11 图形桌面启动，**不经过 LSF**，其余应用走 LSF 批处理：

```sh
eda-run virtuoso
eda-run verdi &
eda-run vmanager -gui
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

- GUI 应用（当前为 `virtuoso`、`verdi`、`vmanager`、`wv`、`simvision`）由应用配置自动识别并本地启动；分派不受 `EDA_JOB_TYPE` 环境变量覆盖影响，无需用户区分命令。
- LSF 专有选项（`--cpu`、`--queue`、`--job-name`、`--log-dir`、`--profile`、`--memory`）在 GUI 路径下静默忽略。
- 命令不在 `PATH` 时自动加载 `apps.d` 的默认 module；已加载版本优先，`--module` 可覆盖。
- `DISPLAY` 已设置时直接使用；未设置时自动探测当前用户正在运行的 ETX 会话显示（如 `:2`）并导出 `DISPLAY`；两者都没有时报错并提示在 ETX 桌面终端中运行或使用 SSH X11 转发。
- 直接 `exec` 目标命令，参数原样透传；需要终端立即返回时在命令后加 `&`。
- 输出 `Module:` / `Command:` / 自动探测的 `DISPLAY:` 到 stderr，不污染应用标准输出。
- Bash 与 tcsh 补全：`eda-run` 同时补全批处理与 GUI 应用命令。
```

- [ ] **Step 4: 更新 `doc/admin-guide.md`**

将 `EDA_JOB_TYPE` 表格行：

```markdown
| `EDA_JOB_TYPE` | `batch` 或 `gui` | 是，`gui` 时 `eda-run` / `eda-submit` 拒绝提交；`eda-interactive --` 命令模式同样拦截 |
```

替换为：

```markdown
| `EDA_JOB_TYPE` | `batch` 或 `gui` | 是，`gui` 时 `eda-run` 自动本地启动 GUI（不提交 LSF），`eda-submit` 拒绝提交，`eda-interactive --` 命令模式拦截；分派只看应用配置，忽略环境变量覆盖 |
```

将段落：

```markdown
Virtuoso、Verdi、vManager、WaveView、SimVision 属于 GUI 应用，`EDA_JOB_TYPE=gui` 由对应 `etc/apps.d/<app>.conf` 提供。`eda-run` 和 `eda-submit` 会在 `EDA_JOB_TYPE=gui` 时拒绝提交，避免误把 GUI 应用送进批处理队列；确需无界面批处理时可设置 `EDA_JOB_TYPE=batch`。GUI 应用推荐用 `eda-gui <command>` 在本地 ETX/X11 桌面启动（自动加载默认 module 与探测 ETX 显示），不要通过 `bsub` 自动包装 GUI 启动命令，避免破坏 EDA 软件之间的调用关系。
```

替换为：

```markdown
Virtuoso、Verdi、vManager、WaveView、SimVision 属于 GUI 应用，`EDA_JOB_TYPE=gui` 由对应 `etc/apps.d/<app>.conf` 提供。`eda-run` 在解析到 GUI 应用时自动在本地 ETX/X11 桌面启动（自动加载默认 module 与探测 ETX 显示），不走 LSF；`eda-submit` 会拒绝 GUI 应用上下文，`eda-interactive --` 会拦截 GUI 命令，`EDA_JOB_TYPE=batch` 环境变量不再能覆盖该行为。不要通过 `bsub` 自动包装 GUI 启动命令，避免破坏 EDA 软件之间的调用关系。
```

- [ ] **Step 5: 更新 `CHANGELOG.md`（[Unreleased]）**

将 Added 中 `eda-gui` 条目：

```markdown
- 新增 `eda-gui` 本地 GUI 启动命令：仅允许 `EDA_JOB_TYPE=gui` 应用，自动解析应用/默认 module，在 `DISPLAY` 未设置时自动探测当前用户的 ETX 会话显示，直接在本机启动 Virtuoso/Verdi/vManager/WaveView；附带 Bash 补全与全量测试
```

替换为：

```markdown
- `eda-run` 按应用配置自动分派 GUI 应用：`EDA_JOB_TYPE=gui` 时在本地 ETX/X11 桌面启动（原 `eda-gui` 已合并并删除），自动解析应用/默认 module，`DISPLAY` 未设置时自动探测当前用户的 ETX 会话显示，`--dry-run` 打印本地启动计划；GUI 路径静默忽略 LSF 专有选项
```

将 SimVision 条目中的 `eda-gui simvision` 改为 `eda-run simvision`。

将 tcsh 补全条目中的 `支持 `eda-run` / `eda-gui` 命令位` 改为 `支持 `eda-run` 命令位`。

将 Changed 中：

```markdown
- `eda-run` / `eda-interactive` 命令模式对命令映射到的 GUI 应用在自动加载 module 前提前拦截，错误提示引导使用 `eda-gui`
- Bash 补全按 `EDA_JOB_TYPE` 过滤：`eda-run` 不再提示 GUI 应用命令，`eda-gui` 仅提示 GUI 应用命令
```

替换为：

```markdown
- `eda-interactive --` 命令模式对命令映射到的 GUI 应用在自动加载 module 前提前拦截，错误提示引导使用 `eda-run`；`eda-submit` 同样拦截 GUI 应用上下文
- `EDA_JOB_TYPE` 环境变量不再覆盖应用配置的作业类型：`eda-run` 始终按解析应用的配置分派 GUI 本地启动或 LSF 批处理
- Bash/tcsh 补全：`eda-run` 同时补全批处理与 GUI 应用命令；移除 `eda-gui` 补全
```

- [ ] **Step 6: 检查残留引用**

Run: `grep -rn "eda-gui" bin/ lib/ etc/ README.md doc/ CHANGELOG.md tests/run.sh`
Expected: 无输出（或仅历史变更描述中明确提到的“原 `eda-gui` 已合并并删除”可保留；确认无命令/示例/测试残留）。

- [ ] **Step 7: 运行完整测试与语法检查**

Run: `sh tests/run.sh 2>&1 | tail -5`
Expected: `Failed: 0`。

Run: `for f in bin/* lib/*.sh; do sh -n "$f" || exit 1; done`（或依赖测试脚本第 1 节的 syntax 检查，全部 PASS）。

Run: `git status --short`
Expected: 列出修改/删除/新增文件，无意外产物。