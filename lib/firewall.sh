#!/bin/sh
# install.sh add-firewall-rules / remove-firewall-rules 的 firewalld 规则逻辑

# 读取 lsf.conf 中指定键的值（跳过注释，去掉尾注释和成对引号）
firewall_conf_value() {
    _fw_key=$1
    _fw_file=$2
    [ -r "$_fw_file" ] || return 0
    _fw_val=$(awk -v key="$_fw_key" '
        /^[[:space:]]*#/ { next }
        {
            line = $0
            sub(/[[:space:]]+#.*$/, "", line)
            if (line ~ "^[[:space:]]*" key "[[:space:]]*=") {
                sub("^[[:space:]]*" key "[[:space:]]*=[[:space:]]*", "", line)
                sub(/[[:space:]]+$/, "", line)
                val = line
            }
        }
        END { if (val != "") print val }
    ' "$_fw_file")
    case "$_fw_val" in
        \"*\") _fw_val=${_fw_val#\"}; _fw_val=${_fw_val%\"} ;;
        \'*\') _fw_val=${_fw_val#\'}; _fw_val=${_fw_val%\'} ;;
    esac
    printf '%s' "$_fw_val"
}

firewall_is_ipv4() {
    case "$1" in
        ''|*[!0-9.]*|.*|*.|*..*) return 1 ;;
    esac
    _fw_ipv4_n=$(printf '%s' "$1" | awk -F. '{print NF}')
    [ "$_fw_ipv4_n" -eq 4 ] || return 1
    printf '%s' "$1" | awk -F. '{for (i = 1; i <= 4; i++) if ($i == "" || $i + 0 > 255) exit 1; exit 0}'
}

firewall_resolve_host() {
    _fw_host=$1
    [ -n "$_fw_host" ] || return 1
    # 纯数字/点组成的输入必须本身是合法 IPv4，避免 getent 把 "3" 解析成 0.0.0.3
    case "$_fw_host" in
        *[!0-9.]*)
            ;;
        *)
            firewall_is_ipv4 "$_fw_host" || return 1
            printf '%s' "$_fw_host"
            return 0
            ;;
    esac
    if firewall_is_ipv4 "$_fw_host"; then
        printf '%s' "$_fw_host"
        return 0
    fi
    _fw_ip=$(getent ahostsv4 "$_fw_host" 2>/dev/null | awk 'NR == 1 { print $1 }')
    if [ -z "$_fw_ip" ]; then
        _fw_ip=$(getent hosts "$_fw_host" 2>/dev/null | awk '$1 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ { print $1; exit }')
    fi
    [ -n "$_fw_ip" ] || return 1
    printf '%s' "$_fw_ip"
}

firewall_uniq_words() {
    _fw_uniq_seen=""
    for _fw_uniq_w in $1; do
        case " $_fw_uniq_seen " in
            *" $_fw_uniq_w "*) ;;
            *) _fw_uniq_seen="$_fw_uniq_seen $_fw_uniq_w" ;;
        esac
    done
    printf '%s' "${_fw_uniq_seen# }"
}

firewall_exclude_words() {
    _fw_ex_list=$1
    _fw_ex_skip=$2
    _fw_ex_out=""
    for _fw_ex_w in $_fw_ex_list; do
        case " $_fw_ex_skip " in
            *" $_fw_ex_w "*) ;;
            *) _fw_ex_out="$_fw_ex_out $_fw_ex_w" ;;
        esac
    done
    printf '%s' "${_fw_ex_out# }"
}

firewall_valid_port() {
    case "$1" in
        ''|*[!0-9]*) return 1 ;;
    esac
    [ "$1" -ge 1 ] && [ "$1" -le 65535 ]
}

firewall_valid_port_range() {
    case "$1" in
        *-*) ;;
        *) return 1 ;;
    esac
    _fw_pr_lo=${1%%-*}
    _fw_pr_hi=${1#*-}
    case "${_fw_pr_lo}-${_fw_pr_hi}" in
        *[!0-9-]*|-*|*-|*--*) return 1 ;;
    esac
    [ -n "$_fw_pr_lo" ] && [ -n "$_fw_pr_hi" ] || return 1
    [ "$_fw_pr_lo" -ge 1 ] && [ "$_fw_pr_hi" -le 65535 ] && [ "$_fw_pr_lo" -le "$_fw_pr_hi" ]
}

