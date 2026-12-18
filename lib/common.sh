#!/bin/sh
# EDA 公共 Shell 函数（POSIX Shell）
# 需要时在命令脚本中 source 本文件。

# 输出错误信息
eda_error() {
    echo "ERROR: $*" >&2
}

# 输出错误信息并退出
eda_die() {
    eda_error "$@"
    exit 1
}

# 判断参数是否为非负整数
eda_is_uint() {
    case "$1" in
        ''|*[!0-9]*) return 1 ;;
    esac
    return 0
}

# 校验 CPU 数量必须为正整数（校验类错误 exit 2）
eda_validate_cpu() {
    eda_is_uint "$1" || { eda_error "Invalid CPU count: $1"; exit 2; }
    [ "$1" -ge 1 ] || { eda_error "CPU must be >= 1"; exit 2; }
}

# 将用户侧内存值（纯数字即 GB，如 8、1.5）换算为 LSF 的 MB 整数
# 1G = 1000MB（与 eda-top 的 LSF 十进制换算一致）；合法时输出 MB 到 stdout，非法值报错并 exit 2
eda_memory_to_mb() {
    case "$1" in
        ''|-*|.*|*.|*.*.*|*[!0-9.]*)
            eda_error "Invalid memory size: $1"
            echo "Memory unit is GB; use a positive number without unit, e.g. 8." >&2
            exit 2
            ;;
    esac
    case "$1" in
        *[1-9]*) ;;
        *)
            eda_error "Invalid memory size: $1"
            echo "Memory unit is GB; use a positive number without unit, e.g. 8." >&2
            exit 2
            ;;
    esac
    _eda_mb=$(awk -v g="$1" 'BEGIN { printf "%d", g * 1000 + 0.5 }')
    case "$_eda_mb" in
        ''|*[!0-9]*|0)
            eda_error "Invalid memory size: $1"
            echo "Memory unit is GB; use a positive number without unit, e.g. 8." >&2
            exit 2
            ;;
    esac
    printf '%s' "$_eda_mb"
}

# 校验作业 ID 必须为数字
eda_validate_jobid() {
    eda_is_uint "$1" || eda_die "Invalid JOBID: $1"
}

# 检查 LSF 命令是否可用，默认检查 bsub
eda_require_lsf() {
    _eda_cmd=${1:-bsub}
    command -v "$_eda_cmd" >/dev/null 2>&1 || eda_die "LSF environment variables are not loaded ($_eda_cmd not found). Initialize the LSF environment first."
}

# 检查 Environment Modules 是否已初始化
# module 通常是 shell 函数，脚本作为独立子进程不会继承父 shell 的函数；
# 父环境已导出 MODULESHOME 时，source 官方 init 在当前脚本内重建 module。
eda_require_module() {
    if ! command -v module >/dev/null 2>&1 && [ -n "${MODULESHOME:-}" ] && [ -r "$MODULESHOME/init/sh" ]; then
        . "$MODULESHOME/init/sh"
    fi
    command -v module >/dev/null 2>&1 || eda_die "Environment Modules is not initialized."
}

# 校验 module 名（拒绝空、-/. 开头、.. 片段和会破坏 shell 的字符）
eda_validate_module() {
    case "$1" in
        ''|-*|.*|*..*|*[!A-Za-z0-9._/-]*)
            eda_error "Invalid module name: $1"
            exit 2
            ;;
    esac
}

# 在当前脚本进程加载 module；失败返回非 0，由调用方决定错误信息
# 非登录 Shell 可能没有 MODULEPATH，先补入本包的 modulefiles（与 profile.d 一致）
eda_load_module() {
    eda_require_module
    case ":${MODULEPATH:-}:" in
        *":$EDA_ROOT/modulefiles:"*) ;;
        *) MODULEPATH="$EDA_ROOT/modulefiles${MODULEPATH:+:$MODULEPATH}" ;;
    esac
    case ":${MODULEPATH:-}:" in
        *":$EDA_ROOT/site/modulefiles:"*) ;;
        *) MODULEPATH="$EDA_ROOT/site/modulefiles${MODULEPATH:+:$MODULEPATH}" ;;
    esac
    export MODULEPATH
    module load "$1"
}

# 校验 Application Profile 名（拒绝 - 开头，与 JOB_NAME 规则一致）
eda_validate_profile() {
    case "$1" in
        ''|-*|*[!A-Za-z0-9._-]*)
            eda_error "Invalid application profile: $1"
            exit 2
            ;;
    esac
}

# 校验队列名（调用方保证非空；拒绝 - 开头，纵深防御）
eda_validate_queue() {
    case "$1" in
        -*|*[!A-Za-z0-9._-]*)
            eda_error "Invalid queue name: $1"
            exit 2
            ;;
    esac
}

# 单引号安全转义：供 bsub 命令拼接与 dry-run 展示使用
# 哨兵点号防止命令替换剥离参数末尾换行
eda_quote() {
    _eda_q=$(printf '%s.' "$1" | sed "s/'/'\\\\''/g")
    _eda_q=${_eda_q%.}
    printf "'%s'" "$_eda_q"
}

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

