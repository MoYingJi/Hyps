#!/usr/bin/bash

# 命令约定:
#   lib/commands/<group>.sh 定义 command_<group>_<sub>（可嵌套），无子命令时定义 command_<group>
#   可选 help_<group>_<sub> 和 complete_<group>_<sub> 提供帮助和补全
#   命令名中的 - 对应函数名中的 _

#shellcheck source=_cli.sh
source "$SCRIPT_DIR/commands/_cli.sh"
#shellcheck source=../core/console.sh
source "$SCRIPT_DIR/core/console.sh"

COMMANDS_DIR="$SCRIPT_DIR/commands"

_command_child() {
    cli_describe "$2"
    printf '%s\t%s\t%s\n' "${1//_/-}" "$CLI_SUMMARY" "$CLI_ARGUMENTS"
}

# 在子 Shell 中加载组说明，避免其他命令的状态进入执行环境
command_children() {
    local fn="$1" file name
    if [[ "$fn" == command ]]; then
        for file in "$COMMANDS_DIR"/[!_]*.sh; do
            [[ -f "$file" ]] || continue
            name="${file##*/}"
            name="${name%.sh}"
            #shellcheck source=/dev/null
            source "$file" || continue
            _command_child "$name" "command_$name"
        done
    else
        while IFS= read -r name; do
            _command_child "${name#"${fn}"_}" "$name"
        done < <(compgen -A function "${fn}_")
    fi
}

command_help() {
    local fn="$1" path="${2:-}" name description args rows="" option short label
    cli_describe "$fn"
    if [[ "$fn" == command ]]; then
        cli_usage "" "<命令> [参数]"
    fi
    cli_print_usage "$path"
    while IFS=$'\t' read -r name description args; do
        [[ "$fn" != command ]] || args=""
        rows+="  $name${args:+ $args}"$'\t'"$description"$'\n'
    done < <(command_children "$fn")
    if [[ -n "$rows" ]]; then
        printf '\n子命令:\n'
        printf '%s' "$rows" | print_table
    fi

    printf '\n选项:\n'
    {
        for option in "${CLI_OPTIONS[@]}"; do
            short="${CLI_OPTION_SHORT[$option]}"
            label="${short:+$short, }$option"
            [[ -z "${CLI_OPTION_VALUE[$option]:-}" ]] || label+=" ${CLI_OPTION_VALUE[$option]}"
            printf '  %s\t%s\n' "$label" "${CLI_OPTION_TEXT[$option]}"
        done
    } | print_table
    if (( ${#CLI_EXAMPLES[@]} )); then
        printf '\n示例:\n'
        printf '  %s\n' "${CLI_EXAMPLES[@]}"
    fi
}

complete_command() {
    local fn="$1" handler="complete${1#command}" child description
    shift
    local -a COMPLETE_POSITIONALS=() COMPLETE_FLAGS=()
    local -A COMPLETE_HIDDEN=()
    local COMPLETE_VALUE_FOR=""

    cli_describe "$fn"
    complete_parse_args "$@" || return 0
    if (( ! $# )) && [[ "$COMPLETE_CURRENT" != -* ]]; then
        while IFS=$'\t' read -r child description _; do
            complete_emit "$child" "$description" command
        done < <(command_children "$fn")
    fi

    if [[ "$fn" != command ]] && declare -F "$handler" >/dev/null; then
        "$handler" "$@" || return $?
    fi
    [[ -n "$COMPLETE_VALUE_FOR" ]] || complete_options
}

dispatch() {
    if [[ "${1:-}" == __complete ]]; then
        shift
        (( $# )) || return 0
        # 避免用户设置的日志文件在按 Tab 时被创建或写入
        #shellcheck disable=SC2034 # LOG_FILE 由 core/log.sh 读取
        local COMPLETE_CURRENT="${!#}" LOG_FILE=""
        # 配置解析失败可能直接退出，补全时静默结束
        ( _dispatch complete "${@:1:$#-1}" ) 2>/dev/null || :
        return 0
    fi
    _dispatch run "$@"
}

_dispatch() {
    local mode="$1" group="${2:-}" fn=command next file cli_path="" arg
    shift
    if [[ -n "$group" && "$group" != -h && "$group" != --help ]]; then
        file="$COMMANDS_DIR/${group//-/_}.sh"
        if [[ ! "$group" =~ ^[a-z][a-z0-9_-]*$ || ! -f "$file" ]]; then
            [[ "$mode" == complete ]] && return 0
            echo "未知的命令: $group" >&2
            command_help command >&2
            return 2
        fi
        #shellcheck source=/dev/null
        source "$file" || return $?
        shift

        cli_path="${group//_/-}"
        fn="command_${group//-/_}"
        while (( $# )) && [[ "$1" != -* ]]; do
            next="${fn}_${1//-/_}"
            declare -F "$next" &>/dev/null || break
            cli_path+=" ${1//_/-}"
            fn="$next"
            shift
        done
    fi

    if [[ "$mode" == complete ]]; then
        complete_command "$fn" "$@"
        return
    fi

    if [[ "$fn" == command ]] || ! declare -F "$fn" >/dev/null; then
        case "${1:-}" in
            -h|--help) command_help "$fn" "$cli_path"; return 0 ;;
            "") ;;
            *) printf '未知的子命令: %s\n' "$1" >&2 ;;
        esac
        command_help "$fn" "$cli_path" >&2
        return 2
    fi

    # 所有命令都在加载配置和执行操作之前处理帮助
    for arg do
        if [[ "$arg" == -h || "$arg" == --help ]]; then
            command_help "$fn" "$cli_path"
            return 0
        fi
    done

    "$fn" "$@"
}