# 将 "21000 21099" / "21000-21099" / "21000,21099" 规范化为 "21000-21099"
firewall_normalize_range() {
    _fw_nr_raw=$(printf '%s' "$1" | sed 's/[,:-]/ /g')
    _fw_nr_a=""
    _fw_nr_b=""
    for _fw_nr_t in $_fw_nr_raw; do
        if [ -z "$_fw_nr_a" ]; then
            _fw_nr_a=$_fw_nr_t
        elif [ -z "$_fw_nr_b" ]; then
            _fw_nr_b=$_fw_nr_t
        else
            return 1
        fi
    done
    case "${_fw_nr_a}${_fw_nr_b}" in
        ''|*[!0-9]*) return 1 ;;
    esac
    if [ -n "$_fw_nr_b" ]; then
        [ "$_fw_nr_a" -ge 1 ] && [ "$_fw_nr_b" -le 65535 ] && [ "$_fw_nr_a" -le "$_fw_nr_b" ] || return 1
        printf '%s-%s' "$_fw_nr_a" "$_fw_nr_b"
    else
        firewall_valid_port "$_fw_nr_a" || return 1
        printf '%s' "$_fw_nr_a"
    fi
}

firewall_resolve_list() {
    _fw_rl_raw=$(printf '%s' "$1" | tr ',' ' ')
    _fw_rl_out=""
    _fw_rl_bad=""
    for _fw_rl_t in $_fw_rl_raw; do
        _fw_rl_ip=$(firewall_resolve_host "$_fw_rl_t") || {
            _fw_rl_bad="$_fw_rl_bad $_fw_rl_t"
            continue
        }
        _fw_rl_out="$_fw_rl_out $_fw_rl_ip"
    done
    if [ -n "$_fw_rl_bad" ]; then
        echo "ERROR: 无法解析主机:${_fw_rl_bad}" >&2
        return 1
    fi
    firewall_uniq_words "$_fw_rl_out"
}

# 从 lsf.cluster.* 的 Host 段提取 server=1/0 的主机名
firewall_cluster_hosts() {
    _fw_ch_file=$1
    _fw_ch_want=$2
    [ -r "$_fw_ch_file" ] || return 0
    awk -v want="$_fw_ch_want" '
        tolower($0) ~ /^[[:space:]]*begin[[:space:]]+host([[:space:]]|$)/ { inh = 1; next }
        tolower($0) ~ /^[[:space:]]*end[[:space:]]+host([[:space:]]|$)/ { inh = 0; next }
        !inh || /^[[:space:]]*#/ { next }
        {
            line = $0
            sub(/[[:space:]]*#.*/, "", line)
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", line)
            if (line == "") next
            n = split(line, a, /[[:space:]]+/)
            if (a[1] == "HOSTNAME" || n < 4) next
            if (want == "server" && a[4] == "1") print a[1]
            if (want == "client" && a[4] == "0") print a[1]
        }
    ' "$_fw_ch_file"
}

firewall_self_ips() {
    _fw_self_out=""
    for _fw_self_h in "$(hostname -f 2>/dev/null || true)" "$(hostname -s 2>/dev/null || true)"; do
        [ -n "$_fw_self_h" ] || continue
        _fw_self_ip=$(firewall_resolve_host "$_fw_self_h" 2>/dev/null) || continue
        _fw_self_out="$_fw_self_out $_fw_self_ip"
    done
    firewall_uniq_words "$_fw_self_out"
}

# 查找唯一的 lsf.cluster.* 文件，忽略 .bak* / .old / *~ 备份文件
firewall_find_cluster_file() {
    _fw_cf_dir=$1
    _fw_cf_found=""
    _fw_cf_count=0
    for _fw_cf_f in "$_fw_cf_dir"/lsf.cluster.*; do
        [ -f "$_fw_cf_f" ] || continue
        case "$_fw_cf_f" in
            *.bak*|*.old|*~) continue ;;
        esac
        _fw_cf_found=$_fw_cf_f
        _fw_cf_count=$((_fw_cf_count + 1))
    done
    if [ "$_fw_cf_count" -eq 1 ]; then
        printf '%s' "$_fw_cf_found"
        return 0
    fi
    return 1
}

