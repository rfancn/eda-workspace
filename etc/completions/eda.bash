# eda-workspace Bash 交互补全
# 由 etc/profile.d/eda.sh 在交互 Bash 中加载；未加载时可手动 source 本文件。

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
        words=$(_eda_comp_app_commands "${EDA_ROOT:-/shared/eda}")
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

# install.sh 子命令与选项补全
_eda_install() {
    local cur prev i mode_seen=0
    cur=${COMP_WORDS[COMP_CWORD]}
    prev=
    if [ "$COMP_CWORD" -gt 0 ]; then
        prev=${COMP_WORDS[COMP_CWORD-1]}
    fi

    # 有值选项的取值交给默认文件补全
    case "$prev" in
        --prefix|--eda-root|--lsf-root)
            return 0 ;;
    esac

    if [ "${cur#-}" != "$cur" ]; then
        COMPREPLY=( $(compgen -W "--prefix --dry-run --eda-root --lsf-root --force -h --help" -- "$cur") )
        return 0
    fi

    # 扫描是否已输入子命令（跳过选项及其值）
    i=1
    while [ "$i" -lt "$COMP_CWORD" ]; do
        case "${COMP_WORDS[i]}" in
            --prefix|--eda-root|--lsf-root)
                i=$((i + 1)) ;;
            -*)
                ;;
            *)
                mode_seen=1 ;;
        esac
        i=$((i + 1))
    done

    if [ "$mode_seen" -eq 0 ]; then
        COMPREPLY=( $(compgen -W "full package environment lsf-apps add-firewall-rules remove-firewall-rules" -- "$cur") )
    fi
}

complete -o default -F _eda_install install.sh
