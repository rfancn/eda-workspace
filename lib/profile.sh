#!/bin/sh
# 生成系统级 EDA 登录脚本（由 install.sh --with-profile 调用）
# 用法: eda_write_profile PROFILE_DIR EDA_ROOT LSF_ROOT

eda_write_profile() {
    _pdir=$1
    _eda_root=$2
    _lsf_root=$3

    [ -d "$_pdir" ] || { echo "ERROR: Profile directory does not exist: $_pdir" >&2; return 1; }
    [ -w "$_pdir" ] || { echo "ERROR: Profile directory is not writable: $_pdir" >&2; return 1; }

    _tmp_sh=$(mktemp "$_pdir/.eda.sh.XXXXXX") || { echo "ERROR: Failed to create temp profile" >&2; return 1; }
    if ! sed -e "s|@EDA_ROOT@|$_eda_root|g" -e "s|@LSF_ROOT@|$_lsf_root|g" > "$_tmp_sh" <<'EOF'
#!/bin/sh
# 由 eda-workspace install.sh 生成；升级请重新执行 install.sh --with-profile
if [ -z "${EDA_ROOT:-}" ]; then
    EDA_ROOT='@EDA_ROOT@'
fi
export EDA_ROOT

# EDA 环境
if [ -r "$EDA_ROOT/etc/profile.d/eda.sh" ]; then
    . "$EDA_ROOT/etc/profile.d/eda.sh"
fi

# LSF 环境（合并自 /etc/profile.d/lsf.sh）
if [ -r '@LSF_ROOT@/conf/profile.lsf' ]; then
    . '@LSF_ROOT@/conf/profile.lsf'
fi
EOF
    then
        rm -f "$_tmp_sh"
        echo "ERROR: Failed to generate $_pdir/eda.sh" >&2
        return 1
    fi
    chmod 644 "$_tmp_sh" || { rm -f "$_tmp_sh"; return 1; }
    mv "$_tmp_sh" "$_pdir/eda.sh" || { rm -f "$_tmp_sh"; return 1; }

    _tmp_csh=$(mktemp "$_pdir/.eda.csh.XXXXXX") || { echo "ERROR: Failed to create temp profile" >&2; return 1; }
    if ! sed -e "s|@EDA_ROOT@|$_eda_root|g" -e "s|@LSF_ROOT@|$_lsf_root|g" > "$_tmp_csh" <<'EOF'
# 由 eda-workspace install.sh 生成；升级请重新执行 install.sh --with-profile
if ( ! $?EDA_ROOT ) setenv EDA_ROOT '@EDA_ROOT@'

# EDA 环境
if ( -r "$EDA_ROOT/etc/profile.d/eda.csh" ) then
    source "$EDA_ROOT/etc/profile.d/eda.csh"
endif

# LSF 环境（合并自 /etc/profile.d/lsf.csh）
if ( -r '@LSF_ROOT@/conf/cshrc.lsf' ) then
    source '@LSF_ROOT@/conf/cshrc.lsf'
endif
EOF
    then
        rm -f "$_tmp_csh"
        echo "ERROR: Failed to generate $_pdir/eda.csh" >&2
        return 1
    fi
    chmod 644 "$_tmp_csh" || { rm -f "$_tmp_csh"; return 1; }
    mv "$_tmp_csh" "$_pdir/eda.csh" || { rm -f "$_tmp_csh"; return 1; }

    echo "已生成: $_pdir/eda.sh"
    echo "已生成: $_pdir/eda.csh"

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