#!/hint/bash

[[ -n "${__CONFIG_ACCESS_SH_LOADED:-}" ]] && return 0
__CONFIG_ACCESS_SH_LOADED=1

#shellcheck source=state.sh
source "$SCRIPT_DIR/config/state.sh"
#shellcheck source=schema.sh
source "$SCRIPT_DIR/config/schema.sh"
#shellcheck source=types.sh
source "$SCRIPT_DIR/config/types.sh"
#shellcheck source=../core/log.sh
source "$SCRIPT_DIR/core/log.sh"
#shellcheck source=../utils/string.sh
source "$SCRIPT_DIR/utils/string.sh"
#shellcheck source=../utils/array.sh
source "$SCRIPT_DIR/utils/array.sh"

declare -gA _CONFIG_RESOLVING=()

_config_view() {
    local -n _cfg_view_out="$3"
    local _cfg_view_schema
    _config_schema_key "$1" _cfg_view_schema
    local _cfg_view_layers=",${CONFIG_SCHEMA[$_cfg_view_schema.in]:-global,game-instance},"
    _cfg_view_out="$2"
    if [[ "$_cfg_view_layers" == ',bootstrap,' ]]; then
        _cfg_view_out=bootstrap
    elif [[ "$2" == effective && "$_cfg_view_layers" != *',runner,'* &&
            "$_cfg_view_layers" != *',game-instance,'* ]]; then
        _cfg_view_out=global
    fi
}

# 求值和显式性查询共用输入选择
_config_input() {
    local _cfg_input_key="$1" _cfg_input_view="$2"
    local -n _cfg_input_out="$3"
    local -n _cfg_input_values=CONFIG _cfg_input_sources=CONFIG_SOURCE _cfg_input_kinds=CONFIG_KIND
    if [[ "$_cfg_input_view" == bootstrap && "$_CONFIG_BOOTSTRAP_READY" == true ]]; then
        local -n _cfg_input_values=_CONFIG_BOOTSTRAP _cfg_input_sources=_CONFIG_BOOTSTRAP_ORIGINS _cfg_input_kinds=_CONFIG_BOOTSTRAP_KIND
    elif [[ "$_cfg_input_view" == global && "$_CONFIG_GLOBAL_READY" == true ]]; then
        local -n _cfg_input_values=_CONFIG_GLOBAL _cfg_input_sources=_CONFIG_GLOBAL_ORIGINS _cfg_input_kinds=_CONFIG_GLOBAL_KIND
    elif [[ "$_cfg_input_view" == effective && -n "${_CONFIG_OVERRIDE[$_cfg_input_key]+exists}" ]]; then
        local -n _cfg_input_values=_CONFIG_OVERRIDE _cfg_input_sources=_CONFIG_OVERRIDE_SOURCE _cfg_input_kinds=_CONFIG_OVERRIDE_KIND
    fi
    [[ -n "${_cfg_input_values[$_cfg_input_key]+exists}" ]] || return 1
    _cfg_input_out["explicit"]=true
    _cfg_input_out["value"]="${_cfg_input_values[$_cfg_input_key]}"
    _cfg_input_out["source"]="${_cfg_input_sources[$_cfg_input_key]:-运行时}"
    _cfg_input_out["kind"]="${_cfg_input_kinds[$_cfg_input_key]}"
}

_config_dependency_allowed() {
    local _cfg_dep_schema
    _config_schema_key "$1" _cfg_dep_schema
    local _cfg_dep_layers=",${CONFIG_SCHEMA[$_cfg_dep_schema.in]:-global,game-instance},"
    case "$2" in
        effective) return 0 ;;
        bootstrap) [[ "$_cfg_dep_layers" == *',bootstrap,'* ]] ;;
        global) [[ "$_cfg_dep_layers" == *',global,'* || "$_cfg_dep_layers" == *',bootstrap,'* ]] ;;
        *) false ;;
    esac || { log_error config "$3 无法在 $2 视图读取 '$1'"; return 1; }
}

