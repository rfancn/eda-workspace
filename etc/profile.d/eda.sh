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

# 站点定制 modulefiles（前置，同名遮蔽包定义）
case ":${MODULEPATH:-}:" in
    *":$EDA_ROOT/site/modulefiles:"*) ;;
    *) MODULEPATH="$EDA_ROOT/site/modulefiles${MODULEPATH:+:$MODULEPATH}" ;;
esac
export MODULEPATH

# 站点全局环境（license 服务器等），未创建时零影响
if [ -r "$EDA_ROOT/site/env.sh" ]; then
    . "$EDA_ROOT/site/env.sh"
fi

# EDA 命令
case ":${PATH:-}:" in
    *":$EDA_ROOT/bin:"*) ;;
    *) PATH="$EDA_ROOT/bin${PATH:+:$PATH}" ;;
esac
export PATH
