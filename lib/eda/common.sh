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

# 校验 CPU 数量必须为正整数
eda_validate_cpu() {
    eda_is_uint "$1" || eda_die "Invalid CPU count: $1"
    [ "$1" -ge 1 ] || eda_die "CPU must be >= 1"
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