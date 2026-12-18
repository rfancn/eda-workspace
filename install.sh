#!/bin/sh

# EDA Workspace 安装脚本
# 用法: ./install.sh [options] [full|package|environment|lsf-apps|add-firewall-rules|remove-firewall-rules]

set -u

PREFIX=/shared/eda
DRY_RUN=0
MODE=full
MODE_SET=0
FORCE=0
PROFILE_DIR=/etc/profile.d
EDA_ROOT_OPT=""
LSF_ROOT_OPT=""
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd) || exit 1
if [ ! -r "$SCRIPT_DIR/lib/profile.sh" ]; then
    echo "ERROR: Missing installer library: $SCRIPT_DIR/lib/profile.sh" >&2
    exit 1
fi
. "$SCRIPT_DIR/lib/profile.sh"
if [ ! -r "$SCRIPT_DIR/lib/firewall.sh" ]; then
    echo "ERROR: Missing installer library: $SCRIPT_DIR/lib/firewall.sh" >&2
    exit 1
fi
. "$SCRIPT_DIR/lib/firewall.sh"

usage() {
    cat <<EOF
Usage: $0 [options] [mode]

Modes:
  full                   安装/升级包 + 生成登录脚本 + 接入 LSF profiles（默认）
  package                仅安装/升级包文件
  environment            仅生成登录环境（/etc/profile.d/eda.sh|csh 及本地快照）
  lsf-apps               仅接入 LSF Application Profile
  add-firewall-rules     在当前节点按角色添加 LSF firewalld 规则
  remove-firewall-rules  在当前节点按角色移除 LSF firewalld 规则

Options:
  --prefix DIR      安装目录（默认 /shared/eda）
  --dry-run         只显示操作，不实际写入
  --eda-root DIR    生成脚本中的 EDA_ROOT（默认 --prefix 的值）
  --lsf-root DIR    LSF 安装根目录（默认自动探测，失败回退 /opt/lsf）
  --force           覆盖已有 etc/eda.conf 和 apps.d 配置
  -h, --help        显示帮助
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --prefix)
            [ $# -ge 2 ] || { usage >&2; exit 2; }
            PREFIX=$2
            shift 2
            ;;
        --dry-run)
            DRY_RUN=1
            shift
            ;;
        --eda-root)
            [ $# -ge 2 ] && [ -n "$2" ] || { usage >&2; exit 2; }
            EDA_ROOT_OPT=$2
            shift 2
            ;;
        --lsf-root)
            [ $# -ge 2 ] && [ -n "$2" ] || { usage >&2; exit 2; }
            LSF_ROOT_OPT=$2
            shift 2
            ;;
        --force)
            FORCE=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        -*)
            echo "Unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
        *)
            [ "$MODE_SET" -eq 0 ] || { echo "ERROR: Only one mode may be specified." >&2; usage >&2; exit 2; }
            case "$1" in
                full|package|environment|lsf-apps|add-firewall-rules|remove-firewall-rules) MODE=$1 ;;
                *)
                    echo "ERROR: Unknown mode: $1" >&2
                    usage >&2
                    exit 2
                    ;;
            esac
            MODE_SET=1
            shift
            ;;
    esac
done

# 必须为绝对路径，后续 rm -rf 只允许落在规范化后的包属子目录
case "$PREFIX" in
    /*) ;;
    *)
        echo "ERROR: Prefix must be an absolute path: $PREFIX" >&2
        exit 2
        ;;
esac

# 折叠重复斜杠并去除末尾单个斜杠（根目录保持原样，交给下方非法检查拒绝）
PREFIX=$(printf '%s' "$PREFIX" | sed 's|//*|/|g')
case "$PREFIX" in
    /) ;;
    */) PREFIX=${PREFIX%/} ;;
esac

