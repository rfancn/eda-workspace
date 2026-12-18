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
for f in "$ROOT"/bin/* "$ROOT"/lib/*.sh "$ROOT"/etc/apps.d/*.conf "$ROOT"/etc/profile.d/eda.sh "$ROOT"/install.sh "$ROOT"/tests/run.sh; do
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
        sh -c '. "$EDA_ROOT/lib/config.sh"; printf "%s|%s|%s|%s" "${EDA_LSF_APP:-}" "${EDA_DEFAULT_NCPU:-}" "${EDA_JOB_TYPE:-}" "${EDA_LOG_DIR:-}"'
    )
}

assert_eq "spectre|2|batch|logs" "$(config_values spectre)" "config: spectre"
assert_eq "vcs|2|batch|logs" "$(config_values vcs)" "config: vcs"
assert_eq "verdi|2|gui|logs" "$(config_values verdi)" "config: verdi"
assert_eq "virtuoso|2|gui|logs" "$(config_values virtuoso)" "config: virtuoso"
assert_eq "simvision|2|gui|logs" "$(config_values simvision)" "config: simvision"
assert_eq "spectre|32|batch|logs" "$(config_values spectre EDA_DEFAULT_NCPU=32)" "config: user override"
assert_eq "|2||logs" "$(config_values '../etc/passwd')" "config: invalid app ignored"

# 4. eda-resources
res_out=$(EDA_ROOT="$ROOT" EDA_APP=spectre "$ROOT/bin/eda-resources")
assert_contains "LSF Profile     : spectre" "$res_out" "eda-resources: spectre profile"
assert_contains "Default CPU     : 2" "$res_out" "eda-resources: spectre cpu"
assert_contains "Default Module  : cadence/spectre/20.10.073-isr1" "$res_out" "eda-resources: spectre default module"

# 4.1 全量应用配置一致性：每个 modulefile EDA_APP 都有唯一 apps.d 与 LSF profile
ALL_MOD_APPS=$(find "$ROOT/modulefiles" -type f -exec awk '$1=="setenv" && $2=="EDA_APP" {print $3}' {} + | sort -u)
ALL_MOD_APP_COUNT=$(printf '%s\n' "$ALL_MOD_APPS" | grep -c .)
assert_eq "30" "$ALL_MOD_APP_COUNT" "apps: modulefile EDA_APP count"

ALL_PROFILES=$(awk '$1=="NAME" && $2=="=" {print $3}' "$ROOT/etc/lsf/lsb.applications.eda" | tr -d '\r')
dup_profile_out=$(printf '%s\n' "$ALL_PROFILES" | sort | uniq -d)
assert_eq "" "$dup_profile_out" "apps: LSF profile names unique"

for _app in $ALL_MOD_APPS; do
    if [ -r "$ROOT/etc/apps.d/$_app.conf" ]; then
        pass "apps: $_app config exists"
    else
        fail "apps: $_app config exists"
        continue
    fi
    _meta=$(
        EDA_ROOT="$ROOT" EDA_APP="$_app" sh -c '. "$EDA_ROOT/lib/config.sh"; printf "%s|%s|%s|%s|%s" "${EDA_LSF_APP:-}" "${EDA_DEFAULT_NCPU:-}" "${EDA_DEFAULT_MODULE:-}" "${EDA_JOB_TYPE:-}" "${EDA_APP_COMMANDS:-}"'
    )
    _lsf=${_meta%%|*}; _rest=${_meta#*|}
    _ncpu=${_rest%%|*}; _rest=${_rest#*|}
    _mod=${_rest%%|*}; _rest=${_rest#*|}
    _jobtype=${_rest%%|*}; _cmds=${_rest#*|}
    [ -n "$_lsf" ] && [ -n "$_ncpu" ] && [ -n "$_mod" ] && [ -n "$_jobtype" ] && [ -n "$_cmds" ]
    assert_eq "0" "$?" "apps: $_app required fields populated"
    case "$_ncpu" in ''|*[!0-9]*) _ncpu_ok=1 ;; *) _ncpu_ok=0 ;; esac
    assert_eq "0" "$_ncpu_ok" "apps: $_app default CPU numeric"
    if [ -f "$ROOT/modulefiles/$_mod" ]; then
        pass "apps: $_app default module exists ($_mod)"
    else
        fail "apps: $_app default module exists ($_mod)"
    fi
    if printf '%s\n' "$ALL_PROFILES" | grep -qxF "$_lsf"; then
        pass "apps: $_app LSF profile defined ($_lsf)"
    else
        fail "apps: $_app LSF profile defined ($_lsf)"
    fi
done

ALL_CONF_COUNT=$(find "$ROOT/etc/apps.d" -name '*.conf' -type f | grep -c .)
assert_eq "$ALL_MOD_APP_COUNT" "$ALL_CONF_COUNT" "apps: apps.d config count matches modulefile apps"

# 4.2 所有软件 modulefile 的 EDA_SOFTWARE_ROOT 回退为 /shared/cad（不依赖不存在的路径）
if command -v tclsh >/dev/null 2>&1; then
    sw_harness="$TMP_ROOT/sw_harness_all.tcl"
    cat > "$sw_harness" <<'EOF'
proc module-whatis {args} {}
proc module {args} {}
proc conflict {args} {}
proc prepend-path {var val} { puts "PREPEND $var=$val" }
proc setenv {var val} { puts "SETENV $var=$val" }
source [lindex $argv 0]
EOF
    for _f in $(find "$ROOT/modulefiles" -type f | sort); do
        case "$_f" in
            "$ROOT"/modulefiles/eda/*) continue ;;
        esac
        _rel=${_f#"$ROOT"/modulefiles/}
        _out=$(EDA_SOFTWARE_ROOT=/opt/sw tclsh "$sw_harness" "$_f")
        case "$_out" in
            *"/opt/sw/"*) pass "modulefile: $_rel software root override" ;;
            *) fail "modulefile: $_rel software root override" ;;
        esac
        case "$_out" in
            *"/shared/cad/"*|*"/shared/cad"*) fail "modulefile: $_rel ignores EDA_ROOT" ;;
            *) pass "modulefile: $_rel ignores EDA_ROOT" ;;
        esac
        _out=$(env -u EDA_ROOT -u EDA_SOFTWARE_ROOT tclsh "$sw_harness" "$_f")
        case "$_out" in
            *"/shared/cad/"*) pass "modulefile: $_rel software root fallback" ;;
            *) fail "modulefile: $_rel software root fallback" ;;
        esac
        case "$_out" in
            *"/shared/eda/software"*) fail "modulefile: $_rel no nonexistent software fallback" ;;
            *) pass "modulefile: $_rel no nonexistent software fallback" ;;
        esac
    done
else
    echo "SKIP: tclsh not found (all modulefile fallback checks)"
fi

# 4.3 全量 app 命令：eda-run / eda-interactive / eda-resources / eda-info / eda-apps
ALL_BIN="$TMP_ROOT/allapps-bin"
ALL_CMD_BIN="$TMP_ROOT/allapps-cmd-bin"
ALL_AUTO_BIN="$TMP_ROOT/allapps-autobin"
ALL_MODHOME="$TMP_ROOT/allapps-modhome"
mkdir -p "$ALL_BIN" "$ALL_CMD_BIN" "$ALL_AUTO_BIN" "$ALL_MODHOME/init"
cat > "$ALL_BIN/bsub" <<'EOF'
#!/bin/sh
echo "FAKE_BSUB: $*"
echo "Job <5555> is submitted to queue <normal>."
EOF
cat > "$ALL_BIN/bapp" <<'EOF'
#!/bin/sh
if [ "$1" = "-l" ]; then
    echo "Application Name: $2"
    echo "RES_REQ: rusage[mem=2000]"
    exit 0
fi
echo "No application profiles found."
exit 0
EOF
chmod +x "$ALL_BIN/bsub" "$ALL_BIN/bapp"

# 为每个 apps.d 声明的命令创建假可执行文件
for _conf in "$ROOT"/etc/apps.d/*.conf; do
    _cmds=$( . "$_conf" >/dev/null 2>&1; printf '%s' "${EDA_APP_COMMANDS:-}" )
    for _c in $_cmds; do
        printf '#!/bin/sh\nexit 0\n' > "$ALL_CMD_BIN/$_c"
        chmod +x "$ALL_CMD_BIN/$_c"
    done
done

# 动态生成假 module init：按 apps.d 的默认 module 注入对应命令与 EDA_APP
{
    echo 'module() {'
    echo '    case "$1" in'
    echo '        load)'
    echo '            case "$2" in'
    for _conf in "$ROOT"/etc/apps.d/*.conf; do
        (
            . "$_conf" >/dev/null 2>&1
            printf '                %s)\n' "${EDA_DEFAULT_MODULE:-}"
            for _c in ${EDA_APP_COMMANDS:-}; do
                printf '                    printf "#!/bin/sh\\nexit 0\\n" > "%s/%s"; chmod +x "%s/%s"\n' "$ALL_AUTO_BIN" "$_c" "$ALL_AUTO_BIN" "$_c"
            done
            printf '                    PATH="%s:$PATH"; export PATH\n' "$ALL_AUTO_BIN"
            printf '                    EDA_APP=%s; export EDA_APP\n' "$(basename "$_conf" .conf)"
            printf '                    ;;\n'
        )
    done
    echo '                *) echo "module: $2 not found" >&2; return 1 ;;'
    echo '            esac'
    echo '            ;;'
    echo '        avail) echo "FAKE_AVAIL: $*" ;;'
    echo '    esac'
    echo '}'
} > "$ALL_MODHOME/init/sh"

ALL_APPS_OUT=$(env -i PATH="$ALL_BIN:/usr/bin:/bin" MODULESHOME="$ALL_MODHOME" EDA_ROOT="$ROOT" "$ROOT/bin/eda-apps" 2>&1)
assert_eq "0" "$?" "allapps: eda-apps exit"
assert_contains "FAKE_AVAIL: avail cadence synopsys mentor atec" "$ALL_APPS_OUT" "allapps: eda-apps module avail vendors"

for _conf in "$ROOT"/etc/apps.d/*.conf; do
    _app=$(basename "$_conf" .conf)
    _meta=$(
        . "$_conf" >/dev/null 2>&1
        printf '%s|%s|%s|%s|%s' "$_app" "${EDA_LSF_APP:-}" "${EDA_DEFAULT_MODULE:-}" "${EDA_JOB_TYPE:-}" "${EDA_APP_COMMANDS:-}"
    )
    _app=${_meta%%|*}; _rest=${_meta#*|}
    _lsf=${_rest%%|*}; _rest=${_rest#*|}
    _mod=${_rest%%|*}; _rest=${_rest#*|}
    _jobtype=${_rest%%|*}; _cmds=${_rest#*|}

    assert_contains "$_app" "$ALL_APPS_OUT" "allapps: eda-apps lists $_app"
    assert_contains "$_mod" "$ALL_APPS_OUT" "allapps: eda-apps lists $_mod"

    _res_out=$(env -i PATH="$ALL_BIN:/usr/bin:/bin" EDA_ROOT="$ROOT" EDA_APP="$_app" "$ROOT/bin/eda-resources" 2>&1)
    assert_eq "0" "$?" "allapps: eda-resources rc ($_app)"
    assert_contains "LSF Profile     : $_lsf" "$_res_out" "allapps: eda-resources profile ($_app)"
    assert_contains "Default Module  : $_mod" "$_res_out" "allapps: eda-resources module ($_app)"
    assert_contains "Default CPU     : 2" "$_res_out" "allapps: eda-resources cpu ($_app)"
    assert_contains "Job Type        : $_jobtype" "$_res_out" "allapps: eda-resources job type ($_app)"
    assert_contains "live from bapp" "$_res_out" "allapps: eda-resources live profile ($_app)"

    _info_out=$(env -i PATH="/usr/bin:/bin" EDA_ROOT="$ROOT" EDA_APP="$_app" "$ROOT/bin/eda-info" 2>&1)
    assert_eq "0" "$?" "allapps: eda-info rc ($_app)"
    assert_contains "EDA_APP        : $_app" "$_info_out" "allapps: eda-info app ($_app)"
    assert_contains "DEFAULT_MODULE : $_mod" "$_info_out" "allapps: eda-info module ($_app)"
    assert_contains "LSF_APP        : $_lsf" "$_info_out" "allapps: eda-info profile ($_app)"

    for _c in $_cmds; do
        assert_contains "$_c" "$ALL_APPS_OUT" "allapps: eda-apps lists command $_c"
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
            _out=$(env -i PATH="$ALL_BIN:$ALL_CMD_BIN:/usr/bin:/bin" EDA_ROOT="$ROOT" EDA_LOG_DIR="$TMP_ROOT/all-logs" "$ROOT/bin/eda-run" --dry-run "$_c" arg 2>&1)
            assert_eq "0" "$?" "allapps: eda-run dry-run rc ($_c)"
            assert_contains "-app '$_lsf'" "$_out" "allapps: eda-run profile ($_c)"
            assert_contains "-n '2'" "$_out" "allapps: eda-run cpu ($_c)"

            _int_out=$(env -i PATH="$ALL_BIN:$ALL_CMD_BIN:/usr/bin:/bin" EDA_ROOT="$ROOT" "$ROOT/bin/eda-interactive" -- "$_c" arg 2>&1)
            assert_eq "0" "$?" "allapps: eda-interactive command rc ($_c)"
            assert_contains "-app $_lsf" "$_int_out" "allapps: eda-interactive profile ($_c)"
            assert_contains "-n 2" "$_int_out" "allapps: eda-interactive cpu ($_c)"
        fi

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
    done
done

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
for _gc in virtuoso verdi vmanager imc wv simvision; do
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

run_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=spectre "$ROOT/bin/eda-run" --dry-run --cpu 16 --job-name testjob --log-dir "$TMP_ROOT/logs" spectre input.scs)
assert_contains "-app 'spectre'" "$run_out" "eda-run: app profile"
assert_contains "-n '16'" "$run_out" "eda-run: cpu"
assert_contains "-J 'testjob'" "$run_out" "eda-run: job name"
assert_contains "$TMP_ROOT/logs/testjob.%J.out" "$run_out" "eda-run: log path"

run_profile_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=spectre "$ROOT/bin/eda-run" --dry-run --profile spectre_highmem --log-dir "$TMP_ROOT/logs" spectre input.scs)
assert_contains "-app 'spectre_highmem'" "$run_profile_out" "eda-run: --profile overrides app profile"

# 6. eda-submit 日志路径
cat > "$TMP_ROOT/job.sh" <<'EOF'
#!/bin/sh
echo hi
EOF
submit_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=spectre EDA_LOG_DIR="$TMP_ROOT/submit-logs" "$ROOT/bin/eda-submit" "$TMP_ROOT/job.sh" -n 4 2>&1)
assert_contains "-J job.sh" "$submit_out" "eda-submit: job name"
assert_contains "$TMP_ROOT/submit-logs/job.sh.%J.out" "$submit_out" "eda-submit: out log"
assert_contains "$TMP_ROOT/submit-logs/job.sh.%J.err" "$submit_out" "eda-submit: err log"

# 7. GUI 上下文保护：未解析到 GUI 命令时，当前 EDA_APP 为 GUI 应用仍禁止提交
gui_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=virtuoso DISPLAY=":99" "$ROOT/bin/eda-run" --dry-run --job-name guidemo --log-dir "$TMP_ROOT/logs" /bin/echo hi 2>&1)
gui_rc=$?
assert_eq "1" "$gui_rc" "eda-run: GUI guard exit code"
assert_contains "GUI application" "$gui_out" "eda-run: GUI guard message"
assert_contains "eda-run" "$gui_out" "eda-run: GUI guard hints eda-run"
gui_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=virtuoso EDA_JOB_TYPE=batch DISPLAY=":99" "$ROOT/bin/eda-run" --dry-run /bin/echo hi 2>&1)
assert_eq "1" "$?" "eda-run: GUI guard ignores env override"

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
version=$(cat "$ROOT/lib/version")
info_out=$(EDA_ROOT="$ROOT" PATH=/usr/bin:/bin "$ROOT/bin/eda-info")
assert_contains "EDA_VERSION    : $version" "$info_out" "eda-info: version"
assert_contains "EDA_CONFIG" "$info_out" "eda-info: config path"
assert_contains "SOFTWARE_ROOT" "$info_out" "eda-info: software root"
assert_contains "MEMORY_POLICY  : see bapp -l" "$info_out" "eda-info: memory policy pointer"
assert_contains "DEFAULT_MODULE : Not configured" "$info_out" "eda-info: default module unset"
info_app_out=$(EDA_ROOT="$ROOT" EDA_APP=spectre PATH=/usr/bin:/bin "$ROOT/bin/eda-info")
assert_contains "DEFAULT_MODULE : cadence/spectre/20.10.073-isr1" "$info_app_out" "eda-info: default module per app"

help_out=$("$ROOT/bin/eda-help")
assert_contains "eda-resources" "$help_out" "eda-help: eda-resources"
assert_contains "eda-apps" "$help_out" "eda-help: eda-apps"
assert_contains "eda-submit" "$help_out" "eda-help: eda-submit"
assert_contains "eda-log -d" "$help_out" "eda-help: eda-log -d"

# 10.1 eda-apps：module 是 shell 函数，脚本需按 MODULESHOME/init/sh 重建
mkdir -p "$TMP_ROOT/fake-modules/init" "$TMP_ROOT/emptybin"
cat > "$TMP_ROOT/fake-modules/init/sh" <<'EOF'
module() { echo "FAKE_AVAIL: $*"; }
EOF
apps_out=$(env -i PATH="$TMP_ROOT/emptybin" EDA_ROOT="$ROOT" MODULESHOME="$TMP_ROOT/fake-modules" "$ROOT/bin/eda-apps" 2>&1)
apps_rc=$?
assert_eq "0" "$apps_rc" "eda-apps: init from MODULESHOME exit code"
assert_contains "FAKE_AVAIL: avail cadence synopsys mentor atec" "$apps_out" "eda-apps: init from MODULESHOME output"

# eda-info 同样从 MODULESHOME 重建 module 函数后执行 module list
info_mod_out=$(env -i PATH=/usr/bin:/bin EDA_ROOT="$ROOT" MODULESHOME="$TMP_ROOT/fake-modules" "$ROOT/bin/eda-info" 2>&1)
assert_contains "FAKE_AVAIL: list" "$info_mod_out" "eda-info: module list rebuilt from MODULESHOME"

apps_out=$(env -i PATH="$TMP_ROOT/emptybin" EDA_ROOT="$ROOT" "$ROOT/bin/eda-apps" 2>&1)
apps_rc=$?
assert_eq "1" "$apps_rc" "eda-apps: uninitialized modules exit code"
assert_contains "Environment Modules is not initialized" "$apps_out" "eda-apps: uninitialized modules message"

# 11. profile.d 幂等性
profile_out=$(MODULEPATH=/existing/modulefiles PATH=/usr/bin:/bin sh -c '. "$1/etc/profile.d/eda.sh"; . "$1/etc/profile.d/eda.sh"; printf "%s|%s" "$MODULEPATH" "$PATH"' sh "$ROOT")
assert_eq "/shared/eda/site/modulefiles:/shared/eda/modulefiles:/existing/modulefiles|/shared/eda/bin:/usr/bin:/bin" "$profile_out" "profile.d: sh idempotent"

if command -v csh >/dev/null 2>&1; then
    csh_out=$(csh -f <<EOF
setenv MODULEPATH /existing/modulefiles
setenv PATH /usr/bin:/bin
source "$ROOT/etc/profile.d/eda.csh"
source "$ROOT/etc/profile.d/eda.csh"
echo "\$MODULEPATH|\$PATH"
EOF
)
    assert_eq "/shared/eda/site/modulefiles:/shared/eda/modulefiles:/existing/modulefiles|/shared/eda/bin:/usr/bin:/bin" "$csh_out" "profile.d: csh idempotent"

    # PATH 只含后缀诱饵（/opt/shared/eda/bin）时仍应补上真实 EDA bin
    csh_decoy_out=$(csh -f <<EOF
setenv EDA_ROOT /shared/eda
setenv PATH /opt/shared/eda/bin:/usr/bin:/bin
source "$ROOT/etc/profile.d/eda.csh"
echo "\$PATH"
EOF
)
    assert_eq "/shared/eda/bin:/opt/shared/eda/bin:/usr/bin:/bin" "$csh_decoy_out" "profile.d: csh PATH guard ignores suffix decoy"
else
    echo "SKIP: csh not found"
fi

# 12. install.sh --dry-run
install_out=$("$ROOT/install.sh" --dry-run --prefix "$TMP_ROOT/install-prefix" package)
assert_contains "DRY-RUN: mkdir -p $TMP_ROOT/install-prefix" "$install_out" "install.sh: dry-run"
assert_contains "安装完成" "$install_out" "install.sh: completion message"

# 12.1 默认启用 profile / lsf-apps；--no-* 显式关闭
DEF_LSF="$TMP_ROOT/lsf-default"
mkdir -p "$DEF_LSF/lsbatch/cluster1/configdir"
printf '# stock\n' > "$DEF_LSF/lsbatch/cluster1/configdir/lsb.applications"
def_out=$(LSF_ENVDIR="$DEF_LSF" "$ROOT/install.sh" --dry-run --prefix "$TMP_ROOT/inst-default" 2>&1)
assert_contains "DRY-RUN: generate /etc/profile.d/eda.sh" "$def_out" "install: profile enabled by default"
assert_contains "DRY-RUN: backup and prepend INCLUDE" "$def_out" "install: lsf-apps enabled by default"
opt_out=$(LSF_ENVDIR="$DEF_LSF" "$ROOT/install.sh" --dry-run --prefix "$TMP_ROOT/inst-default" package 2>&1)
case "$opt_out" in
    *"DRY-RUN: generate /etc/profile.d"*|*"DRY-RUN: backup and prepend INCLUDE"*)
        fail "install: package mode skips defaults" ;;
    *)
        pass "install: package mode skips defaults" ;;
esac

# 子命令只执行对应步骤
prof_dry=$(LSF_ENVDIR="$DEF_LSF" "$ROOT/install.sh" --dry-run --prefix "$TMP_ROOT/inst-default" environment 2>&1)
assert_contains "DRY-RUN: generate /etc/profile.d/eda.sh" "$prof_dry" "install: environment mode"
case "$prof_dry" in
    *"DRY-RUN: mkdir -p $TMP_ROOT/inst-default"*) fail "install: environment mode skips package" ;;
    *) pass "install: environment mode skips package" ;;
esac
lsf_dry=$(LSF_ENVDIR="$DEF_LSF" "$ROOT/install.sh" --dry-run --prefix "$TMP_ROOT/inst-default" lsf-apps 2>&1)
assert_contains "DRY-RUN: backup and prepend INCLUDE" "$lsf_dry" "install: lsf-apps mode"
case "$lsf_dry" in
    *"DRY-RUN: mkdir -p $TMP_ROOT/inst-default"*) fail "install: lsf-apps mode skips package" ;;
    *) pass "install: lsf-apps mode skips package" ;;
esac
mode_out=$("$ROOT/install.sh" bogus 2>&1)
assert_eq "2" "$?" "install: unknown mode rejected"
assert_contains "Unknown mode" "$mode_out" "install: unknown mode message"
mode_out=$("$ROOT/install.sh" environment package 2>&1)
assert_eq "2" "$?" "install: duplicate mode rejected"
assert_contains "Only one mode" "$mode_out" "install: duplicate mode message"
mode_out=$("$ROOT/install.sh" profile 2>&1)
assert_eq "2" "$?" "install: removed profile mode rejected"
assert_contains "Unknown mode" "$mode_out" "install: removed profile mode message"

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
        sh -c '. "$1/lib/config.sh"; printf "%s|%s" "${EDA_LOG_DIR:-}" "${EDA_DEFAULT_NCPU:-}"' sh "$ROOT"
    )
}
assert_eq "spectre-logs|8" "$(prio_val)" "priority: apps.d overrides eda.conf"
assert_eq "user-logs|32" "$(prio_val EDA_LOG_DIR=user-logs EDA_DEFAULT_NCPU=32)" "priority: user env overrides both"

# 14. common.sh 基础函数
common_out=$(EDA_ROOT="$ROOT" sh -c '
    . "$EDA_ROOT/lib/common.sh"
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
    . "$EDA_ROOT/lib/common.sh"
    printf "%s\n" "$(eda_resolve_app vcs)"
    printf "%s\n" "$(eda_resolve_app simv)"
    printf "%s\n" "$(eda_resolve_app spectre)"
    printf "%s\n" "$(eda_resolve_app verdi)"
    printf "%s\n" "$(eda_resolve_app simvision)"
    printf "%s\n" "$(eda_resolve_app imc)"
    printf "[%s]\n" "$(eda_resolve_app unknown_cmd)"
')
assert_eq "vcs
vcs
spectre
verdi
simvision
vmanager
[]" "$resolve_out" "resolve: command names map to app policies"

# vcs+verdi 混载上下文：EDA_APP=verdi 时按命令仍解析出 vcs
mixed_out=$(EDA_ROOT="$ROOT" EDA_APP=verdi sh -c '
    . "$EDA_ROOT/lib/common.sh"
    r=$(eda_resolve_app vcs)
    [ -n "$r" ] && EDA_APP=$r
    . "$EDA_ROOT/lib/config.sh"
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
    . "$EDA_ROOT/lib/common.sh"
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
    . "$EDA_ROOT/lib/common.sh"
    v=$(printf "a\nx"); v=${v%x}
    q=$(eda_quote "$v")
    eval "set -- $q"
    [ "$1" = "$v" ] && printf "trailing preserved"
')
assert_eq "trailing preserved" "$nl_tail" "quote: trailing newline preserved"

# 校验器拒绝 - 开头
EDA_ROOT="$ROOT" sh -c '. "$EDA_ROOT/lib/common.sh"; eda_validate_profile "-J"' >/dev/null 2>&1
assert_eq "2" "$?" "validate: profile leading dash rejected"
EDA_ROOT="$ROOT" sh -c '. "$EDA_ROOT/lib/common.sh"; eda_validate_queue "-q"' >/dev/null 2>&1
assert_eq "2" "$?" "validate: queue leading dash rejected"

# 缺库回归保护：全部命令（eda-help 除外），含 eda-top 带非法参数场景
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
_out=$(EDA_ROOT="$TMP_ROOT/broken-install" "$ROOT/bin/eda-top" --bogus </dev/null 2>&1)
assert_eq "1" "$?" "missing lib: eda-top reports install error before usage"

# 16. eda-run 预检 / 转义 / dry-run 命令桥
cat > "$FAKEBIN/bapp" <<'EOF'
#!/bin/sh
if [ "$1" = "-l" ]; then
    case "$2" in
        spectre|vcs)
            echo "Application Name: $2"
            echo "RES_REQ: rusage[mem=2000]"
            exit 0
            ;;
    esac
fi
echo "No application profiles found."
exit 0
EOF
chmod +x "$FAKEBIN/bsub" "$FAKEBIN/bapp" 2>/dev/null
# vcs 的第二个命令名 simv（用于 eda-run 级映射集成测试）
printf '#!/bin/sh\nexit 0\n' > "$FAKEBIN/simv"
chmod +x "$FAKEBIN/simv"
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

# 短选项已移除：旧 bsub 风格短选项应报 Unknown option
short_opt_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" "$ROOT/bin/eda-run" -n 16 /bin/echo hi 2>&1)
assert_eq "2" "$?" "options: short option rejected exit"
assert_contains "Unknown option: -n" "$short_opt_out" "options: short option rejected message"

# 选项值校验先于命令查找（非法 --cpu / --profile / --queue 返回 rc 2）
early_opt_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" "$ROOT/bin/eda-run" --cpu 0 definitely_missing_cmd 2>&1)
assert_eq "2" "$?" "precheck: invalid cpu before command lookup"
assert_contains "CPU must be >= 1" "$early_opt_out" "precheck: invalid cpu message"
early_opt_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" "$ROOT/bin/eda-run" --profile 'a b' definitely_missing_cmd 2>&1)
assert_eq "2" "$?" "precheck: invalid profile before command lookup"
early_opt_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" "$ROOT/bin/eda-run" --queue 'a b' definitely_missing_cmd 2>&1)
assert_eq "2" "$?" "precheck: invalid queue before command lookup"

# profile 未定义 → 报错指路（fake bapp 对 generic 返回 No application profiles）
noprof_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" "$ROOT/bin/eda-run" --job-name t1 --log-dir "$TMP_ROOT/logs" /bin/echo hi 2>&1)
noprof_rc=$?
assert_eq "1" "$noprof_rc" "precheck: undefined profile exit"
assert_contains "Application profile 'generic' is not defined" "$noprof_out" "precheck: undefined profile message"

# dry-run 输出完整命令：反斜杠/双引号/$ 字面量必须保真（printf 不得解释转义）
bridge_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=spectre "$ROOT/bin/eda-run" --dry-run --cpu 16 --job-name testjob --log-dir "$TMP_ROOT/logs" /bin/echo "a b" "it's" 'd"q' 'a\cb' '\n' '$HOME' 2>&1)
assert_contains "-app 'spectre'" "$bridge_out" "bridge: quoted app"
assert_contains "-n '16'" "$bridge_out" "bridge: quoted cpu"
assert_contains "'a b'" "$bridge_out" "bridge: space arg quoted"
assert_contains "'a\\cb'" "$bridge_out" "bridge: backslash-c preserved"
assert_contains "'\\n'" "$bridge_out" "bridge: backslash-n preserved"
assert_contains "'\$HOME'" "$bridge_out" "bridge: dollar literal"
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
echo "BRIDGE_ARGC=$#"
i=0
for a in "$@"; do i=$((i+1)); printf 'BRIDGE_ARG%s=<%s>\n' "$i" "$a"; done
EOF
chmod +x "$TMP_ROOT/bridge-bin/bsub"
bridge_run=$(PATH="$TMP_ROOT/bridge-bin:$FAKEBIN:$PATH" sh "$TMP_ROOT/bridge_cmd.sh" 2>&1)
assert_contains "BRIDGE_ARGC=7" "$bridge_run" "bridge: executed argc"
assert_contains "BRIDGE_ARG1=</bin/echo>" "$bridge_run" "bridge: executed arg1"
assert_contains "BRIDGE_ARG2=<a b>" "$bridge_run" "bridge: executed space arg"
assert_contains "BRIDGE_ARG3=<it's>" "$bridge_run" "bridge: executed single quote"
assert_contains 'BRIDGE_ARG4=<d"q>' "$bridge_run" "bridge: executed double quote"
assert_contains 'BRIDGE_ARG5=<a\cb>' "$bridge_run" "bridge: executed backslash-c"
assert_contains 'BRIDGE_ARG6=<\n>' "$bridge_run" "bridge: executed backslash-n"
assert_contains 'BRIDGE_ARG7=<$HOME>' "$bridge_run" "bridge: executed dollar literal"

# bapp 不存在时 dry-run 仍可用（PATH 只有 fake bsub，无 bapp）
mkdir -p "$TMP_ROOT/no-bapp-bin"
cat > "$TMP_ROOT/no-bapp-bin/bsub" <<'EOF'
#!/bin/sh
echo "FAKE_BSUB: $*"
EOF
chmod +x "$TMP_ROOT/no-bapp-bin/bsub"
nobapp_out=$(PATH="$TMP_ROOT/no-bapp-bin:/usr/bin:/bin" EDA_ROOT="$ROOT" EDA_APP=spectre "$ROOT/bin/eda-run" --dry-run --job-name nobapp --log-dir "$TMP_ROOT/logs" /bin/echo hi 2>&1)
nobapp_rc=$?
assert_eq "0" "$nobapp_rc" "bridge: dry-run works without bapp"

# dry-run 不创建日志目录
dry_nolog_dir="$TMP_ROOT/dry-nologs"
dry_nolog_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=spectre "$ROOT/bin/eda-run" --dry-run --log-dir "$dry_nolog_dir" /bin/echo hi 2>&1)
assert_eq "0" "$?" "dry-run: exit without logdir"
if [ -e "$dry_nolog_dir" ]; then fail "dry-run: log dir not created"; else pass "dry-run: log dir not created"; fi

# --memory 用户侧数值单位为 G（无需写单位），内部换算为 MB 生成 bsub -R "rusage[mem=...]"
mem_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=spectre "$ROOT/bin/eda-run" --dry-run --memory 8 --log-dir "$TMP_ROOT/logs" /bin/echo hi 2>&1)
assert_eq "0" "$?" "memory: dry-run exit"
assert_contains "-R 'rusage[mem=8000]'" "$mem_out" "memory: rusage passed to bsub"
assert_contains "Memory          : 8G (rusage[mem=8000])" "$mem_out" "memory: dry-run display shows GB"
mem_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=spectre "$ROOT/bin/eda-run" --dry-run --memory 1.5 --log-dir "$TMP_ROOT/logs" /bin/echo hi 2>&1)
assert_eq "0" "$?" "memory: decimal GB exit"
assert_contains "-R 'rusage[mem=1500]'" "$mem_out" "memory: decimal GB converted to MB"
mem_bad_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" "$ROOT/bin/eda-run" --memory 0 definitely_missing_cmd 2>&1)
assert_eq "2" "$?" "memory: zero rejected exit"
assert_contains "Invalid memory size" "$mem_bad_out" "memory: zero rejected message"
mem_bad_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" "$ROOT/bin/eda-run" --memory '8 G' definitely_missing_cmd 2>&1)
assert_eq "2" "$?" "memory: invalid format rejected exit"
mem_bad_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" "$ROOT/bin/eda-run" --memory 8G definitely_missing_cmd 2>&1)
assert_eq "2" "$?" "memory: unit suffix rejected exit"
assert_contains "Memory unit is GB" "$mem_bad_out" "memory: unit suffix rejected message"
mem_bad_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" "$ROOT/bin/eda-run" --memory bad definitely_missing_cmd 2>&1)
assert_eq "2" "$?" "memory: non-numeric rejected exit"

# 空选项值快速失败（不得静默回退默认值）
for opt in --cpu --queue --job-name --log-dir --profile --memory; do
    empty_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=spectre "$ROOT/bin/eda-run" "$opt" "" /bin/echo hi 2>&1)
    empty_rc=$?
    assert_eq "2" "$empty_rc" "option: $opt empty value exit"
done
assert_contains "requires a non-empty value" "$empty_out" "option: empty value message"

# 空命令快速失败
emptycmd_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" "$ROOT/bin/eda-run" "" 2>&1)
emptycmd_rc=$?
assert_eq "2" "$emptycmd_rc" "option: empty command exit"

# 真实提交：fake bsub 收到的命令参数转义正确（空格拼接 + eval 还原）
cat > "$FAKEBIN/bsub" <<'EOF'
#!/bin/sh
# 原始 argv（用于断言注入选项）与按 bsub 语义还原后的作业 argv
i=0
for a in "$@"; do i=$((i+1)); printf 'RAW_ARG%s=<%s>\n' "$i" "$a"; done
while [ $# -gt 0 ]; do
    case "$1" in
        -app|-n|-cwd|-J|-o|-e|-q) shift 2 ;;
        *) break ;;
    esac
done
last="$*"
eval "set -- $last"
echo "JOB_ARGC=$#"
i=0
for a in "$@"; do i=$((i+1)); printf 'JOB_ARG%s=<%s>\n' "$i" "$a"; done
echo "Job <12345> is submitted to queue <normal>."
EOF
chmod +x "$FAKEBIN/bsub"
quote_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=spectre "$ROOT/bin/eda-run" --job-name tq --log-dir "$TMP_ROOT/logs" /bin/echo "a b" "it's" 'd"q' 'a\cb' '\n' '$HOME' 2>&1)
quote_rc=$?
assert_eq "0" "$quote_rc" "quote: bsub submit exit"
assert_contains "JOB_ARGC=7" "$quote_out" "quote: bsub argc"
assert_contains "JOB_ARG1=</bin/echo>" "$quote_out" "quote: bsub arg1"
assert_contains "JOB_ARG2=<a b>" "$quote_out" "quote: bsub space arg"
assert_contains "JOB_ARG3=<it's>" "$quote_out" "quote: bsub single quote"
assert_contains 'JOB_ARG4=<d"q>' "$quote_out" "quote: bsub double quote"
assert_contains 'JOB_ARG5=<a\cb>' "$quote_out" "quote: bsub backslash-c"
assert_contains 'JOB_ARG6=<\n>' "$quote_out" "quote: bsub backslash-n"
assert_contains 'JOB_ARG7=<$HOME>' "$quote_out" "quote: bsub dollar literal"

# eda-run 级映射集成：EDA_APP=verdi 上下文提交 simv → vcs 策略、不被 GUI 拦截
simv_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=verdi "$ROOT/bin/eda-run" --job-name simvjob --log-dir "$TMP_ROOT/simv-logs" simv +test 2>&1)
simv_rc=$?
assert_eq "0" "$simv_rc" "resolve: simv under verdi submits"
assert_contains "RAW_ARG2=<vcs>" "$simv_out" "resolve: simv maps to vcs profile"

# -- 分隔符后按命令处理
sep_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=spectre "$ROOT/bin/eda-run" --log-dir "$TMP_ROOT/sep-logs" -- /bin/echo hi 2>&1)
sep_rc=$?
assert_eq "0" "$sep_rc" "args: -- separator submits"
assert_contains "JOB_ARG2=<hi>" "$sep_out" "args: -- separator passes command args"

# 点号 profile 按字面量匹配（spectre.highmem 不得命中 spectre_highmem）
mkdir -p "$TMP_ROOT/dot-bin"
cat > "$TMP_ROOT/dot-bin/bapp" <<'EOF'
#!/bin/sh
echo "Application Name: spectre_highmem"
EOF
chmod +x "$TMP_ROOT/dot-bin/bapp"
EDA_ROOT="$ROOT" PATH="$TMP_ROOT/dot-bin:/usr/bin:/bin" sh -c '. "$EDA_ROOT/lib/common.sh"; eda_require_profile spectre_highmem' >/dev/null 2>&1
assert_eq "0" "$?" "precheck: profile exact name accepted"
EDA_ROOT="$ROOT" PATH="$TMP_ROOT/dot-bin:/usr/bin:/bin" sh -c '. "$EDA_ROOT/lib/common.sh"; eda_require_profile spectre.highmem' >/dev/null 2>&1
assert_eq "1" "$?" "precheck: profile dot is literal"
# bapp 返回 spectre_highmem 时，查询 spectre 不得误判为已定义
EDA_ROOT="$ROOT" PATH="$TMP_ROOT/dot-bin:/usr/bin:/bin" sh -c '. "$EDA_ROOT/lib/common.sh"; eda_require_profile spectre' >/dev/null 2>&1
assert_eq "1" "$?" "precheck: profile underscore suffix does not match"

# 17. 提交反馈与审计
cat > "$FAKEBIN/bsub" <<'EOF'
#!/bin/sh
echo "Job <777> is submitted to queue <normal>."
EOF
chmod +x "$FAKEBIN/bsub"
fb_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=spectre "$ROOT/bin/eda-run" --job-name fb --log-dir "$TMP_ROOT/fb-logs" /bin/echo hi 2>&1)
fb_rc=$?
assert_eq "0" "$fb_rc" "feedback: exit code passthrough"
assert_contains "Job <777>" "$fb_out" "feedback: bsub output preserved"
assert_contains "eda-log -f 777" "$fb_out" "feedback: log hint"
assert_contains "eda-top 777" "$fb_out" "feedback: eda-top hint"
assert_contains "eda-cancel 777" "$fb_out" "feedback: cancel hint"
assert_contains "|spectre|2|" "$(cat "$TMP_ROOT/fb-logs/.eda-submit.log")" "audit: fields recorded"
assert_contains "777" "$(cat "$TMP_ROOT/fb-logs/.eda-submit.log")" "audit: jobid recorded"
# 审计格式：8 个字段，应用/CPU/队列/jobid 位置固定（清洗后仍须成立）
if awk -F'|' 'NF==8 && $4=="spectre" && $5=="2" && $6=="default" && $7=="777" { found=1 } END { exit !found }' "$TMP_ROOT/fb-logs/.eda-submit.log"; then
    pass "audit: NF==8 and field order"
else
    fail "audit: NF==8 and field order"
fi

# bsub 失败：退出码透传、无引导
cat > "$FAKEBIN/bsub" <<'EOF'
#!/bin/sh
echo "some LSF error" >&2
exit 3
EOF
chmod +x "$FAKEBIN/bsub"
fail_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=spectre "$ROOT/bin/eda-run" --job-name ff --log-dir "$TMP_ROOT/fb-logs" /bin/echo hi 2>&1)
fail_rc=$?
assert_eq "3" "$fail_rc" "feedback: failure exit passthrough"
case "$fail_out" in *"Next steps"*) fail "feedback: no hints on failure" ;; *) pass "feedback: no hints on failure" ;; esac

# 双门控：rc 非 0 但输出含 Job 行 → 不引导、不审计
cat > "$FAKEBIN/bsub" <<'EOF'
#!/bin/sh
echo "Job <555> is submitted to queue <normal>."
exit 3
EOF
chmod +x "$FAKEBIN/bsub"
gate_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=spectre "$ROOT/bin/eda-run" --job-name gate --log-dir "$TMP_ROOT/gate-logs" /bin/echo hi 2>&1)
gate_rc=$?
assert_eq "3" "$gate_rc" "gate: failure rc with Job line passthrough"
case "$gate_out" in *"Next steps"*) fail "gate: no hints when rc!=0" ;; *) pass "gate: no hints when rc!=0" ;; esac
if [ ! -e "$TMP_ROOT/gate-logs/.eda-submit.log" ]; then pass "gate: no audit when rc!=0"; else fail "gate: no audit when rc!=0"; fi

# 审计 best-effort：审计文件本身不可写时提交仍成功
# （把 .eda-submit.log 预先做成目录，追加写必然失败；root/非 root 行为一致）
mkdir -p "$TMP_ROOT/audit-logs/.eda-submit.log"
cat > "$FAKEBIN/bsub" <<'EOF'
#!/bin/sh
echo "Job <888> is submitted to queue <normal>."
EOF
chmod +x "$FAKEBIN/bsub"
ro_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=spectre "$ROOT/bin/eda-run" --job-name ro --log-dir "$TMP_ROOT/audit-logs" /bin/echo hi 2>&1)
ro_rc=$?
assert_eq "0" "$ro_rc" "audit: unwritable audit file does not block submission"
assert_contains "eda-log -f 888" "$ro_out" "audit: hints still printed"
# 重定向静默：审计目标不可写时不得向 stderr 漏出 shell 噪声
case "$ro_out" in
    *"Is a directory"*|*"No such file"*) fail "audit: silent on unwritable target" ;;
    *) pass "audit: silent on unwritable target" ;;
esac

# 18. eda-submit 用户透传选项优先 / 公共函数复用 / 提交反馈
# 统计输出中某个 bsub 选项出现的次数（grep -oF 按字面量）
submit_count() {
    printf '%s\n' "$1" | grep -oF -- "$2" | wc -l | tr -d ' '
}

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
assert_eq "1" "$(submit_count "$sub2_out" "-o ")" "submit: user -o wins (no duplicate)"
assert_eq "1" "$(submit_count "$sub2_out" "-J ")" "submit: user -J wins (no duplicate)"
assert_contains "$TMP_ROOT/custom.out" "$sub2_out" "submit: user -o value used"
assert_contains "myjob" "$sub2_out" "submit: user -J value used"
assert_contains "eda-log -f 999" "$sub2_out" "submit: feedback hints"

# 用户 -app / -cwd / -e 同样优先
app_sub_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=spectre EDA_LOG_DIR="$TMP_ROOT/sub2-logs" "$ROOT/bin/eda-submit" "$TMP_ROOT/job2.sh" -app customapp 2>&1)
assert_eq "1" "$(submit_count "$app_sub_out" "-app ")" "submit: user -app wins (no duplicate)"
assert_contains "-app customapp" "$app_sub_out" "submit: user -app value used"
case "$app_sub_out" in
    *"-app spectre"*) fail "submit: default app skipped on conflict" ;;
    *) pass "submit: default app skipped on conflict" ;;
esac

cwd_sub_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=spectre EDA_LOG_DIR="$TMP_ROOT/sub2-logs" "$ROOT/bin/eda-submit" "$TMP_ROOT/job2.sh" -cwd "$TMP_ROOT/cwd-custom" 2>&1)
assert_eq "1" "$(submit_count "$cwd_sub_out" "-cwd ")" "submit: user -cwd wins (no duplicate)"
assert_contains "-cwd $TMP_ROOT/cwd-custom" "$cwd_sub_out" "submit: user -cwd value used"

err_sub_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=spectre EDA_LOG_DIR="$TMP_ROOT/sub2-logs" "$ROOT/bin/eda-submit" "$TMP_ROOT/job2.sh" -e "$TMP_ROOT/custom.err" 2>&1)
assert_eq "1" "$(submit_count "$err_sub_out" "-e ")" "submit: user -e wins (no duplicate)"
assert_contains "-e $TMP_ROOT/custom.err" "$err_sub_out" "submit: user -e value used"

# 用户覆盖 -app/-cwd 后，审计第 4/3 字段记录用户值而非 wrapper 默认值
mkdir -p "$TMP_ROOT/audit-custom-logs"
custom_audit_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=spectre EDA_LOG_DIR="$TMP_ROOT/audit-custom-logs" "$ROOT/bin/eda-submit" "$TMP_ROOT/job2.sh" -app customapp -cwd "$TMP_ROOT/cwd-custom" 2>&1)
if awk -F'|' -v app=customapp -v cwd="$TMP_ROOT/cwd-custom" 'NF==8 && $4==app && $3==cwd { found=1 } END { exit !found }' "$TMP_ROOT/audit-custom-logs/.eda-submit.log"; then
    pass "submit: audit records user -app and -cwd"
else
    fail "submit: audit records user -app and -cwd"
fi

# 无冲突时五个默认项照常注入
all_sub_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=spectre EDA_LOG_DIR="$TMP_ROOT/sub2-logs" "$ROOT/bin/eda-submit" "$TMP_ROOT/job2.sh" 2>&1)
assert_eq "1" "$(submit_count "$all_sub_out" "-app ")" "submit: default app injected"
assert_eq "1" "$(submit_count "$all_sub_out" "-cwd ")" "submit: default cwd injected"
assert_eq "1" "$(submit_count "$all_sub_out" "-J ")" "submit: default job name injected"
assert_eq "1" "$(submit_count "$all_sub_out" "-o ")" "submit: default out log injected"
assert_eq "1" "$(submit_count "$all_sub_out" "-e ")" "submit: default err log injected"

# 作业脚本内容经 stdin 传给 bsub
mkdir -p "$TMP_ROOT/stdin-bin"
cat > "$TMP_ROOT/stdin-bin/bsub" <<'EOF'
#!/bin/sh
echo "STDIN_BEGIN"
cat
echo "STDIN_END"
echo "Job <4444> is submitted to queue <normal>."
EOF
chmod +x "$TMP_ROOT/stdin-bin/bsub"
stdin_sub_out=$(PATH="$TMP_ROOT/stdin-bin:$PATH" EDA_ROOT="$ROOT" EDA_APP=spectre EDA_LOG_DIR="$TMP_ROOT/sub2-logs" "$ROOT/bin/eda-submit" "$TMP_ROOT/job2.sh" 2>&1)
assert_contains "STDIN_BEGIN" "$stdin_sub_out" "submit: bsub reads stdin"
assert_contains "echo hi" "$stdin_sub_out" "submit: script content reaches bsub"
assert_contains "STDIN_END" "$stdin_sub_out" "submit: stdin closed after script"

# GUI 应用禁止批处理提交
gui_sub_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=verdi "$ROOT/bin/eda-submit" "$TMP_ROOT/job2.sh" 2>&1)
gui_sub_rc=$?
assert_eq "1" "$gui_sub_rc" "submit: GUI guard exit code"
assert_contains "GUI application" "$gui_sub_out" "submit: GUI guard message"
assert_contains "eda-run" "$gui_sub_out" "submit: GUI guard hints eda-run"

# 脚本不存在
miss_sub_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=spectre "$ROOT/bin/eda-submit" "$TMP_ROOT/no-such-job.sh" 2>&1)
miss_sub_rc=$?
assert_eq "1" "$miss_sub_rc" "submit: missing script exit code"
assert_contains "Script not found" "$miss_sub_out" "submit: missing script message"

# 恶意参数 argv 保真：空格/引号/反斜杠/$ 必须原样到达 bsub
mkdir -p "$TMP_ROOT/argv-bin"
cat > "$TMP_ROOT/argv-bin/bsub" <<'EOF'
#!/bin/sh
for a in "$@"; do printf '[%s]\n' "$a"; done
echo "Job <4242> is submitted to queue <normal>."
EOF
chmod +x "$TMP_ROOT/argv-bin/bsub"
argv_sub_out=$(PATH="$TMP_ROOT/argv-bin:$PATH" EDA_ROOT="$ROOT" EDA_APP=spectre EDA_LOG_DIR="$TMP_ROOT/sub2-logs" "$ROOT/bin/eda-submit" "$TMP_ROOT/job2.sh" "a b" "it's" 'd"q' 'a\cb' '$HOME' 2>&1)
argv_sub_rc=$?
assert_eq "0" "$argv_sub_rc" "submit: nasty args exit"
assert_contains "[a b]" "$argv_sub_out" "submit: nasty arg space"
assert_contains "[it's]" "$argv_sub_out" "submit: nasty arg single quote"
assert_contains '[d"q]' "$argv_sub_out" "submit: nasty arg double quote"
assert_contains '[a\cb]' "$argv_sub_out" "submit: nasty arg backslash"
assert_contains '[$HOME]' "$argv_sub_out" "submit: nasty arg dollar literal"

# 用户选项值含空格/单引号时，注入跳过与 argv 保真同时成立
optval_sub_out=$(PATH="$TMP_ROOT/argv-bin:$PATH" EDA_ROOT="$ROOT" EDA_APP=spectre EDA_LOG_DIR="$TMP_ROOT/sub2-logs" "$ROOT/bin/eda-submit" "$TMP_ROOT/job2.sh" -o "$TMP_ROOT/my out's.log" -J "my job" 2>&1)
assert_eq "1" "$(submit_count "$optval_sub_out" "[-o]")" "submit: spaced -o suppresses default"
assert_eq "1" "$(submit_count "$optval_sub_out" "[-J]")" "submit: spaced -J suppresses default"
assert_contains "[$TMP_ROOT/my out's.log]" "$optval_sub_out" "submit: user -o value with space/quote intact"
assert_contains "[my job]" "$optval_sub_out" "submit: user -J value with space intact"

# 脏注入值保真：EDA_LOG_DIR 含空格+单引号+竖线，cwd 含空格/单引号/竖线
dirty_dir="$TMP_ROOT/dir with 'quote'|pipe"
dirty_logs="$TMP_ROOT/logs with 'quote'|pipe"
mkdir -p "$dirty_dir"
dirty_out=$(cd "$dirty_dir" && PATH="$TMP_ROOT/argv-bin:$PATH" EDA_ROOT="$ROOT" EDA_APP=spectre EDA_LOG_DIR="$dirty_logs" "$ROOT/bin/eda-submit" "$TMP_ROOT/job2.sh" 2>&1)
assert_eq "0" "$?" "submit: dirty injected values exit"
assert_contains "[$dirty_dir]" "$dirty_out" "submit: dirty cwd argv intact"
assert_contains "[$dirty_logs/job2.sh.%J.out]" "$dirty_out" "submit: dirty out log argv intact"
assert_contains "[$dirty_logs/job2.sh.%J.err]" "$dirty_out" "submit: dirty err log argv intact"
# 审计 cwd 的竖线替换为空格，固定字段不错位（cmd 保留竖线，NF 可 >8）
dirty_audit_cwd=$(printf '%s' "$dirty_dir" | tr '\n\r|' '   ')
if awk -F'|' -v cwd="$dirty_audit_cwd" 'NF>=8 && $3==cwd && $4=="spectre" && $7=="4242" { found=1 } END { exit !found }' "$dirty_logs/.eda-submit.log"; then
    pass "submit: audit cwd pipe sanitized"
else
    fail "submit: audit cwd pipe sanitized"
fi

# 相对 EDA_LOG_DIR 绝对化：用户 -cwd 覆盖后 -o 仍锚定调用目录
mkdir -p "$TMP_ROOT/rel-cwd"
rel_out=$(cd "$TMP_ROOT/rel-cwd" && PATH="$TMP_ROOT/argv-bin:$PATH" EDA_ROOT="$ROOT" EDA_APP=spectre EDA_LOG_DIR=rel-logs "$ROOT/bin/eda-submit" "$TMP_ROOT/job2.sh" -cwd "$TMP_ROOT/rel-elsewhere" 2>&1)
assert_eq "0" "$?" "submit: relative log dir exit"
assert_contains "[$TMP_ROOT/rel-cwd/rel-logs/job2.sh.%J.out]" "$rel_out" "submit: relative log dir made absolute"
assert_contains "[$TMP_ROOT/rel-cwd/rel-logs/job2.sh.%J.err]" "$rel_out" "submit: relative err log made absolute"
case "$rel_out" in
    *"[$TMP_ROOT/rel-elsewhere/rel-logs"*) fail "submit: relative log not moved by -cwd" ;;
    *) pass "submit: relative log not moved by -cwd" ;;
esac

# eda_run_bsub 参数守卫：不足 7 个参数返回 2，且不得杀死调用方 shell
guard_out=$(EDA_ROOT="$ROOT" sh -c '
    . "$EDA_ROOT/lib/common.sh"
    eda_run_bsub onlyone
    printf "RC=%s" "$?"
' 2>&1)
assert_contains "insufficient arguments" "$guard_out" "eda_run_bsub: guard message"
assert_contains "RC=2" "$guard_out" "eda_run_bsub: guard returns 2 without killing caller"

# eda_run_bsub：rc=0 但无 Job 行 → 审计 jobid=unknown、不引导
mkdir -p "$TMP_ROOT/func-bin" "$TMP_ROOT/nojob-logs"
cat > "$TMP_ROOT/func-bin/bsub" <<'EOF'
#!/bin/sh
echo "submitted but no job line"
EOF
chmod +x "$TMP_ROOT/func-bin/bsub"
nojob_out=$(EDA_ROOT="$ROOT" PATH="$TMP_ROOT/func-bin:$PATH" sh -c '
    . "$EDA_ROOT/lib/common.sh"
    eda_run_bsub "$1" spectre 8 default "echo hi" "$2" bsub
' sh "$TMP_ROOT/nojob-logs" "$TMP_ROOT" 2>&1)
nojob_rc=$?
assert_eq "0" "$nojob_rc" "eda_run_bsub: rc passthrough without Job line"
case "$nojob_out" in
    *"Next steps"*) fail "eda_run_bsub: no hints without Job line" ;;
    *) pass "eda_run_bsub: no hints without Job line" ;;
esac
if [ -f "$TMP_ROOT/nojob-logs/.eda-submit.log" ] &&
   awk -F'|' 'NF==8 && $7=="unknown" { found=1 } END { exit !found }' "$TMP_ROOT/nojob-logs/.eda-submit.log"; then
    pass "eda_run_bsub: audit jobid unknown without Job line"
else
    fail "eda_run_bsub: audit jobid unknown without Job line"
fi

# eda_run_bsub：Job 行前后有噪声行 → 正确提取、引导一次
cat > "$TMP_ROOT/func-bin/bsub" <<'EOF'
#!/bin/sh
echo "noise before"
echo "Job <321> is submitted to queue <normal>."
echo "noise after"
EOF
chmod +x "$TMP_ROOT/func-bin/bsub"
noise_out=$(EDA_ROOT="$ROOT" PATH="$TMP_ROOT/func-bin:$PATH" sh -c '
    . "$EDA_ROOT/lib/common.sh"
    eda_run_bsub "$1" spectre 8 default "echo hi" "$2" bsub
' sh "$TMP_ROOT/noise-logs" "$TMP_ROOT" 2>&1)
assert_contains "noise before" "$noise_out" "eda_run_bsub: noisy output preserved"
assert_contains "eda-log -f 321" "$noise_out" "eda_run_bsub: jobid extracted amid noise"
assert_eq "1" "$(printf '%s\n' "$noise_out" | grep -c "Next steps:")" "eda_run_bsub: hints printed once"
assert_eq "1" "$(submit_count "$noise_out" "eda-log -f 321")" "eda_run_bsub: single jobid hint"

# 审计字段清洗：命令展示中的换行不得破坏 8 字段格式
cat > "$TMP_ROOT/func-bin/bsub" <<'EOF'
#!/bin/sh
echo "Job <654> is submitted to queue <normal>."
EOF
chmod +x "$TMP_ROOT/func-bin/bsub"
mkdir -p "$TMP_ROOT/sanitize-logs"
san_out=$(EDA_ROOT="$ROOT" PATH="$TMP_ROOT/func-bin:$PATH" sh -c '
    . "$EDA_ROOT/lib/common.sh"
    eda_run_bsub "$1" spectre 8 default "echo a
b" "$2" bsub
' sh "$TMP_ROOT/sanitize-logs" "$TMP_ROOT" 2>&1)
assert_contains "eda-log -f 654" "$san_out" "eda_run_bsub: sanitize still extracts jobid"
if awk -F'|' 'NF==8 && $7=="654" && $8=="echo a b" { found=1 } END { exit !found }' "$TMP_ROOT/sanitize-logs/.eda-submit.log"; then
    pass "eda_run_bsub: audit newline sanitized"
else
    fail "eda_run_bsub: audit newline sanitized"
fi

# 19. eda-interactive 命令模式
cat > "$FAKEBIN/bsub" <<'EOF'
#!/bin/sh
echo "FAKE_BSUB: $*"
EOF
chmod +x "$FAKEBIN/bsub"
int_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" "$ROOT/bin/eda-interactive" --cpu 8 -- /bin/echo "a b" 2>&1)
assert_contains "-Is" "$int_out" "interactive: -Is preserved"
assert_contains "-n 8" "$int_out" "interactive: cpu"
assert_contains "'a b'" "$int_out" "interactive: command quoted"
int_mem_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" "$ROOT/bin/eda-interactive" --memory 4 -- /bin/echo hi 2>&1)
assert_eq "0" "$?" "interactive: --memory exit"
assert_contains "-R rusage[mem=4000]" "$int_mem_out" "interactive: --memory passes rusage"
int_mem_shell=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" SHELL=/bin/bash "$ROOT/bin/eda-interactive" --memory 1.5 2>&1)
assert_contains "-R rusage[mem=1500]" "$int_mem_shell" "interactive: --memory shell mode passes rusage"
int_mem_bad=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" "$ROOT/bin/eda-interactive" --memory 0 -- /bin/echo hi 2>&1)
assert_eq "2" "$?" "interactive: --memory invalid exit"
assert_contains "Invalid memory size" "$int_mem_bad" "interactive: --memory invalid message"
# GUI 上下文拦截：命令本身真实存在（/bin/echo），EDA_APP=verdi 触发 gui 策略
int_gui_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=verdi "$ROOT/bin/eda-interactive" -- /bin/echo hi 2>&1)
int_gui_rc=$?
assert_eq "1" "$int_gui_rc" "interactive: GUI command blocked"
assert_contains "GUI application" "$int_gui_out" "interactive: GUI message"
assert_contains "eda-run" "$int_gui_out" "interactive: GUI hints eda-run"
# 无 -- 时行为不变（shell 模式）；显式 SHELL 保证确定性
int_shell_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" SHELL=/bin/bash "$ROOT/bin/eda-interactive" 2>&1)
assert_contains "-Is" "$int_shell_out" "interactive: shell mode unchanged"
assert_contains "/bin/bash -l" "$int_shell_out" "interactive: shell mode login shell"
case "$int_shell_out" in *"/bin/echo"*) fail "interactive: shell mode has no command" ;; *) pass "interactive: shell mode has no command" ;; esac

# shell 模式不应用 GUI 拦截：EDA_APP=verdi 上下文中仍可申请交互 shell
int_shell_gui_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" SHELL=/bin/bash EDA_APP=verdi "$ROOT/bin/eda-interactive" 2>&1)
int_shell_gui_rc=$?
assert_eq "0" "$int_shell_gui_rc" "interactive: shell mode ignores GUI context"
assert_contains "-Is" "$int_shell_gui_out" "interactive: GUI-context shell has -Is"
assert_contains "/bin/bash -l" "$int_shell_gui_out" "interactive: GUI-context shell login"
case "$int_shell_gui_out" in *"GUI application"*) fail "interactive: GUI context does not block shell" ;; *) pass "interactive: GUI context does not block shell" ;; esac

# --profile 覆盖优先级（命令模式与 shell 模式）
int_appcmd_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" "$ROOT/bin/eda-interactive" --profile custom -- /bin/echo hi 2>&1)
int_appcmd_rc=$?
assert_eq "0" "$int_appcmd_rc" "interactive: --profile command mode exit"
assert_contains "-app custom" "$int_appcmd_out" "interactive: --profile command mode wins"
int_appshell_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" "$ROOT/bin/eda-interactive" --profile custom 2>&1)
int_appshell_rc=$?
assert_eq "0" "$int_appshell_rc" "interactive: --profile shell mode exit"
assert_contains "-app custom" "$int_appshell_out" "interactive: --profile shell mode wins"

# -- 后无命令 → 回退 shell 模式
int_sep_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" "$ROOT/bin/eda-interactive" -- 2>&1)
assert_contains "-Is" "$int_sep_out" "interactive: bare -- falls back to shell mode"

# 空选项值快速失败（不得静默回退默认值）
for opt in --cpu --queue --profile --memory; do
    int_empty_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" "$ROOT/bin/eda-interactive" "$opt" "" /bin/echo hi 2>&1)
    int_empty_rc=$?
    assert_eq "2" "$int_empty_rc" "interactive: $opt empty value exit"
done
assert_contains "requires a non-empty value" "$int_empty_out" "interactive: empty value message"

# -- 后空命令 → 与 eda-run 一致 rc 2
int_emptycmd_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" "$ROOT/bin/eda-interactive" -- "" 2>&1)
int_emptycmd_rc=$?
assert_eq "2" "$int_emptycmd_rc" "interactive: empty command exit"
assert_contains "Usage:" "$int_emptycmd_out" "interactive: empty command usage"

# 命令不存在 → rc 1
int_miss_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" "$ROOT/bin/eda-interactive" -- definitely_missing_cmd 2>&1)
int_miss_rc=$?
assert_eq "1" "$int_miss_rc" "interactive: missing command exit"
assert_contains "Command not found in PATH" "$int_miss_out" "interactive: missing command message"

# 命令模式策略跟命令走：simv → vcs，不被 GUI 拦截
int_simv_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=verdi "$ROOT/bin/eda-interactive" -- simv +test 2>&1)
int_simv_rc=$?
assert_eq "0" "$int_simv_rc" "interactive: simv under verdi submits"
assert_contains "-app vcs" "$int_simv_out" "interactive: simv maps to vcs"

# 站点配置接线：交互式 CPU / 队列环境变量生效
int_wire_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_INTERACTIVE_NCPU=12 EDA_LSF_INTERACTIVE_QUEUE=night "$ROOT/bin/eda-interactive" -- /bin/echo hi 2>&1)
int_wire_rc=$?
assert_eq "0" "$int_wire_rc" "interactive: config wiring exit"
assert_contains "-n 12" "$int_wire_out" "interactive: interactive cpu wired"
assert_contains "-q night" "$int_wire_out" "interactive: interactive queue wired"
assert_contains "-app generic" "$int_wire_out" "interactive: interactive app wired"

# --cpu 0 / 非法 --profile → rc 2
int_zero_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" "$ROOT/bin/eda-interactive" --cpu 0 -- /bin/echo hi 2>&1)
assert_eq "2" "$?" "interactive: zero cpu exit"
int_badapp_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" "$ROOT/bin/eda-interactive" --profile 'a b' -- /bin/echo hi 2>&1)
assert_eq "2" "$?" "interactive: invalid app exit"
# 非法 --profile 先于 GUI 拦截（错误优先级对齐 eda-run）
int_prio_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=verdi "$ROOT/bin/eda-interactive" --profile 'a b' -- /bin/echo hi 2>&1)
int_prio_rc=$?
assert_eq "2" "$int_prio_rc" "interactive: invalid --profile before GUI guard"
assert_contains "Invalid application profile" "$int_prio_out" "interactive: invalid --profile message"

# 裸命令（无 --）→ rc 2 并指路
int_bare_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" "$ROOT/bin/eda-interactive" /bin/echo hi 2>&1)
int_bare_rc=$?
assert_eq "2" "$int_bare_rc" "interactive: bare command exit"
assert_contains "commands must follow '--'" "$int_bare_out" "interactive: bare command hint"

# --help
int_help_out=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" "$ROOT/bin/eda-interactive" --help 2>&1)
assert_eq "0" "$?" "interactive: --help exit"
assert_contains "Usage:" "$int_help_out" "interactive: --help usage"
assert_contains "--help" "$int_help_out" "interactive: --help lists --help"

# shell 模式遵守 SHELL 覆盖
int_shell_override=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" SHELL=/bin/sh "$ROOT/bin/eda-interactive" 2>&1)
assert_contains "/bin/sh -l" "$int_shell_override" "interactive: SHELL override preserved"

# 恶意命令参数 argv 保真：按 bsub 语义空格拼接后交 sh 还原原始 argv
mkdir -p "$TMP_ROOT/int-bin"
cat > "$TMP_ROOT/int-bin/bsub" <<'EOF'
#!/bin/sh
while [ $# -gt 0 ]; do
    case "$1" in
        -app|-q|-n|-cwd) shift 2 ;;
        -Is) shift ;;
        *) break ;;
    esac
done
last="$*"
eval "set -- $last"
echo "INT_ARGC=$#"
i=0
for a in "$@"; do i=$((i+1)); printf 'INT_ARG%s=<%s>\n' "$i" "$a"; done
EOF
chmod +x "$TMP_ROOT/int-bin/bsub"
int_argv_out=$(PATH="$TMP_ROOT/int-bin:$PATH" EDA_ROOT="$ROOT" "$ROOT/bin/eda-interactive" -- /bin/echo "" "a b" "it's" 'd"q' 'a\cb' '$HOME' 2>&1)
assert_eq "0" "$?" "interactive: nasty args exit"
assert_contains "INT_ARGC=7" "$int_argv_out" "interactive: nasty args argc"
assert_contains "INT_ARG1=</bin/echo>" "$int_argv_out" "interactive: nasty args cmd"
assert_contains "INT_ARG2=<>" "$int_argv_out" "interactive: nasty args empty at position 2"
assert_contains "INT_ARG3=<a b>" "$int_argv_out" "interactive: nasty args space"
assert_contains "INT_ARG4=<it's>" "$int_argv_out" "interactive: nasty args single quote"
assert_contains 'INT_ARG5=<d"q>' "$int_argv_out" "interactive: nasty args double quote"
assert_contains 'INT_ARG6=<a\cb>' "$int_argv_out" "interactive: nasty args backslash"
assert_contains 'INT_ARG7=<$HOME>' "$int_argv_out" "interactive: nasty args dollar literal"

# 19.1 module 自动加载：apps.d 默认 module、--module 覆盖、失败不提交
AUTO_MODHOME="$TMP_ROOT/auto-modhome"
AUTO_MODBIN="$TMP_ROOT/auto-modbin"
AUTO_BIN="$TMP_ROOT/auto-bin"
AUTO_PRELOAD="$TMP_ROOT/auto-preload"
AUTO_CMD="$TMP_ROOT/auto-cmdpath"
mkdir -p "$AUTO_MODHOME/init" "$AUTO_MODBIN" "$AUTO_BIN" "$AUTO_PRELOAD"
printf '#!/bin/sh\nexit 0\n' > "$AUTO_MODBIN/spectre"
printf '#!/bin/sh\nexit 0\n' > "$AUTO_PRELOAD/spectre"
printf '#!/bin/sh\nexit 0\n' > "$AUTO_MODBIN/custom_sim"
chmod +x "$AUTO_MODBIN/spectre" "$AUTO_PRELOAD/spectre" "$AUTO_MODBIN/custom_sim"
cat > "$AUTO_MODHOME/init/sh" <<EOF
module() {
    case "\$1" in
        load)
            case "\$2" in
                cadence/spectre/20.10.073-isr1|fake/spectre)
                    PATH="$AUTO_MODBIN:\$PATH"; export PATH
                    EDA_APP=spectre; export EDA_APP
                    ;;
                fake/wrongapp)
                    PATH="$AUTO_MODBIN:\$PATH"; export PATH
                    EDA_APP=vcs; export EDA_APP
                    ;;
                fake/noop) : ;;
                *)
                    echo "module: '\$2' not found" >&2
                    return 1
                    ;;
            esac
            ;;
        avail)
            echo "FAKE_AVAIL: \$*"
            ;;
    esac
}
EOF
cat > "$AUTO_BIN/bsub" <<EOF
#!/bin/sh
command -v spectre > "$AUTO_CMD" 2>/dev/null || echo NOT_FOUND > "$AUTO_CMD"
echo "FAKE_BSUB: \$*"
echo "Job <4242> is submitted to queue <normal>."
EOF
cat > "$AUTO_BIN/bapp" <<'EOF'
#!/bin/sh
if [ "$1" = "-l" ]; then
    echo "Application Name: $2"
    echo "RES_REQ: rusage[mem=2000]"
    exit 0
fi
echo "No application profiles found."
exit 0
EOF
chmod +x "$AUTO_BIN/bsub" "$AUTO_BIN/bapp"

auto_out=$(env -i PATH="$AUTO_BIN:/usr/bin:/bin" MODULESHOME="$AUTO_MODHOME" EDA_ROOT="$ROOT" EDA_LOG_DIR="$TMP_ROOT/auto-logs" "$ROOT/bin/eda-run" --dry-run spectre input.scs 2>&1)
assert_eq "0" "$?" "autoload: dry-run exit"
assert_contains "cadence/spectre/20.10.073-isr1 (auto-loaded)" "$auto_out" "autoload: apps.d default module"
assert_contains "$AUTO_MODBIN/spectre" "$auto_out" "autoload: resolved command path"
auto_dry_last=$(printf '%s\n' "$auto_out" | tail -n 1)
assert_contains "'$AUTO_MODBIN/spectre'" "$auto_dry_last" "autoload: dry-run uses resolved command path"

# 命令未映射到 apps.d 时，--module 设置的 EDA_APP 应在加载 module 后生效
custom_out=$(env -i PATH="$AUTO_BIN:/usr/bin:/bin" MODULESHOME="$AUTO_MODHOME" EDA_ROOT="$ROOT" "$ROOT/bin/eda-run" --dry-run --module cadence/spectre/20.10.073-isr1 custom_sim arg 2>&1)
assert_eq "0" "$?" "autoload: --module policy exit"
assert_contains "LSF Application : spectre" "$custom_out" "autoload: --module apps.d profile"
assert_contains "CPU             : 2" "$custom_out" "autoload: --module apps.d cpu"

int_custom_out=$(env -i PATH="$AUTO_BIN:/usr/bin:/bin" MODULESHOME="$AUTO_MODHOME" EDA_ROOT="$ROOT" "$ROOT/bin/eda-interactive" --module cadence/spectre/20.10.073-isr1 -- custom_sim arg 2>&1)
assert_eq "0" "$?" "autoload: interactive --module policy exit"
assert_contains "-app spectre" "$int_custom_out" "autoload: interactive --module apps.d profile"

rm -f "$AUTO_CMD"
auto_out=$(env -i PATH="$AUTO_BIN:/usr/bin:/bin" MODULESHOME="$AUTO_MODHOME" EDA_ROOT="$ROOT" EDA_LOG_DIR="$TMP_ROOT/auto-logs" "$ROOT/bin/eda-run" spectre input.scs 2>&1)
assert_eq "0" "$?" "autoload: submit exit"
assert_contains "Module: cadence/spectre/20.10.073-isr1 (auto-loaded)" "$auto_out" "autoload: submit module line"
assert_eq "$AUTO_MODBIN/spectre" "$(cat "$AUTO_CMD" 2>/dev/null)" "autoload: bsub inherits module PATH"

auto_out=$(env -i PATH="$AUTO_PRELOAD:$AUTO_BIN:/usr/bin:/bin" MODULESHOME="$AUTO_MODHOME" EDA_ROOT="$ROOT" EDA_LOG_DIR="$TMP_ROOT/auto-logs" "$ROOT/bin/eda-run" --dry-run spectre input.scs 2>&1)
assert_eq "0" "$?" "autoload: preloaded exit"
assert_contains "$AUTO_PRELOAD/spectre" "$auto_out" "autoload: user module wins"
case "$auto_out" in
    *"(auto-loaded)"*|*"(selected)"*) fail "autoload: user module not overridden" ;;
    *) pass "autoload: user module not overridden" ;;
esac

auto_out=$(env -i PATH="$AUTO_PRELOAD:$AUTO_BIN:/usr/bin:/bin" MODULESHOME="$AUTO_MODHOME" EDA_ROOT="$ROOT" EDA_LOG_DIR="$TMP_ROOT/auto-logs" "$ROOT/bin/eda-run" --dry-run --module cadence/spectre/20.10.073-isr1 spectre input.scs 2>&1)
assert_eq "0" "$?" "autoload: --module exit"
assert_contains "(selected)" "$auto_out" "autoload: --module selected"
assert_contains "$AUTO_MODBIN/spectre" "$auto_out" "autoload: --module prepends PATH"

rm -f "$AUTO_CMD"
auto_out=$(env -i PATH="$AUTO_BIN:/usr/bin:/bin" MODULESHOME="$AUTO_MODHOME" EDA_ROOT="$ROOT" EDA_LOG_DIR="$TMP_ROOT/auto-logs" "$ROOT/bin/eda-run" --module fake/bad spectre input.scs 2>&1)
assert_eq "1" "$?" "autoload: bad module exit"
assert_contains "Failed to load module" "$auto_out" "autoload: bad module message"
if [ -e "$AUTO_CMD" ]; then fail "autoload: bad module not submitted"; else pass "autoload: bad module not submitted"; fi

auto_out=$(env -i PATH="$AUTO_BIN:/usr/bin:/bin" MODULESHOME="$AUTO_MODHOME" EDA_ROOT="$ROOT" EDA_LOG_DIR="$TMP_ROOT/auto-logs" "$ROOT/bin/eda-run" --dry-run --module fake/noop spectre input.scs 2>&1)
assert_eq "1" "$?" "autoload: command still missing exit"
assert_contains "did not make" "$auto_out" "autoload: command still missing message"

auto_out=$(env -i PATH="$AUTO_BIN:/usr/bin:/bin" MODULESHOME="$AUTO_MODHOME" EDA_ROOT="$ROOT" EDA_LOG_DIR="$TMP_ROOT/auto-logs" "$ROOT/bin/eda-run" --dry-run --module fake/wrongapp spectre input.scs 2>&1)
assert_eq "1" "$?" "autoload: wrong app exit"
assert_contains "set EDA_APP=vcs, expected spectre" "$auto_out" "autoload: wrong app message"

auto_out=$(env -i PATH="$AUTO_BIN:/usr/bin:/bin" MODULESHOME="$AUTO_MODHOME" EDA_ROOT="$ROOT" EDA_LOG_DIR="$TMP_ROOT/auto-logs" "$ROOT/bin/eda-run" --dry-run --module '../x' spectre input.scs 2>&1)
assert_eq "2" "$?" "autoload: invalid module exit"
assert_contains "Invalid module name" "$auto_out" "autoload: invalid module message"

rm -f "$AUTO_CMD"
int_auto_out=$(env -i PATH="$AUTO_BIN:/usr/bin:/bin" MODULESHOME="$AUTO_MODHOME" EDA_ROOT="$ROOT" "$ROOT/bin/eda-interactive" -- spectre input.scs 2>&1)
assert_eq "0" "$?" "autoload: interactive exit"
assert_contains "Module: cadence/spectre/20.10.073-isr1 (auto-loaded)" "$int_auto_out" "autoload: interactive module line"
assert_contains "Command: $AUTO_MODBIN/spectre" "$int_auto_out" "autoload: interactive command path"
assert_contains "-app spectre" "$int_auto_out" "autoload: interactive app profile"
assert_eq "$AUTO_MODBIN/spectre" "$(cat "$AUTO_CMD" 2>/dev/null)" "autoload: interactive bsub env"

rm -f "$AUTO_CMD"
int_shell_auto=$(env -i PATH="$AUTO_BIN:/usr/bin:/bin" MODULESHOME="$AUTO_MODHOME" EDA_ROOT="$ROOT" "$ROOT/bin/eda-interactive" --module cadence/spectre/20.10.073-isr1 2>&1)
assert_eq "0" "$?" "autoload: interactive shell --module exit"
assert_contains "Module: cadence/spectre/20.10.073-isr1 (selected)" "$int_shell_auto" "autoload: interactive shell module line"
assert_contains "-Is" "$int_shell_auto" "autoload: interactive shell -Is"
assert_eq "$AUTO_MODBIN/spectre" "$(cat "$AUTO_CMD" 2>/dev/null)" "autoload: interactive shell bsub env"

# eda-apps 显示默认 module 与当前命令状态（不解析 module list）
APPS_BIN="$TMP_ROOT/apps-bin"
mkdir -p "$APPS_BIN"
printf '#!/bin/sh\nexit 0\n' > "$APPS_BIN/spectre"
chmod +x "$APPS_BIN/spectre"
apps_out=$(env -i PATH="$APPS_BIN:/usr/bin:/bin" MODULESHOME="$AUTO_MODHOME" EDA_ROOT="$ROOT" "$ROOT/bin/eda-apps" 2>&1)
assert_eq "0" "$?" "apps: exit"
assert_contains "cadence/spectre/20.10.073-isr1" "$apps_out" "apps: spectre default module"
assert_contains "$APPS_BIN/spectre" "$apps_out" "apps: loaded command path"
assert_contains "synopsys/vcs/t-2022.06" "$apps_out" "apps: vcs default module"
assert_contains "not in PATH (auto-load)" "$apps_out" "apps: unloaded app status"
assert_contains "FAKE_AVAIL: avail cadence synopsys mentor atec" "$apps_out" "apps: module avail still runs"

# eda_run_bsub 审计 app 字段清洗：竖线/换行不得破坏 8 字段格式
mkdir -p "$TMP_ROOT/appsan-logs"
cat > "$TMP_ROOT/func-bin/bsub" <<'EOF'
#!/bin/sh
echo "Job <7777> is submitted to queue <normal>."
EOF
chmod +x "$TMP_ROOT/func-bin/bsub"
appsan_out=$(EDA_ROOT="$ROOT" PATH="$TMP_ROOT/func-bin:$PATH" sh -c '
    . "$EDA_ROOT/lib/common.sh"
    eda_run_bsub "$1" "x|y" 8 default "echo hi" "$2" bsub
' sh "$TMP_ROOT/appsan-logs" "$TMP_ROOT" 2>&1)
assert_contains "eda-log -f 7777" "$appsan_out" "eda_run_bsub: app sanitize still extracts jobid"
if awk -F'|' 'NF==8 && $4=="x y" { found=1 } END { exit !found }' "$TMP_ROOT/appsan-logs/.eda-submit.log"; then
    pass "eda_run_bsub: audit app pipe sanitized"
else
    fail "eda_run_bsub: audit app pipe sanitized"
fi

# 20. eda-log 本地命中时不查 LSF
mkdir -p "$TMP_ROOT/logtest2"
printf 'local-hit\n' > "$TMP_ROOT/logtest2/job.54321.out"
TMP_ROOT_MARKER="$TMP_ROOT"
export TMP_ROOT_MARKER
cat > "$FAKEBIN/bjobs" <<'EOF'
#!/bin/sh
echo CALLED > "$TMP_ROOT_MARKER/bjobs_called"
echo "DONE"
EOF
chmod +x "$FAKEBIN/bjobs"
local_out=$(EDA_ROOT="$ROOT" PATH="$FAKEBIN:/usr/bin:/bin" "$ROOT/bin/eda-log" -d "$TMP_ROOT/logtest2" 54321 2>&1)
assert_eq "local-hit" "$local_out" "eda-log: local hit content"
if [ -e "$TMP_ROOT/bjobs_called" ]; then
    fail "eda-log: local hit skips bjobs RPC"
else
    pass "eda-log: local hit skips bjobs RPC"
fi
rm -f "$TMP_ROOT/bjobs_called"

# 本地命中 + -f：快速路径不得吞掉 follow，仍优先走 bpeek
cat > "$FAKEBIN/bjobs" <<'EOF'
#!/bin/sh
echo "RUN"
EOF
cat > "$FAKEBIN/bpeek" <<'EOF'
#!/bin/sh
echo CALLED > "$TMP_ROOT_MARKER/bpeek_called"
echo "PEEK-OUTPUT"
EOF
chmod +x "$FAKEBIN/bjobs" "$FAKEBIN/bpeek"
follow_out=$(EDA_ROOT="$ROOT" PATH="$FAKEBIN:/usr/bin:/bin" "$ROOT/bin/eda-log" -f -d "$TMP_ROOT/logtest2" 54321 2>&1)
follow_rc=$?
assert_eq "0" "$follow_rc" "eda-log: -f local hit bpeek exit"
assert_eq "PEEK-OUTPUT" "$follow_out" "eda-log: -f local hit bpeek output"
if [ -e "$TMP_ROOT/bpeek_called" ]; then
    pass "eda-log: -f local hit keeps bpeek"
else
    fail "eda-log: -f local hit keeps bpeek"
fi
rm -f "$TMP_ROOT/bpeek_called"

# 清理本节创建的 fake 命令与导出变量，避免影响后续追加用例
rm -f "$FAKEBIN/bjobs" "$FAKEBIN/bpeek"
unset TMP_ROOT_MARKER

# 20.1 eda-log 支持 Virtuoso/ADE DP 日志（adp_*.stdout/.stderr）
mkdir -p "$TMP_ROOT/adetest"
printf 'ade-stdout\n' > "$TMP_ROOT/adetest/adp_fanyu_job001_123_0.stdout"
printf 'ade-stderr\n' > "$TMP_ROOT/adetest/adp_fanyu_job001_123_0.stderr"
cat > "$FAKEBIN/bjobs" <<'EOF'
#!/bin/sh
for a in "$@"; do
    if [ "$a" = "job_name" ]; then
        echo "job001"
        exit 0
    fi
done
echo "DONE"
EOF
chmod +x "$FAKEBIN/bjobs"
ade_out=$(EDA_ROOT="$ROOT" PATH="$FAKEBIN:/usr/bin:/bin" "$ROOT/bin/eda-log" -d "$TMP_ROOT/adetest" 55555 2>&1)
assert_eq "ade-stdout" "$ade_out" "eda-log: ADE stdout by job name match"
ade_err=$(EDA_ROOT="$ROOT" PATH="$FAKEBIN:/usr/bin:/bin" "$ROOT/bin/eda-log" -e -d "$TMP_ROOT/adetest" 55555 2>&1)
assert_eq "ade-stderr" "$ade_err" "eda-log: ADE stderr option"
ade_name=$(EDA_ROOT="$ROOT" PATH=/usr/bin:/bin "$ROOT/bin/eda-log" --job-name job001 -d "$TMP_ROOT/adetest" 55555 2>&1)
assert_eq "ade-stdout" "$ade_name" "eda-log: ADE --job-name override"

mkdir -p "$TMP_ROOT/adehome"
printf 'state-stdout\n' > "$TMP_ROOT/adp_state.out"
printf 'state-stderr\n' > "$TMP_ROOT/adp_state.err"
cat > "$TMP_ROOT/adehome/.adpState" <<EOF
__179 (nil finishTime 180 lbsId "77777" outFile "$TMP_ROOT/adp_state.out" errFile "$TMP_ROOT/adp_state.err" name job)
EOF
state_out=$(HOME="$TMP_ROOT/adehome" EDA_ROOT="$ROOT" PATH=/usr/bin:/bin "$ROOT/bin/eda-log" 77777 2>&1)
assert_eq "state-stdout" "$state_out" "eda-log: ADE .adpState stdout lookup"
state_err=$(HOME="$TMP_ROOT/adehome" EDA_ROOT="$ROOT" PATH=/usr/bin:/bin "$ROOT/bin/eda-log" -e 77777 2>&1)
assert_eq "state-stderr" "$state_err" "eda-log: ADE .adpState stderr lookup"
rm -f "$FAKEBIN/bjobs"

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

# LSF profile 未配置（virtuoso 无 EDA_LSF_APP）：即使 bapp 存在也只指路
res_none=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=unknownapp "$ROOT/bin/eda-resources")
assert_contains "Managed by LSF profile '<none>'" "$res_none" "memory: no profile pointer"
case "$res_none" in *"live from bapp"*) fail "memory: no profile skips live" ;; *) pass "memory: no profile skips live" ;; esac

# bapp 存在但 profile 未定义：指路
cat > "$FAKEBIN/bapp" <<'EOF'
#!/bin/sh
echo "No application profiles found."
exit 0
EOF
chmod +x "$FAKEBIN/bapp"
res_noprof=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=spectre "$ROOT/bin/eda-resources")
assert_contains "bapp -l spectre" "$res_noprof" "memory: pointer when profile undefined"
case "$res_noprof" in *"live from bapp"*) fail "memory: undefined profile skips live" ;; *) pass "memory: undefined profile skips live" ;; esac

# RES_REQ 等号形态可解析
cat > "$FAKEBIN/bapp" <<'EOF'
#!/bin/sh
if [ "$1" = "-l" ] && [ "$2" = "spectre" ]; then
    echo "Application Name: spectre"
    echo "RES_REQ = rusage[mem=4000]"
    exit 0
fi
echo "No application profiles found."
exit 0
EOF
chmod +x "$FAKEBIN/bapp"
res_eq=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=spectre "$ROOT/bin/eda-resources")
assert_contains "rusage[mem=4000]" "$res_eq" "memory: RES_REQ equals form parsed"

# 名称归属守卫：bapp 对 spectre 返回 spectre_highmem 内容时不得张冠李戴
cat > "$FAKEBIN/bapp" <<'EOF'
#!/bin/sh
if [ "$1" = "-l" ] && [ "$2" = "spectre" ]; then
    echo "Application Name: spectre_highmem"
    echo "RES_REQ: rusage[mem=8000]"
    exit 0
fi
echo "No application profiles found."
exit 0
EOF
chmod +x "$FAKEBIN/bapp"
res_guard=$(PATH="$FAKEBIN:$PATH" EDA_ROOT="$ROOT" EDA_APP=spectre "$ROOT/bin/eda-resources")
case "$res_guard" in *"live from bapp"*) fail "memory: profile guard rejects foreign profile" ;; *) pass "memory: profile guard rejects foreign profile" ;; esac
case "$res_guard" in *"8000"*) fail "memory: profile guard hides foreign value" ;; *) pass "memory: profile guard hides foreign value" ;; esac
assert_contains "bapp -l spectre" "$res_guard" "memory: profile guard pointer fallback"

# 提示变量不得回归到 apps.d 配置
if grep -q EDA_DEFAULT_MEM "$ROOT"/etc/apps.d/*.conf 2>/dev/null; then
    fail "memory: EDA_DEFAULT_MEM absent from apps.d"
else
    pass "memory: EDA_DEFAULT_MEM absent from apps.d"
fi

rm -f "$FAKEBIN/bapp"

# 22. site 层：env 守卫 source + eda/base 尊重 EDA_ROOT
mkdir -p "$TMP_ROOT/site-root/site"
printf 'export SITE_TEST_VAR=site-ok\n' > "$TMP_ROOT/site-root/site/env.sh"
site_out=$(EDA_ROOT="$TMP_ROOT/site-root" sh -c '. "$1/etc/profile.d/eda.sh"; printf "%s" "${SITE_TEST_VAR:-}"' sh "$ROOT")
assert_eq "site-ok" "$site_out" "site: env.sh sourced when present"

# 缺失 env.sh 时不得产生任何 stderr（不以 2>/dev/null 掩蔽）
no_site_err="$TMP_ROOT/no-site.err"
no_site_out=$(EDA_ROOT="$TMP_ROOT/empty-root" sh -c '. "$1/etc/profile.d/eda.sh"; echo rc=$?' sh "$ROOT" 2>"$no_site_err")
assert_contains "rc=0" "$no_site_out" "site: absent env.sh is harmless"
assert_eq "" "$(cat "$no_site_err")" "site: absent env.sh has no stderr"

# csh 侧：env.csh 守卫 source + 缺失时零影响
if command -v csh >/dev/null 2>&1; then
    mkdir -p "$TMP_ROOT/csh-site-root/site"
    printf 'setenv SITE_CSH_VAR site-csh-ok\n' > "$TMP_ROOT/csh-site-root/site/env.csh"
    csh_site_out=$(csh -f <<EOF
setenv EDA_ROOT "$TMP_ROOT/csh-site-root"
source "$ROOT/etc/profile.d/eda.csh"
echo "\$SITE_CSH_VAR"
EOF
)
    assert_eq "site-csh-ok" "$csh_site_out" "site: env.csh sourced when present (csh)"

    csh_absent_err="$TMP_ROOT/csh-absent.err"
    csh_absent_out=$(csh -f <<EOF 2>"$csh_absent_err"
setenv EDA_ROOT "$TMP_ROOT/empty-root"
source "$ROOT/etc/profile.d/eda.csh"
echo "rc=\$status"
EOF
)
    assert_contains "rc=0" "$csh_absent_out" "site: absent env.csh is harmless (csh)"
    assert_eq "" "$(cat "$csh_absent_err")" "site: absent env.csh has no stderr (csh)"
else
    echo "SKIP: csh not found (site csh checks)"
fi

# 守卫路径边界：后缀诱饵不得被误判为已存在条目
decoy_mp=/opt/shared/eda/site/modulefiles
decoy_expected="/shared/eda/site/modulefiles:/shared/eda/modulefiles:$decoy_mp"
sh_decoy_out=$(MODULEPATH="$decoy_mp" EDA_ROOT=/shared/eda sh -c '. "$1/etc/profile.d/eda.sh"; printf "%s" "$MODULEPATH"' sh "$ROOT")
assert_eq "$decoy_expected" "$sh_decoy_out" "profile.d: sh site guard ignores suffix decoy"
if command -v csh >/dev/null 2>&1; then
    csh_decoy_out=$(csh -f <<EOF
setenv EDA_ROOT /shared/eda
setenv MODULEPATH "$decoy_mp"
source "$ROOT/etc/profile.d/eda.csh"
echo "\$MODULEPATH"
EOF
)
    assert_eq "$decoy_expected" "$csh_decoy_out" "profile.d: csh site guard ignores suffix decoy"
else
    echo "SKIP: csh not found (decoy guard check)"
fi

# 包层后缀诱饵：/opt/shared/eda/modulefiles 不得被误判为已包含包路径
pkg_decoy=/opt/shared/eda/modulefiles
pkg_decoy_expected="/shared/eda/site/modulefiles:/shared/eda/modulefiles:$pkg_decoy"
sh_pkg_decoy_out=$(MODULEPATH="$pkg_decoy" EDA_ROOT=/shared/eda sh -c '. "$1/etc/profile.d/eda.sh"; printf "%s" "$MODULEPATH"' sh "$ROOT")
assert_eq "$pkg_decoy_expected" "$sh_pkg_decoy_out" "profile.d: sh package guard ignores suffix decoy"
if command -v csh >/dev/null 2>&1; then
    csh_pkg_decoy_out=$(csh -f <<EOF
setenv EDA_ROOT /shared/eda
setenv MODULEPATH "$pkg_decoy"
source "$ROOT/etc/profile.d/eda.csh"
echo "\$MODULEPATH"
EOF
)
    assert_eq "$pkg_decoy_expected" "$csh_pkg_decoy_out" "profile.d: csh package guard ignores suffix decoy"
else
    echo "SKIP: csh not found (package decoy guard check)"
fi

# eda/base 行为级测试：stub module 命令后 source，验证前缀与覆盖语义
if command -v tclsh >/dev/null 2>&1; then
    base_harness="$TMP_ROOT/base_harness.tcl"
    cat > "$base_harness" <<'EOF'
proc module-whatis {args} {}
proc module {args} {}
proc conflict {args} {}
proc prepend-path {var val} { puts "PREPEND $var=$val" }
proc setenv {var val} {
    puts "SETENV $var=$val"
    set ::env($var) $val
}
source [lindex $argv 0]
foreach v {EDA_ROOT EDA_CONFIG EDA_SOFTWARE_ROOT} {
    if { [info exists ::env($v)] } {
        puts "ENV $v=$::env($v)"
    }
}
EOF

    # a) 自定义前缀完整流转
    base_custom=$(EDA_ROOT=/custom/pfx env -u EDA_CONFIG -u EDA_SOFTWARE_ROOT tclsh "$base_harness" "$ROOT/modulefiles/eda/base")
    assert_contains "PREPEND PATH=/custom/pfx/bin" "$base_custom" "eda/base: custom prefix PATH"
    assert_contains "ENV EDA_ROOT=/custom/pfx" "$base_custom" "eda/base: custom prefix EDA_ROOT"
    assert_contains "ENV EDA_CONFIG=/custom/pfx/etc/eda.conf" "$base_custom" "eda/base: custom prefix EDA_CONFIG"
    assert_contains "ENV EDA_SOFTWARE_ROOT=/shared/cad" "$base_custom" "eda/base: shared software root"

    # b) 未设置 EDA_ROOT → /shared/eda
    base_default=$(env -u EDA_ROOT -u EDA_CONFIG -u EDA_SOFTWARE_ROOT tclsh "$base_harness" "$ROOT/modulefiles/eda/base")
    assert_contains "PREPEND PATH=/shared/eda/bin" "$base_default" "eda/base: default prefix PATH"
    assert_contains "ENV EDA_ROOT=/shared/eda" "$base_default" "eda/base: default prefix EDA_ROOT"
    assert_contains "ENV EDA_CONFIG=/shared/eda/etc/eda.conf" "$base_default" "eda/base: default prefix EDA_CONFIG"
    assert_contains "ENV EDA_SOFTWARE_ROOT=/shared/cad" "$base_default" "eda/base: default shared software root"

    # c) 预置 EDA_SOFTWARE_ROOT 不被覆盖
    base_presw=$(EDA_ROOT=/custom/pfx EDA_SOFTWARE_ROOT=/opt/sw env -u EDA_CONFIG tclsh "$base_harness" "$ROOT/modulefiles/eda/base")
    assert_contains "ENV EDA_SOFTWARE_ROOT=/opt/sw" "$base_presw" "eda/base: preset software root preserved"
    case "$base_presw" in
        *"SETENV EDA_SOFTWARE_ROOT"*) fail "eda/base: preset software root not overwritten" ;;
        *) pass "eda/base: preset software root not overwritten" ;;
    esac

    # EDA_ROOT 为空串 → 回退默认前缀
    base_empty=$(EDA_ROOT= env -u EDA_CONFIG -u EDA_SOFTWARE_ROOT tclsh "$base_harness" "$ROOT/modulefiles/eda/base")
    assert_contains "PREPEND PATH=/shared/eda/bin" "$base_empty" "eda/base: empty EDA_ROOT falls back to PATH"
    assert_contains "ENV EDA_ROOT=/shared/eda" "$base_empty" "eda/base: empty EDA_ROOT falls back to root"

    # 预置 EDA_CONFIG 不被覆盖
    base_prescfg=$(EDA_ROOT=/custom/pfx EDA_CONFIG=/custom/cfg.conf env -u EDA_SOFTWARE_ROOT tclsh "$base_harness" "$ROOT/modulefiles/eda/base")
    assert_contains "ENV EDA_CONFIG=/custom/cfg.conf" "$base_prescfg" "eda/base: preset EDA_CONFIG preserved"
    case "$base_prescfg" in
        *"SETENV EDA_CONFIG"*) fail "eda/base: preset EDA_CONFIG not overwritten" ;;
        *) pass "eda/base: preset EDA_CONFIG not overwritten" ;;
    esac

    # eda/base 不再包含 Cadence 专用变量
    case "$base_default" in
        *"CDS_AUTO_64BIT"*|*"CLS_CDSD_COMPATIBILITY_LOCKING"*|*"DD_DONT_DO_OS_LOCKS"*|*"CDS_LSF_MODE"*)
            fail "eda/base: no vendor-specific CDS env" ;;
        *) pass "eda/base: no vendor-specific CDS env" ;;
    esac

    # Cadence 厂商环境模块
    vendor_out=$(tclsh "$base_harness" "$ROOT/modulefiles/eda/vendor/cadence")
    assert_contains "SETENV CDS_AUTO_64BIT=ALL" "$vendor_out" "eda/vendor/cadence: auto 64bit"
    assert_contains "SETENV CDS_LOG_VERSION=pid" "$vendor_out" "eda/vendor/cadence: log version"
    assert_contains "SETENV CLS_CDSD_COMPATIBILITY_LOCKING=NO" "$vendor_out" "eda/vendor/cadence: compatibility locking"
    assert_contains "SETENV DD_DONT_DO_OS_LOCKS=SET" "$vendor_out" "eda/vendor/cadence: os locks"
    vendor_lic_preset=$(LM_LICENSE_FILE=custom@lic tclsh "$base_harness" "$ROOT/modulefiles/eda/vendor/cadence")
    case "$vendor_lic_preset" in
        *"SETENV LM_LICENSE_FILE"*) fail "eda/vendor/cadence: preset license preserved" ;;
        *) pass "eda/vendor/cadence: preset license preserved" ;;
    esac

    # Virtuoso 专属 LSF 提交变量
    virt_out=$(EDA_ROOT=/shared/eda EDA_SOFTWARE_ROOT=/opt/sw tclsh "$base_harness" "$ROOT/modulefiles/cadence/virtuoso/ic06.18.140")
    assert_contains "SETENV LBS_BASE_SYSTEM=LBS_LSF" "$virt_out" "virtuoso: LSF DP base system"
    assert_contains "SETENV CDS_SITE=/shared/eda/site/cadence" "$virt_out" "virtuoso: site setup dir"
    assert_contains "SETENV CDS_LOAD_ENV=CSF" "$virt_out" "virtuoso: CSF lookup"
    assert_contains "module load cadence/spectre/20.10.073-isr1" "$(cat "$ROOT/modulefiles/cadence/virtuoso/ic06.18.140")" "virtuoso: auto-loads default spectre"
    assert_contains "asimenv.startup hostMode string \"distributed\"" "$(cat "$ROOT/site/cadence/cdssetup/.cdsenv")" "virtuoso: ADE distributed default"
    assert_contains "asimenv.distributed autoJobSubmit boolean t" "$(cat "$ROOT/site/cadence/cdssetup/.cdsenv")" "virtuoso: ADE auto submit default"
    assert_contains "asimenv.distributed queueName string \"normal\"" "$(cat "$ROOT/site/cadence/cdssetup/.cdsenv")" "virtuoso: ADE LSF queue default"
else
    echo "SKIP: tclsh not found (eda/base checks)"
fi

# 软件 modulefile 的 EDA_SOFTWARE_ROOT 回退：未设置时跟随 EDA_ROOT
if command -v tclsh >/dev/null 2>&1; then
    sw_harness="$TMP_ROOT/sw_harness.tcl"
    cat > "$sw_harness" <<'EOF'
proc module-whatis {args} {}
proc module {args} {}
proc prepend-path {var val} {}
proc setenv {var val} { puts "SETENV $var=$val" }
source [lindex $argv 0]
EOF
    for spec in "cadence/spectre/23.1:CADENCE_HOME" \
                "synopsys/vcs/2024.09:SYNOPSYS_HOME" \
                "synopsys/verdi/2024.09:SYNOPSYS_HOME"; do
        _mod=${spec%%:*}
        _var=${spec##*:}
        _out=$(EDA_SOFTWARE_ROOT=/opt/sw tclsh "$sw_harness" "$ROOT/modulefiles/$_mod")
        assert_contains "SETENV $_var=/opt/sw/" "$_out" "modulefile: $_mod software root override"
        _out=$(EDA_ROOT=/custom/pfx env -u EDA_SOFTWARE_ROOT tclsh "$sw_harness" "$ROOT/modulefiles/$_mod")
        assert_contains "SETENV $_var=/shared/cad/" "$_out" "modulefile: $_mod software root ignores EDA_ROOT"
        _out=$(env -u EDA_ROOT -u EDA_SOFTWARE_ROOT tclsh "$sw_harness" "$ROOT/modulefiles/$_mod")
        assert_contains "SETENV $_var=/shared/cad/" "$_out" "modulefile: $_mod software root fallback"
    done
else
    echo "SKIP: tclsh not found (software modulefile checks)"
fi

# 23. install.sh 失败检测 / 整体替换 / site 骨架 / etc/lsf
# 不可写 prefix → 非零退出且无「安装完成」
mkdir -p "$TMP_ROOT/ro-prefix"
chmod 555 "$TMP_ROOT/ro-prefix"
inst_fail_out=$("$ROOT/install.sh" --prefix "$TMP_ROOT/ro-prefix/sub" package 2>&1)
inst_fail_rc=$?
chmod 755 "$TMP_ROOT/ro-prefix"
if [ "$(id -u)" -eq 0 ]; then
    echo "SKIP: root 下不可写目录用例无意义"
else
    assert_eq "1" "$inst_fail_rc" "install: failure exit code"
    case "$inst_fail_out" in
        *"安装完成"*) fail "install: no false success" ;;
        *) pass "install: no false success" ;;
    esac
fi

# 非法 PREFIX：必须在任何写入前以 rc 2 拒绝，且不打印完成信息
inst_reject() {
    label=$1
    bad_prefix=$2
    # 加 --dry-run：校验先于 dry-run 分支，rc 2 不受影响；防止校验回归时以 root 运行造成破坏
    out=$(cd "$TMP_ROOT" && "$ROOT/install.sh" --dry-run --prefix "$bad_prefix" package 2>&1)
    rc=$?
    assert_eq "2" "$rc" "install: reject $label"
    case "$out" in
        *"安装完成"*) fail "install: reject $label (no false success)" ;;
        *) pass "install: reject $label (no false success)" ;;
    esac
}
inst_reject "duplicate slashes" "//"
inst_reject "dot component" "/./"
inst_reject "parent component" "/tmp/.."
inst_reject "relative path" "relative-prefix"
inst_reject "dash-prefixed value" "-rf"
# $PWD 在进入子目录后展开，避免 RED 阶段误操作仓库
pwd_dot_out=$(cd "$TMP_ROOT" && "$ROOT/install.sh" --dry-run --prefix "$PWD/." package 2>&1)
pwd_dot_rc=$?
assert_eq "2" "$pwd_dot_rc" "install: reject PWD dot"
case "$pwd_dot_out" in
    *"安装完成"*) fail "install: reject PWD dot (no false success)" ;;
    *) pass "install: reject PWD dot (no false success)" ;;
esac

# 就地安装（含符号链接等价前缀）：规范化比较后跳过复制，包属目录不被删除
INPLACE_ROOT="$TMP_ROOT/repo-copy"
mkdir -p "$INPLACE_ROOT"
cp -a "$ROOT/bin" "$ROOT/lib" "$ROOT/modulefiles" "$ROOT/doc" "$ROOT/etc" "$ROOT/tests" "$ROOT/install.sh" "$INPLACE_ROOT/"
"$INPLACE_ROOT/install.sh" --prefix "$INPLACE_ROOT" package >/dev/null 2>&1
assert_eq "0" "$?" "install: in-place prefix exits 0"
if [ -f "$INPLACE_ROOT/bin/eda-run" ]; then pass "install: in-place package intact"; else fail "install: in-place package intact"; fi
# 就地安装同样需要创建 site 站点层骨架
if [ -d "$INPLACE_ROOT/site/modulefiles" ]; then pass "install: in-place site skeleton created"; else fail "install: in-place site skeleton created"; fi
ln -s "$INPLACE_ROOT" "$TMP_ROOT/repo-link"
"$INPLACE_ROOT/install.sh" --prefix "$TMP_ROOT/repo-link" package >/dev/null 2>&1
assert_eq "0" "$?" "install: symlink-equal prefix exits 0"
if [ -f "$INPLACE_ROOT/bin/eda-run" ]; then pass "install: symlink-equal package intact"; else fail "install: symlink-equal package intact"; fi

# tests 源缺失时，升级应清理已存在的包属 tests 目录
SRC_NO_TESTS="$TMP_ROOT/src-no-tests"
mkdir -p "$SRC_NO_TESTS"
cp -a "$ROOT/bin" "$ROOT/lib" "$ROOT/modulefiles" "$ROOT/doc" "$ROOT/etc" "$ROOT/install.sh" "$SRC_NO_TESTS/"
mkdir -p "$TMP_ROOT/inst-notests/tests"
touch "$TMP_ROOT/inst-notests/tests/stale"
"$SRC_NO_TESTS/install.sh" --prefix "$TMP_ROOT/inst-notests" package >/dev/null 2>&1
if [ -e "$TMP_ROOT/inst-notests/tests" ]; then
    fail "install: stale tests dir removed"
else
    pass "install: stale tests dir removed"
fi

# 整体替换清除残留 + site 骨架 + etc/lsf 落盘
INST_PREFIX="$TMP_ROOT/inst-full"
mkdir -p "$INST_PREFIX/bin"
touch "$INST_PREFIX/bin/eda-obsolete"
"$ROOT/install.sh" --prefix "$INST_PREFIX" package >/dev/null 2>&1
if [ -e "$INST_PREFIX/bin/eda-obsolete" ]; then
    fail "install: stale package file removed"
else
    pass "install: stale package file removed"
fi
if [ -d "$INST_PREFIX/site/modulefiles" ]; then pass "install: site skeleton created"; else fail "install: site skeleton created"; fi
if [ -f "$INST_PREFIX/etc/lsf/lsb.applications.eda" ]; then pass "install: lsf profiles shipped"; else fail "install: lsf profiles shipped"; fi
if [ -f "$INST_PREFIX/etc/completions/eda.bash" ]; then pass "install: completions shipped"; else fail "install: completions shipped"; fi
if [ -f "$INST_PREFIX/etc/completions/eda.tcsh" ] && [ -f "$INST_PREFIX/etc/completions/eda-complete.bash" ]; then pass "install: tcsh completions shipped"; else fail "install: tcsh completions shipped"; fi

# install: module 通常是 shell 函数，MODULESHOME 已导出时不应误报
INST_MODWARN="$TMP_ROOT/inst-modwarn"
modwarn_out=$(env -i PATH=/usr/bin:/bin MODULESHOME=/nonexistent "$ROOT/install.sh" --prefix "$INST_MODWARN" package 2>&1)
case "$modwarn_out" in
    *"WARNING: module command not found"*) fail "install: MODULESHOME suppresses module warning" ;;
    *) pass "install: MODULESHOME suppresses module warning" ;;
esac
modwarn_out=$(env -i PATH=/usr/bin:/bin MODULESHOME= "$ROOT/install.sh" --prefix "$INST_MODWARN" package 2>&1)
case "$modwarn_out" in
    *"WARNING: module command not found"*) pass "install: missing modules warns" ;;
    *) fail "install: missing modules warns" ;;
esac

# dry-run 只打印 rm，不实际删除
DRY_PREFIX="$TMP_ROOT/inst-dry"
mkdir -p "$DRY_PREFIX/bin"
touch "$DRY_PREFIX/bin/eda-obsolete"
inst_dry_out=$("$ROOT/install.sh" --dry-run --prefix "$DRY_PREFIX" package)
assert_contains "DRY-RUN: rm -rf -- $DRY_PREFIX/bin" "$inst_dry_out" "install: dry-run prints rm"
if [ -e "$DRY_PREFIX/bin/eda-obsolete" ]; then
    pass "install: dry-run keeps stale file"
else
    fail "install: dry-run keeps stale file"
fi

# site 内容与 etc/eda.conf 站点修改在重装后保留
echo keep > "$INST_PREFIX/site/modulefiles/keepfile"
printf '\n# site edit\n' >> "$INST_PREFIX/etc/eda.conf"
"$ROOT/install.sh" --prefix "$INST_PREFIX" package >/dev/null 2>&1
if [ -f "$INST_PREFIX/site/modulefiles/keepfile" ]; then pass "install: site content preserved"; else fail "install: site content preserved"; fi
case "$(cat "$INST_PREFIX/etc/eda.conf")" in
    *"# site edit"*) pass "install: etc/eda.conf site edit preserved" ;;
    *) fail "install: etc/eda.conf site edit preserved" ;;
esac

# 24. lsf-apps 幂等接入
LSF_FAKE="$TMP_ROOT/lsf-conf"
LSF_APP_FILE="$LSF_FAKE/lsbatch/cluster1/configdir/lsb.applications"
mkdir -p "$LSF_FAKE/lsbatch/cluster1/configdir"
printf '# stock template\n' > "$LSF_APP_FILE"
INC_LINE="#INCLUDE \"$INST_PREFIX/etc/lsf/lsb.applications.eda\""
cp "$LSF_APP_FILE" "$TMP_ROOT/stock-applications"
LSF_ENVDIR="$LSF_FAKE" "$ROOT/install.sh" --prefix "$INST_PREFIX" lsf-apps >/dev/null 2>&1
inc_rc=$?
assert_eq "0" "$inc_rc" "lsf-apps: first run succeeds"
inc_count=$(grep -cF "$INC_LINE" "$LSF_APP_FILE")
assert_eq "1" "$inc_count" "lsf-apps: include inserted once"
# #INCLUDE 必须位于文件顶部，原有本地配置保留在其后
assert_eq "$INC_LINE" "$(head -n 1 "$LSF_APP_FILE")" "lsf-apps: include at top"
assert_contains "# stock template" "$(cat "$LSF_APP_FILE")" "lsf-apps: stock content preserved"
# 备份保留原始内容
set -- "$LSF_FAKE"/lsbatch/cluster1/configdir/lsb.applications.bak.*
if [ -f "$1" ] && cmp -s "$1" "$TMP_ROOT/stock-applications"; then
    pass "lsf-apps: backup preserves original"
else
    fail "lsf-apps: backup preserves original"
fi
if [ -f "$1" ] && [ ! -L "$1" ]; then
    pass "lsf-apps: backup is regular file"
else
    fail "lsf-apps: backup is regular file"
fi
LSF_ENVDIR="$LSF_FAKE" "$ROOT/install.sh" --prefix "$INST_PREFIX" lsf-apps >/dev/null 2>&1
inc_count2=$(grep -cF "$INC_LINE" "$LSF_APP_FILE")
assert_eq "1" "$inc_count2" "lsf-apps: idempotent second run"
bak_count=$(ls "$LSF_FAKE/lsbatch/cluster1/configdir/" | grep -c "lsb.applications.bak")
if [ "$bak_count" -eq 1 ]; then pass "lsf-apps: backup created"; else fail "lsf-apps: backup created"; fi
# 已存在时明确提示跳过，且不再生成新备份
bak_count_before=$bak_count
skip_out=$(LSF_ENVDIR="$LSF_FAKE" "$ROOT/install.sh" --prefix "$INST_PREFIX" lsf-apps 2>&1)
assert_contains "已存在，跳过" "$skip_out" "lsf-apps: skip message"
bak_count_after=$(ls "$LSF_FAKE/lsbatch/cluster1/configdir/" | grep -c "lsb.applications.bak")
assert_eq "$bak_count_before" "$bak_count_after" "lsf-apps: skip leaves no new backup"

# 被注释的 #INCLUDE（##INCLUDE / # #INCLUDE）不算已安装，应插入生效指令
LSF_CMT="$TMP_ROOT/lsf-conf-comment"
LSF_CMT_FILE="$LSF_CMT/lsbatch/cluster1/configdir/lsb.applications"
mkdir -p "$LSF_CMT/lsbatch/cluster1/configdir"
printf '#%s\n# stock template\n' "$INC_LINE" > "$LSF_CMT_FILE"
cmt_out=$(LSF_ENVDIR="$LSF_CMT" "$ROOT/install.sh" --prefix "$INST_PREFIX" lsf-apps 2>&1)
assert_eq "0" "$?" "lsf-apps: commented include still installs"
assert_eq "$INC_LINE" "$(head -n 1 "$LSF_CMT_FILE")" "lsf-apps: commented include active line at top"
assert_contains "# stock template" "$(cat "$LSF_CMT_FILE")" "lsf-apps: commented include stock preserved"

LSF_CMT2="$TMP_ROOT/lsf-conf-comment2"
LSF_CMT2_FILE="$LSF_CMT2/lsbatch/cluster1/configdir/lsb.applications"
mkdir -p "$LSF_CMT2/lsbatch/cluster1/configdir"
printf '# #INCLUDE "/other/lsb.applications.eda"\n# stock\n' > "$LSF_CMT2_FILE"
cmt2_out=$(LSF_ENVDIR="$LSF_CMT2" "$ROOT/install.sh" --prefix "$INST_PREFIX" lsf-apps 2>&1)
assert_eq "0" "$?" "lsf-apps: commented other include not rejected"
assert_eq "$INC_LINE" "$(head -n 1 "$LSF_CMT2_FILE")" "lsf-apps: commented other include inserted"

# 重装保留目标文件 mode/owner：umask 077 下也不应退化为 600
LSF_PERM="$TMP_ROOT/lsf-conf-perm"
LSF_PERM_FILE="$LSF_PERM/lsbatch/cluster1/configdir/lsb.applications"
mkdir -p "$LSF_PERM/lsbatch/cluster1/configdir"
printf '# stock template\n' > "$LSF_PERM_FILE"
chmod 664 "$LSF_PERM_FILE"
(umask 077; LSF_ENVDIR="$LSF_PERM" "$ROOT/install.sh" --prefix "$INST_PREFIX" lsf-apps >/dev/null 2>&1)
perm_rc=$?
assert_eq "0" "$perm_rc" "lsf-apps: keep-perm run succeeds"
assert_eq "664" "$(stat -c '%a' "$LSF_PERM_FILE")" "lsf-apps: target mode preserved"

# 只读 444 目标：仍可插入并恢复原 mode（root 下权限语义不同，SKIP）
if [ "$(id -u)" -eq 0 ]; then
    echo "SKIP: root 下 444 目标用例无意义"
else
    LSF_ROTGT="$TMP_ROOT/lsf-conf-rotgt"
    LSF_ROTGT_FILE="$LSF_ROTGT/lsbatch/cluster1/configdir/lsb.applications"
    mkdir -p "$LSF_ROTGT/lsbatch/cluster1/configdir"
    printf '# stock template\n' > "$LSF_ROTGT_FILE"
    chmod 444 "$LSF_ROTGT_FILE"
    rotgt_out=$(LSF_ENVDIR="$LSF_ROTGT" "$ROOT/install.sh" --prefix "$INST_PREFIX" lsf-apps 2>&1)
    rotgt_rc=$?
    assert_eq "0" "$rotgt_rc" "lsf-apps: read-only target succeeds"
    assert_eq "$INC_LINE" "$(head -n 1 "$LSF_ROTGT_FILE")" "lsf-apps: read-only target include at top"
    assert_eq "444" "$(stat -c '%a' "$LSF_ROTGT_FILE")" "lsf-apps: read-only target mode restored"
    chmod 644 "$LSF_ROTGT_FILE"
fi

# LSF_ENVDIR 缺失 → 报错
noenv_out=$(env -u LSF_ENVDIR "$ROOT/install.sh" --prefix "$INST_PREFIX" lsf-apps 2>&1)
noenv_rc=$?
assert_eq "1" "$noenv_rc" "lsf-apps: missing LSF_ENVDIR fails"
assert_contains "LSF_ENVDIR" "$noenv_out" "lsf-apps: missing LSF_ENVDIR message"

# dry-run 只打印计划，不修改 LSF 配置
LSF_DRY="$TMP_ROOT/lsf-conf-dry"
LSF_DRY_FILE="$LSF_DRY/lsbatch/cluster1/configdir/lsb.applications"
mkdir -p "$LSF_DRY/lsbatch/cluster1/configdir"
printf '# stock template\n' > "$LSF_DRY_FILE"
dry_lsf_out=$(LSF_ENVDIR="$LSF_DRY" "$ROOT/install.sh" --prefix "$INST_PREFIX" --dry-run lsf-apps 2>&1)
assert_contains "DRY-RUN: backup and prepend INCLUDE" "$dry_lsf_out" "lsf-apps: dry-run prints plan"
if grep -qF "$INC_LINE" "$LSF_DRY_FILE"; then
    fail "lsf-apps: dry-run does not modify"
else
    pass "lsf-apps: dry-run does not modify"
fi

# lsb.applications 缺失时创建仅含 #INCLUDE 的文件，权限固定 644（不受 umask 影响）
LSF_MISS="$TMP_ROOT/lsf-conf-miss"
LSF_MISS_FILE="$LSF_MISS/lsbatch/cluster1/configdir/lsb.applications"
mkdir -p "$LSF_MISS/lsbatch/cluster1/configdir"
(umask 077; LSF_ENVDIR="$LSF_MISS" "$ROOT/install.sh" --prefix "$INST_PREFIX" lsf-apps >/dev/null 2>&1)
assert_eq "0" "$?" "lsf-apps: missing applications file succeeds"
assert_eq "$INC_LINE" "$(cat "$LSF_MISS_FILE")" "lsf-apps: missing applications file created"
assert_eq "644" "$(stat -c '%a' "$LSF_MISS_FILE")" "lsf-apps: new file mode 644"

# 多集群目录 → 拒绝并要求人工处理
LSF_MULTI="$TMP_ROOT/lsf-conf-multi"
mkdir -p "$LSF_MULTI/lsbatch/cluster1/configdir" "$LSF_MULTI/lsbatch/cluster2/configdir"
multi_out=$(LSF_ENVDIR="$LSF_MULTI" "$ROOT/install.sh" --prefix "$INST_PREFIX" lsf-apps 2>&1)
multi_rc=$?
assert_eq "1" "$multi_rc" "lsf-apps: multiple clusters fail"
assert_contains "Handle multiple clusters manually" "$multi_out" "lsf-apps: multiple clusters message"

# 无集群目录 → 明确提示未找到
LSF_NONE="$TMP_ROOT/lsf-conf-none"
mkdir -p "$LSF_NONE/lsbatch"
none_out=$(LSF_ENVDIR="$LSF_NONE" "$ROOT/install.sh" --prefix "$INST_PREFIX" lsf-apps 2>&1)
none_rc=$?
assert_eq "1" "$none_rc" "lsf-apps: no cluster fails"
assert_contains "No cluster configdir found under" "$none_out" "lsf-apps: no cluster message"

# 已存在异路径 include → 拒绝，避免重复定义
LSF_OTHER="$TMP_ROOT/lsf-conf-other"
LSF_OTHER_FILE="$LSF_OTHER/lsbatch/cluster1/configdir/lsb.applications"
mkdir -p "$LSF_OTHER/lsbatch/cluster1/configdir"
printf '#INCLUDE "/other/path/lsb.applications.eda"\n# stock template\n' > "$LSF_OTHER_FILE"
cp "$LSF_OTHER_FILE" "$TMP_ROOT/stock-applications-other"
other_out=$(LSF_ENVDIR="$LSF_OTHER" "$ROOT/install.sh" --prefix "$INST_PREFIX" lsf-apps 2>&1)
other_rc=$?
assert_eq "1" "$other_rc" "lsf-apps: other-path include fails"
assert_contains "different lsb.applications.eda path" "$other_out" "lsf-apps: other-path include message"
if cmp -s "$LSF_OTHER_FILE" "$TMP_ROOT/stock-applications-other"; then
    pass "lsf-apps: other-path file unchanged"
else
    fail "lsf-apps: other-path file unchanged"
fi
other_line_count=$(grep -cF "$INC_LINE" "$LSF_OTHER_FILE")
assert_eq "0" "$other_line_count" "lsf-apps: other-path no second include"

# 小写 include 与 tab 分隔的异路径变体也必须识别
LSF_LC="$TMP_ROOT/lsf-conf-lc"
LSF_LC_FILE="$LSF_LC/lsbatch/cluster1/configdir/lsb.applications"
mkdir -p "$LSF_LC/lsbatch/cluster1/configdir"
printf '#include "/other/path/lsb.applications.eda"\n# stock template\n' > "$LSF_LC_FILE"
lc_out=$(LSF_ENVDIR="$LSF_LC" "$ROOT/install.sh" --prefix "$INST_PREFIX" lsf-apps 2>&1)
lc_rc=$?
assert_eq "1" "$lc_rc" "lsf-apps: lowercase include fails"
assert_eq "0" "$(grep -cF "$INC_LINE" "$LSF_LC_FILE")" "lsf-apps: lowercase include no second"

LSF_TAB="$TMP_ROOT/lsf-conf-tab"
LSF_TAB_FILE="$LSF_TAB/lsbatch/cluster1/configdir/lsb.applications"
mkdir -p "$LSF_TAB/lsbatch/cluster1/configdir"
printf '#INCLUDE\t"/other/path/lsb.applications.eda"\n# stock template\n' > "$LSF_TAB_FILE"
tab_out=$(LSF_ENVDIR="$LSF_TAB" "$ROOT/install.sh" --prefix "$INST_PREFIX" lsf-apps 2>&1)
tab_rc=$?
assert_eq "1" "$tab_rc" "lsf-apps: tab-separated include fails"
assert_eq "0" "$(grep -cF "$INC_LINE" "$LSF_TAB_FILE")" "lsf-apps: tab-separated no second"

# 不可写 configdir → 拒绝（root 下无意义）
if [ "$(id -u)" -eq 0 ]; then
    echo "SKIP: root 下不可写 configdir 用例无意义"
else
    LSF_RO="$TMP_ROOT/lsf-conf-ro"
    mkdir -p "$LSF_RO/lsbatch/cluster1/configdir"
    chmod 555 "$LSF_RO/lsbatch/cluster1/configdir"
    ro_out=$(LSF_ENVDIR="$LSF_RO" "$ROOT/install.sh" --prefix "$INST_PREFIX" lsf-apps 2>&1)
    ro_rc=$?
    chmod 755 "$LSF_RO/lsbatch/cluster1/configdir"
    assert_eq "1" "$ro_rc" "lsf-apps: unwritable configdir fails"
    assert_contains "not writable" "$ro_out" "lsf-apps: unwritable configdir message"
fi

# 陈旧只读 .new 与指向哨兵的 .new 符号链接：均被忽略，目标正确且不触碰旧文件
if [ "$(id -u)" -eq 0 ]; then
    echo "SKIP: root 下只读 .new 用例无意义"
else
    LSF_STALE="$TMP_ROOT/lsf-conf-stale"
    STALE_DIR="$LSF_STALE/lsbatch/cluster1/configdir"
    mkdir -p "$STALE_DIR"
    printf '# stock template\n' > "$STALE_DIR/lsb.applications"
    printf 'STALE NEW CONTENT\n' > "$STALE_DIR/lsb.applications.new"
    chmod 444 "$STALE_DIR/lsb.applications.new"
    cp "$STALE_DIR/lsb.applications.new" "$TMP_ROOT/stale-new-sentinel"
    stale_out=$(LSF_ENVDIR="$LSF_STALE" "$ROOT/install.sh" --prefix "$INST_PREFIX" lsf-apps 2>&1)
    stale_rc=$?
    assert_eq "0" "$stale_rc" "lsf-apps: stale .new ignored"
    assert_eq "$INC_LINE" "$(head -n 1 "$STALE_DIR/lsb.applications")" "lsf-apps: stale .new target correct"
    if cmp -s "$STALE_DIR/lsb.applications.new" "$TMP_ROOT/stale-new-sentinel"; then
        pass "lsf-apps: stale .new untouched"
    else
        fail "lsf-apps: stale .new untouched"
    fi
    chmod 644 "$STALE_DIR/lsb.applications.new"

    # .new 是指向哨兵文件的符号链接：mktemp 不应沿链接写入
    LSF_LINK="$TMP_ROOT/lsf-conf-link"
    LINK_DIR="$LSF_LINK/lsbatch/cluster1/configdir"
    mkdir -p "$LINK_DIR"
    printf '# stock template\n' > "$LINK_DIR/lsb.applications"
    printf 'LINK SENTINEL\n' > "$TMP_ROOT/link-sentinel"
    ln -s "$TMP_ROOT/link-sentinel" "$LINK_DIR/lsb.applications.new"
    link_out=$(LSF_ENVDIR="$LSF_LINK" "$ROOT/install.sh" --prefix "$INST_PREFIX" lsf-apps 2>&1)
    link_rc=$?
    assert_eq "0" "$link_rc" "lsf-apps: .new symlink ignored"
    assert_eq "$INC_LINE" "$(head -n 1 "$LINK_DIR/lsb.applications")" "lsf-apps: .new symlink target correct"
    assert_eq "LINK SENTINEL" "$(cat "$TMP_ROOT/link-sentinel")" "lsf-apps: symlink sentinel untouched"
fi

# 备份名符号链接攻击：后台安装取 $!（即 install.sh 的 $$），按当前及随后数秒预置备份名链接→哨兵
# 竞态说明：若安装已先创建真备份则跳过预置，避免反向覆盖；无论是否命中攻击，均断言安全属性
LSF_RACE="$TMP_ROOT/lsf-conf-race"
RACE_DIR="$LSF_RACE/lsbatch/cluster1/configdir"
mkdir -p "$RACE_DIR"
printf '# stock template\n' > "$RACE_DIR/lsb.applications"
printf 'RACE SENTINEL\n' > "$TMP_ROOT/race-sentinel"
LSF_ENVDIR="$LSF_RACE" "$ROOT/install.sh" --prefix "$INST_PREFIX" lsf-apps >/dev/null 2>&1 &
race_pid=$!
race_now=$(date +%s)
for s in -1 0 1 2 3 4 5; do
    race_ts=$(date -d "@$((race_now + s))" +%Y%m%d%H%M%S)
    race_name="$RACE_DIR/lsb.applications.bak.$race_ts.$race_pid"
    [ -e "$race_name" ] || ln -s "$TMP_ROOT/race-sentinel" "$race_name" 2>/dev/null || true
done
wait "$race_pid"
race_rc=$?
# 清理未被安装器替换掉的多余攻击链接，只保留真实备份
for f in "$RACE_DIR"/lsb.applications.bak.*; do
    [ -L "$f" ] && rm -f "$f"
done
assert_eq "0" "$race_rc" "lsf-apps: backup symlink attack install succeeds"
assert_eq "RACE SENTINEL" "$(cat "$TMP_ROOT/race-sentinel")" "lsf-apps: backup symlink sentinel untouched"
race_bak_count=0
for f in "$RACE_DIR"/lsb.applications.bak.*; do
    [ -f "$f" ] && race_bak_count=$((race_bak_count + 1))
done
assert_eq "1" "$race_bak_count" "lsf-apps: backup regular after attack"
assert_eq "$INC_LINE" "$(head -n 1 "$RACE_DIR/lsb.applications")" "lsf-apps: attack target include at top"

# 内置 profile 缺失（非 dry-run）→ 拒绝，避免写入指向无效文件的 include
SRC_NOLSF="$TMP_ROOT/src-nolsf"
mkdir -p "$SRC_NOLSF"
cp -a "$ROOT/bin" "$ROOT/lib" "$ROOT/modulefiles" "$ROOT/doc" "$ROOT/etc" "$ROOT/install.sh" "$SRC_NOLSF/"
mv "$SRC_NOLSF/etc/lsf/lsb.applications.eda" "$TMP_ROOT/nolsf-builtin.saved"
LSF_NOLSF="$TMP_ROOT/lsf-conf-nolsf"
mkdir -p "$LSF_NOLSF/lsbatch/cluster1/configdir"
nolsf_out=$(LSF_ENVDIR="$LSF_NOLSF" "$SRC_NOLSF/install.sh" --prefix "$TMP_ROOT/inst-nolsf" lsf-apps 2>&1)
nolsf_rc=$?
mv "$TMP_ROOT/nolsf-builtin.saved" "$SRC_NOLSF/etc/lsf/lsb.applications.eda"
assert_eq "1" "$nolsf_rc" "lsf-apps: missing builtin profile fails"
assert_contains "Built-in profile missing" "$nolsf_out" "lsf-apps: missing builtin profile message"

# 24.1 生成含 LSF 初始化的 eda.sh/eda.csh（lib/profile.sh）
PROF_DIR="$TMP_ROOT/profile.d"
PROF_LSF="$TMP_ROOT/profile-lsf"
PROF_EDA="$TMP_ROOT/inst-profile"
mkdir -p "$PROF_DIR" "$PROF_LSF/conf"
printf 'export LSF_MARKER=fake-lsf-sh\n' > "$PROF_LSF/conf/profile.lsf"
printf 'setenv LSF_MARKER fake-lsf-csh\n' > "$PROF_LSF/conf/cshrc.lsf"
printf 'legacy-lsf-sh\n' > "$PROF_DIR/lsf.sh"
printf 'legacy-lsf-csh\n' > "$PROF_DIR/lsf.csh"
"$ROOT/install.sh" --prefix "$PROF_EDA" package >/dev/null 2>&1
# site/env 由包内 profile source：记录此时 LSF 变量是否已初始化
printf 'export SITE_SAW_LSF=${LSF_MARKER:-missing}\n' > "$PROF_EDA/site/env.sh"
cat > "$PROF_EDA/site/env.csh" <<'EOF'
if ( $?LSF_MARKER ) then
    setenv SITE_SAW_LSF "$LSF_MARKER"
else
    setenv SITE_SAW_LSF missing
endif
EOF

. "$ROOT/lib/profile.sh"
prof_out=$(eda_write_profile "$PROF_DIR" "$PROF_EDA" "$PROF_LSF" 2>&1)
prof_rc=$?
assert_eq "0" "$prof_rc" "profile: generate exit code"
if [ -f "$PROF_DIR/eda.sh" ] && [ -f "$PROF_DIR/eda.csh" ]; then
    pass "profile: generated eda.sh/eda.csh"
else
    fail "profile: generated eda.sh/eda.csh"
fi
if sh -n "$PROF_DIR/eda.sh" 2>/dev/null; then pass "profile: eda.sh syntax"; else fail "profile: eda.sh syntax"; fi
if [ -f "$PROF_DIR/eda.d/load.sh" ] && [ -f "$PROF_DIR/eda.d/load.csh" ]; then
    pass "profile: generated load.sh/load.csh"
else
    fail "profile: generated load.sh/load.csh"
fi
if sh -n "$PROF_DIR/eda.d/load.sh" 2>/dev/null; then pass "profile: load.sh syntax"; else fail "profile: load.sh syntax"; fi
eda_sh_content=$(cat "$PROF_DIR/eda.sh")
load_sh_content=$(cat "$PROF_DIR/eda.d/load.sh")
eda_csh_content=$(cat "$PROF_DIR/eda.csh")
load_csh_content=$(cat "$PROF_DIR/eda.d/load.csh")
assert_contains "EDA_ROOT='$PROF_EDA'" "$load_sh_content" "profile: EDA_ROOT embedded"
assert_contains "_EDA_LOCAL_ENV_DIR='$PROF_DIR/eda.d'" "$load_sh_content" "profile: sh local snapshot dir embedded"
assert_contains '$_EDA_LOCAL_ENV_DIR/profile.lsf' "$load_sh_content" "profile: LSF snapshot referenced"
assert_contains '$_EDA_LOCAL_ENV_DIR/etc/profile.d/eda.sh' "$load_sh_content" "profile: local package profile referenced"
assert_contains "_EDA_LOCAL_ENV_DIR='$PROF_DIR/eda.d'" "$eda_sh_content" "profile: sh login script references snapshot dir"
assert_contains '$_EDA_LOCAL_ENV_DIR/load.sh' "$eda_sh_content" "profile: sh login script delegates to load.sh"
assert_contains "EDA_ROOT '$PROF_EDA'" "$load_csh_content" "profile: csh EDA_ROOT embedded"
assert_contains "_EDA_LOCAL_ENV_DIR = '$PROF_DIR/eda.d'" "$load_csh_content" "profile: csh local snapshot dir embedded"
assert_contains '$_EDA_LOCAL_ENV_DIR/cshrc.lsf' "$load_csh_content" "profile: csh LSF snapshot referenced"
assert_contains '$_EDA_LOCAL_ENV_DIR/etc/profile.d/eda.csh' "$load_csh_content" "profile: csh local package profile referenced"
assert_contains "_EDA_LOCAL_ENV_DIR = '$PROF_DIR/eda.d'" "$eda_csh_content" "profile: csh login script references snapshot dir"
assert_contains '$_EDA_LOCAL_ENV_DIR/load.csh' "$eda_csh_content" "profile: csh login script delegates to load.csh"
assert_eq "export LSF_MARKER=fake-lsf-sh" "$(cat "$PROF_DIR/eda.d/profile.lsf")" "profile: LSF sh snapshot copied"
assert_eq "setenv LSF_MARKER fake-lsf-csh" "$(cat "$PROF_DIR/eda.d/cshrc.lsf")" "profile: LSF csh snapshot copied"
assert_contains "export SITE_SAW_LSF" "$(cat "$PROF_DIR/eda.d/site/env.sh")" "profile: site env snapshot copied"
if [ -r "$PROF_DIR/eda.d/etc/completions/eda.bash" ]; then pass "profile: completion snapshot copied"; else fail "profile: completion snapshot copied"; fi
assert_eq "drwxr-xr-x" "$(ls -ld "$PROF_DIR/eda.d" | cut -c1-10)" "profile: snapshot dir traversable"
assert_eq "drwxr-xr-x" "$(ls -ld "$PROF_DIR/eda.d/etc/profile.d" | cut -c1-10)" "profile: snapshot subdir traversable"

# 生成的登录/加载脚本不得引用 NFS 路径
for _script in "$PROF_DIR/eda.sh" "$PROF_DIR/eda.d/load.sh" "$PROF_DIR/eda.csh" "$PROF_DIR/eda.d/load.csh"; do
    _content=$(cat "$_script")
    for _needle in "$PROF_LSF/conf/profile.lsf" "$PROF_EDA/etc/profile.d/eda.sh" "$PROF_EDA/site/env.sh" "$PROF_EDA/etc/completions"; do
        case "$_content" in
            *"$_needle"*) fail "profile: ${_script#$PROF_DIR/} avoids NFS ($_needle)" ;;
            *) pass "profile: ${_script#$PROF_DIR/} avoids NFS ($_needle)" ;;
        esac
    done
done

# 用可控 id 模拟 root / 非 root，避免测试宿主机身份影响结果
PROF_FAKE_ID_NONROOT="$TMP_ROOT/profile-id-nonroot"
PROF_FAKE_ID_ROOT="$TMP_ROOT/profile-id-root"
mkdir -p "$PROF_FAKE_ID_NONROOT" "$PROF_FAKE_ID_ROOT"
printf '#!/bin/sh\necho 1000\n' > "$PROF_FAKE_ID_NONROOT/id"
printf '#!/bin/sh\necho 0\n' > "$PROF_FAKE_ID_ROOT/id"
chmod +x "$PROF_FAKE_ID_NONROOT/id" "$PROF_FAKE_ID_ROOT/id"

# 功能验证：source 后 LSF 先于包内 EDA profile 初始化，两者均生效
prof_env=$(env -i PATH="$PROF_FAKE_ID_NONROOT:/usr/bin:/bin" MODULEPATH=/existing sh -c '. "$1"; printf "%s|%s|%s|%s" "$EDA_ROOT" "$LSF_MARKER" "$SITE_SAW_LSF" "$MODULEPATH"' sh "$PROF_DIR/eda.sh")
assert_eq "$PROF_EDA|fake-lsf-sh|fake-lsf-sh|$PROF_EDA/site/modulefiles:$PROF_EDA/modulefiles:/existing" "$prof_env" "profile: sh loads LSF before EDA"

# root 登录直接跳过，不初始化任何 EDA/LSF 环境
root_prof_env=$(env -i PATH="$PROF_FAKE_ID_ROOT:/usr/bin:/bin" MODULEPATH=/existing sh -c '. "$1"; printf "%s|%s|%s" "${EDA_ROOT:-}" "${LSF_MARKER:-}" "$MODULEPATH"' sh "$PROF_DIR/eda.sh")
assert_eq "||/existing" "$root_prof_env" "profile: sh root login skipped"

# root 可手动 source 本地加载脚本，初始化 LSF/EDA 环境
root_load_env=$(env -i PATH="$PROF_FAKE_ID_ROOT:/usr/bin:/bin" MODULEPATH=/existing sh -c '. "$1"; printf "%s|%s|%s|%s" "$EDA_ROOT" "$LSF_MARKER" "$SITE_SAW_LSF" "$MODULEPATH"' sh "$PROF_DIR/eda.d/load.sh")
assert_eq "$PROF_EDA|fake-lsf-sh|fake-lsf-sh|$PROF_EDA/site/modulefiles:$PROF_EDA/modulefiles:/existing" "$root_load_env" "profile: sh root manual load"

# 旧 lsf.sh/lsf.csh 备份并停用
set -- "$PROF_DIR"/lsf.sh.bak.*
if [ -f "$1" ] && [ ! -e "$PROF_DIR/lsf.sh" ]; then pass "profile: lsf.sh backed up"; else fail "profile: lsf.sh backed up"; fi
set -- "$PROF_DIR"/lsf.csh.bak.*
if [ -f "$1" ] && [ ! -e "$PROF_DIR/lsf.csh" ]; then pass "profile: lsf.csh backed up"; else fail "profile: lsf.csh backed up"; fi

# 重复执行幂等：不重复备份、不报错
eda_write_profile "$PROF_DIR" "$PROF_EDA" "$PROF_LSF" >/dev/null 2>&1
assert_eq "0" "$?" "profile: rerun exit code"
set -- "$PROF_DIR"/lsf.sh.bak.*
assert_eq "1" "$#" "profile: no duplicate lsf.sh backup"

# csh 功能验证（可用时）
if command -v csh >/dev/null 2>&1; then
    csh_prof=$(env -i PATH="$PROF_FAKE_ID_NONROOT:/usr/bin:/bin" csh -f <<EOF
source "$PROF_DIR/eda.csh"
echo "\$EDA_ROOT|\$LSF_MARKER|\$SITE_SAW_LSF|\$MODULEPATH"
EOF
)
    assert_eq "$PROF_EDA|fake-lsf-csh|fake-lsf-csh|$PROF_EDA/site/modulefiles:$PROF_EDA/modulefiles" "$csh_prof" "profile: csh loads LSF before EDA"

    root_csh_env=$(env -i PATH="$PROF_FAKE_ID_ROOT:/usr/bin:/bin" MODULEPATH=/existing csh -f <<EOF
source "$PROF_DIR/eda.csh"
echo "\$?EDA_ROOT|\$?LSF_MARKER|\$MODULEPATH"
EOF
)
    assert_eq "0|0|/existing" "$root_csh_env" "profile: csh root login skipped"

    root_csh_load=$(env -i PATH="$PROF_FAKE_ID_ROOT:/usr/bin:/bin" MODULEPATH=/existing csh -f <<EOF
source "$PROF_DIR/eda.d/load.csh"
echo "\$EDA_ROOT|\$LSF_MARKER|\$SITE_SAW_LSF|\$MODULEPATH"
EOF
)
    assert_eq "$PROF_EDA|fake-lsf-csh|fake-lsf-csh|$PROF_EDA/site/modulefiles:$PROF_EDA/modulefiles:/existing" "$root_csh_load" "profile: csh root manual load"
fi

# 生成目录不存在 / 非法 root 拒绝
bad_out=$(eda_write_profile "$TMP_ROOT/no-such-profile-dir" "$PROF_EDA" "$PROF_LSF" 2>&1)
assert_eq "1" "$?" "profile: missing profile dir rejected"
assert_contains "Profile directory does not exist" "$bad_out" "profile: missing profile dir message"
bad_out=$("$ROOT/install.sh" --prefix "$TMP_ROOT/inst-bad" environment \
    --eda-root relative < /dev/null 2>&1)
assert_eq "2" "$?" "profile: relative EDA_ROOT rejected"
assert_contains "absolute" "$bad_out" "profile: relative EDA_ROOT message"
bad_out=$("$ROOT/install.sh" --prefix "$TMP_ROOT/inst-bad2" \
    --profile-dir "$TMP_ROOT/x" < /dev/null 2>&1)
assert_eq "2" "$?" "profile: --profile-dir removed"
assert_contains "Unknown option" "$bad_out" "profile: --profile-dir removed message"

# 25. eda-top 兼容基础版 LSF 10.1.0.0（nalloc_slot / 宽度-only 格式回退）
# 假 bjobs 模拟基础版 10.1.0.0：拒绝 nreq_slot 与 mem:12:G，接受 LEGACY 格式
TOP_BIN="$TMP_ROOT/top-bin"
mkdir -p "$TOP_BIN"
cat > "$TOP_BIN/bjobs" <<'EOF'
#!/bin/sh
fmt=""
prev=""
for arg in "$@"; do
    if [ "$prev" = "-o" ]; then
        fmt=$arg
    fi
    prev=$arg
done
case "$fmt" in
    *nreq_slot*)
        echo "bjobs: <nreq_slot> is not a valid field name" >&2
        exit 1
        ;;
    *:12:G*)
        echo "bjobs: specified width is incorrect" >&2
        exit 1
        ;;
    *nalloc_slot*)
        # LEGACY 输出：RUN 行含单位后缀内存（2.0G/4G），PEND 行含纯数值内存（512/1G 中的纯数值）
        cat <<'OUT'
12345^sim_job^testuser^RUN^host01^8^1500^2.0G^4G^01:02:03
67890^sim_pend^testuser^PEND^-^2^0^512^1G^-
OUT
        exit 0
        ;;
esac
echo "bjobs: unsupported format" >&2
exit 1
EOF
chmod +x "$TOP_BIN/bjobs"
top_out=$(PATH="$TOP_BIN:$PATH" EDA_ROOT="$ROOT" USER=testuser \
    "$ROOT/bin/eda-top" -n 1 -i 1 2>&1)
top_rc=$?
assert_eq "0" "$top_rc" "eda-top legacy: fallback succeeds"
assert_contains "12345" "$top_out" "eda-top legacy: jobid rendered"
assert_contains "2GB" "$top_out" "eda-top legacy: unit-suffixed mem parsed"
assert_contains "512MB" "$top_out" "eda-top legacy: plain mem parsed"
assert_contains "4GB" "$top_out" "eda-top legacy: memlimit parsed"
assert_contains "Total Running Jobs: 1" "$top_out" "eda-top legacy: running count"

# 25. eda-run Bash 补全
if command -v bash >/dev/null 2>&1; then
    COMP_FILE="$ROOT/etc/completions/eda.bash"
    if bash -n "$COMP_FILE" 2>/dev/null; then
        pass "completion: syntax"
    else
        fail "completion: syntax"
    fi
    comp_bin="$TMP_ROOT/comp-bin"
    mkdir -p "$comp_bin"
    cat > "$comp_bin/bapp" <<'EOF'
#!/bin/sh
case "$1" in
    -l)
        printf '%s\n' "APPLICATION DESCRIPTION" "spectre Cadence Spectre" "spectre_highmem High Memory"
        exit 0 ;;
esac
echo "No application profiles found."
exit 0
EOF
    cat > "$comp_bin/bqueues" <<'EOF'
#!/bin/sh
printf '%s\n' "QUEUE_NAME PRIO STATUS" "normal 30 Open" "highmem 20 Open"
EOF
    chmod +x "$comp_bin/bapp" "$comp_bin/bqueues"

    comp_reply() {
        _EDA_CWORD=$1
        shift
        PATH="$comp_bin:$PATH" EDA_ROOT="$ROOT" _EDA_CWORD="$_EDA_CWORD" bash -c '
            . "$1"
            shift
            COMP_WORDS=("$@")
            COMP_CWORD=$_EDA_CWORD
            _eda_run
            if [ "${#COMPREPLY[@]}" -gt 0 ]; then
                printf "%s\n" "${COMPREPLY[@]}"
            fi
        ' bash "$COMP_FILE" "$@"
    }
    comp_out=$(comp_reply 1 eda-run sp)
    assert_contains "spectre" "$comp_out" "completion: app command prefix"
    comp_out=$(comp_reply 1 eda-run sim)
    assert_contains "simv" "$comp_out" "completion: second command alias"
    comp_out=$(comp_reply 1 eda-run virt)
    assert_contains "virtuoso" "$comp_out" "completion: eda-run includes gui command"
    comp_out=$(comp_reply 1 eda-run --mod)
    assert_contains "--module" "$comp_out" "completion: eda-run module option"
    comp_out=$(comp_reply 1 eda-run --pro)
    assert_contains "--profile" "$comp_out" "completion: option prefix"
    comp_out=$(comp_reply 2 eda-run --profile sp)
    assert_contains "spectre_highmem" "$comp_out" "completion: profile values"
    comp_out=$(comp_reply 2 eda-run --queue no)
    assert_contains "normal" "$comp_out" "completion: queue values"
    comp_out=$(comp_reply 2 eda-run --cpu 8)
    assert_eq "" "$comp_out" "completion: cpu value no commands"
    comp_out=$(comp_reply 2 eda-run --memory 8)
    assert_eq "" "$comp_out" "completion: memory value no commands"
    comp_out=$(comp_reply 2 eda-run spectre in)
    assert_eq "" "$comp_out" "completion: args fall back to default"
    comp_out=$(comp_reply 3 eda-run --cpu 8 sp)
    assert_contains "spectre" "$comp_out" "completion: command after option value"
    comp_out=$(comp_reply 2 eda-run -- sp)
    assert_contains "spectre" "$comp_out" "completion: command after double dash"

    # 交互 Bash 加载 profile.d 后应注册补全
    comp_load=$(EDA_ROOT="$ROOT" bash --norc -i -c '. "$1/etc/profile.d/eda.sh"; complete -p eda-run' bash "$ROOT" 2>/dev/null)
    assert_contains "_eda_run" "$comp_load" "completion: registered by profile.d"
    comp_gone=$(EDA_ROOT="$ROOT" bash --norc -i -c '. "$1/etc/profile.d/eda.sh"; complete -p eda-gui' bash "$ROOT" 2>/dev/null)
    assert_eq "" "$comp_gone" "completion: eda-gui not registered by profile.d"

    # install.sh 子命令/选项补全
    inst_comp_reply() {
        _EDA_CWORD=$1
        shift
        PATH="$comp_bin:$PATH" EDA_ROOT="$ROOT" _EDA_CWORD="$_EDA_CWORD" bash -c '
            . "$1"
            shift
            COMP_WORDS=("$@")
            COMP_CWORD=$_EDA_CWORD
            _eda_install
            if [ "${#COMPREPLY[@]}" -gt 0 ]; then
                printf "%s\n" "${COMPREPLY[@]}"
            fi
        ' bash "$COMP_FILE" "$@"
    }
    comp_out=$(inst_comp_reply 1 install.sh env)
    assert_contains "environment" "$comp_out" "completion: install environment mode"
    comp_out=$(inst_comp_reply 1 install.sh ad)
    assert_contains "add-firewall-rules" "$comp_out" "completion: install firewall mode"
    comp_out=$(inst_comp_reply 1 install.sh --dr)
    assert_contains "--dry-run" "$comp_out" "completion: install option prefix"
    comp_out=$(inst_comp_reply 1 ./install.sh env)
    assert_contains "environment" "$comp_out" "completion: ./install.sh mode"
    comp_out=$(inst_comp_reply 2 install.sh environment ls)
    assert_eq "" "$comp_out" "completion: install no second mode"
    comp_out=$(inst_comp_reply 3 install.sh --eda-root /shared/eda en)
    assert_contains "environment" "$comp_out" "completion: install mode after option value"
    comp_load=$(EDA_ROOT="$ROOT" bash --norc -i -c '. "$1/etc/profile.d/eda.sh"; complete -p install.sh' bash "$ROOT" 2>/dev/null)
    assert_contains "_eda_install" "$comp_load" "completion: install.sh registered by profile.d"

    # 25.1 tcsh 补全：通过 eda-complete.bash 复用 eda.bash 的候选逻辑
    COMP_HELPER="$ROOT/etc/completions/eda-complete.bash"
    COMP_TCSH="$ROOT/etc/completions/eda.tcsh"
    if bash -n "$COMP_HELPER" 2>/dev/null; then
        pass "completion-tcsh: helper syntax"
    else
        fail "completion-tcsh: helper syntax"
    fi
    mkdir -p "$TMP_ROOT/comp-tcsh-work"
    : > "$TMP_ROOT/comp-tcsh-work/input.scs"
    comp_tcsh_reply() {
        _line=$1
        _mode=${2:-run}
        ( cd "$TMP_ROOT/comp-tcsh-work" &&
          PATH="$comp_bin:$PATH" EDA_ROOT="$ROOT" COMMAND_LINE="$_line" bash "$COMP_HELPER" "$_mode" )
    }
    comp_out=$(comp_tcsh_reply "eda-run spec")
    assert_contains "spectre" "$comp_out" "completion-tcsh: app command prefix"
    comp_out=$(comp_tcsh_reply "eda-run --cpu 16 spec")
    assert_contains "spectre" "$comp_out" "completion-tcsh: command after option value"
    comp_out=$(comp_tcsh_reply "eda-run --job-name 'my job' spec")
    assert_contains "spectre" "$comp_out" "completion-tcsh: quoted option value skipped"
    comp_out=$(comp_tcsh_reply "eda-run --pro")
    assert_contains "--profile" "$comp_out" "completion-tcsh: option prefix"
    comp_out=$(comp_tcsh_reply "eda-run --profile sp")
    assert_contains "spectre_highmem" "$comp_out" "completion-tcsh: profile values"
    comp_out=$(comp_tcsh_reply "eda-run --queue no")
    assert_contains "normal" "$comp_out" "completion-tcsh: queue values"
    comp_out=$(comp_tcsh_reply "eda-run spectre in")
    assert_contains "input.scs" "$comp_out" "completion-tcsh: file fallback after command"
    comp_out=$(comp_tcsh_reply "eda-run virt")
    assert_contains "virtuoso" "$comp_out" "completion-tcsh: eda-run gui command"
    comp_out=$(comp_tcsh_reply "eda-run spec")
    assert_contains "spectre" "$comp_out" "completion-tcsh: eda-run batch command"
    comp_out=$(comp_tcsh_reply "install.sh env")
    assert_contains "environment" "$comp_out" "completion-tcsh: install environment mode"
    comp_out=$(comp_tcsh_reply "install.sh --dr")
    assert_contains "--dry-run" "$comp_out" "completion-tcsh: install option prefix"

    if command -v tcsh >/dev/null 2>&1; then
        comp_load=$(tcsh -f -c "setenv EDA_ROOT '$ROOT'; source '$COMP_TCSH'; complete eda-run" 2>/dev/null)
        assert_contains "_eda_comp_helper" "$comp_load" "completion-tcsh: eda.tcsh rules"
        comp_load=$(tcsh -f -c "set prompt = '> '; setenv EDA_ROOT '$ROOT'; source '$ROOT/etc/profile.d/eda.csh'; complete eda-run" 2>/dev/null)
        assert_contains "_eda_comp_helper" "$comp_load" "completion-tcsh: registered by profile.d"
        comp_load=$(tcsh -f -c "setenv EDA_ROOT '$ROOT'; source '$COMP_TCSH'; complete install.sh" 2>/dev/null)
        assert_contains "_eda_comp_helper" "$comp_load" "completion-tcsh: install.sh rules"
    else
        echo "SKIP: tcsh not found"
    fi
fi

# 26. install.sh add-firewall-rules / remove-firewall-rules
FW_CONF="$TMP_ROOT/fw-conf"
mkdir -p "$FW_CONF"
cat > "$FW_CONF/lsf.conf" <<'EOF'
#LSF_MASTER_LIST="198.51.100.99"
LSF_LIM_PORT=17869
LSF_RES_PORT=16878 # RES 端口
LSB_MBD_PORT=16881
LSB_SBD_PORT=16882
LSB_QUERY_PORT=16891
LSF_MASTER_LIST="198.51.100.11"
LSF_NIOS_PORT_RANGE="21000 21099"
EOF
cat > "$FW_CONF/lsf.cluster.cluster1" <<'EOF'
# lsf.cluster(5)
Begin ClusterAdmins
Administrators = lsfadmin
End ClusterAdmins

Begin Host
HOSTNAME model type server RESOURCES #Keywords
#198.51.100.98 ! ! 1 (ignored)
198.51.100.11 ! ! 1 (mg)
198.51.100.13 ! ! 1 ()
198.51.100.12 Intel_Platinum X86_64 0 ()
End Host
EOF
# 备份文件不应干扰集群文件识别
cp "$FW_CONF/lsf.cluster.cluster1" "$FW_CONF/lsf.cluster.cluster1.bak.20261216172758"

fw_master_out=$(printf '1\n' | LSF_ENVDIR="$FW_CONF" "$ROOT/install.sh" add-firewall-rules --dry-run 2>&1)
fw_master_rc=$?
assert_eq "0" "$fw_master_rc" "firewall master: dry-run exit"
assert_contains "节点类型: master" "$fw_master_out" "firewall master: role selected"
assert_contains 'source address="198.51.100.12/24" port port="17869" protocol="tcp"' "$fw_master_out" "firewall master: client LIM tcp"
assert_contains 'source address="198.51.100.13/24" port port="17869" protocol="udp"' "$fw_master_out" "firewall master: compute LIM udp"
assert_contains 'source address="198.51.100.12/24" port port="16881" protocol="tcp"' "$fw_master_out" "firewall master: mbatchd port"
assert_contains 'source address="198.51.100.12/24" port port="16891" protocol="tcp"' "$fw_master_out" "firewall master: query port"
assert_contains 'source address="198.51.100.13/24" port port="21000-21099" protocol="tcp"' "$fw_master_out" "firewall master: NIOS range"
assert_contains "DRY-RUN: firewall-cmd --reload" "$fw_master_out" "firewall master: reload in dry-run"

fw_client_out=$(printf '2\n' | LSF_ENVDIR="$FW_CONF" "$ROOT/install.sh" add-firewall-rules --dry-run 2>&1)
assert_contains "节点类型: client" "$fw_client_out" "firewall client: role selected"
assert_contains 'source address="198.51.100.13/24" port port="21000-21099" protocol="tcp"' "$fw_client_out" "firewall client: NIOS range from compute"
case "$fw_client_out" in
    *'port port="17869"'*) fail "firewall client: should not open LIM port" ;;
    *) pass "firewall client: should not open LIM port" ;;
esac

fw_dyn_range=$(awk '{print $1"-"$2}' /proc/sys/net/ipv4/ip_local_port_range 2>/dev/null)
[ -n "$fw_dyn_range" ] || fw_dyn_range="32768-60999"
fw_compute_out=$(printf '3\n' | LSF_ENVDIR="$FW_CONF" "$ROOT/install.sh" remove-firewall-rules --dry-run 2>&1)
assert_contains "节点类型: compute" "$fw_compute_out" "firewall compute: role selected"
assert_contains "DRY-RUN: firewall-cmd --permanent --remove-rich-rule 'rule family=\"ipv4\" source address=\"198.51.100.11/24\" port port=\"16878\" protocol=\"tcp\" accept'" "$fw_compute_out" "firewall compute: remove RES rule"
assert_contains 'source address="198.51.100.11/24" port port="16882" protocol="tcp"' "$fw_compute_out" "firewall compute: sbatchd from master"
assert_contains "port port=\"$fw_dyn_range\" protocol=\"tcp\"" "$fw_compute_out" "firewall compute: RES dynamic range"
case "$fw_compute_out" in
    *'source address="198.51.100.12/24" port port="16882"'*) fail "firewall compute: sbatchd must not allow client" ;;
    *) pass "firewall compute: sbatchd must not allow client" ;;
esac
case "$fw_compute_out" in
    *--add-rich-rule*) fail "firewall compute: remove must not add" ;;
    *) pass "firewall compute: remove must not add" ;;
esac

# 缺失 LSF 配置时交互式提示节点信息
fw_prompt_out=$(printf '198.51.100.11\n198.51.100.12\n198.51.100.13\n1\n' | \
    LSF_ENVDIR="$TMP_ROOT/no-such-conf" "$ROOT/install.sh" add-firewall-rules --dry-run 2>&1)
fw_prompt_rc=$?
assert_eq "0" "$fw_prompt_rc" "firewall prompt: exit"
assert_contains "未从 LSF 配置获取到 master 节点" "$fw_prompt_out" "firewall prompt: master prompt"
assert_contains "未从 LSF 配置获取到 client 节点" "$fw_prompt_out" "firewall prompt: client prompt"
assert_contains "未从 LSF 配置获取到 计算节点" "$fw_prompt_out" "firewall prompt: compute prompt"
assert_contains 'source address="198.51.100.12/24" port port="7869" protocol="tcp"' "$fw_prompt_out" "firewall prompt: uses prompted IPs"
assert_contains "LSF_NIOS_PORT_RANGE" "$fw_prompt_out" "firewall prompt: NIOS warning"

# 输入提前结束应报错退出而不是死循环
fw_eof_out=$(printf '' | LSF_ENVDIR="$TMP_ROOT/no-such-conf" "$ROOT/install.sh" add-firewall-rules --dry-run 2>&1)
fw_eof_rc=$?
assert_eq "2" "$fw_eof_rc" "firewall eof: exit 2"
assert_contains "输入结束" "$fw_eof_out" "firewall eof: message"

# 非法节点类型
fw_bad_out=$(printf '9\n' | LSF_ENVDIR="$FW_CONF" "$ROOT/install.sh" add-firewall-rules --dry-run 2>&1)
fw_bad_rc=$?
assert_eq "2" "$fw_bad_rc" "firewall bad role: exit 2"
assert_contains "无效的节点类型" "$fw_bad_out" "firewall bad role: message"

echo
echo "Passed: $passed"
echo "Failed: $failed"
[ "$failed" -eq 0 ]
