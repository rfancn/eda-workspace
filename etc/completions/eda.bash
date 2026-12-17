# eda-workspace Bash 交互补全
# 由 etc/profile.d/eda.sh 在交互 Bash 中加载；未加载时可手动 source 本文件。

# 输出 apps.d 中声明的命令（EDA_APP_COMMANDS）
# 可选第二个参数按 EDA_JOB_TYPE 过滤：batch（eda-run）或 gui（eda-gui）
_eda_comp_app_commands() {
    local root=$1 want=${2:-} conf line jt
    for conf in "$root"/etc/apps.d/*.conf; do
        [ -r "$conf" ] || continue
        if [ -n "$want" ]; then
            jt=$(
                unset EDA_JOB_TYPE
                # shellcheck disable=SC1090
                . "$conf" >/dev/null 2>&1
                printf '%s' "${EDA_JOB_TYPE:-batch}"
            )
            [ "$jt" = "$want" ] || continue
        fi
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

# 输出 LSF application profile 名（bapp 可用时）
_eda_comp_lsf_profiles() {
    command -v bapp >/dev/null 2>&1 || return 0
    bapp -l 2>/dev/null | awk '
        $1 == "Application" && $2 == "Name:" { print $3; next }
        $1 ~ /^[A-Za-z0-9][A-Za-z0-9._-]*$/ &&
        $1 !~ /^[A-Z0-9_]+$/ && $1 != "Application" { print $1 }'
}

# 输出 LSF 队列名（bqueues 可用时）
_eda_comp_lsf_queues() {
    command -v bqueues >/dev/null 2>&1 || return 0
    bqueues 2>/dev/null | awk 'NR > 1 && $1 ~ /^[A-Za-z0-9][A-Za-z0-9._-]*$/ { print $1 }'
}

_eda_run() {
    local cur prev
    cur=${COMP_WORDS[COMP_CWORD]}
    prev=
    if [ "$COMP_CWORD" -gt 0 ]; then
        prev=${COMP_WORDS[COMP_CWORD-1]}
    fi

    # 有值选项的取值补全
    case "$prev" in
        --profile)
            COMPREPLY=( $(compgen -W "$(_eda_comp_lsf_profiles)" -- "$cur") )
            return 0 ;;
        --queue)
            COMPREPLY=( $(compgen -W "$(_eda_comp_lsf_queues)" -- "$cur") )
            return 0 ;;
        --cpu|--job-name|--log-dir|--memory|--module)
            return 0 ;;
    esac

    # 扫描已输入词，跳过选项及其值，判断当前是否处于命令位置
    local i=1 seen_cmd=0
    while [ "$i" -lt "$COMP_CWORD" ]; do
        case "${COMP_WORDS[i]}" in
            --cpu|--queue|--job-name|--log-dir|--profile|--memory|--module)
                i=$((i + 1)) ;;
            -*) ;;
            *)
                seen_cmd=1 ;;
        esac
        i=$((i + 1))
    done

    if [ "$seen_cmd" -eq 0 ]; then
        case "$cur" in
            -*)
                COMPREPLY=( $(compgen -W "--cpu --queue --job-name --log-dir --profile --memory --module --dry-run --help" -- "$cur") )
                return 0 ;;
        esac

        # 命令候选：apps.d 声明的命令优先；有前缀时合并 PATH 命令兜底
        local words
        words=$(_eda_comp_app_commands "${EDA_ROOT:-/shared/eda}" batch)
        if [ -n "$cur" ]; then
            words="$words
$(compgen -c -- "$cur")"
        fi
        case "$cur" in
            */*)
                # 路径形式（如 ./simv）按文件补全
                COMPREPLY=( $(compgen -f -- "$cur") ) ;;
            *)
                COMPREPLY=( $(compgen -W "$(printf '%s\n' "$words" | sort -u)" -- "$cur") ) ;;
        esac
        return 0
    fi

    # 命令之后的参数：返回空，由 complete -o default 做默认文件补全
    return 0
}

complete -o default -F _eda_run eda-run

_eda_gui() {
    local cur prev
    cur=${COMP_WORDS[COMP_CWORD]}
    prev=
    if [ "$COMP_CWORD" -gt 0 ]; then
        prev=${COMP_WORDS[COMP_CWORD-1]}
    fi

    case "$prev" in
        --module)
            return 0 ;;
    esac

    local i=1 seen_cmd=0
    while [ "$i" -lt "$COMP_CWORD" ]; do
        case "${COMP_WORDS[i]}" in
            --module)
                i=$((i + 1)) ;;
            -*) ;;
            *)
                seen_cmd=1 ;;
        esac
        i=$((i + 1))
    done

    if [ "$seen_cmd" -eq 0 ]; then
        case "$cur" in
            -*)
                COMPREPLY=( $(compgen -W "--module --help" -- "$cur") )
                return 0 ;;
        esac

        local words
        words=$(_eda_comp_app_commands "${EDA_ROOT:-/shared/eda}" gui)
        case "$cur" in
            */*)
                COMPREPLY=( $(compgen -f -- "$cur") ) ;;
            *)
                COMPREPLY=( $(compgen -W "$words" -- "$cur") ) ;;
        esac
        return 0
    fi

    return 0
}

complete -o default -F _eda_gui eda-gui
