# EDA 全局环境初始化（C Shell）
# 由 /etc/csh.cshrc、/etc/csh.login 或 /etc/profile.d/eda.csh source。
# 只设置环境变量，不加载 LSF，也不加载具体 EDA 软件。

if ( ! $?EDA_ROOT ) then
    setenv EDA_ROOT /shared/eda
endif
if ( ! $?EDA_CONFIG ) then
    setenv EDA_CONFIG $EDA_ROOT/etc/eda.conf
endif
if ( ! $?EDA_SOFTWARE_ROOT ) then
    setenv EDA_SOFTWARE_ROOT /shared/cad
endif

if ( ! $?MODULEPATH ) then
    setenv MODULEPATH ""
endif
if ( ":"$MODULEPATH":" !~ *":$EDA_ROOT/modulefiles:"* ) then
    if ( "$MODULEPATH" == "" ) then
        setenv MODULEPATH "$EDA_ROOT/modulefiles"
    else
        setenv MODULEPATH "$EDA_ROOT/modulefiles:$MODULEPATH"
    endif
endif

# 站点定制 modulefiles（前置，同名遮蔽包定义）
if ( ":"$MODULEPATH":" !~ *":$EDA_ROOT/site/modulefiles:"* ) then
    setenv MODULEPATH "$EDA_ROOT/site/modulefiles:$MODULEPATH"
endif

# 站点全局环境（license 服务器等），未创建时零影响
if ( -r "$EDA_ROOT/site/env.csh" ) then
    source "$EDA_ROOT/site/env.csh"
endif

if ( ! $?PATH ) then
    setenv PATH ""
endif
if ( ":${PATH}:" !~ *":$EDA_ROOT/bin:"* ) then
    if ( "$PATH" == "" ) then
        setenv PATH "$EDA_ROOT/bin"
    else
        setenv PATH "$EDA_ROOT/bin:$PATH"
    endif
endif

# 交互 tcsh 的 Tab 补全（原生 bsd-csh 不支持 complete，自动跳过）
if ( $?tcsh && $?prompt ) then
    if ( -r "$EDA_ROOT/etc/completions/eda.tcsh" ) then
        source "$EDA_ROOT/etc/completions/eda.tcsh"
    endif
endif
