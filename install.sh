#!/bin/sh

# EDA Workspace 安装脚本
# 用法: ./install.sh [--prefix DIR] [--dry-run] [--with-profile] [--with-lsf-apps] [--force]

set -u

PREFIX=/shared/eda
DRY_RUN=0
WITH_PROFILE=0
WITH_LSF_APPS=0
FORCE=0
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd) || exit 1

usage() {
    cat <<EOF
Usage: $0 [options]

Options:
  --prefix DIR      安装目录（默认 /shared/eda）
  --dry-run         只显示操作，不实际写入
  --with-profile    安装 /etc/profile.d/eda.sh 和 eda.csh loader（需要 root）
  --with-lsf-apps   在集群 lsb.applications 幂等插入 #INCLUDE（需 LSF conf 写权限）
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
        --with-profile)
            WITH_PROFILE=1
            shift
            ;;
        --with-lsf-apps)
            WITH_LSF_APPS=1
            shift
            ;;
        --force)
            FORCE=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            usage >&2
            exit 2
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

if [ "$WITH_PROFILE" -eq 1 ] && [ "$DRY_RUN" -eq 0 ] && [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: --with-profile requires root." >&2
    exit 1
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
    for f in "$PREFIX"/lib/eda/* "$PREFIX"/etc/eda.conf "$PREFIX"/etc/apps.d/*.conf "$PREFIX"/etc/profile.d/*; do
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

if [ "$WITH_PROFILE" -eq 1 ]; then
    echo "安装 /etc/profile.d loader"
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "DRY-RUN: write /etc/profile.d/eda.sh"
        echo "DRY-RUN: write /etc/profile.d/eda.csh"
    else
        cat > /etc/profile.d/eda.sh <<EOF || { echo "ERROR: Failed to write /etc/profile.d loader" >&2; exit 1; }
#!/bin/sh
: "\${EDA_ROOT:=$PREFIX}"
export EDA_ROOT
if [ -r "$PREFIX/etc/profile.d/eda.sh" ]; then
    . "$PREFIX/etc/profile.d/eda.sh"
fi
EOF
        cat > /etc/profile.d/eda.csh <<EOF || { echo "ERROR: Failed to write /etc/profile.d loader" >&2; exit 1; }
if ( ! \$?EDA_ROOT ) setenv EDA_ROOT $PREFIX
if ( -r "$PREFIX/etc/profile.d/eda.csh" ) then
    source "$PREFIX/etc/profile.d/eda.csh"
endif
EOF
        chmod 644 /etc/profile.d/eda.sh /etc/profile.d/eda.csh || { echo "ERROR: Failed to write /etc/profile.d loader" >&2; exit 1; }
    fi
fi

if [ "$WITH_LSF_APPS" -eq 1 ]; then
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
    # 非 dry-run 时内置 profile 必须已落盘，否则 include 指向不存在的文件
    if [ "$DRY_RUN" -eq 0 ] && [ ! -f "$PREFIX/etc/lsf/lsb.applications.eda" ]; then
        echo "ERROR: Built-in profile missing: $PREFIX/etc/lsf/lsb.applications.eda" >&2
        exit 1
    fi
    if [ -f "$LSB_APP_FILE" ] && grep -qF "$INCLUDE_LINE" "$LSB_APP_FILE"; then
        echo "已存在，跳过: $INCLUDE_LINE"
    elif [ -f "$LSB_APP_FILE" ] && grep -qi '#include[[:space:]].*lsb\.applications\.eda' "$LSB_APP_FILE"; then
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

if [ "$DRY_RUN" -eq 0 ]; then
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
echo "安装完成: $PREFIX"
echo "下一步:"
echo "  1. 按站点规定初始化 LSF 环境"
if [ "$WITH_PROFILE" -eq 0 ]; then
    echo "  2. 在 /etc/profile.d/eda.sh 中 source $PREFIX/etc/profile.d/eda.sh"
    echo "     C Shell 在 /etc/csh.cshrc 中 source $PREFIX/etc/profile.d/eda.csh"
else
    echo "  2. C Shell 请确认 /etc/csh.cshrc 会 source /etc/profile.d/eda.csh"
fi
echo "  3. 验证: module avail cadence synopsys"

if [ "$DRY_RUN" -eq 0 ]; then
    command -v module >/dev/null 2>&1 || echo "WARNING: module command not found."
    command -v bsub >/dev/null 2>&1 || echo "WARNING: bsub not found; initialize LSF before use."
fi
