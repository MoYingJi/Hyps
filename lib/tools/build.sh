#!/hint/bash

[[ -n "${__TOOLS_BUILD_SH_LOADED:-}" ]] && return 0

#shellcheck source=spec.sh
source "$SCRIPT_DIR/tools/spec.sh" || return $?
#shellcheck source=compiler.sh
source "$SCRIPT_DIR/tools/compiler.sh" || return $?
#shellcheck source=../config/build.sh
source "$SCRIPT_DIR/config/build.sh" || return $?
#shellcheck source=../core/log.sh
source "$SCRIPT_DIR/core/log.sh" || return $?
#shellcheck source=../utils/command.sh
source "$SCRIPT_DIR/utils/command.sh" || return $?
#shellcheck source=../utils/cache.sh
source "$SCRIPT_DIR/utils/cache.sh" || return $?
#shellcheck source=../utils/path.sh
source "$SCRIPT_DIR/utils/path.sh" || return $?

__TOOLS_BUILD_SH_LOADED=1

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
