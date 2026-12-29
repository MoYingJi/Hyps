#!/hint/bash

# ToolSpec: 描述一个 C 工具的编译输入 (源文件, 后端, 宏, 链接库, 额外的开发头文件)
# 运行时与 development/gen-compile-db.sh 共用; 本文件不依赖日志与配置, 可被单独 source

[[ -n "${__UTILS_TOOLSPEC_SH_LOADED:-}" ]] && return 0
#shellcheck source=path.sh
source "${BASH_SOURCE[0]%toolspec.sh}path.sh" || return 1
__UTILS_TOOLSPEC_SH_LOADED=1

HYPS_DEFAULT_C_STANDARD=gnu23
# 公共构建规则变化且无法从工具输入看出时递增
HYPS_TOOLSPEC_BUILD_REVISION=1

# toolspec_load <工具目录>
# 清空上一次的 TOOLSPEC_* 后读取 <工具目录>/toolspec.sh
toolspec_load() {
    local dir="$1"
    local -a vars=()
    mapfile -t vars < <(compgen -v TOOLSPEC_)
    unset "${vars[@]}"

    TOOLSPEC_DIR="$dir"
    path_basename "$dir" TOOLSPEC_NAME
    TOOLSPEC_OUTPUT="$TOOLSPEC_NAME"
    # shellcheck disable=SC2034 # 默认值, spec 可覆盖
    TOOLSPEC_TOOLCHAIN=host
    # shellcheck disable=SC2034 # 预构建由工具显式启用
    TOOLSPEC_PREBUILT=false
    TOOLSPEC_LICENSES=()
    # shellcheck disable=SC2034 # Linux 预构建必须声明 glibc 基线
    TOOLSPEC_PREBUILT_GLIBC=
    # shellcheck disable=SC2034 # 除 libc.so.6 外允许动态链接的系统库
    TOOLSPEC_PREBUILT_LIBS=()
    TOOLSPEC_C_STANDARD="$HYPS_DEFAULT_C_STANDARD"
    TOOLSPEC_CFLAGS=()
    TOOLSPEC_INCLUDES=()
    TOOLSPEC_SOURCES=()
    TOOLSPEC_DEPS=()
    TOOLSPEC_BACKENDS=()
    # shellcheck disable=SC2034 # 供 toolspec_runtime_build 检查
    TOOLSPEC_REQUIRED_HEADERS=()

    # shellcheck source=/dev/null
    source "$dir/toolspec.sh" || return 1
    # 产物直接放在 bin 下，app 是进程别名目录
    if [[ ! "$TOOLSPEC_OUTPUT" =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.+-]*$ || "$TOOLSPEC_OUTPUT" == app ]]; then
        echo "[$TOOLSPEC_NAME] 无效的产物名称: $TOOLSPEC_OUTPUT" >&2
        return 1
    fi
}

toolspec_backend_pkg() {
    local -n _pkg="TOOLSPEC_BACKEND_${1}_PKG"
    echo "${_pkg:-}"
}

# 后端未声明 PKG 时视为总是可用
toolspec_backend_available() {
    local pkg
    pkg="$(toolspec_backend_pkg "$1")"
    [[ -z "$pkg" ]] || { command -v pkg-config >/dev/null 2>&1 && pkg-config --exists "$pkg"; }
}

_toolspec_is_backend() {
    local b
    for b in "${TOOLSPEC_BACKENDS[@]}"; do
        [[ "$b" == "$1" ]] && return 0
    done
    return 1
}

# _toolspec_add_backend <后端> <sources 数组名> <defines 数组名> <libs 数组名>
_toolspec_add_backend() {
    local backend="$1"
    local -n _out_sources="$2" _out_defines="$3" _out_libs="$4"
    local -n _bsources="TOOLSPEC_BACKEND_${backend}_SOURCES"
    local -n _bdefines="TOOLSPEC_BACKEND_${backend}_DEFINES"
    local -n _blibs="TOOLSPEC_BACKEND_${backend}_LIBS"
    _out_sources+=("${_bsources[@]}")
    _out_defines+=("${_bdefines[@]}")
    _out_libs+=("${_blibs[@]}")
}

# 在子 shell 中展开相对路径，隔离调用方的 glob 选项，按字节排序
_toolspec_glob() (
    local LC_ALL=C IFS='' file
    unset GLOBIGNORE GLOBSORT
    set +f
    shopt -u failglob dotglob nocaseglob globstar extglob
    shopt -s nullglob
    # shellcheck disable=SC2086 # 仅展开 spec 中的模式，工具目录按字面量处理
    for file in "$TOOLSPEC_DIR"/$1; do
        if [[ -f "$file" ]]; then printf '%s\0' "$file"; fi
    done
)