firewall_find_confdir() {
    if [ -n "$LSF_ROOT_OPT" ] && [ -d "$LSF_ROOT_OPT/conf" ]; then
        printf '%s' "$LSF_ROOT_OPT/conf"
        return 0
    fi
    # 显式 LSF_ENVDIR 优先且不再回退 /opt/lsf/conf，避免测试或站点指定错误目录时读到宿主机配置
    if [ -n "${LSF_ENVDIR:-}" ]; then
        if [ -d "$LSF_ENVDIR" ]; then
            printf '%s' "$LSF_ENVDIR"
            return 0
        fi
        return 1
    fi
    if [ -d /opt/lsf/conf ]; then
        printf '%s' /opt/lsf/conf
        return 0
    fi
    return 1
}

firewall_prompt_ips() {
    _fw_pi_what=$1
    _fw_pi_example=$2
    _fw_pi_allow_empty=$3
    while :; do
        printf '未从 LSF 配置获取到 %s，请输入（空格或逗号分隔的主机名/IP，输入 - 表示无，示例: %s）: ' \
            "$_fw_pi_what" "$_fw_pi_example" >&2
        _fw_pi_eof=0
        _fw_pi_ans=""
        IFS= read -r _fw_pi_ans || _fw_pi_eof=1
        if [ "$_fw_pi_eof" -eq 1 ] && [ -z "$_fw_pi_ans" ]; then
            echo "ERROR: 输入结束，无法获取 ${_fw_pi_what}。" >&2
            return 1
        fi
        if [ "$_fw_pi_ans" = "-" ] || [ "$_fw_pi_ans" = "none" ]; then
            if [ "$_fw_pi_allow_empty" -eq 1 ]; then
                printf ''
                return 0
            fi
            echo "ERROR: ${_fw_pi_what}不能为空，请重新输入。" >&2
            continue
        fi
        if [ -z "$_fw_pi_ans" ]; then
            if [ "$_fw_pi_allow_empty" -eq 1 ]; then
                printf ''
                return 0
            fi
            echo "ERROR: ${_fw_pi_what}不能为空，请重新输入。" >&2
            continue
        fi
        _fw_pi_resolved=$(firewall_resolve_list "$_fw_pi_ans") || {
            echo "ERROR: 输入中存在无法解析的主机名/IP，请重新输入。" >&2
            continue
        }
        if [ -n "$_fw_pi_resolved" ]; then
            printf '%s' "$_fw_pi_resolved"
            return 0
        fi
    done
}

firewall_prompt_node_type() {
    _fw_nt_default=$1
    _fw_nt_hint=""
    case "$_fw_nt_default" in
        master|client|compute) _fw_nt_hint=$_fw_nt_default ;;
        *) _fw_nt_hint="" ;;
    esac
    {
        echo "请选择当前节点类型:"
        echo "  1) master   管理节点"
        echo "  2) client   提交节点"
        echo "  3) compute  计算节点"
        if [ -n "$_fw_nt_hint" ]; then
            case "$_fw_nt_hint" in
                master) _fw_nt_code=1 ;;
                client) _fw_nt_code=2 ;;
                compute) _fw_nt_code=3 ;;
            esac
            printf '请输入 [1/2/3]（回车默认 %s）: ' "$_fw_nt_code"
        else
            printf '请输入 [1/2/3]: '
        fi
    } >&2
    _fw_nt_eof=0
    _fw_nt_ans=""
    IFS= read -r _fw_nt_ans || _fw_nt_eof=1
    if [ "$_fw_nt_eof" -eq 1 ] && [ -z "$_fw_nt_ans" ]; then
        echo "ERROR: 输入结束，未选择节点类型。" >&2
        return 1
    fi
    [ -n "$_fw_nt_ans" ] || _fw_nt_ans=$_fw_nt_hint
    case "$_fw_nt_ans" in
        1|master) printf 'master' ;;
        2|client) printf 'client' ;;
        3|compute) printf 'compute' ;;
        *)
            echo "ERROR: 无效的节点类型: ${_fw_nt_ans:-<空>}" >&2
            return 1
            ;;
    esac
}

