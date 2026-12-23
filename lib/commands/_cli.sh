#!/hint/bash

[[ -n "${__CLI_SH_LOADED:-}" ]] && return 0
__CLI_SH_LOADED=1

# 每次只保存当前命令的帮助，子命令列表在独立的子 Shell 中枚举
declare -ga CLI_OPTIONS=() CLI_EXAMPLES=()
declare -gA CLI_OPTION_TEXT=() CLI_OPTION_SHORT=() CLI_OPTION_VALUE=()
declare -ga CLI_COMPAT_FLAGS=()

cli_usage() {
    CLI_SUMMARY="$1"
    CLI_ARGUMENTS="${2:-}"
    CLI_NOTE="${3:-}"
}

# cli_option <长选项> <说明> [短选项]
cli_option() {
    CLI_OPTIONS+=("$1")
    CLI_OPTION_TEXT["$1"]="$2"
    CLI_OPTION_SHORT["$1"]="${3:-}"
}

# cli_value_option <长选项> <值名称> <说明> [短选项]
cli_value_option() {
    cli_option "$1" "$3" "${4:-}"
    CLI_OPTION_VALUE["$1"]="$2"
}

# 只识别旧脚本中的开关，不展示在帮助或候选中
cli_compat_flag() {
    CLI_COMPAT_FLAGS+=("$1")
}

cli_example() {
    CLI_EXAMPLES+=("$1")
}

cli_describe() {
    local help_fn="help${1#command}"
    CLI_OPTIONS=() CLI_OPTION_TEXT=() CLI_OPTION_SHORT=() CLI_OPTION_VALUE=()
    CLI_COMPAT_FLAGS=() CLI_EXAMPLES=()
    cli_usage ""
    if declare -F "$help_fn" >/dev/null; then
        "$help_fn"
    fi
    cli_option --help "显示帮助" -h
}

cli_print_usage() {
    printf '用法: hyps%s%s\n' "${1:+ $1}" "${CLI_ARGUMENTS:+ $CLI_ARGUMENTS}"
    if [[ -n "$CLI_SUMMARY" ]]; then
        printf '  %s\n' "$CLI_SUMMARY"
    fi
    if [[ -n "$CLI_NOTE" ]]; then
        printf '\n%s\n' "$CLI_NOTE"
    fi
}

cli_usage_error() {
    local path="$*"
    cli_describe "command_${path//[ -]/_}"
    cli_print_usage "$path" >&2
    return 2
}

# 每行依次为插入值、描述、类型，匹配和排序交给 Shell
complete_emit() {
    local description="${2//[$'\t\r\n']/ }"
    printf '%s\t%s\t%s\n' "$1" "$description" "$3"
}

# 仅分类光标前已输入的参数，选项别名统一为长名称，位置参数的含义由命令决定
complete_parse_args() {
    local arg option
    for arg do
        if [[ -n "$COMPLETE_VALUE_FOR" ]]; then
            [[ -n "$arg" && "$arg" != -* ]] || return 1
            COMPLETE_VALUE_FOR=""
            continue
        fi
        case "$arg" in
            -h|--help) return 1 ;;
            -*)
                for option in "${CLI_OPTIONS[@]}" "${CLI_COMPAT_FLAGS[@]}"; do
                    [[ "$arg" == "$option" || "$arg" == "${CLI_OPTION_SHORT[$option]:-}" ]] || continue
                    if [[ -n "${CLI_OPTION_VALUE[$option]:-}" ]]; then
                        complete_has "$option" && return 1
                        COMPLETE_VALUE_FOR="$option"
                    fi
                    COMPLETE_FLAGS+=("$option")
                    continue 2
                done
                return 1
                ;;
            *) COMPLETE_POSITIONALS+=("$arg") ;;
        esac
    done
    return 0
}

complete_has() {
    local arg want
    for arg in "${COMPLETE_FLAGS[@]}"; do
        for want do
            [[ "$arg" != "$want" ]] || return 0
        done
    done
    return 1
}

# 动态补全只需排除当前不可用的选项，其余选项从帮助声明中取得
complete_hide() {
    local option
    for option do
        COMPLETE_HIDDEN["$option"]=1
    done
}

complete_options() {
    local option short
    [[ -z "$COMPLETE_CURRENT" || "$COMPLETE_CURRENT" == -* ]] || return 0
    for option in "${CLI_OPTIONS[@]}"; do
        short="${CLI_OPTION_SHORT[$option]}"
        [[ "$option" != --help || "$COMPLETE_CURRENT" == -* ]] || continue
        [[ -z "${COMPLETE_HIDDEN[$option]:-}" ]] || continue
        complete_has "$option" && continue
        complete_emit "$option" "${CLI_OPTION_TEXT[$option]}" option
        if [[ -n "$short" && "$COMPLETE_CURRENT" == -* ]]; then
            complete_emit "$short" "${CLI_OPTION_TEXT[$option]}" option
        fi
    done
}