# SOURCES 和 DEPS 中的模式要加引号，如 'profiles/*.c'
# 每个模式至少匹配一个文件，重叠时保留首次出现的位置
_toolspec_expand() {
    local -n _result="$1"
    shift
    local entry file
    local -a matches
    local -A seen=()
    for entry in "$@"; do
        case "$entry" in
            *'**'*)
                echo "[$TOOLSPEC_NAME] 不支持递归匹配: $entry" >&2
                return 1 ;;
            *'*'*|*'?'*|*'['*)
                mapfile -d '' -t matches < <(_toolspec_glob "$entry")
                if (( ! ${#matches[@]} )); then
                    echo "[$TOOLSPEC_NAME] 未匹配到文件: $entry" >&2
                    return 1
                fi ;;
            *) matches=("$TOOLSPEC_DIR/$entry") ;;
        esac
        for file in "${matches[@]}"; do
            [[ ${seen[$file]+yes} ]] && continue
            seen[$file]=1
            _result+=("$file")
        done
    done
}

# toolspec_resolve <CC 数组名> <用户 CFLAGS 数组名> [backend...]
# 结果: TOOLSPEC_RESULT_CC / _CFLAGS / _SOURCES / _LIBS / _INPUTS / _BACKENDS
toolspec_resolve() {
    local -n _user_cc="$1" _user_cflags="$2"
    shift 2

    local -a sources=() defines=() libs=() deps=()
    local -a entries=("${TOOLSPEC_SOURCES[@]}")
    local d b

    for b in "$@"; do
        if ! _toolspec_is_backend "$b"; then
            echo "[$TOOLSPEC_NAME] 未知后端: '$b'" >&2
            return 1
        fi
        _toolspec_add_backend "$b" entries defines libs
    done
    _toolspec_expand sources "${entries[@]}" || return 1
    _toolspec_expand deps "${TOOLSPEC_DEPS[@]}" || return 1

    TOOLSPEC_RESULT_CC=("${_user_cc[@]}")
    TOOLSPEC_RESULT_CFLAGS=("${_user_cflags[@]}" "-std=$TOOLSPEC_C_STANDARD" "${TOOLSPEC_CFLAGS[@]}")
    for d in "${TOOLSPEC_INCLUDES[@]}"; do
        if [[ "$d" == . ]]; then
            TOOLSPEC_RESULT_CFLAGS+=("-I$TOOLSPEC_DIR")
        else
            TOOLSPEC_RESULT_CFLAGS+=("-I$TOOLSPEC_DIR/$d")
        fi
    done
    for d in "${defines[@]}"; do
        TOOLSPEC_RESULT_CFLAGS+=("-D$d")
    done
    TOOLSPEC_RESULT_SOURCES=("${sources[@]}")
    TOOLSPEC_RESULT_LIBS=("${libs[@]}")
    TOOLSPEC_RESULT_INPUTS=("${sources[@]}" "${deps[@]}")
    TOOLSPEC_RESULT_BACKENDS=("$@")
}

# 用相对路径和文件摘要表示输入，NUL 分隔记录，避免文件名或内容混淆边界
_toolspec_source_manifest() (
    local f
    local -a files=(./toolspec.sh)
    for f in "${TOOLSPEC_RESULT_INPUTS[@]}"; do
        files+=("./${f#"$TOOLSPEC_DIR"/}")
    done
    # 已发布的同名附件不会覆盖，许可证内容变更也要得到新包名
    if [[ "$TOOLSPEC_PREBUILT" == true ]]; then
        for f in "${TOOLSPEC_LICENSES[@]}"; do
            files+=("../../$f")
        done
    fi
    CDPATH='' cd -- "$TOOLSPEC_DIR" || return 1
    printf '%s\0' "$HYPS_TOOLSPEC_BUILD_REVISION" "$TOOLSPEC_TOOLCHAIN" "$TOOLSPEC_C_STANDARD" \
        "${#TOOLSPEC_RESULT_BACKENDS[@]}" "${TOOLSPEC_RESULT_BACKENDS[@]}"
    sha256sum --zero -- "${files[@]}"
)

# 在 toolspec_resolve 后调用，同一后端组合不受检出路径、用户 CC 和 CFLAGS 影响
toolspec_source_hash() (
    set -o pipefail
    local digest
    [[ -v 'TOOLSPEC_RESULT_INPUTS[0]' ]] || {
        echo "未解析工具的构建输入，无法计算源码哈希" >&2
        return 1
    }
    digest="$(_toolspec_source_manifest | sha256sum)" || return 1
    printf '%s\n' "${digest%% *}"
)

# toolspec_resolve 后由发布端和下载端共用，安装路径仍由 feature 决定
toolspec_prebuilt_names() {
    local target suffix backend hash
    [[ "$TOOLSPEC_PREBUILT" == true && "$TOOLSPEC_NAME" =~ ^[a-z0-9][a-z0-9-]*$ ]] || return 1
    case "$TOOLSPEC_TOOLCHAIN" in
        mingw) target=windows-x86_64; suffix=exe ;;
        host)
            [[ "$TOOLSPEC_PREBUILT_GLIBC" =~ ^[0-9]+\.[0-9]+$ ]] || {
                echo "[$TOOLSPEC_NAME] Linux 预构建需要声明 TOOLSPEC_PREBUILT_GLIBC" >&2
                return 1
            }
            target="linux-x86_64-glibc$TOOLSPEC_PREBUILT_GLIBC"
            suffix=bin
            [[ " ${TOOLSPEC_CFLAGS[*]} " == *" -shared "* ]] && suffix=so
            ;;
        *) return 1 ;;
    esac
    for backend in "${TOOLSPEC_RESULT_BACKENDS[@]}"; do
        [[ "$backend" =~ ^[a-z0-9_]+$ ]] || return 1
        target+="-$backend"
    done
    hash="$(toolspec_source_hash)" || return 1
    TOOLSPEC_RESULT_BINARY="$TOOLSPEC_NAME-$target-$hash.$suffix"
    # shellcheck disable=SC2034 # 发布端和下载端使用相同包名
    TOOLSPEC_RESULT_ARCHIVE="${TOOLSPEC_RESULT_BINARY%.*}.tar.gz"
}

# 本地构建指纹在源码哈希之上保留实际编译参数和本机路径
toolspec_fingerprint() {
    local LC_ALL=C
    toolspec_source_hash || return 1
    # 转义参数中的空白和换行，保留空参数与参数边界
    printf '%q\n' "${TOOLSPEC_RESULT_CC[@]}" "${TOOLSPEC_RESULT_CFLAGS[@]}" \
        "${TOOLSPEC_RESULT_SOURCES[@]}" "${TOOLSPEC_RESULT_LIBS[@]}"
}
