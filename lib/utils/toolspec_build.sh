#!/hint/bash

[[ -n "${__UTILS_TOOLSPEC_BUILD_SH_LOADED:-}" ]] && return 0
__UTILS_TOOLSPEC_BUILD_SH_LOADED=1

#shellcheck source=../config/build.sh
source "$SCRIPT_DIR/config/build.sh"
#shellcheck source=toolspec.sh
source "$SCRIPT_DIR/utils/toolspec.sh"
#shellcheck source=command.sh
source "$SCRIPT_DIR/utils/command.sh"
#shellcheck source=cache.sh
source "$SCRIPT_DIR/utils/cache.sh"
#shellcheck source=path.sh
source "$SCRIPT_DIR/utils/path.sh"

# 按工具链选择编译器与用户 CFLAGS 后解析 ToolSpec
# toolspec_runtime_resolve <工具目录> [backend...]
toolspec_runtime_resolve() {
    local dir="$1"
    shift
    toolspec_load "$dir" || return 1

    # shellcheck disable=SC2034 # 通过 nameref 传递编译命令和参数
    local -a cc=() cflags=()
    build_read_args "$TOOLSPEC_NAME" "$TOOLSPEC_TOOLCHAIN" CC cc || return 1
    build_read_args "$TOOLSPEC_NAME" "$TOOLSPEC_TOOLCHAIN" CFLAGS cflags || return 1
    toolspec_resolve cc cflags "$@"
}

# toolspec_runtime_fingerprint <工具目录> [backend...]
toolspec_runtime_fingerprint() {
    toolspec_runtime_resolve "$@" && toolspec_fingerprint
}

# 用最小程序检查编译和链接，不运行产物。MinGW 链接器需要普通输出文件
_toolspec_probe_cc() (
    local chain="$1" source_code="$2" probe_dir
    shift 2
    probe_dir="$(mktemp -d)" || return 1
    trap 'rm -rf -- "$probe_dir"' EXIT
    if [[ "$chain" == mingw ]]; then
        source_code+=$'\n#include <windows.h>\nint wmain(void);\nint wmain(void) { return 0; }'
    fi
    source_code+=$'\nint main(void) { return 0; }'
    "$@" -x c - -o "$probe_dir/probe.exe" <<< "$source_code" && [[ -s "$probe_dir/probe.exe" ]]
)

# toolspec_select_cc <工具链> <配置数组名> <输出数组名> <头文件数组名> [编译和链接参数...]
# 只在构建或环境检查时调用，保留指纹里的 auto，避免缓存命中依赖编译器
toolspec_select_cc() {
    local chain="$1" candidate includes="" reason
    local -n _requested="$2" _selected="$3" _headers="$4"
    shift 4
    local -a candidates=() failures=()
    if (( ${#_headers[@]} )); then
        printf -v includes '#include <%s>\n' "${_headers[@]}"
    fi
    if [[ ${#_requested[@]} -ne 1 || ${_requested[0]:-} != auto ]]; then
        [[ -n "${_requested[0]:-}" ]] || { echo "编译器命令为空" >&2; return 1; }
        _toolspec_probe_cc "$chain" "$includes" "${_requested[@]}" "$@" || return 1
        _selected=("${_requested[@]}")
        return 0
    fi

    case "$chain" in
        host) candidates=(gcc clang cc) ;;
        mingw) candidates=(x86_64-w64-mingw32-gcc x86_64-w64-mingw32-clang) ;;
        *) echo "未知工具链: $chain" >&2; return 1 ;;
    esac
    for candidate in "${candidates[@]}"; do
        if ! type -P -- "$candidate" >/dev/null; then
            failures+=("$candidate 未安装")
        elif reason="$(_toolspec_probe_cc "$chain" "$includes" "$candidate" "$@" 2>&1)"; then
            _selected=("$candidate")
            return 0
        else
            failures+=("$candidate: ${reason:-未生成产物}")
        fi
    done
    printf '%s\n' "${failures[@]}" >&2
    return 1
}

# toolspec_runtime_build <工具目录> <输出文件> [backend...]
toolspec_runtime_build() {
    local dir="$1" output="$2"
    shift 2
    toolspec_runtime_resolve "$dir" "$@" || return 1

    _toolspec_build_resolved "$output"
}

_toolspec_build_resolved() {
    local output="$1"
    local -a compiler=()
    if ! toolspec_select_cc "$TOOLSPEC_TOOLCHAIN" TOOLSPEC_RESULT_CC compiler TOOLSPEC_REQUIRED_HEADERS \
        "${TOOLSPEC_RESULT_CFLAGS[@]}" "${TOOLSPEC_RESULT_LIBS[@]}"; then
        log_error "$TOOLSPEC_NAME" "无法用 $TOOLSPEC_C_STANDARD 编译并链接测试程序，请检查工具链、编译参数和开发依赖"
        return 1
    fi

    mkdir_parent "$output" || return 1
    run_and_log DEBUG "$TOOLSPEC_NAME" "编译命令" \
        "${compiler[@]}" "${TOOLSPEC_RESULT_CFLAGS[@]}" \
        "${TOOLSPEC_RESULT_SOURCES[@]}" "${TOOLSPEC_RESULT_LIBS[@]}" \
        -o "$output"
}

_toolspec_verify_output() {
    [[ -f "$1" && ! -L "$1" && -s "$1" ]]
}

# tool_ensure <工具目录名> <路径输出变量> [backend...]
# 指纹与实际构建使用同一次解析的结果，宿主集成由调用方在返回后处理
tool_ensure() {
    local -n _tool_result="$2"
    local _tool_name="$1" _tool_path
    shift 2
    [[ "$_tool_name" =~ ^[a-z0-9][a-z0-9-]*$ ]] || return 1
    toolspec_runtime_resolve "$PROJECT_ROOT/tools/$_tool_name" "$@" || return 1
    _tool_path="$(cache_bin_path "$TOOLSPEC_OUTPUT")" || return 1
    check_cache_and_compile "$_tool_name" "$_tool_path" toolspec_fingerprint \
        _toolspec_verify_output _toolspec_build_resolved || return 1
    _tool_result="$_tool_path"
}
