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
eda_require_module() {
    command -v module >/dev/null 2>&1 || eda_die "Environment Modules is not initialized."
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