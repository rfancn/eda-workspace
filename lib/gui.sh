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