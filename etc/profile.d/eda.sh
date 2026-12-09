#!/bin/sh
# EDA 全局环境初始化（Bash/POSIX Shell）
# 由 /etc/profile.d/eda.sh 或登录脚本 source。
# 只设置环境变量，不加载 LSF，也不加载具体 EDA 软件。

# EDA 根目录
: "${EDA_ROOT:=/shared/eda}"
: "${EDA_CONFIG:=$EDA_ROOT/etc/eda.conf}"
: "${EDA_SOFTWARE_ROOT:=$EDA_ROOT/software}"
export EDA_ROOT EDA_CONFIG EDA_SOFTWARE_ROOT

# EDA Modulefiles
case ":${MODULEPATH:-}:" in
    *":$EDA_ROOT/modulefiles:"*) ;;
    *) MODULEPATH="$EDA_ROOT/modulefiles${MODULEPATH:+:$MODULEPATH}" ;;
esac
export MODULEPATH

# EDA 命令
case ":${PATH:-}:" in
    *":$EDA_ROOT/bin:"*) ;;
    *) PATH="$EDA_ROOT/bin${PATH:+:$PATH}" ;;
esac
export PATH
