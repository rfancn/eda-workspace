#!/bin/sh
# 生成系统级 EDA 登录脚本（由 install.sh environment 调用）
# 用法: eda_write_profile PROFILE_DIR EDA_ROOT LSF_ROOT
# 登录脚本只读取 PROFILE_DIR/eda.d 下的本地快照，避免 NFS/autofs 故障阻塞登录。

eda_write_profile() {
    _pdir=$1
    _eda_root=$2
    _lsf_root=$3

    [ -d "$_pdir" ] || { echo "ERROR: Profile directory does not exist: $_pdir" >&2; return 1; }
    [ -w "$_pdir" ] || { echo "ERROR: Profile directory is not writable: $_pdir" >&2; return 1; }

    _local_dir=$_pdir/eda.d
    _tmp_snap=$(mktemp -d "$_pdir/.eda.d.XXXXXX") || { echo "ERROR: Failed to create profile snapshot" >&2; return 1; }
    chmod 755 "$_tmp_snap" || { rm -rf "$_tmp_snap"; echo "ERROR: Failed to set permissions on $_local_dir" >&2; return 1; }

    # 将登录阶段需要读取的文件复制为本地快照；LSF/site/补全文件缺失时跳过
    _snap_failed=0
    _snap_put() {
        _snap_src=$1
        _snap_rel=$2
        _snap_required=$3
        if [ ! -r "$_snap_src" ]; then
            [ "$_snap_required" -eq 1 ] || return 0
            echo "ERROR: Required profile file not found: $_snap_src" >&2
            return 1
        fi
        mkdir -p "$_tmp_snap/$(dirname "$_snap_rel")" || return 1
        cp "$_snap_src" "$_tmp_snap/$_snap_rel" || return 1
        chmod 644 "$_tmp_snap/$_snap_rel" || return 1
    }
    _snap_put "$_eda_root/etc/profile.d/eda.sh" "etc/profile.d/eda.sh" 1 || _snap_failed=1
    _snap_put "$_eda_root/etc/profile.d/eda.csh" "etc/profile.d/eda.csh" 1 || _snap_failed=1
    _snap_put "$_lsf_root/conf/profile.lsf" "profile.lsf" 0 || _snap_failed=1
    _snap_put "$_lsf_root/conf/cshrc.lsf" "cshrc.lsf" 0 || _snap_failed=1
    _snap_put "$_eda_root/site/env.sh" "site/env.sh" 0 || _snap_failed=1
    _snap_put "$_eda_root/site/env.csh" "site/env.csh" 0 || _snap_failed=1
    _snap_put "$_eda_root/etc/completions/eda.bash" "etc/completions/eda.bash" 0 || _snap_failed=1
    _snap_put "$_eda_root/etc/completions/eda.tcsh" "etc/completions/eda.tcsh" 0 || _snap_failed=1
    if [ "$_snap_failed" -ne 0 ]; then
        rm -rf "$_tmp_snap"
        return 1
    fi

    # 渲染生成脚本模板（替换站点路径并设置权限）
    _gen_profile() {
        _gen_dst=$1
        if ! sed -e "s|@EDA_ROOT@|$_eda_root|g" -e "s|@LOCAL_DIR@|$_local_dir|g" > "$_gen_dst"; then
            echo "ERROR: Failed to generate $_gen_dst" >&2
            return 1
        fi
        chmod 644 "$_gen_dst"
    }

    # 手动加载脚本（供 root 等跳过登录初始化的账户 source）
    if ! _gen_profile "$_tmp_snap/load.sh" <<'EOF'
#!/bin/sh
# 由 eda-workspace install.sh 生成；升级请重新执行 install.sh environment
# 手动加载 LSF/EDA 本地快照环境（root 等跳过登录初始化的账户可直接 source）
# 用法: . @LOCAL_DIR@/load.sh
if [ -z "${EDA_ROOT:-}" ]; then
    EDA_ROOT='@EDA_ROOT@'
fi
export EDA_ROOT

# 以下文件为安装时复制的本地快照，不访问 NFS
_EDA_LOCAL_ENV_DIR='@LOCAL_DIR@'

# LSF 环境（本地快照）
if [ -r "$_EDA_LOCAL_ENV_DIR/profile.lsf" ]; then
    . "$_EDA_LOCAL_ENV_DIR/profile.lsf"
fi

# EDA 环境（本地快照）
if [ -r "$_EDA_LOCAL_ENV_DIR/etc/profile.d/eda.sh" ]; then
    . "$_EDA_LOCAL_ENV_DIR/etc/profile.d/eda.sh"
fi
unset _EDA_LOCAL_ENV_DIR
EOF
    then
        rm -rf "$_tmp_snap"
        return 1
    fi

    if ! _gen_profile "$_tmp_snap/load.csh" <<'EOF'
# 由 eda-workspace install.sh 生成；升级请重新执行 install.sh environment
# 手动加载 LSF/EDA 本地快照环境（root 等跳过登录初始化的账户可直接 source）
# 用法: source @LOCAL_DIR@/load.csh
if ( ! $?EDA_ROOT ) setenv EDA_ROOT '@EDA_ROOT@'

# 以下文件为安装时复制的本地快照，不访问 NFS
set _EDA_LOCAL_ENV_DIR = '@LOCAL_DIR@'

# LSF 环境（本地快照）
if ( -r "$_EDA_LOCAL_ENV_DIR/cshrc.lsf" ) then
    source "$_EDA_LOCAL_ENV_DIR/cshrc.lsf"
endif

# EDA 环境（本地快照）
if ( -r "$_EDA_LOCAL_ENV_DIR/etc/profile.d/eda.csh" ) then
    source "$_EDA_LOCAL_ENV_DIR/etc/profile.d/eda.csh"
endif
unset _EDA_LOCAL_ENV_DIR
EOF
    then
        rm -rf "$_tmp_snap"
        return 1
    fi

    _tmp_sh=$(mktemp "$_pdir/.eda.sh.XXXXXX") || { rm -rf "$_tmp_snap"; echo "ERROR: Failed to create temp profile" >&2; return 1; }
    if ! _gen_profile "$_tmp_sh" <<'EOF'
#!/bin/sh
# 由 eda-workspace install.sh 生成；升级请重新执行 install.sh environment
# root 登录不初始化 EDA/LSF，避免 NFS/autofs 故障阻塞 root 排障登录
if [ "$(id -u)" -eq 0 ]; then
    return 0
fi
_EDA_LOCAL_ENV_DIR='@LOCAL_DIR@'
if [ -r "$_EDA_LOCAL_ENV_DIR/load.sh" ]; then
    . "$_EDA_LOCAL_ENV_DIR/load.sh"
fi
unset _EDA_LOCAL_ENV_DIR
EOF
    then
        rm -f "$_tmp_sh"
        rm -rf "$_tmp_snap"
        return 1
    fi

    _tmp_csh=$(mktemp "$_pdir/.eda.csh.XXXXXX") || { rm -f "$_tmp_sh"; rm -rf "$_tmp_snap"; echo "ERROR: Failed to create temp profile" >&2; return 1; }
    if ! _gen_profile "$_tmp_csh" <<'EOF'
# 由 eda-workspace install.sh 生成；升级请重新执行 install.sh environment
# root 登录不初始化 EDA/LSF，避免 NFS/autofs 故障阻塞 root 排障登录
if ( `id -u` != 0 ) then
set _EDA_LOCAL_ENV_DIR = '@LOCAL_DIR@'
if ( -r "$_EDA_LOCAL_ENV_DIR/load.csh" ) then
    source "$_EDA_LOCAL_ENV_DIR/load.csh"
endif
unset _EDA_LOCAL_ENV_DIR
endif
EOF
    then
        rm -f "$_tmp_sh" "$_tmp_csh"
        rm -rf "$_tmp_snap"
        return 1
    fi

    # 快照目录需要非 root 用户可遍历（mktemp -d 默认 700，嵌套目录可能受 root umask 影响）
    if ! find "$_tmp_snap" -type d -exec chmod 755 {} +; then
        rm -f "$_tmp_sh" "$_tmp_csh"
        rm -rf "$_tmp_snap"
        echo "ERROR: Failed to set permissions on $_local_dir" >&2
        return 1
    fi

    rm -rf -- "$_local_dir" || { rm -f "$_tmp_sh" "$_tmp_csh"; rm -rf "$_tmp_snap"; echo "ERROR: Failed to replace $_local_dir" >&2; return 1; }
    mv "$_tmp_snap" "$_local_dir" || { rm -f "$_tmp_sh" "$_tmp_csh"; echo "ERROR: Failed to install $_local_dir" >&2; return 1; }
    mv "$_tmp_sh" "$_pdir/eda.sh" || { rm -f "$_tmp_sh" "$_tmp_csh"; echo "ERROR: Failed to generate $_pdir/eda.sh" >&2; return 1; }
    mv "$_tmp_csh" "$_pdir/eda.csh" || { rm -f "$_tmp_csh"; echo "ERROR: Failed to generate $_pdir/eda.csh" >&2; return 1; }

    echo "已生成: $_pdir/eda.sh"
    echo "已生成: $_pdir/eda.csh"
    echo "已生成本地快照: $_local_dir"

    # 旧 lsf.sh / lsf.csh 已并入 eda.sh / eda.csh：备份后停用，避免重复 source
    for _legacy in "$_pdir/lsf.sh" "$_pdir/lsf.csh"; do
        [ -e "$_legacy" ] || continue
        _bak="$_legacy.bak.$(date +%Y%m%d%H%M%S)"
        [ -e "$_bak" ] && _bak="$_bak.$$"
        if mv "$_legacy" "$_bak"; then
            echo "已备份并停用: $_legacy -> $_bak"
        else
            echo "WARNING: 无法备份 $_legacy" >&2
        fi
    done
    return 0
}