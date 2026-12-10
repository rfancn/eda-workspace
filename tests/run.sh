#!/bin/sh

# EDA Workspace 测试脚本

# 清理继承的 EDA_* 环境变量，避免开发者已 load module 时污染测试
for _v in $(env | sed -n 's/^\(EDA_[A-Za-z0-9_]*\)=.*/\1/p'); do
    unset "$_v"
done
unset _v

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd) || exit 1
TMP_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/eda-tests.XXXXXX") || exit 1
trap 'rm -rf "$TMP_ROOT"' 0 1 2 15

passed=0
failed=0

pass() {
    passed=$((passed + 1))
    echo "PASS: $1"
}

fail() {
    failed=$((failed + 1))
    echo "FAIL: $1" >&2
}

assert_eq() {
    expected=$1
    actual=$2
    name=$3
    if [ "$expected" = "$actual" ]; then
        pass "$name"
    else
        fail "$name (expected [$expected], got [$actual])"
    fi
}

assert_contains() {
    needle=$1
    haystack=$2
    name=$3
    case "$haystack" in
        *"$needle"*) pass "$name" ;;
        *) fail "$name (missing [$needle])" ;;
    esac
}

# 1. Shell 语法
for f in "$ROOT"/bin/* "$ROOT"/lib/eda/*.sh "$ROOT"/etc/apps.d/*.conf "$ROOT"/etc/profile.d/eda.sh "$ROOT"/install.sh "$ROOT"/tests/run.sh; do
    [ -e "$f" ] || continue
    if sh -n "$f" 2>/dev/null; then
        pass "syntax: ${f#$ROOT/}"
    else
        fail "syntax: ${f#$ROOT/}"
    fi
done

# 2. Tcl 语法
if command -v tclsh >/dev/null 2>&1; then
    for f in $(find "$ROOT/modulefiles" -type f | sort); do
        if tclsh <<EOF
set fh [open "$f" r]
set data [read \$fh]
close \$fh
exit [expr {[info complete \$data] ? 0 : 1}]
EOF
        then
            pass "tcl: ${f#$ROOT/}"
        else
            fail "tcl: ${f#$ROOT/}"
        fi
    done
else
    echo "SKIP: tclsh not found"
fi

# 3. 配置优先级
config_values() {
    app=$1
    shift
    (
        EDA_ROOT="$ROOT"
        EDA_APP="$app"
        export EDA_ROOT EDA_APP
        if [ $# -gt 0 ]; then
            export "$@"
        fi
        sh -c '. "$EDA_ROOT/lib/eda/config.sh"; printf "%s|%s|%s|%s|%s" "${EDA_LSF_APP:-}" "${EDA_DEFAULT_NCPU:-}" "${EDA_DEFAULT_MEM:-}" "${EDA_JOB_TYPE:-}" "${EDA_LOG_DIR:-}"'
    )
}

assert_eq "spectre|8|16G|batch|logs" "$(config_values spectre)" "config: spectre"
assert_eq "vcs|8|16G|batch|logs" "$(config_values vcs)" "config: vcs"
assert_eq "verdi|||gui|logs" "$(config_values verdi)" "config: verdi"
assert_eq "|||gui|logs" "$(config_values virtuoso)" "config: virtuoso"
assert_eq "spectre|32|16G|batch|logs" "$(config_values spectre EDA_DEFAULT_NCPU=32)" "config: user override"
assert_eq "||||logs" "$(config_values '../etc/passwd')" "config: invalid app ignored"

# 4. eda-resources
res_out=$(EDA_ROOT="$ROOT" EDA_APP=spectre "$ROOT/bin/eda-resources")
assert_contains "LSF Profile     : spectre" "$res_out" "eda-resources: spectre profile"
assert_contains "Default CPU     : 8" "$res_out" "eda-resources: spectre cpu"

# 5. eda-run --dry-run（假 bsub）
FAKEBIN="$TMP_ROOT/bin"
mkdir -p "$FAKEBIN"
cat > "$FAKEBIN/bsub" <<'EOF'
#!/bin/sh
echo "FAKE_BSUB: $*"
EOF
chmod +x "$FAKEBIN/bsub"
# 命令预检要求提交的命令存在于 PATH，提供假 EDA 命令供既有用例使用
for c in spectre virtuoso vcs; do
    printf '#!/bin/sh\nexit 0\n' > "$FAKEBIN/$c"
    chmod +x "$FAKEBIN/$c"
done

run_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=spectre "$ROOT/bin/eda-run" --dry-run -n 16 -J testjob -o "$TMP_ROOT/logs" spectre input.scs)
assert_contains "-app 'spectre'" "$run_out" "eda-run: app profile"
assert_contains "-n '16'" "$run_out" "eda-run: cpu"
assert_contains "-J 'testjob'" "$run_out" "eda-run: job name"
assert_contains "$TMP_ROOT/logs/testjob.%J.out" "$run_out" "eda-run: log path"

# 6. eda-submit 日志路径
cat > "$TMP_ROOT/job.sh" <<'EOF'
#!/bin/sh
echo hi
EOF
submit_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=spectre EDA_LOG_DIR="$TMP_ROOT/submit-logs" "$ROOT/bin/eda-submit" "$TMP_ROOT/job.sh" -n 4 2>&1)
assert_contains "-J job.sh" "$submit_out" "eda-submit: job name"
assert_contains "$TMP_ROOT/submit-logs/job.sh.%J.out" "$submit_out" "eda-submit: out log"
assert_contains "$TMP_ROOT/submit-logs/job.sh.%J.err" "$submit_out" "eda-submit: err log"

# 7. GUI 作业保护
gui_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=virtuoso "$ROOT/bin/eda-run" --dry-run -J guidemo -o "$TMP_ROOT/logs" virtuoso 2>&1)
gui_rc=$?
assert_eq "1" "$gui_rc" "eda-run: GUI guard exit code"
assert_contains "GUI application" "$gui_out" "eda-run: GUI guard message"

# 8. eda-cancel 参数校验
cancel_out=$(EDA_ROOT="$ROOT" "$ROOT/bin/eda-cancel" abc 2>&1)
cancel_rc=$?
assert_eq "2" "$cancel_rc" "eda-cancel: invalid id exit code"
assert_contains "Invalid JOBID" "$cancel_out" "eda-cancel: invalid id message"

# 9. eda-log 日志目录
mkdir -p "$TMP_ROOT/logtest"
printf 'hello-log\n' > "$TMP_ROOT/logtest/job.12345.out"
log_out=$(EDA_ROOT="$ROOT" PATH=/usr/bin:/bin "$ROOT/bin/eda-log" -d "$TMP_ROOT/logtest" 12345)
assert_eq "hello-log" "$log_out" "eda-log: -d log dir"
log_out2=$(EDA_ROOT="$ROOT" EDA_LOG_DIR="$TMP_ROOT/logtest" PATH=/usr/bin:/bin "$ROOT/bin/eda-log" 12345)
assert_eq "hello-log" "$log_out2" "eda-log: EDA_LOG_DIR"
missing_out=$(EDA_ROOT="$ROOT" PATH=/usr/bin:/bin "$ROOT/bin/eda-log" -d "$TMP_ROOT/logtest" 99999 2>&1)
missing_rc=$?
assert_eq "1" "$missing_rc" "eda-log: missing log exit code"
assert_contains "Log not found" "$missing_out" "eda-log: missing log message"

# 10. eda-info 版本
version=$(cat "$ROOT/lib/eda/version")
info_out=$(EDA_ROOT="$ROOT" PATH=/usr/bin:/bin "$ROOT/bin/eda-info")
assert_contains "EDA_VERSION    : $version" "$info_out" "eda-info: version"
assert_contains "EDA_CONFIG" "$info_out" "eda-info: config path"
assert_contains "SOFTWARE_ROOT" "$info_out" "eda-info: software root"

help_out=$("$ROOT/bin/eda-help")
assert_contains "eda-resources" "$help_out" "eda-help: eda-resources"
assert_contains "eda-apps" "$help_out" "eda-help: eda-apps"
assert_contains "eda-submit" "$help_out" "eda-help: eda-submit"
assert_contains "eda-log -d" "$help_out" "eda-help: eda-log -d"

# 11. profile.d 幂等性
profile_out=$(MODULEPATH=/existing/modulefiles PATH=/usr/bin:/bin sh -c '. "$1/etc/profile.d/eda.sh"; . "$1/etc/profile.d/eda.sh"; printf "%s|%s" "$MODULEPATH" "$PATH"' sh "$ROOT")
assert_eq "/shared/eda/modulefiles:/existing/modulefiles|/shared/eda/bin:/usr/bin:/bin" "$profile_out" "profile.d: sh idempotent"

if command -v csh >/dev/null 2>&1; then
    csh_out=$(csh -f <<EOF
setenv MODULEPATH /existing/modulefiles
setenv PATH /usr/bin:/bin
source "$ROOT/etc/profile.d/eda.csh"
source "$ROOT/etc/profile.d/eda.csh"
echo "\$MODULEPATH|\$PATH"
EOF
)
    assert_eq "/shared/eda/modulefiles:/existing/modulefiles|/shared/eda/bin:/usr/bin:/bin" "$csh_out" "profile.d: csh idempotent"
else
    echo "SKIP: csh not found"
fi

# 12. install.sh --dry-run
install_out=$("$ROOT/install.sh" --dry-run --prefix "$TMP_ROOT/install-prefix")
assert_contains "DRY-RUN: mkdir -p $TMP_ROOT/install-prefix" "$install_out" "install.sh: dry-run"
assert_contains "安装完成" "$install_out" "install.sh: completion message"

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

# 转义保真：内嵌换行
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

# 转义保真：末尾换行（哨兵法，命令替换会剥离裸末尾换行）
nl_tail=$(EDA_ROOT="$ROOT" sh -c '
    . "$EDA_ROOT/lib/eda/common.sh"
    v=$(printf "a\nx"); v=${v%x}
    q=$(eda_quote "$v")
    eval "set -- $q"
    [ "$1" = "$v" ] && printf "trailing preserved"
')
assert_eq "trailing preserved" "$nl_tail" "quote: trailing newline preserved"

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
# 末行可被 sh 解析
printf '%s\n' "$bridge_out" | tail -n 1 > "$TMP_ROOT/bridge_cmd.sh"
if sh -n "$TMP_ROOT/bridge_cmd.sh" 2>/dev/null; then pass "bridge: last line parseable"; else fail "bridge: last line parseable"; fi

# 末行实际执行：fake bsub 按 LSF 语义用空格拼接命令尾部后交 sh -c，argv 应完整还原
mkdir -p "$TMP_ROOT/bridge-bin"
cat > "$TMP_ROOT/bridge-bin/bsub" <<'EOF'
#!/bin/sh
# 跳过选项，余下参数即命令串（真实 bsub 以空格拼接后交 sh -c）
while [ $# -gt 0 ]; do
    case "$1" in
        -app|-n|-cwd|-J|-o|-e|-q) shift 2 ;;
        *) break ;;
    esac
done
last="$*"
eval "set -- $last"
echo "BRIDGE_ARGC=$# BRIDGE_ARG1=$1 BRIDGE_ARG2=$2 BRIDGE_ARG3=$3"
EOF
chmod +x "$TMP_ROOT/bridge-bin/bsub"
bridge_run=$(PATH="$TMP_ROOT/bridge-bin:$FAKEBIN:$PATH" sh "$TMP_ROOT/bridge_cmd.sh" 2>&1)
assert_contains "BRIDGE_ARGC=3 BRIDGE_ARG1=/bin/echo BRIDGE_ARG2=a b BRIDGE_ARG3=it's" "$bridge_run" "bridge: executed argv roundtrip"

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

echo
echo "Passed: $passed"
echo "Failed: $failed"
[ "$failed" -eq 0 ]
