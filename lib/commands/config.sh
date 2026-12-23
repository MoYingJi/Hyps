#!/usr/bin/bash

#shellcheck source=_cli.sh
source "$SCRIPT_DIR/commands/_cli.sh"
#shellcheck source=_game_completion.sh
source "$SCRIPT_DIR/commands/_game_completion.sh"

#shellcheck source=../modules.sh
source "$SCRIPT_DIR/modules.sh"
#shellcheck source=../config.sh
source "$SCRIPT_DIR/config.sh"
#shellcheck source=../config/schema.sh
source "$SCRIPT_DIR/config/schema.sh"
#shellcheck source=../config/access.sh
source "$SCRIPT_DIR/config/access.sh"
#shellcheck source=../core/console.sh
source "$SCRIPT_DIR/core/console.sh"
#shellcheck source=../core/log.sh
source "$SCRIPT_DIR/core/log.sh"

help_config() {
    cli_usage "查看和检查配置" "<子命令> [游戏名] [--prefix 前缀]" "省略游戏名时查看全局配置。"
    cli_example "./hyps config show endfield --prefix runner"
}

_config_usage() {
    cli_usage "$1" "[游戏名] [--prefix 前缀]" "省略游戏名时查看全局配置。"
    cli_value_option --prefix 前缀 "限定配置范围，例如 runner 或 features.time_record"
}

help_config_schema() {
    _config_usage "查看配置声明，无需初始化"
}

help_config_show() {
    _config_usage "查看配置生效值和来源"
}

help_config_check() {
    _config_usage "检查配置位置、类型和约束"
}

_config_command_prepare() {
    local mode="$1" game="" impl
    shift
    CONFIG_COMMAND_PREFIX=""
    while (( $# )); do
        case "$1" in
            --prefix)
                [[ -z "$CONFIG_COMMAND_PREFIX" ]] || die 2 config "--prefix 只能指定一次"
                [[ $# -ge 2 && -n "$2" && "$2" != -* ]] || die 2 config "--prefix 缺少配置前缀"
                CONFIG_COMMAND_PREFIX="$2"
                shift 2
                ;;
            -*) die 2 config "未知选项 '$1'" ;;
            *)
                [[ -z "$game" ]] || die 2 config "一次只能指定一个游戏名"
                game_name_valid "$1" || die 2 config "无效的游戏名 '$1'"
                game="$1"
                shift
                ;;
        esac
    done

    hyps_load_modules || return $?
    if [[ -n "$game" ]]; then
        #shellcheck disable=SC2034
        GAME_NAME="$game"
        impl="$SCRIPT_DIR/games/$game.sh"
        if [[ -f "$impl" ]]; then
            #shellcheck source=/dev/null
            source "$impl" || return $?
        fi
    fi

    if [[ "$mode" != schema ]]; then
        load_global_config || return $?
        if [[ -n "$game" ]]; then
            load_game_config "$game" || return $?
        fi
    fi
    return 0
}

command_config_schema() {
    _config_command_prepare schema "$@" || return $?
    local key default_value
    local -a schema_keys=()
    local -A schema=()
    config_schema_keys schema_keys
    for key in "${schema_keys[@]}"; do
        [[ -z "$CONFIG_COMMAND_PREFIX" || "$key" == "$CONFIG_COMMAND_PREFIX" ||
           "$key" == "$CONFIG_COMMAND_PREFIX".* ||
           ( "$key" == *'.*' && "$CONFIG_COMMAND_PREFIX" == "${key%.*}".* ) ]] || continue
        config_schema_read "$key" schema || return 1
        default_value="${schema[default]-未设置}"
        if [[ -n "${schema[default-fn]:-}" ]]; then
            default_value="由 ${schema[default-fn]} 计算"
        fi
        printf '%s [%s]\n' "$(style_quote bright_blue,bold "$key")" \
            "$(style_quote cyan "${schema[type]}")"
        if [[ "$key" == *'.*' ]]; then
            printf '  %s\n' "$(style_quote bright_black '开放命名空间，仅检查实际出现的成员')"
        else
            printf '  %s %s\n' "$(style_quote bright_black '默认值:')" "$default_value"
        fi
        printf '  %s %s\n' "$(style_quote bright_black '允许的位置:')" "${schema[in]}"
        [[ -z "${schema[choices]:-}" ]] ||
            printf '  %s %s\n' "$(style_quote bright_black '可选值:')" "${schema[choices]}"
        [[ -z "${schema[when]:-}" ]] ||
            printf '  %s %s\n' "$(style_quote bright_black '条件:')" "${schema[when]}"
        [[ "${schema[required]:-}" != true ]] ||
            printf '  %s\n' "$(style_quote yellow '必需: 是')"
        [[ -z "${schema[description]:-}" ]] ||
            printf '  %s %s\n' "$(style_quote bright_black '说明:')" "${schema[description]}"
    done
    return 0
}

command_config_show() {
    _config_command_prepare show "$@" || return $?
    local key value origin active value_style
    local -a keys=()
    local -A result=()
    config_keys keys effective "$CONFIG_COMMAND_PREFIX"
    while IFS= read -r key; do
        [[ -n "$key" ]] || continue
        config_is_active "$key" active partial || return 1
        [[ "$active" == true ]] || continue
        config_resolve "$key" result || return 1
        value="${result[value]}" origin="${result[source]}" value_style=green
        case "${result[state]}" in
            unset) value='<未设置>' ;;
            needs_game) value='<需要游戏上下文>' ;;
            resolved)
                [[ "${result[kind]}" != scalar || -n "$value" ]] || value='""'
                ;;
        esac
        [[ "${result[state]}" == resolved ]] || value_style=bright_black
        origin="${origin:-${result[reason]}}"
        if [[ "$value" == *[$'\n\t\r\b\f']* ]]; then
            format_quoted_string value "$value"
        fi
        printf '%s = %s\t%s\n' "$(style_quote bright_blue "$key")" \
            "$(style_quote "$value_style" "$value")" "$(style_quote bright_black "# $origin")"
    done < <(printf '%s\n' "${keys[@]}" | LC_ALL=C sort)
}