# 拒绝根目录及 . / .. 路径分量
case "$PREFIX" in
    /|*/.|*/..|*/./*|*/../*)
        echo "ERROR: Invalid prefix: $PREFIX" >&2
        exit 2
        ;;
esac

# 校验并规范化生成脚本中使用的绝对路径；仅允许可安全嵌入的字符
normalize_path() {
    _path=$1
    case "$_path" in
        /*) ;;
        *)
            echo "ERROR: Path must be absolute: $_path" >&2
            return 2
            ;;
    esac
    _path=$(printf '%s' "$_path" | sed 's|//*|/|g')
    case "$_path" in
        /) ;;
        */) _path=${_path%/} ;;
    esac
    case "$_path" in
        /|*/.|*/..|*/./*|*/../*)
            echo "ERROR: Invalid path: $_path" >&2
            return 2
            ;;
    esac
    case "$_path" in
        *[!A-Za-z0-9._/-]*)
            echo "ERROR: Invalid characters in path: $_path" >&2
            return 2
            ;;
    esac
    printf '%s' "$_path"
}

if [ -n "$EDA_ROOT_OPT" ]; then
    EDA_ROOT_OPT=$(normalize_path "$EDA_ROOT_OPT") || exit 2
fi
if [ -n "$LSF_ROOT_OPT" ]; then
    LSF_ROOT_OPT=$(normalize_path "$LSF_ROOT_OPT") || exit 2
fi

# 登录脚本生成要求 /etc/profile.d 已存在且可写（通常需要 root）
if { [ "$MODE" = full ] || [ "$MODE" = environment ]; } && [ "$DRY_RUN" -eq 0 ]; then
    [ -d "$PROFILE_DIR" ] || { echo "ERROR: Profile directory does not exist: $PROFILE_DIR" >&2; exit 1; }
    [ -w "$PROFILE_DIR" ] || { echo "ERROR: Generating login scripts requires write access to $PROFILE_DIR (run as root)." >&2; exit 1; }
fi

run() {
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "DRY-RUN: $*"
    else
        "$@" || { echo "ERROR: Command failed: $*" >&2; exit 1; }
    fi
}

copy_file() {
    src=$1
    dst=$2
    override=$3

    if [ -e "$dst" ] && [ "$override" -ne 1 ] && [ "$FORCE" -ne 1 ]; then
        echo "保留已有文件: $dst"
        return 0
    fi

    echo "安装: $dst"
    run mkdir -p "$(dirname "$dst")"
    run cp -a "$src" "$dst"
}

# 交互读取路径；回车沿用默认值。提示写 stderr，值写 stdout 供命令替换捕获。
prompt_path() {
    _label=$1
    _default=$2
    printf '%s [%s]: ' "$_label" "$_default" >&2
    IFS= read -r _answer || _answer=
    [ -n "$_answer" ] || _answer=$_default
    printf '%s' "$_answer"
}


if [ "$MODE" = full ] || [ "$MODE" = package ]; then

# 以物理路径比较源目录与目标目录，避免 "."、尾斜杠或符号链接导致误判
SCRIPT_DIR_CANON=$(CDPATH= cd -- "$SCRIPT_DIR" && pwd -P) || exit 1
if [ -d "$PREFIX" ]; then
    PREFIX_CANON=$(CDPATH= cd -- "$PREFIX" && pwd -P) || exit 1
else
    PREFIX_CANON=$PREFIX
fi

if [ "$SCRIPT_DIR_CANON" != "$PREFIX_CANON" ]; then
    run mkdir -p "$PREFIX"

    for dir in bin lib modulefiles doc tests; do
        if [ ! -d "$SCRIPT_DIR/$dir" ]; then
            if [ "$dir" = "tests" ]; then
                # tests 可选：源缺失时清理目标端既有的包属 tests 目录
                if [ -e "$PREFIX/tests" ]; then
                    run rm -rf -- "$PREFIX/tests"
                fi
                continue
            fi
            echo "ERROR: Missing source directory: $SCRIPT_DIR/$dir" >&2
            exit 1
        fi
        echo "安装目录: $PREFIX/$dir（整体替换）"
        if [ -e "$PREFIX/$dir" ]; then
            run rm -rf -- "$PREFIX/$dir"
        fi
        run cp -a "$SCRIPT_DIR/$dir" "$PREFIX/"
    done

    # 全局和应用配置：默认保留已有文件
    copy_file "$SCRIPT_DIR/etc/eda.conf" "$PREFIX/etc/eda.conf" 0
    for f in "$SCRIPT_DIR"/etc/apps.d/*.conf; do
        [ -e "$f" ] || continue
        copy_file "$f" "$PREFIX/etc/apps.d/$(basename "$f")" 0
    done

    # LSF profile 内置文件：项目包属，随包更新
    if [ -d "$SCRIPT_DIR/etc/lsf" ]; then
        for f in "$SCRIPT_DIR"/etc/lsf/*; do
            [ -e "$f" ] || continue
            copy_file "$f" "$PREFIX/etc/lsf/$(basename "$f")" 1
        done
    fi

    # profile.d 属于代码，始终更新
    for f in "$SCRIPT_DIR"/etc/profile.d/*; do
        [ -e "$f" ] || continue
        copy_file "$f" "$PREFIX/etc/profile.d/$(basename "$f")" 1
    done

    # completions 属于代码，始终更新
    if [ -d "$SCRIPT_DIR/etc/completions" ]; then
        for f in "$SCRIPT_DIR"/etc/completions/*; do
            [ -e "$f" ] || continue
            copy_file "$f" "$PREFIX/etc/completions/$(basename "$f")" 1
        done
    fi

    copy_file "$SCRIPT_DIR/install.sh" "$PREFIX/install.sh" 1
else
    echo "安装目录与源目录相同，跳过复制。"
fi

# site 站点层骨架：就地与异地安装均需创建，只创建，永不覆盖内容
run mkdir -p "$PREFIX/site/modulefiles"

if [ "$DRY_RUN" -eq 0 ]; then
    for f in "$PREFIX"/bin/*; do
        [ -e "$f" ] && chmod 755 "$f"
    done
    for f in "$PREFIX"/lib/* "$PREFIX"/etc/eda.conf "$PREFIX"/etc/apps.d/*.conf "$PREFIX"/etc/profile.d/* "$PREFIX"/etc/completions/*; do
        [ -e "$f" ] && chmod 644 "$f"
    done
    if [ -d "$PREFIX/modulefiles" ]; then
        find "$PREFIX/modulefiles" -type f -exec chmod 644 {} \;
    fi
    for f in "$PREFIX"/doc/* "$PREFIX"/tests/*; do
        [ -f "$f" ] && chmod 644 "$f"
    done
    [ -e "$PREFIX/install.sh" ] && chmod 755 "$PREFIX/install.sh"
fi

fi # MODE=full|package

if [ "$MODE" = full ] || [ "$MODE" = lsf-apps ]; then
    if [ -z "${LSF_ENVDIR:-}" ]; then
        echo "ERROR: LSF_ENVDIR is not set. Initialize the LSF environment first." >&2
        exit 1
    fi
    # 定位唯一集群 configdir；无匹配时 glob 保持字面量，由 -d 检查捕获
    set -- "$LSF_ENVDIR"/lsbatch/*/configdir
    if [ $# -eq 1 ] && [ ! -d "$1" ]; then
        echo "ERROR: No cluster configdir found under $LSF_ENVDIR/lsbatch/." >&2
        exit 1
    fi
    if [ $# -ne 1 ]; then
        echo "ERROR: Expected exactly one cluster configdir under $LSF_ENVDIR/lsbatch/, found $#." >&2
        echo "Handle multiple clusters manually." >&2
        exit 1
    fi
    if [ ! -w "$1" ]; then
        echo "ERROR: LSF configdir not writable: $1 (need LSF admin/root)." >&2
        exit 1
    fi
    LSB_APP_FILE="$1/lsb.applications"
    INCLUDE_LINE="#INCLUDE \"$PREFIX/etc/lsf/lsb.applications.eda\""
    _include_path_re=$(printf '%s' "$PREFIX/etc/lsf/lsb.applications.eda" | sed 's/\./\\./g')
    # 非 dry-run 时内置 profile 必须已落盘，否则 include 指向不存在的文件
    if [ "$DRY_RUN" -eq 0 ] && [ ! -f "$PREFIX/etc/lsf/lsb.applications.eda" ]; then
        echo "ERROR: Built-in profile missing: $PREFIX/etc/lsf/lsb.applications.eda" >&2
        exit 1
    fi
    # 只认行首生效的 #INCLUDE 指令；被注释的 ##INCLUDE / # #INCLUDE 不算已安装
    if [ -f "$LSB_APP_FILE" ] && grep -Eq "^[[:space:]]*#INCLUDE[[:space:]]+\"${_include_path_re}\"[[:space:]]*$" "$LSB_APP_FILE"; then
        echo "已存在，跳过: $INCLUDE_LINE"
    elif [ -f "$LSB_APP_FILE" ] && grep -Eqi '^[[:space:]]*#INCLUDE[[:space:]].*lsb\.applications\.eda' "$LSB_APP_FILE"; then
        # 已指向其他路径的 profile：拒绝重复定义，交人工处理
        echo "ERROR: $LSB_APP_FILE already includes a different lsb.applications.eda path." >&2
        echo "检测到异路径 #INCLUDE，请人工确认后处理，避免重复定义。" >&2
        exit 1
    elif [ "$DRY_RUN" -eq 1 ]; then
        echo "DRY-RUN: backup and prepend INCLUDE to $LSB_APP_FILE"
    else
        # mktemp 生成同目录不可预测临时文件：防符号链接攻击，且不受陈旧 .new 阻塞
        TMP_NEW=$(mktemp "$1/.lsb.applications.XXXXXX") || exit 1
        if [ -f "$LSB_APP_FILE" ]; then
            # 备份同样经 mktemp+mv：备份名可能被预置为符号链接，mv 只替换链接本身，不穿透写入
            BAK_TMP=$(mktemp "$1/lsb.applications.bak.XXXXXX") || { rm -f "$TMP_NEW"; exit 1; }
            cp -p "$LSB_APP_FILE" "$BAK_TMP" || { rm -f "$TMP_NEW" "$BAK_TMP"; exit 1; }
            mv "$BAK_TMP" "$LSB_APP_FILE.bak.$(date +%Y%m%d%H%M%S).$$" || { rm -f "$TMP_NEW" "$BAK_TMP"; exit 1; }
            # 先 cp -p 继承 mode/owner，再截断写入保留 inode 属性
            cp -p "$LSB_APP_FILE" "$TMP_NEW" || { rm -f "$TMP_NEW"; exit 1; }
            # 只读目标：临时放开写位完成写入，随后恢复原 mode；stat 不可用时保留 u+w
            _orig_mode=$(stat -c %a "$LSB_APP_FILE" 2>/dev/null || stat -f %Lp "$LSB_APP_FILE" 2>/dev/null || echo "")
            chmod u+w "$TMP_NEW" || { rm -f "$TMP_NEW"; exit 1; }
            printf '%s\n' "$INCLUDE_LINE" > "$TMP_NEW" || { rm -f "$TMP_NEW"; echo "ERROR: Failed to write $TMP_NEW" >&2; exit 1; }
            cat "$LSB_APP_FILE" >> "$TMP_NEW" || { rm -f "$TMP_NEW"; echo "ERROR: Failed to write $TMP_NEW" >&2; exit 1; }
            if [ -n "$_orig_mode" ]; then
                chmod "$_orig_mode" "$TMP_NEW" || { rm -f "$TMP_NEW"; exit 1; }
            fi
        else
            printf '%s\n' "$INCLUDE_LINE" > "$TMP_NEW" || { rm -f "$TMP_NEW"; echo "ERROR: Failed to write $TMP_NEW" >&2; exit 1; }
            chmod 644 "$TMP_NEW" || { rm -f "$TMP_NEW"; echo "ERROR: Failed to chmod $TMP_NEW" >&2; exit 1; }
        fi
        mv "$TMP_NEW" "$LSB_APP_FILE" || { rm -f "$TMP_NEW"; exit 1; }
        echo "已插入: $INCLUDE_LINE"
        echo "下一步: 由 LSF 管理员执行 badmin reconfig，然后用 bapp -l 验证。"
    fi
fi

if [ "$MODE" = add-firewall-rules ] || [ "$MODE" = remove-firewall-rules ]; then
    firewall_main
fi

if { [ "$MODE" = full ] || [ "$MODE" = package ]; } && [ "$DRY_RUN" -eq 0 ]; then
    if [ ! -d "$PREFIX/bin" ]; then
        echo "ERROR: Install target bin/ missing; installation failed." >&2
        exit 1
    fi
    failed=0
    for f in "$PREFIX"/bin/*; do
        [ -e "$f" ] || continue
        sh -n "$f" || failed=1
    done
    if [ "$failed" -ne 0 ]; then
        echo "ERROR: Shell syntax check failed." >&2
        exit 1
    fi
fi

echo
case "$MODE" in
    full)
        echo "安装完成: $PREFIX"
        echo "下一步:"
        echo "  1. 按提示生成登录环境（LSF_ROOT / EDA_ROOT）"
        echo "  2. 重新登录，或 source $PROFILE_DIR/eda.sh（C Shell: $PROFILE_DIR/eda.csh）"
        echo "  3. 验证: command -v bsub && module avail cadence synopsys"
        ;;
    package)
        echo "包安装完成: $PREFIX"
        echo "下一步: 按需执行 install.sh environment / install.sh lsf-apps"
        ;;
esac

if [ "$MODE" = full ] || [ "$MODE" = environment ]; then
    PROFILE_EDA_ROOT=${EDA_ROOT_OPT:-$PREFIX}
    if [ -n "${LSF_ENVDIR:-}" ]; then
        case "$LSF_ENVDIR" in
            /*) _lsf_default=$(dirname "${LSF_ENVDIR%/}") ;;
            *) _lsf_default=/opt/lsf ;;
        esac
    else
        _lsf_default=/opt/lsf
    fi
    PROFILE_LSF_ROOT=${LSF_ROOT_OPT:-$_lsf_default}

    if [ "$DRY_RUN" -eq 0 ] && [ -t 0 ]; then
        [ -n "$LSF_ROOT_OPT" ] || PROFILE_LSF_ROOT=$(prompt_path "LSF_ROOT" "$PROFILE_LSF_ROOT")
        [ -n "$EDA_ROOT_OPT" ] || PROFILE_EDA_ROOT=$(prompt_path "EDA_ROOT" "$PROFILE_EDA_ROOT")
    fi

    PROFILE_EDA_ROOT=$(normalize_path "$PROFILE_EDA_ROOT") || exit 2
    PROFILE_LSF_ROOT=$(normalize_path "$PROFILE_LSF_ROOT") || exit 2

    if [ "$DRY_RUN" -eq 0 ]; then
        _eda_profile_missing=""
        for _f in "$PROFILE_EDA_ROOT/etc/profile.d/eda.sh" "$PROFILE_EDA_ROOT/etc/profile.d/eda.csh"; do
            [ -r "$_f" ] || _eda_profile_missing=$_f
        done
        if [ -n "$_eda_profile_missing" ]; then
            echo "ERROR: EDA profile not found: $_eda_profile_missing" >&2
            exit 1
        fi
        for _f in "$PROFILE_LSF_ROOT/conf/profile.lsf" "$PROFILE_LSF_ROOT/conf/cshrc.lsf"; do
            [ -r "$_f" ] || echo "WARNING: LSF profile not found: $_f (generated script will skip LSF initialization)" >&2
        done
    fi

    if [ "$DRY_RUN" -eq 1 ]; then
        echo "DRY-RUN: generate $PROFILE_DIR/eda.sh (LSF_ROOT=$PROFILE_LSF_ROOT, EDA_ROOT=$PROFILE_EDA_ROOT)"
        echo "DRY-RUN: generate $PROFILE_DIR/eda.csh (LSF_ROOT=$PROFILE_LSF_ROOT, EDA_ROOT=$PROFILE_EDA_ROOT)"
        for _f in "$PROFILE_DIR/lsf.sh" "$PROFILE_DIR/lsf.csh"; do
            [ -e "$_f" ] && echo "DRY-RUN: backup and disable $_f"
        done
    else
        if ! eda_write_profile "$PROFILE_DIR" "$PROFILE_EDA_ROOT" "$PROFILE_LSF_ROOT"; then
            exit 1
        fi
    fi
fi

if { [ "$MODE" = full ] || [ "$MODE" = package ]; } && [ "$DRY_RUN" -eq 0 ]; then
    # module 通常是 shell 函数，脚本子进程不会继承；MODULESHOME 已导出即视为已初始化
    command -v module >/dev/null 2>&1 || [ -n "${MODULESHOME:-}" ] || echo "WARNING: module command not found."
    command -v bsub >/dev/null 2>&1 || echo "WARNING: bsub not found; initialize LSF before use."
fi