_config_expand_reference() {
    local _cfg_ref="$1" _cfg_ref_key="$3" _cfg_ref_origin="$4" _cfg_ref_view="$5" _cfg_ref_kind="$6"
    local -n _cfg_ref_out="$2"
    local _cfg_ref_schema _cfg_ref_target
    local _cfg_ref_label="$_cfg_ref_origin 配置项 '$_cfg_ref_key'"
    local -A _cfg_ref_result=()
    _config_schema_key "$_cfg_ref_key" _cfg_ref_schema
    _config_schema_key "$_cfg_ref" _cfg_ref_target
    if [[ "$_cfg_ref_kind" == scalar && "${CONFIG_SCHEMA[$_cfg_ref_schema.type]:-}" == args ]]; then
        log_error config "$_cfg_ref_label 的参数模板需要使用数组"
        return 1
    fi
    if [[ "$_cfg_ref" == game.name && ",${CONFIG_SCHEMA[$_cfg_ref_schema.in]:-global,game-instance}," != *',game-instance,'* ]]; then
        log_error config "$_cfg_ref_label 不能引用游戏名"
        return 1
    fi
    _config_dependency_allowed "$_cfg_ref" "$_cfg_ref_view" "$_cfg_ref_label" || return 1
    _config_resolve "$_cfg_ref" _cfg_ref_result "$_cfg_ref_view" || return 1
    case "${_cfg_ref_result[state]}" in
        needs_game) return 4 ;;
        unset)
            if config_is_declared "$_cfg_ref"; then
                log_error config "$_cfg_ref_label 引用的 '$_cfg_ref' 尚未设置"
            else
                log_error config "$_cfg_ref_label 使用了未知的模板引用 '\${$_cfg_ref}'"
            fi
            return 1
            ;;
    esac
    if [[ "${_cfg_ref_result[kind]}" != scalar ]]; then
        log_error config "$_cfg_ref_label 需要引用标量，'$_cfg_ref' 是数组"
        return 1
    fi
    if [[ "${CONFIG_SCHEMA[$_cfg_ref_target.type]:-}" == path && -z "${_cfg_ref_result[value]}" ]]; then
        log_error config "$_cfg_ref_label 引用的路径 '$_cfg_ref' 为空"
        return 1
    fi
    _cfg_ref_out="${_cfg_ref_result[value]}"
}

_config_evaluate() {
    local _cfg_eval_key="$1" _cfg_eval_view="$3" _cfg_eval_schema="$4"
    local -n _cfg_eval_out="$2"
    local _cfg_eval_fn _cfg_eval_rc=0 _cfg_eval_literal=false
    local _cfg_eval_value="" _cfg_eval_kind=scalar
    local -A _cfg_eval_default=(["state"]=resolved ["value"]="" ["kind"]=scalar ["reason"]="")

    if [[ "$_cfg_eval_key" == game.name && -n "$_CONFIG_GAME_NAME" ]]; then
        _cfg_eval_out["source"]="游戏上下文"
        _cfg_eval_value="$_CONFIG_GAME_NAME"
    elif _config_input "$_cfg_eval_key" "$_cfg_eval_view" "$2"; then
        _cfg_eval_value="${_cfg_eval_out[value]}"
        _cfg_eval_kind="${_cfg_eval_out[kind]}"
        [[ "$_cfg_eval_kind" != literal ]] || _cfg_eval_literal=true
    elif [[ -n "${CONFIG_SCHEMA[$_cfg_eval_schema.default]+exists}" ]]; then
        _cfg_eval_out["source"]="默认值"
        _cfg_eval_value="${CONFIG_SCHEMA[$_cfg_eval_schema.default]}"
        _cfg_eval_literal=true
    elif [[ -n "${CONFIG_SCHEMA[$_cfg_eval_schema.default-fn]:-}" ]]; then
        _cfg_eval_fn="${CONFIG_SCHEMA[$_cfg_eval_schema.default-fn]}"
        _cfg_eval_out["source"]="默认值 ($_cfg_eval_fn)"
        if ! declare -F "$_cfg_eval_fn" >/dev/null; then
            log_error config "配置项 '$_cfg_eval_key' 的默认值函数 '$_cfg_eval_fn' 不存在"
            return 1
        fi
        if ! "$_cfg_eval_fn" _cfg_eval_default "$_cfg_eval_view"; then
            log_error config "配置项 '$_cfg_eval_key' 的默认值计算失败"
            return 1
        fi
        case "${_cfg_eval_default[state]:-}" in
            resolved)
                _cfg_eval_value="${_cfg_eval_default[value]}"
                _cfg_eval_kind="${_cfg_eval_default[kind]}"
                ;;
            unset | needs_game)
                _cfg_eval_out["state"]="${_cfg_eval_default[state]}"
                _cfg_eval_out["reason"]="${_cfg_eval_default[reason]:-}"
                return 0
                ;;
            *) log_error config "配置项 '$_cfg_eval_key' 的默认值函数返回了无效状态"; return 1 ;;
        esac
    elif [[ -z "$_CONFIG_GAME_NAME" && "${CONFIG_SCHEMA[$_cfg_eval_schema.in]:-}" == game-instance ]]; then
        _cfg_eval_out["state"]=needs_game
        _cfg_eval_out["reason"]="需要游戏上下文才能读取 '$_cfg_eval_key'"
        return 0
    else
        _cfg_eval_out["state"]="unset"
        _cfg_eval_out["reason"]="配置项 '$_cfg_eval_key' 未设置"
        return 0
    fi

    _cfg_eval_out["value"]=""
    _cfg_eval_out["kind"]=""
    if [[ "$_cfg_eval_literal" == true ]]; then
        _config_value_parse "$_cfg_eval_value" _cfg_eval_value _cfg_eval_kind \
            "${_cfg_eval_out[source]} 配置项 '$_cfg_eval_key'" _config_expand_reference \
            "$_cfg_eval_key" "${_cfg_eval_out[source]}" "$_cfg_eval_view" || _cfg_eval_rc=$?
        if [[ "$_cfg_eval_rc" -eq 4 ]]; then
            _cfg_eval_out["state"]=needs_game
            _cfg_eval_out["reason"]="配置项 '$_cfg_eval_key' 的模板需要游戏上下文"
            return 0
        fi
        [[ "$_cfg_eval_rc" -eq 0 ]] || return 1
    fi

    _config_normalize "$_cfg_eval_key" _cfg_eval_value "${_cfg_eval_out[source]}" "$_cfg_eval_kind" || return 1
    _cfg_eval_fn="${CONFIG_SCHEMA[$_cfg_eval_schema.validate]:-}"
    if [[ -n "$_cfg_eval_fn" ]]; then
        if ! declare -F "$_cfg_eval_fn" >/dev/null; then
            log_error config "配置项 '$_cfg_eval_key' 的校验函数 '$_cfg_eval_fn' 不存在"
            return 1
        fi
        "$_cfg_eval_fn" "$_cfg_eval_value" "$_cfg_eval_kind" || {
            log_error config "配置项 '$_cfg_eval_key' 的值 '$_cfg_eval_value' 无效 (${_cfg_eval_out[source]})"
            return 1
        }
    fi
    _cfg_eval_out["value"]="$_cfg_eval_value"
    _cfg_eval_out["kind"]="$_cfg_eval_kind"
}

