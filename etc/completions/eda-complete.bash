#!/bin/bash
# eda-workspace C Shell (tcsh) 补全候选生成器
# 由 etc/completions/eda.tcsh 的 complete 规则调用；读取 tcsh 设置的
# COMMAND_LINE 环境变量，复用 eda.bash 中的补全函数，保持与 Bash 补全一致。

EDA_ROOT=${EDA_ROOT:-/shared/eda}
export EDA_ROOT

# shellcheck disable=SC1091
. "$EDA_ROOT/etc/completions/eda.bash" >/dev/null 2>&1 || exit 0

# 将 COMMAND_LINE 按 shell 词法拆成 COMP_WORDS，并设置 COMP_CWORD
_eda_comp_from_command_line() {
    local line=${COMMAND_LINE-}
    local word='' quote='' in_word=0 last_delim=0 ch i
    COMP_WORDS=()
    for ((i = 0; i < ${#line}; i++)); do
        ch=${line:i:1}
        if [ -n "$quote" ]; then
            if [ "$ch" = "$quote" ]; then
                quote=''
            elif [ "$quote" = '"' ] && [ "$ch" = '\' ] && [ $((i + 1)) -lt ${#line} ]; then
                i=$((i + 1))
                word+=${line:i:1}
            else
                word+=$ch
            fi
            continue
        fi
        case "$ch" in
            "'"|'"')
                quote=$ch
                in_word=1
                last_delim=0
                ;;
            '\')
                in_word=1
                last_delim=0
                if [ $((i + 1)) -lt ${#line} ]; then
                    i=$((i + 1))
                    word+=${line:i:1}
                fi
                ;;
            ' '|$'\t')
                if [ "$in_word" -eq 1 ]; then
                    COMP_WORDS+=("$word")
                    word=''
                    in_word=0
                fi
                last_delim=1
                ;;
            *)
                word+=$ch
                in_word=1
                last_delim=0
                ;;
        esac
    done
    if [ "$in_word" -eq 1 ]; then
        COMP_WORDS+=("$word")
    elif [ "$last_delim" -eq 1 ]; then
        # 行尾空白表示当前词为空，等待补全
        COMP_WORDS+=("")
    fi
    COMP_CWORD=$(( ${#COMP_WORDS[@]} - 1 ))
}

_eda_comp_from_command_line

if [ "${#COMP_WORDS[@]}" -eq 0 ] || [ -z "${COMP_WORDS[0]}" ]; then
    exit 0
fi

case "${COMP_WORDS[0]##*/}" in
    install.sh) _eda_install ;;
    *) _eda_run ;;
esac

# 无命令候选时回退到文件名补全（对应 Bash 的 complete -o default）
if [ "${#COMPREPLY[@]}" -eq 0 ]; then
    _cur=${COMP_WORDS[COMP_CWORD]}
    COMPREPLY=( $(compgen -f -- "$_cur") )
fi

if [ "${#COMPREPLY[@]}" -gt 0 ]; then
    printf '%s\n' "${COMPREPLY[@]}"
fi