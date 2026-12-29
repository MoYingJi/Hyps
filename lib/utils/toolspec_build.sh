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

# toolspec_probe_c <编译器数组名> <C 源码> [编译参数...]
# 源码为空时使用最小声明，用于检测编译选项是否可用
toolspec_probe_c() {
    local -n _probe_cc="$1"
    local code="$2"
    shift 2

    "${_probe_cc[@]}" "$@" -x c -fsyntax-only - <<< "${code:-int hyps_probe(void);}"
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
    local compiler="${TOOLSPEC_RESULT_CC[0]:-}" standard_flag="-std=$TOOLSPEC_C_STANDARD"
    require_commands "$TOOLSPEC_NAME" "未找到编译器 '$compiler'，请检查 compile 相关配置或安装对应工具链" \
        "$compiler" || return 1
    if ! toolspec_probe_c TOOLSPEC_RESULT_CC '' "$standard_flag"; then
        log_error "$TOOLSPEC_NAME" "C 编译器无法使用 $standard_flag 编译，请检查 compile 相关配置和工具链"
        return 1
    fi
    if (( ${#TOOLSPEC_REQUIRED_HEADERS[@]} > 0 )); then
        local includes
        printf -v includes '#include <%s>\n' "${TOOLSPEC_REQUIRED_HEADERS[@]}"
        if ! toolspec_probe_c TOOLSPEC_RESULT_CC "$includes" "${TOOLSPEC_RESULT_CFLAGS[@]}"; then
            log_error "$TOOLSPEC_NAME" "无法读取开发头文件（${TOOLSPEC_REQUIRED_HEADERS[*]}），请安装相应开发包或检查头文件搜索路径"
            return 1
        fi
    fi

    mkdir_parent "$output" || return 1
    run_and_log DEBUG "$TOOLSPEC_NAME" "编译命令" \
        "${TOOLSPEC_RESULT_CC[@]}" "${TOOLSPEC_RESULT_CFLAGS[@]}" \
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
