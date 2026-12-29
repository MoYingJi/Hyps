#!/usr/bin/bash

# 按 ToolSpec 编译或检查单个工具
#
# 用法:
#   development/build-tool.sh <工具名> [输出文件 [额外编译参数...]]
#   development/build-tool.sh --all
#   development/build-tool.sh --prebuilt <新目录>
#
#   <工具名>      tools/ 下的目录名
#   输出文件      省略时检查编译和链接，支持时启用 -fanalyzer，不保留产物；给出时编译到该路径
#   额外编译参数  追加在 ToolSpec 的参数之后
#   --all         依次检查 tools/ 下所有带 toolspec.sh 的工具
#   --prebuilt    为启用分发的工具准备二进制和许可证
#
# 编译器与参数的取法和 gen-compile-db.sh 一致: 只读环境变量，不读取 Hyps 配置
#   compile.CC 与 compile.CFLAGS              HYPS_CC > CC, HYPS_CFLAGS > CFLAGS
#   compile.mingw.CC 与 compile.mingw.CFLAGS  HYPS_MINGW_CC, HYPS_MINGW_CFLAGS
# 未设置时使用默认值。基础参数固定为 -Wall -Wextra
# 环境变量可以写成带引号的参数字符串或 Bash 数组，解析方式与运行时相同
#
# 与运行时的差别:
#   - 不经过配置求值，所以不会应用 config.conf 里的 compile.* 设置
#   - xwin-watch 的后端按 pkg-config 是否可用来选择，与运行时按配置选择可能不同
# 本脚本不写运行时缓存目录
#
# 退出码: 参数错误 2，工具不存在或未声明输入 1，检查或编译失败 1
# 不使用 set -u: read_env_args 靠 ${!name@a} 探测未设置的变量，与 set -u 不兼容

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"

usage() {
    sed -n '3,/^$/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

die() {
    echo "build-tool: $*" >&2
    exit "${2:-1}"
}

[[ $# -ge 1 ]] || { usage >&2; exit 2; }

#shellcheck source=../lib/tools/spec.sh
source "$ROOT/lib/tools/spec.sh" || exit 1
#shellcheck source=../lib/utils/path.sh
source "$ROOT/lib/utils/path.sh"
#shellcheck source=../lib/utils/array.sh
source "$ROOT/lib/utils/array.sh"

# 从环境变量读取编译器与参数，没有任何环境变量已设置时保持 target 原有的默认值
# 与 build_read_args 的规则相同: 取第一个已设置的环境变量，显式空值也算设置
# shellcheck disable=SC2034  # 通过 nameref 写入调用方的数组
read_build_args() {
    local -n target="$1"
    local source_name
    local -a args=()
    local status=0
    shift

    read_env_args args source_name "$@" || status=$?
    case "$status" in
        0) target=("${args[@]}") ;;
        1) ;;
        *) die "环境变量 '$source_name' 格式无效，请使用参数字符串或 Bash 数组" ;;
    esac
}

# 四个数组通过 toolspec_resolve 的 nameref 读取
# shellcheck disable=SC2034
BUILD_CC=(gcc)
read_build_args BUILD_CC HYPS_CC CC
# shellcheck disable=SC2034
BUILD_CFLAGS=(-Wall -Wextra)
read_build_args BUILD_CFLAGS HYPS_CFLAGS CFLAGS
# shellcheck disable=SC2034
BUILD_MINGW_CC=(x86_64-w64-mingw32-gcc)
read_build_args BUILD_MINGW_CC HYPS_MINGW_CC
# shellcheck disable=SC2034
BUILD_MINGW_CFLAGS=(-Wall -Wextra)
read_build_args BUILD_MINGW_CFLAGS HYPS_MINGW_CFLAGS

# 某工具可用的后端: 声明了依赖包的后端需要 pkg-config 能找到该包
resolve_backends() {
    BACKENDS=()
    local backend
    for backend in "${TOOLSPEC_BACKENDS[@]}"; do
        toolspec_backend_available "$backend" && BACKENDS+=("$backend")
    done
}