firewall_emit_rule() {
    _fw_er_src=$1
    _fw_er_port=$2
    _fw_er_proto=$3
    _fw_er_rule="rule family=\"ipv4\" source address=\"${_fw_er_src}/32\" port port=\"${_fw_er_port}\" protocol=\"${_fw_er_proto}\" accept"
    if [ "$FIREWALL_ACTION" = add ]; then
        if [ "$DRY_RUN" -eq 1 ]; then
            printf "DRY-RUN: firewall-cmd --permanent --add-rich-rule '%s'\n" "$_fw_er_rule"
            FW_CHANGED=1
        elif firewall-cmd --permanent --query-rich-rule="$_fw_er_rule" >/dev/null 2>&1; then
            echo "已存在，跳过: $_fw_er_rule"
        else
            echo "添加规则: $_fw_er_rule"
            firewall-cmd --permanent --add-rich-rule="$_fw_er_rule" || exit 1
            FW_CHANGED=1
        fi
    else
        if [ "$DRY_RUN" -eq 1 ]; then
            printf "DRY-RUN: firewall-cmd --permanent --remove-rich-rule '%s'\n" "$_fw_er_rule"
            FW_CHANGED=1
        elif firewall-cmd --permanent --query-rich-rule="$_fw_er_rule" >/dev/null 2>&1; then
            echo "移除规则: $_fw_er_rule"
            firewall-cmd --permanent --remove-rich-rule="$_fw_er_rule" || exit 1
            FW_CHANGED=1
        else
            echo "不存在，跳过: $_fw_er_rule"
        fi
    fi
}

firewall_apply_sources() {
    _fw_as_port=$1
    _fw_as_proto=$2
    _fw_as_sources=$3
    for _fw_as_src in $_fw_as_sources; do
        firewall_emit_rule "$_fw_as_src" "$_fw_as_port" "$_fw_as_proto"
    done
}