_config_resolve() {
    local _cfg_resolve_key="$1" _cfg_resolve_view _cfg_resolve_schema _cfg_resolve_slot _cfg_resolve_rc=0
    _config_view "$1" "$3" _cfg_resolve_view
    _config_schema_key "$1" _cfg_resolve_schema
    _cfg_resolve_slot="$_cfg_resolve_view:$_cfg_resolve_key"
    if [[ -n "${_CONFIG_RESOLVING[$_cfg_resolve_slot]+exists}" ]]; then
        log_error config "配置项 '$_cfg_resolve_key' 存在循环依赖"
        return 1
    fi
    local -n _cfg_resolve_result="$2"
    _cfg_resolve_result=(["state"]=resolved ["value"]="" ["kind"]="" ["source"]="" ["explicit"]=false ["reason"]="")
    _CONFIG_RESOLVING["$_cfg_resolve_slot"]=1
    _config_evaluate "$1" "$2" "$_cfg_resolve_view" "$_cfg_resolve_schema" || _cfg_resolve_rc=$?
    unset '_CONFIG_RESOLVING[$_cfg_resolve_slot]'
    return "$_cfg_resolve_rc"
}

config_resolve() {
    [[ $# -ge 2 && $# -le 3 && "$1" =~ ^[A-Za-z_][A-Za-z0-9_.-]*$ &&
       "$2" =~ ^[A-Za-z_][A-Za-z0-9_]*$ && "$2" != _cfg_api_* ]] || {
        log_error config "config_resolve 用法为 <配置键> <结果关联数组> [回调视图]"
        return 1
    }
    [[ "${!2@a}" == *A* && "${!2@a}" != *r* ]] || {
        log_error config "结果变量 '$2' 必须为可写关联数组"
        return 1
    }
    local -n _cfg_api_out="$2"
    local -A _cfg_api_result=()
    _cfg_api_out=()
    _config_dependency_allowed "$1" "${3:-effective}" "配置读取" || return 1
    _config_resolve "$1" _cfg_api_result "${3:-effective}" || return 1
    local _cfg_api_field
    for _cfg_api_field in "${!_cfg_api_result[@]}"; do
        _cfg_api_out["$_cfg_api_field"]="${_cfg_api_result[$_cfg_api_field]}"
    done
}

