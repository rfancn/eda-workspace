#!/bin/sh
# EDA 全局配置读取逻辑
# 在命令脚本中 source 本文件后，可使用 EDA_* 变量。
# 优先级：用户环境变量 > etc/apps.d > etc/eda.conf > 脚本内置默认值。

EDA_ROOT=${EDA_ROOT:-/shared/eda}
EDA_CONFIG=${EDA_CONFIG:-$EDA_ROOT/etc/eda.conf}

# 读取全局配置
if [ -r "$EDA_CONFIG" ]; then
    . "$EDA_CONFIG"
fi

# 读取当前应用的配置；EDA_APP 由软件 Modulefile 设置
case "${EDA_APP:-}" in
    ''|*[!A-Za-z0-9_-]*)
        ;;
    *)
        if [ -r "$EDA_ROOT/etc/apps.d/$EDA_APP.conf" ]; then
            . "$EDA_ROOT/etc/apps.d/$EDA_APP.conf"
        fi
        ;;
esac
