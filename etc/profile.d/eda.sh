#!/bin/sh
# EDA 全局环境初始化（Bash/POSIX Shell）
# 由 /etc/profile.d/eda.sh 或登录脚本 source。
# 只设置环境变量，不加载 LSF，也不加载具体 EDA 软件。

# EDA 根目录
: "${EDA_ROOT:=/shared/eda}"
: "${EDA_CONFIG:=$EDA_ROOT/etc/eda.conf}"
: "${EDA_SOFTWARE_ROOT:=/shared/cad}"
export EDA_ROOT EDA_CONFIG EDA_SOFTWARE_ROOT

# EDA Modulefiles
case ":${MODULEPATH:-}:" in
    *":$EDA_ROOT/modulefiles:"*) ;;
    *) MODULEPATH="$EDA_ROOT/modulefiles${MODULEPATH:+:$MODULEPATH}" ;;
esac
export MODULEPATH

# 站点定制 modulefiles（前置，同名遮蔽包定义）
case ":${MODULEPATH:-}:" in
    *":$EDA_ROOT/site/modulefiles:"*) ;;
    *) MODULEPATH="$EDA_ROOT/site/modulefiles${MODULEPATH:+:$MODULEPATH}" ;;
esac
export MODULEPATH

# 登录时读取的辅助文件根：默认 EDA_ROOT；生成的系统登录脚本会指向本地快照，
# 避免登录阶段访问 NFS/autofs。
_eda_local_env_dir=${_EDA_LOCAL_ENV_DIR:-$EDA_ROOT}

# 站点全局环境（license 服务器等），未创建时零影响
if [ -r "$_eda_local_env_dir/site/env.sh" ]; then
    . "$_eda_local_env_dir/site/env.sh"
fi

# EDA 命令
case ":${PATH:-}:" in
    *":$EDA_ROOT/bin:"*) ;;
    *) PATH="$EDA_ROOT/bin${PATH:+:$PATH}" ;;
esac
export PATH

# 交互 Bash 的 Tab 补全（非交互 shell 不加载）
case $- in
    *i*)
        if [ -r "$_eda_local_env_dir/etc/completions/eda.bash" ]; then
            . "$_eda_local_env_dir/etc/completions/eda.bash"
        fi
        ;;
esac
unset _eda_local_env_dir
