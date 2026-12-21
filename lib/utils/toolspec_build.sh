#!/hint/bash

[[ -n "${__UTILS_TOOLSPEC_BUILD_SH_LOADED:-}" ]] && return 0
__UTILS_TOOLSPEC_BUILD_SH_LOADED=1

#shellcheck source=toolspec.sh
source "$SCRIPT_DIR/utils/toolspec.sh"
#shellcheck source=command.sh
source "$SCRIPT_DIR/utils/command.sh"
#shellcheck source=path.sh
source "$SCRIPT_DIR/utils/path.sh"

# 按工具链选择编译器与用户 CFLAGS 后解析 ToolSpec
# toolspec_runtime_resolve <工具目录> [backend...]
toolspec_runtime_resolve() {
    local dir="$1"
    shift
    toolspec_load "$dir" || return 1

    local cc_name=BUILD_CC flags_name=BUILD_CFLAGS
    local -a default_cc=(gcc)
    if [[ "$TOOLSPEC_TOOLCHAIN" == mingw ]]; then
        cc_name=BUILD_MINGW_CC
        flags_name=BUILD_MINGW_CFLAGS
        # shellcheck disable=SC2034 # 通过 toolspec_resolve 的 nameref 读取
        default_cc=(x86_64-w64-mingw32-gcc)
    fi
    [[ -v "$cc_name" || "${!cc_name@a}" == *a* ]] || cc_name=default_cc
    toolspec_resolve "$cc_name" "$flags_name" "$@"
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
