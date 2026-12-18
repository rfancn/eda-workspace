# 站点 license 环境变量（提取自 192.168.2.13 现有配置）
# 登录时由 profile.d 在 module load 之前 source；用户已设置的变量优先。

if [ -z "${EDA_LICENSE_ROOT:-}" ]; then
    EDA_LICENSE_ROOT=/shared/cad/license
fi
export EDA_LICENSE_ROOT

: "${LM_LICENSE_FILE:=/local/CAD/license/cadence_20201210.dat:27770@192.168.2.13:27006@192.168.20.120:5995@192.168.20.120:27005@192.168.20.120:59001@192.168.20.120}"
export LM_LICENSE_FILE
: "${SNPSLMD_LICENSE_FILE:=27000@192.168.2.13}"
export SNPSLMD_LICENSE_FILE
: "${MGLS_LICENSE_FILE:=$EDA_LICENSE_ROOT/mentor_Linux180.dat}"
export MGLS_LICENSE_FILE