firewall_main() {
    if [ "$MODE" = add-firewall-rules ]; then
        FIREWALL_ACTION=add
    else
        FIREWALL_ACTION=remove
    fi

    if [ "$DRY_RUN" -eq 0 ]; then
        [ "$(id -u)" -eq 0 ] || {
            echo "ERROR: $MODE 需要 root 权限（可先用 --dry-run 查看规则）。" >&2
            exit 1
        }
        command -v firewall-cmd >/dev/null 2>&1 || {
            echo "ERROR: firewall-cmd not found; firewalld is required." >&2
            exit 1
        }
        if ! firewall-cmd --state >/dev/null 2>&1; then
            echo "ERROR: firewalld is not running." >&2
            exit 1
        fi
    fi

    FW_CONFDIR=$(firewall_find_confdir || true)
    FW_LSF_CONF=""
    if [ -n "$FW_CONFDIR" ]; then
        FW_LSF_CONF="$FW_CONFDIR/lsf.conf"
    fi

    FW_LIM_PORT=$(firewall_conf_value LSF_LIM_PORT "$FW_LSF_CONF")
    firewall_valid_port "$FW_LIM_PORT" || FW_LIM_PORT=7869
    FW_RES_PORT=$(firewall_conf_value LSF_RES_PORT "$FW_LSF_CONF")
    firewall_valid_port "$FW_RES_PORT" || FW_RES_PORT=6878
    FW_MBD_PORT=$(firewall_conf_value LSB_MBD_PORT "$FW_LSF_CONF")
    firewall_valid_port "$FW_MBD_PORT" || FW_MBD_PORT=6881
    FW_SBD_PORT=$(firewall_conf_value LSB_SBD_PORT "$FW_LSF_CONF")
    firewall_valid_port "$FW_SBD_PORT" || FW_SBD_PORT=6882
    FW_QUERY_PORT=$(firewall_conf_value LSB_QUERY_PORT "$FW_LSF_CONF")
    if [ -n "$FW_QUERY_PORT" ] && ! firewall_valid_port "$FW_QUERY_PORT"; then
        echo "WARNING: 忽略无效的 LSB_QUERY_PORT: $FW_QUERY_PORT" >&2
        FW_QUERY_PORT=""
    fi

    FW_NIOS_RAW=$(firewall_conf_value LSF_NIOS_PORT_RANGE "$FW_LSF_CONF")
    FW_NIOS_RANGE=""
    if [ -n "$FW_NIOS_RAW" ]; then
        FW_NIOS_RANGE=$(firewall_normalize_range "$FW_NIOS_RAW" || true)
        if [ -z "$FW_NIOS_RANGE" ]; then
            echo "WARNING: 忽略无法解析的 LSF_NIOS_PORT_RANGE: $FW_NIOS_RAW" >&2
            FW_NIOS_RANGE=""
        fi
    fi
    if [ -z "$FW_NIOS_RANGE" ]; then
        echo "WARNING: LSF_NIOS_PORT_RANGE 未配置或无效，跳过 NIOS 端口规则；交互式作业（bsub -Is / eda-interactive）可能被防火墙拦截。" >&2
    fi

    # RES 远程文件服务使用本机 ephemeral 端口范围
    FW_DYN_RANGE="32768-60999"
    if [ -r /proc/sys/net/ipv4/ip_local_port_range ]; then
        _fw_lo=""
        _fw_hi=""
        read -r _fw_lo _fw_hi < /proc/sys/net/ipv4/ip_local_port_range || true
        if firewall_valid_port_range "${_fw_lo}-${_fw_hi}"; then
            FW_DYN_RANGE="${_fw_lo}-${_fw_hi}"
        fi
    fi

    # 从 LSF 配置解析 master / client / 计算节点
    FW_MASTER_IPS=""
    FW_CLIENT_IPS=""
    FW_COMPUTE_IPS=""
    FW_CLUSTER_FILE=""
    if [ -n "$FW_CONFDIR" ]; then
        _fw_master_raw=$(firewall_conf_value LSF_MASTER_LIST "$FW_LSF_CONF")
        if [ -n "$_fw_master_raw" ]; then
            FW_MASTER_IPS=$(firewall_resolve_list "$_fw_master_raw" 2>/dev/null || true)
        fi
        FW_CLUSTER_FILE=$(firewall_find_cluster_file "$FW_CONFDIR" || true)
        if [ -n "$FW_CLUSTER_FILE" ]; then
            _fw_server_raw=$(firewall_cluster_hosts "$FW_CLUSTER_FILE" server)
            _fw_client_raw=$(firewall_cluster_hosts "$FW_CLUSTER_FILE" client)
            _fw_server_ips=""
            if [ -n "$_fw_server_raw" ]; then
                _fw_server_ips=$(firewall_resolve_list "$_fw_server_raw" 2>/dev/null || true)
            fi
            if [ -n "$_fw_client_raw" ]; then
                FW_CLIENT_IPS=$(firewall_resolve_list "$_fw_client_raw" 2>/dev/null || true)
            fi
            FW_COMPUTE_IPS=$(firewall_exclude_words "$_fw_server_ips" "$FW_MASTER_IPS")
        fi
    fi

    if [ -z "$FW_MASTER_IPS" ]; then
        FW_MASTER_IPS=$(firewall_prompt_ips "master 节点" "svr.example.test 或 192.168.2.11" 0) || exit 2
    fi
    if [ -z "$FW_CLIENT_IPS" ]; then
        FW_CLIENT_IPS=$(firewall_prompt_ips "client 节点" "login.example.test 或 192.168.2.12" 1) || exit 2
    fi
    if [ -z "$FW_COMPUTE_IPS" ]; then
        FW_COMPUTE_IPS=$(firewall_prompt_ips "计算节点" "cn01.example.test 或 192.168.2.13" 1) || exit 2
    fi

    FW_SELF_IPS=$(firewall_self_ips)
    FW_DETECTED=""
    for _fw_ip in $FW_SELF_IPS; do
        case " $FW_MASTER_IPS " in *" $_fw_ip "*) FW_DETECTED=master; break ;; esac
        case " $FW_CLIENT_IPS " in *" $_fw_ip "*) FW_DETECTED=client; break ;; esac
        case " $FW_COMPUTE_IPS " in *" $_fw_ip "*) FW_DETECTED=compute; break ;; esac
    done

    FW_ROLE=$(firewall_prompt_node_type "$FW_DETECTED") || exit 2

    echo "LSF 配置目录: ${FW_CONFDIR:-<未找到>}"
    echo "LSF 集群文件: ${FW_CLUSTER_FILE:-<未找到>}"
    echo "节点类型: $FW_ROLE"
    echo "master 节点 : ${FW_MASTER_IPS:-<无>}"
    echo "client 节点 : ${FW_CLIENT_IPS:-<无>}"
    echo "计算节点    : ${FW_COMPUTE_IPS:-<无>}"
    echo "端口: LIM=$FW_LIM_PORT RES=$FW_RES_PORT MBD=$FW_MBD_PORT SBD=$FW_SBD_PORT QUERY=${FW_QUERY_PORT:-<未配置>}"
    if [ -n "$FW_NIOS_RANGE" ]; then
        echo "NIOS 端口范围: $FW_NIOS_RANGE"
    fi
    echo "RES 动态端口范围: $FW_DYN_RANGE"
    echo

    FW_ALL_OTHER=$(firewall_uniq_words "$FW_MASTER_IPS $FW_CLIENT_IPS $FW_COMPUTE_IPS")
    FW_ALL_OTHER=$(firewall_exclude_words "$FW_ALL_OTHER" "$FW_SELF_IPS")
    FW_SUBMIT_OTHER=$(firewall_uniq_words "$FW_CLIENT_IPS $FW_MASTER_IPS")
    FW_SUBMIT_OTHER=$(firewall_exclude_words "$FW_SUBMIT_OTHER" "$FW_SELF_IPS")
    FW_MASTER_OTHER=$(firewall_exclude_words "$FW_MASTER_IPS" "$FW_SELF_IPS")
    FW_CHANGED=0

    case "$FW_ROLE" in
        master)
            firewall_apply_sources "$FW_LIM_PORT" tcp "$FW_ALL_OTHER"
            firewall_apply_sources "$FW_LIM_PORT" udp "$FW_ALL_OTHER"
            firewall_apply_sources "$FW_MBD_PORT" tcp "$FW_ALL_OTHER"
            if [ -n "$FW_QUERY_PORT" ] && [ "$FW_QUERY_PORT" != "$FW_MBD_PORT" ]; then
                firewall_apply_sources "$FW_QUERY_PORT" tcp "$FW_ALL_OTHER"
            fi
            [ -n "$FW_NIOS_RANGE" ] && firewall_apply_sources "$FW_NIOS_RANGE" tcp "$FW_ALL_OTHER"
            ;;
        client)
            if [ -z "$FW_NIOS_RANGE" ]; then
                if [ "$FIREWALL_ACTION" = add ]; then
                    echo "client 节点无需放行 LSF 守护进程端口；未配置 NIOS 端口范围，无规则可添加。"
                else
                    echo "client 节点无需放行 LSF 守护进程端口；未配置 NIOS 端口范围，无规则可移除。"
                fi
            else
                firewall_apply_sources "$FW_NIOS_RANGE" tcp "$FW_ALL_OTHER"
            fi
            ;;
        compute)
            firewall_apply_sources "$FW_LIM_PORT" tcp "$FW_ALL_OTHER"
            firewall_apply_sources "$FW_LIM_PORT" udp "$FW_ALL_OTHER"
            firewall_apply_sources "$FW_RES_PORT" tcp "$FW_ALL_OTHER"
            firewall_apply_sources "$FW_SBD_PORT" tcp "$FW_MASTER_OTHER"
            firewall_apply_sources "$FW_DYN_RANGE" tcp "$FW_SUBMIT_OTHER"
            if [ -n "$FW_NIOS_RANGE" ]; then
                firewall_apply_sources "$FW_NIOS_RANGE" tcp "$FW_ALL_OTHER"
            fi
            ;;
    esac

    if [ "$FW_CHANGED" -eq 1 ]; then
        if [ "$DRY_RUN" -eq 1 ]; then
            echo "DRY-RUN: firewall-cmd --reload"
        else
            echo "重新加载 firewalld 配置..."
            firewall-cmd --reload || {
                echo "ERROR: firewall-cmd --reload failed." >&2
                exit 1
            }
        fi
    else
        echo "没有需要变更的防火墙规则。"
    fi

    if [ "$FIREWALL_ACTION" = add ]; then
        echo "已完成防火墙规则添加（节点类型: $FW_ROLE）。"
    else
        echo "已完成防火墙规则移除（节点类型: $FW_ROLE）。"
    fi
}
