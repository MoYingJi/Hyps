#!/hint/bash

[[ -n "${__TOOLS_BUILD_SH_LOADED:-}" ]] && return 0

#shellcheck source=spec.sh
source "$SCRIPT_DIR/tools/spec.sh" || return $?
#shellcheck source=compiler.sh
source "$SCRIPT_DIR/tools/compiler.sh" || return $?
#shellcheck source=prebuilt.sh
source "$SCRIPT_DIR/tools/prebuilt.sh" || return $?
#shellcheck source=../utils/string.sh
source "$SCRIPT_DIR/utils/string.sh" || return $?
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

    _toolspec_resolve_local "$@"
}

_toolspec_resolve_local() {
    local -a cc=() cflags=()
    build_read_args "$TOOLSPEC_NAME" "$TOOLSPEC_TOOLCHAIN" CC cc || return 1
    build_read_args "$TOOLSPEC_NAME" "$TOOLSPEC_TOOLCHAIN" CFLAGS cflags || return 1
    toolspec_resolve cc cflags "$@" || return 1

    # 自定义参数只能由本地构建兑现，逐项比较以保留参数边界
    TOOLSPEC_ALLOW_FALLBACK=false
    if [[ ${#cc[@]} == 1 && ${cc[0]} == auto && ${#cflags[@]} -eq ${#BUILD_DEFAULT_CFLAGS[@]} ]]; then
        local i
        for i in "${!cflags[@]}"; do
            [[ "${cflags[i]}" == "${BUILD_DEFAULT_CFLAGS[i]}" ]] || return 0
        done
        TOOLSPEC_ALLOW_FALLBACK=true
    fi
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

    local -a compiler=()
    _toolspec_select_compiler compiler || return 1
    _toolspec_compile "$output" "${compiler[@]}"
}

_toolspec_select_compiler() {
    toolspec_select_cc "$TOOLSPEC_TOOLCHAIN" TOOLSPEC_RESULT_CC "$1" TOOLSPEC_REQUIRED_HEADERS \
        "${TOOLSPEC_RESULT_CFLAGS[@]}" "${TOOLSPEC_RESULT_LIBS[@]}"
}

_toolspec_compile() {
    local output="$1"
    shift
    mkdir_parent "$output" || return 1
    run_and_log DEBUG "$TOOLSPEC_NAME" "编译命令" \
        "$@" "${TOOLSPEC_RESULT_CFLAGS[@]}" \
        "${TOOLSPEC_RESULT_SOURCES[@]}" "${TOOLSPEC_RESULT_LIBS[@]}" \
        -o "$output"
}

# 保留旧产物直到编译成功，避免失败的本地构建破坏预构建缓存
_tool_install_local() (
    local output="$1" build_hash="$2" dir work file binary_hash
    shift 2
    path_dirname "$output" dir
    mkdir_if_missing "$dir" || return 1
    work="$(mktemp -d -- "$dir/.build.XXXXXXXX")" || return 1
    trap 'rm -rf -- "$work"' EXIT
    file="$work/$TOOLSPEC_OUTPUT"
    log_info "$TOOLSPEC_NAME" "本地编译"
    _toolspec_compile "$file" "$@" && _toolspec_verify_output "$file" || return 1
    binary_hash="$(cache_binary_hash "$file")" || return 1
    mv -fT -- "$file" "$output" || return 1
    cache_record "$TOOLSPEC_NAME" "$build_hash" "$binary_hash" local
)

_toolspec_verify_output() {
    [[ -f "$1" && ! -L "$1" && -s "$1" ]]
}

_tool_acquire() {
    local output="$1" provider verify build_hash fallback=""
    local key="compile.tool.$TOOLSPEC_NAME"
    shift
    config_read "$key.provider" provider
    if isy "$HYPS_FORCE_RECOMPILE"; then
        provider=local
    elif [[ "$TOOLSPEC_PREBUILT" != true ]]; then
        if [[ "$provider" == prebuilt ]] && config_is_explicit "$key.provider"; then
            log_error "$TOOLSPEC_NAME" "此工具未启用预构建分发"
            return 1
        fi
        provider=local
    fi

    if [[ "$provider" == prebuilt ]]; then
        # shellcheck disable=SC2034 # 预构建只需解析源码和后端
        local -a empty=()
        toolspec_resolve empty empty "$@" || return 1
        config_read "$key.prebuilt.verify" verify
        toolspec_ensure_prebuilt "$output" "$verify"
        return $?
    fi

    _toolspec_resolve_local "$@" || return 1
    build_hash="$(cache_build_hash toolspec_fingerprint)" || return 1
    if ! isy "$HYPS_FORCE_RECOMPILE" && _toolspec_verify_output "$output"; then
        cache_matches "$TOOLSPEC_NAME" "$output" "$build_hash" local && return 0
    fi
    if [[ "$provider" == auto && "$TOOLSPEC_ALLOW_FALLBACK" == true ]]; then
        config_read "$key.prebuilt.verify" fallback
        if _toolspec_verify_output "$output" && _prebuilt_install "$output" "$fallback" check; then
            return 0
        fi
    fi
    local -a compiler=()
    if _toolspec_select_compiler compiler; then
        _tool_install_local "$output" "$build_hash" "${compiler[@]}"
    elif [[ -n "$fallback" ]]; then
        log_info "$TOOLSPEC_NAME" "本地工具链不可用，尝试预构建工具"
        toolspec_ensure_prebuilt "$output" "$fallback"
    else
        log_error "$TOOLSPEC_NAME" "无法用 $TOOLSPEC_C_STANDARD 编译并链接测试程序，请检查工具链、编译参数和开发依赖"
        return 1
    fi
}

# tool_ensure <工具目录名> <路径输出变量> [backend...]
# 指纹与实际构建使用同一次解析的结果，宿主集成由调用方在返回后处理
tool_ensure() {
    local -n _tool_result="$2"
    local _tool_name="$1" _tool_path
    shift 2
    [[ "$_tool_name" =~ ^[a-z0-9][a-z0-9-]*$ ]] || return 1
    toolspec_load "$PROJECT_ROOT/tools/$_tool_name" || return 1
    _tool_path="$(cache_bin_path "$TOOLSPEC_OUTPUT")" || return 1
    _tool_acquire "$_tool_path" "$@" || return 1
    _tool_result="$_tool_path"
}