# 读取应用配置中的默认 EDA_JOB_TYPE（忽略用户环境变量 EDA_JOB_TYPE 覆盖）
# 用法: eda_app_job_type APP
eda_app_job_type() {
    _eda_jt_app=$1
    (
        unset EDA_JOB_TYPE
        EDA_ROOT=${EDA_ROOT:-/shared/eda}
        EDA_APP=$_eda_jt_app
        export EDA_ROOT EDA_APP
        [ -r "$EDA_ROOT/lib/config.sh" ] || exit 0
        . "$EDA_ROOT/lib/config.sh" >/dev/null 2>&1
        printf '%s' "${EDA_JOB_TYPE:-}"
    )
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

# 按命令名解析应用策略：匹配 apps.d 各配置的 EDA_APP_COMMANDS。
# 调用方需传入命令的 basename。
# 无匹配也返回 0（输出空），调用方以输出是否为空判断。
# 返回首个匹配的 app 名；命令名不得跨应用重复。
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

# 判断 bapp -l 输出是否属于指定 profile（按完整名称精确匹配）。
# 避免 grep -w 把 . 和 - 当词边界，导致 spectre 误命中 spectre.highmem 或 spectre-old。
# 用法: eda_profile_in_bapp_output PROFILE OUTPUT
eda_profile_in_bapp_output() {
    printf '%s\n' "$2" | awk -v p="$1" '
        function norm(s) {
            gsub(/^[^A-Za-z0-9._-]+/, "", s)
            gsub(/[^A-Za-z0-9._-]+$/, "", s)
            return s
        }
        /^[[:space:]]*(Application[[:space:]]+Name|NAME)[[:space:]]*[:=]/ {
            seen_name = 1
            v = $0
            sub(/^[^:=]*[:=]/, "", v)
            if (norm(v) == p) matched = 1
        }
        {
            for (i = 1; i <= NF; i++) {
                if (norm($i) == p) token = 1
            }
        }
        END {
            if (seen_name) exit (matched ? 0 : 1)
            exit (token ? 0 : 1)
        }
    '
}

# 预检 application profile 已在 LSF 定义。
# 实测 bapp 对未定义 profile 也返回 0，必须检查输出内容。
# bapp 不可用时跳过（LSF 环境缺失由 eda_require_lsf 负责报错）。
eda_require_profile() {
    command -v bapp >/dev/null 2>&1 || return 0
    _eda_bapp_out=$(bapp -l "$1" 2>/dev/null)
    case "$_eda_bapp_out" in
        *"No application profiles"*|*"not found"*|*"No such application"*|\
        *"not defined"*|*"does not exist"*|*"unknown application"*)
            _eda_bapp_out=""
            ;;
    esac
    if [ -z "$_eda_bapp_out" ] || ! eda_profile_in_bapp_output "$1" "$_eda_bapp_out"; then
        eda_error "Application profile '$1' is not defined."
        echo "List available profiles: bapp -l" >&2
        echo "Ask your LSF admin to add it (doc/admin-guide.md section 5)," >&2
        echo "or deploy with: install.sh lsf-apps" >&2
        exit 1
    fi
}

# 运行 bsub：透传输出与退出码，提取 jobid 打印引导，写提交审计。
# 用法: eda_run_bsub LOG_DIR APP NCPU QUEUE CMD_DISPLAY CWD_DISPLAY bsub [bsub选项...]
# 调用方负责 stdin 重定向（如 eda-submit 的 < 脚本）。
eda_run_bsub() {
    # dash 下 shift 越界会终止调用方 shell，先守参数个数
    [ "$#" -ge 7 ] || { eda_error "eda_run_bsub: insufficient arguments"; return 2; }
    _eda_logdir=$1 _eda_app=$2 _eda_ncpu=$3 _eda_queue=$4 _eda_cmd=$5 _eda_cwd=$6
    shift 6
    # 同时捕获 stdout/stderr，保证 bsub 的提示与错误原样回显
    _eda_out=$("$@" 2>&1)
    _eda_rc=$?
    printf '%s\n' "$_eda_out"
    # 某行形如 "Job <123> is submitted to queue <...>."；输出前后有额外行也能提取
    _eda_jobid=$(printf '%s\n' "$_eda_out" | sed -n 's/^Job <\([0-9][0-9]*\)>.*/\1/p' | head -n 1)
    if [ "$_eda_rc" -eq 0 ] && [ -n "$_eda_logdir" ]; then
        # 审计字段清洗：cmd 保留竖线；app/cwd 的换行/回车/竖线替换为空格，避免破坏 8 字段格式
        _eda_cmd=$(printf '%s' "$_eda_cmd" | tr '\n\r' '  ')
        _eda_app=$(printf '%s' "$_eda_app" | tr '\n\r|' '   ')
        _eda_cwd=$(printf '%s' "$_eda_cwd" | tr '\n\r|' '   ')
        _eda_user=$(id -un 2>/dev/null || printf unknown)
        # 审计 best-effort：组重定向确保追加失败的错误也被静默，绝不阻塞提交
        {
            printf '%s|%s|%s|%s|%s|%s|%s|%s\n' \
                "$(date '+%Y-%m-%d %H:%M:%S')" "${_eda_user:-unknown}" "$_eda_cwd" \
                "$_eda_app" "$_eda_ncpu" "${_eda_queue:-default}" \
                "${_eda_jobid:-unknown}" "$_eda_cmd" \
                >> "$_eda_logdir/.eda-submit.log"
        } 2>/dev/null || true
    fi
    # 双门控：提交成功且提取到 jobid 才引导
    if [ "$_eda_rc" -eq 0 ] && [ -n "$_eda_jobid" ]; then
        printf '\n'
        printf '%s\n' "Next steps:"
        printf '%s\n' "  eda-log -f $_eda_jobid     # view output in real time"
        printf '%s\n' "  eda-top $_eda_jobid        # view CPU / memory usage"
        printf '%s\n' "  eda-cancel $_eda_jobid     # cancel job"
    fi
    return "$_eda_rc"
}