command_config_check() {
    _config_command_prepare check "$@" || return $?
    if [[ -n "$CONFIG_COMMAND_PREFIX" ]]; then
        config_validate "$CONFIG_COMMAND_PREFIX" || return $?
    else
        config_validate || return $?
    fi
    local key
    local -a keys=()
    local -A input=()
    config_keys keys explicit "$CONFIG_COMMAND_PREFIX"
    for key in "${keys[@]}"; do
        config_is_declared "$key" && continue
        _config_input "$key" effective input || continue
        log_warn config "配置项 '$key' 尚未声明 (${input[source]})"
    done
    printf '%s\n' "$(style_quote green,bold '配置检查通过')"
}

# 每次只展开当前层，命名空间本身也是有效前缀
_config_complete_prefix() {
    _config_command_prepare schema "$@" >/dev/null || return 1
    local parent="" key tail value description
    local -a keys=()
    local -A seen=() schema=()
    if [[ "$COMPLETE_CURRENT" == *.* ]]; then
        parent="${COMPLETE_CURRENT%.*}."
    fi
    config_schema_keys keys
    for key in "${keys[@]}"; do
        [[ "$key" == "$parent"* ]] || continue
        tail="${key#"$parent"}"
        value="$parent${tail%%.*}"
        [[ "$value" != *'*' && -z "${seen[$value]:-}" ]] || continue
        seen["$value"]=1
        description="配置前缀"
        if [[ "$value" == "$key" ]]; then
            config_schema_read "$key" schema || continue
            description="${schema[description]:-${schema[type]}}"
        fi
        complete_emit "$value" "$description" config
    done
}

_config_complete() {
    (( ${#COMPLETE_POSITIONALS[@]} <= 1 )) || return 0
    if [[ "$COMPLETE_VALUE_FOR" == --prefix ]]; then
        _config_complete_prefix "${COMPLETE_POSITIONALS[@]}"
    else
        complete_games "$1"
    fi
}

complete_config_schema() { _config_complete all; }
complete_config_show()   { _config_complete configured; }
complete_config_check()  { _config_complete configured; }