# 便捷读取保持致命错误语义，谓词的失败仅表示 false 或缺失
_config_read_check() {
    local -n _cfg_check_result="$2"
    local _cfg_check_schema
    _config_schema_key "$1" _cfg_check_schema
    if [[ "${_cfg_check_result[state]}" == needs_game ]]; then
        [[ "${3:-}" == partial && -z "$_CONFIG_GAME_NAME" ]] && return 0
        log_error config "${_cfg_check_result[reason]}"
        return 1
    fi
    if [[ "${CONFIG_SCHEMA[$_cfg_check_schema.required]:-}" == true ]]; then
        [[ "${_cfg_check_result[state]}" == resolved && -n "${_cfg_check_result[value]}" &&
           "${_cfg_check_result[kind]}:${_cfg_check_result[value]}" != 'array:[]' ]] || {
            log_error config "配置项 '$1' 必须设置且非空"
            return 1
        }
    fi
}

config_read() {
    [[ $# -eq 2 ]] || die 1 config "config_read 用法为 <配置键> <标量输出变量>"
    local -A _cfg_read_result=()
    _config_resolve "$1" _cfg_read_result effective || exit 1
    _config_read_check "$1" _cfg_read_result || exit 1
    [[ "${_cfg_read_result[kind]}" != array ]] || die 1 config "配置项 '$1' 不是标量 (${_cfg_read_result[source]})"
    local -n _cfg_read_out="$2"
    _cfg_read_out="${_cfg_read_result[value]}"
}

config_read_array() {
    [[ $# -eq 2 ]] || die 1 config "config_read_array 用法为 <配置键> <输出数组>"
    local -A _cfg_array_result=()
    _config_resolve "$1" _cfg_array_result effective || exit 1
    _config_read_check "$1" _cfg_array_result || exit 1
    local -n _cfg_array_out="$2"
    _cfg_array_out=()
    [[ "${_cfg_array_result[state]}" == resolved ]] || return 0
    if [[ "${_cfg_array_result[kind]}" == array ]]; then
        parse_array "${_cfg_array_result[value]}" "$2" || die 1 config "配置项 '$1' 的数组无法解析"
    else
        local _cfg_array_schema
        _config_schema_key "$1" _cfg_array_schema
        [[ "${CONFIG_SCHEMA[$_cfg_array_schema.type]:-}" == args ]] ||
            die 1 config "配置项 '$1' 不是数组 (${_cfg_array_result[source]})"
        split_args "${_cfg_array_result[value]}" "$2" "${_cfg_array_result[source]} 配置项 '$1'" || exit 1
    fi
}

config_is_true() {
    local _cfg_bool_value _cfg_bool_schema
    _config_schema_key "$1" _cfg_bool_schema
    [[ "${CONFIG_SCHEMA[$_cfg_bool_schema.type]:-}" == bool ]] || die 1 config "配置项 '$1' 未声明为 bool"
    config_read "$1" _cfg_bool_value
    [[ "$_cfg_bool_value" == true ]]
}

config_is_explicit() {
    local _cfg_explicit_view
    local -A _cfg_explicit_input=()
    _config_view "$1" effective _cfg_explicit_view
    _config_input "$1" "$_cfg_explicit_view" _cfg_explicit_input
}

config_override() {
    [[ $# -ge 2 && $# -le 4 && "$1" =~ ^[A-Za-z_][A-Za-z0-9_.-]*$ && "$1" != game.name ]] ||
        die 1 config "config_override 用法为 <可写配置键> <值> [来源] [scalar|array]"
    local _cfg_override_view
    _config_view "$1" effective _cfg_override_view
    [[ "$_cfg_override_view" == effective ]] || die 1 config "配置项 '$1' 由引导或全局加载器管理"
    _config_value_validate "$2" "${4:-scalar}" "${3:-运行时} 配置项 '$1'" || exit 1
    _CONFIG_OVERRIDE["$1"]="$2"
    _CONFIG_OVERRIDE_SOURCE["$1"]="${3:-运行时}"
    _CONFIG_OVERRIDE_KIND["$1"]="${4:-scalar}"
}

config_clear_override() {
    unset '_CONFIG_OVERRIDE[$1]' '_CONFIG_OVERRIDE_SOURCE[$1]' '_CONFIG_OVERRIDE_KIND[$1]'
}

# 键列举不求值，保留未声明的显式键供诊断
config_keys() {
    local -n _cfg_keys_out="$1"
    local _cfg_keys_key _cfg_keys_prefix="${3:-}"
    local -A _cfg_keys_seen=()
    _cfg_keys_out=()
    for _cfg_keys_key in "${!CONFIG[@]}" "${!_CONFIG_OVERRIDE[@]}" "${CONFIG_SCHEMA_KEYS[@]}"; do
        [[ -z "$_cfg_keys_prefix" || "$_cfg_keys_key" == "$_cfg_keys_prefix" ||
           "$_cfg_keys_key" == "$_cfg_keys_prefix".* ]] || continue
        [[ -z "${_cfg_keys_seen[$_cfg_keys_key]+exists}" ]] || continue
        if [[ "${2:-effective}" == explicit ]]; then
            config_is_explicit "$_cfg_keys_key" || continue
        fi
        _cfg_keys_seen["$_cfg_keys_key"]=1
        _cfg_keys_out+=("$_cfg_keys_key")
    done
}

# 条件查询通过输出变量区分未启用和求值失败
config_is_active() {
    local _cfg_active_schema _cfg_active_when _cfg_active_field
    local -n _cfg_active_out="$2"
    _config_schema_key "$1" _cfg_active_schema
    for _cfg_active_field in default-fn validate; do
        local _cfg_active_fn="${CONFIG_SCHEMA[$_cfg_active_schema.$_cfg_active_field]:-}"
        [[ -z "$_cfg_active_fn" ]] || declare -F "$_cfg_active_fn" >/dev/null || {
            log_error config "配置项 '$1' 引用的函数 '$_cfg_active_fn' 不存在"
            return 1
        }
    done
    _cfg_active_out=true
    _cfg_active_when="${CONFIG_SCHEMA[$_cfg_active_schema.when]:-}"
    [[ -z "$_cfg_active_when" ]] || config_test_bool "$_cfg_active_when" "$2" "${3:-}"
}

config_test_bool() {
    local _cfg_test_schema
    _config_schema_key "$1" _cfg_test_schema
    [[ "${CONFIG_SCHEMA[$_cfg_test_schema.type]:-}" == bool ]] || {
        log_error config "配置项 '$1' 未声明为 bool"
        return 1
    }
    local -A _cfg_test_result=()
    _config_resolve "$1" _cfg_test_result effective || return 1
    _config_read_check "$1" _cfg_test_result "${3:-}" || return 1
    local -n _cfg_test_out="$2"
    _cfg_test_out="${_cfg_test_result[value]:-false}"
}

# 路径存在性属于操作要求，检查只读且不会创建目录
config_require() {
    local key="$1" kind="${2:-value}" value
    config_read "$key" value
    [[ -n "$value" ]] || die 1 config "配置项 '$key' 不能为空"
    case "$kind" in
        value) ;;
        file) [[ -f "$value" ]] || die 1 config "配置项 '$key' 指向的文件不存在：'$value'" ;;
        dir) [[ -d "$value" ]] || die 1 config "配置项 '$key' 指向的目录不存在：'$value'" ;;
        executable)
            type -P -- "$value" >/dev/null ||
                die 1 config "配置项 '$key' 指向的可执行文件不存在：'$value'"
            ;;
        *) die 1 config "未知配置检查 '$kind'" ;;
    esac
}

# 多个前缀之间取并集，尚无成员的命名空间也算匹配
config_validate() {
    local key prefix selected active matched=false
    local -a keys=()
    local -A result=()
    config_keys keys
    for key in "${keys[@]}" "${CONFIG_NAMESPACE_KEYS[@]/%/.*}"; do
        config_is_declared "$key" || continue
        selected=false
        [[ $# -gt 0 ]] || selected=true
        for prefix in "$@"; do
            if [[ "$key" == "$prefix" || "$key" == "$prefix".* ||
                  ( "$key" == *'.*' && ( "${key%.*}" == "$prefix" || "$prefix" == "${key%.*}".* ) ) ]]; then
                selected=true
            fi
        done
        [[ "$selected" == true ]] || continue
        matched=true
        config_is_active "$key" active partial || return 1
        [[ "$active" == true && "$key" != *'.*' ]] || continue
        config_resolve "$key" result || return 1
        _config_read_check "$key" result partial || return 1
    done
    [[ $# -eq 0 || "$matched" == true ]] || { log_error config "没有匹配的配置声明：$*"; return 1; }
}
