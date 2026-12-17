# eda-workspace tcsh Tab 补全
# 由 etc/profile.d/eda.csh 在交互 tcsh 中加载；未加载时可手动 source 本文件。
# 候选生成逻辑复用 etc/completions/eda-complete.bash（内部调用 eda.bash 的函数），
# 命令之后参数的文件名回退也由该脚本产生。

if ( ! $?EDA_ROOT ) then
    setenv EDA_ROOT /shared/eda
endif

set _eda_comp_helper = "$EDA_ROOT/etc/completions/eda-complete.bash"

complete eda-run 'p/*/`bash "$_eda_comp_helper" run`/'
complete eda-gui 'p/*/`bash "$_eda_comp_helper" gui`/'