# 检查一个工具，输出解析结果供编译使用
# check_tool <工具目录>
check_tool() {
    local dir="$1" file missing=()

    toolspec_load "$dir" || return 1
    resolve_backends

    local cc_name=BUILD_CC flags_name=BUILD_CFLAGS
    [[ "$TOOLSPEC_TOOLCHAIN" == mingw ]] && cc_name=BUILD_MINGW_CC && flags_name=BUILD_MINGW_CFLAGS
    toolspec_resolve "$cc_name" "$flags_name" "${BACKENDS[@]}" || return 1

    # 一次列出缺失的输入
    for file in "${TOOLSPEC_RESULT_INPUTS[@]}"; do
        [[ -f "$file" ]] || missing+=("$file")
    done
    (( ${#missing[@]} == 0 )) || {
        printf 'build-tool: %s 声明的输入不存在:\n' "$TOOLSPEC_NAME" >&2
        printf '  %s\n' "${missing[@]}" >&2
        return 1
    }
}

# 许可证路径相对仓库根目录，允许直接附带保留原始版权声明的协议文件
check_distribution() {
    local file
    for file in "${TOOLSPEC_LICENSES[@]}"; do
        [[ "$file" != /* && "/$file/" != */../* && -s "$ROOT/$file" && -f "$ROOT/$file" ]] ||
            { echo "[$TOOLSPEC_NAME] 无效的许可证文件: $file" >&2; return 1; }
    done
    case "$TOOLSPEC_PREBUILT" in
        false) return 0 ;;
        true) ;;
        *) echo "[$TOOLSPEC_NAME] TOOLSPEC_PREBUILT 必须为 true 或 false" >&2; return 1 ;;
    esac
    (( ${#TOOLSPEC_LICENSES[@]} )) || { echo "[$TOOLSPEC_NAME] 未声明许可证" >&2; return 1; }
    toolspec_prebuilt_names
}

# 检查直接依赖和 glibc 符号版本，避免滚动更新悄悄提高运行库要求
check_elf() {
    local LC_ALL=C file="$1" dynamic versions lib version
    export LC_ALL
    dynamic="$(readelf -Wd "$file")" || return 1
    versions="$(readelf -WV "$file")" || return 1
    while read -r lib; do
        [[ "$lib" == libc.so.6 || " ${TOOLSPEC_PREBUILT_LIBS[*]} " == *" $lib "* ]] ||
            { echo "[$TOOLSPEC_NAME] 未声明的动态库: $lib" >&2; return 1; }
    done < <(sed -n 's/.*(NEEDED).*\[\(.*\)\].*/\1/p' <<< "$dynamic")
    version="$(sed -n 's/.*Name: GLIBC_\([^ ]*\).*/\1/p' <<< "$versions" | sort -V | tail -1)"
    if [[ ! "$version" =~ ^[0-9]+(\.[0-9]+)+$ ]] ||
        ! printf '%s\n' "$version" "$TOOLSPEC_PREBUILT_GLIBC" | sort -VC; then
        echo "[$TOOLSPEC_NAME] GLIBC_${version:-未知} 不符合基线 $TOOLSPEC_PREBUILT_GLIBC" >&2
        return 1
    fi
}

compile_resolved() {
    local output="$1"
    shift
    "${TOOLSPEC_RESULT_CC[@]}" "${TOOLSPEC_RESULT_CFLAGS[@]}" \
        "${TOOLSPEC_RESULT_SOURCES[@]}" "${TOOLSPEC_RESULT_LIBS[@]}" "$@" -o "$output"
}

# MinGW 链接器需要可寻址的输出文件
# 一次检查共用一个临时目录
prepare_checks() {
    check_dir="$(mktemp -d)" || exit 1
    trap 'rm -rf -- "$check_dir"' EXIT
}

# 每个工具链的编译器命令在脚本启动时已固定
declare -A analyzer_support=()
build() {
    local dir="$1" output="${2-}"
    shift
    check_tool "$dir" || return 1
    if (( $# )); then
        shift
        mkdir_parent "$output" || return 1
    else
        check_distribution || return 1
        output="$check_dir/check.exe"
        if [[ ! -v analyzer_support[$TOOLSPEC_TOOLCHAIN] ]]; then
            if "${TOOLSPEC_RESULT_CC[@]}" -Werror -fanalyzer -x c -c - -o /dev/null \
                <<< 'int main(void) { return 0; }' >/dev/null 2>&1; then
                analyzer_support[$TOOLSPEC_TOOLCHAIN]=yes
            else
                analyzer_support[$TOOLSPEC_TOOLCHAIN]=no
            fi
        fi
        if [[ ${analyzer_support[$TOOLSPEC_TOOLCHAIN]} == yes ]]; then
            set -- -fanalyzer
        fi
    fi
    compile_resolved "$output" "$@"
}

if [[ "$1" == --prebuilt ]]; then
    [[ $# -eq 2 ]] || { usage >&2; exit 2; }
    mkdir -- "$2" || exit 1
    for spec in "$ROOT"/tools/*/toolspec.sh; do
        check_tool "${spec%/*}" && check_distribution || exit 1
        [[ "$TOOLSPEC_PREBUILT" == true ]] || continue
        # 不允许依赖缺失导致发布的后端组合发生变化
        (( ${#BACKENDS[@]} == ${#TOOLSPEC_BACKENDS[@]} )) || die "工具 $TOOLSPEC_NAME 缺少后端依赖"
        output="$2/$TOOLSPEC_RESULT_BINARY"
        compile_resolved "$output" || exit 1
        if [[ "$TOOLSPEC_TOOLCHAIN" == host ]]; then
            check_elf "$output" || exit 1
        fi
        licenses="$2/${TOOLSPEC_RESULT_ARCHIVE%.tar.gz}/licenses"
        mkdir -p -- "$licenses" || exit 1
        for file in "${TOOLSPEC_LICENSES[@]}"; do
            [[ ! -e "$licenses/${file##*/}" ]] || die "重名的许可证: $file"
            cp -- "$ROOT/$file" "$licenses/" || exit 1
        done
        echo "预构建 $TOOLSPEC_RESULT_BINARY"
    done
    exit 0
fi

if [[ "$1" == --all ]]; then
    [[ $# -eq 1 ]] || { usage >&2; exit 2; }
    prepare_checks
    status=0
    for spec in "$ROOT"/tools/*/toolspec.sh; do
        dir="${spec%/toolspec.sh}"
        if build "$dir" >"$check_dir/log" 2>&1; then
            echo "通过  ${dir#"$ROOT/"}"
        else
            echo "失败  ${dir#"$ROOT/"}"
            status=1
        fi
        sed 's/^/      /' "$check_dir/log"
    done
    exit "$status"
fi

TOOL="$ROOT/tools/$1"
[[ -d "$TOOL" && -f "$TOOL/toolspec.sh" ]] || die "工具不存在或没有 toolspec.sh: $1" 1
shift

if [[ $# -eq 0 ]]; then
    prepare_checks
fi
build "$TOOL" "$@"
