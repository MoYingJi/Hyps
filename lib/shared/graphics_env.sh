#!/hint/bash

[[ -n "${__SHARED_GRAPHICS_ENV_SH_LOADED:-}" ]] && return 0
__SHARED_GRAPHICS_ENV_SH_LOADED=1

#shellcheck source=../config/environment.sh
source "$SCRIPT_DIR/config/environment.sh"
#shellcheck source=../core/lifecycle.sh
source "$SCRIPT_DIR/core/lifecycle.sh"
#shellcheck source=../utils/wine.sh
source "$SCRIPT_DIR/utils/wine.sh"

# NVAPI 由 dxvk-nvapi 提供，D3D11 与 D3D12 都会用到
# 历史配置根 nvapi.* 已迁移到 dxvk.nvapi.*
config_declare_namespace dxvk.nvapi.drs string --description "NVAPI DRS 设置，成员名对应驱动设置名"
config_declare dxvk.nvapi.drs.settings array --default '[]'
config_declare dxvk.nvapi.vkreflex bool
config_declare dxvk.nvapi.gpu_arch string

# dxvk.config 成员名直接对应 dxvk.conf 的键，聚合到 DXVK_CONFIG
config_declare_namespace dxvk.config string --description "DXVK 配置项，成员名对应 dxvk.conf 的键，如 dxgi.customDeviceDesc"
config_declare dxvk.config.file path --description "dxvk.conf 文件路径，接受宿主路径，运行时转为 Wine Z: 路径"
env_declare DXVK_CONFIG string

declare -gA _DXVK_OPTION_LINES=() _DXVK_OPTION_SOURCES=() _DXVK_OPTION_CONFLICTS=()

env_encode_nvapi_drs() {
    local key drs_value
    local -n result="$2"
    local drs_settings=()
    config_read_array dxvk.nvapi.drs.settings drs_settings

    while IFS= read -r key; do
        if [[ "$key" == dxvk.nvapi.drs.* ]]; then
            [[ "$key" == dxvk.nvapi.drs.settings ]] && continue
            config_read "$key" drs_value
            drs_settings+=("${key#dxvk.nvapi.drs.}=$drs_value")
        fi
    done < <(printf '%s\n' "${!CONFIG[@]}" | LC_ALL=C sort)

    local IFS=,
    #shellcheck disable=SC2034 # 通过 nameref 写回调用方
    result="${drs_settings[*]}"
}

# DXVK_CONFIG_FILE 需要 Windows 路径，宿主路径经 Z: 盘映射传入
env_encode_wine_unix_path() {
    local -n _env_wine_out="$2"
    if [[ -z "$1" ]]; then
        _env_wine_out=""
        return 0
    fi
    _env_wine_out="$(wine_unix_path_to_windows "$1")"
}

# 把单个 dxvk.config 成员格式化成 dxvk.conf 的一行
# DXVK 以 ';' 硬分隔且值遇空白即截止，所以含空白要加双引号
_dxvk_config_option_line() {
    local option="$1" value="$2"
    local -n _dxvk_line_out="$3"
    [[ "$option" =~ ^[A-Za-z0-9_.]+$ ]] ||
        die 1 dxvk-config "配置项 'dxvk.config.$option' 的成员名不是合法的 DXVK 配置键"
    [[ "$value" != *';'* && "$value" != *$'\n'* && "$value" != *'"'* ]] ||
        die 1 dxvk-config "配置项 'dxvk.config.$option' 的值不能包含 ';'、换行或双引号：'$value'"
    if [[ "$value" =~ [[:space:]] ]]; then
        _dxvk_line_out="$option = \"$value\""
    else
        _dxvk_line_out="$option = $value"
    fi
}

_dxvk_config_has_user_option() {
    [[ "$1" != file ]] && config_has "dxvk.config.$1"
}

_dxvk_config_has_input_override() {
    if [[ "$_ENV_INPUT_READY" == true ]]; then
        [[ -n "${ENV_INPUT[DXVK_CONFIG]+exists}" ]]
    else
        [[ -v DXVK_CONFIG && "${DXVK_CONFIG@a}" == *x* && "${DXVK_CONFIG@a}" != *[aA]* ]]
    fi
}

# 基于当前输入环境和配置判断覆盖来源
_dxvk_config_registration_result() {
    local -n _dxvk_result_out="$2" || return 1
    local _dxvk_result_attributes
    _dxvk_result_attributes="$(declare -p -- "${!_dxvk_result_out}" 2>/dev/null)" ||
        die 1 dxvk-config "结果变量 '$2' 需要是已声明的关联数组"
    _dxvk_result_attributes="${_dxvk_result_attributes#declare -}"
    _dxvk_result_attributes="${_dxvk_result_attributes%% *}"
    [[ "$_dxvk_result_attributes" == *A* && "$_dxvk_result_attributes" != *r* ]] ||
        die 1 dxvk-config "结果变量 '$2' 需要是可写的关联数组"

    _dxvk_result_out=()
    _dxvk_result_out["status"]=registered
    if _dxvk_config_has_input_override; then
        _dxvk_result_out["status"]=shadowed
        _dxvk_result_out["key"]=DXVK_CONFIG
        _dxvk_result_out["source"]="输入环境 DXVK_CONFIG"
        return 0
    fi

    local _dxvk_result_key=env.DXVK_CONFIG _dxvk_result_source _dxvk_result_value
    if ! config_has "$_dxvk_result_key"; then
        _dxvk_config_has_user_option "$1" || return 0
        _dxvk_result_key="dxvk.config.$1"
        config_read "$_dxvk_result_key" _dxvk_result_value || return $?
        _dxvk_result_out["value"]="$_dxvk_result_value"
    fi
    config_source "$_dxvk_result_key" _dxvk_result_source || return $?
    _dxvk_result_out["status"]=shadowed
    _dxvk_result_out["key"]="$_dxvk_result_key"
    _dxvk_result_out["source"]="$_dxvk_result_source"
}

# 功能在 load_config 登记选项，最终收集时重新检查覆盖与冲突
dxvk_config_add_option() {
    [[ $# -ge 2 && $# -le 4 ]] ||
        die 1 dxvk-config "dxvk_config_add_option 用法为 <选项键> <值> [来源 [结果变量]]"
    local _dxvk_add_option="$1" _dxvk_add_origin="${3:-${FUNCNAME[1]:-运行时功能}}" _dxvk_add_line
    _dxvk_config_option_line "$_dxvk_add_option" "$2" _dxvk_add_line
    if [[ $# -eq 4 ]]; then
        _dxvk_config_registration_result "$_dxvk_add_option" "$4" || return $?
    fi

    if [[ -n "${_DXVK_OPTION_LINES[$_dxvk_add_option]+exists}" ]]; then
        # 解析时只检查实际生效的登记项，允许用户配置解决冲突
        if [ "${_DXVK_OPTION_LINES[$_dxvk_add_option]}" != "$_dxvk_add_line" ]; then
            _DXVK_OPTION_CONFLICTS["$_dxvk_add_option"]="${_DXVK_OPTION_SOURCES[$_dxvk_add_option]} 与 $_dxvk_add_origin"
        fi
        return 0
    fi
    _DXVK_OPTION_LINES["$_dxvk_add_option"]="$_dxvk_add_line"
    _DXVK_OPTION_SOURCES["$_dxvk_add_option"]="$_dxvk_add_origin"
}

# 汇总用户配置与功能登记，显式环境变量优先于汇总结果
dxvk_config_finalize() {
    local key option value line source="" registered_source=""
    local -A options=()
    while IFS= read -r key; do
        [[ "$key" == dxvk.config.* ]] || continue
        [[ "$key" != dxvk.config.file ]] || continue
        config_read "$key" value || continue
        option="${key#dxvk.config.}"
        _dxvk_config_option_line "$option" "$value" line
        options["$option"]="$line"
        source="dxvk.config.*"
    done < <(printf '%s\n' "${!CONFIG[@]}")

    if [[ -n "${ENV_PRIORITY[DXVK_CONFIG]+exists}" ]] && (( ENV_PRIORITY[DXVK_CONFIG] >= 20 )); then
        return 0
    fi

    for option in "${!_DXVK_OPTION_LINES[@]}"; do
        if _dxvk_config_has_user_option "$option"; then
            continue
        fi
        [[ -z "${_DXVK_OPTION_CONFLICTS[$option]+exists}" ]] ||
            die 1 dxvk-config "选项 '$option' 的同级来源冲突：${_DXVK_OPTION_CONFLICTS[$option]}"
        options["$option"]="${_DXVK_OPTION_LINES[$option]}"
        registered_source="功能登记的 DXVK 选项"
    done
    (( ${#options[@]} )) || return 0

    local joined=""
    while IFS= read -r option; do
        joined+="${joined:+; }${options[$option]}"
    done < <(printf '%s\n' "${!options[@]}" | LC_ALL=C sort)
    ENV_OUTPUT[DXVK_CONFIG]="$joined"
    ENV_SOURCE[DXVK_CONFIG]="$source${registered_source:+${source:+、}$registered_source}"
    ENV_PRIORITY[DXVK_CONFIG]=20
    ENV_CHECK[DXVK_CONFIG]=""
}

_dxvk_env_load_config() {
    local key
    while IFS= read -r key; do
        [[ "$key" != nvapi.* ]] || die 1 dxvk-config "配置项 '$key' 已迁移到 'dxvk.nvapi.*'，请更新配置"
    done < <(printf '%s\n' "${!CONFIG[@]}")
    if config_has dxvk.config.file; then
        config_require dxvk.config.file file
    fi
}

env_bind dxvk.nvapi.drs.settings DXVK_NVAPI_DRS_SETTINGS --encode nvapi_drs
env_bind dxvk.nvapi.vkreflex DXVK_NVAPI_VKREFLEX --encode bool01
env_bind dxvk.nvapi.gpu_arch DXVK_NVAPI_GPU_ARCH
env_bind dxvk.config.file DXVK_CONFIG_FILE --encode wine_unix_path

environment_register_finalizer dxvk_config_finalize
register_hook load_config _dxvk_env_load_config

env_declare VK_INSTANCE_LAYERS 'string|array' --encode colon_list --description "显式启用的 Vulkan 层，按加载顺序列出"

declare -ga _VULKAN_LAYERS=()

# 功能在 load_config 阶段登记自己需要的层
vulkan_layer_add() {
    [[ $# -eq 1 && -n "$1" && "$1" != *:* && "$1" != *[[:space:]]* ]] ||
        die 1 environment "vulkan_layer_add 需要一个非空的 Vulkan 层名，层名不能包含冒号或空白"
    _VULKAN_LAYERS+=("$1")
}

_vulkan_layers_finalize() {
    local base="${ENV_OUTPUT[VK_INSTANCE_LAYERS]-}" layer delimited
    local layer_list="$base"
    for layer in "${_VULKAN_LAYERS[@]}"; do
        delimited=":$layer_list:"
        # 匹配完整层名，字符串比较不受 nocasematch 影响
        [ "${delimited#*":$layer:"}" = "$delimited" ] || continue
        layer_list+="${layer_list:+:}$layer"
    done
    [[ "$layer_list" != "$base" ]] || return 0

    local source="${ENV_SOURCE[VK_INSTANCE_LAYERS]-}"
    ENV_OUTPUT[VK_INSTANCE_LAYERS]="$layer_list"
    ENV_SOURCE[VK_INSTANCE_LAYERS]="${source:+$source、}功能登记的 Vulkan 层"
    ENV_PRIORITY[VK_INSTANCE_LAYERS]="${ENV_PRIORITY[VK_INSTANCE_LAYERS]:-20}"
    ENV_CHECK[VK_INSTANCE_LAYERS]=""
}

environment_register_finalizer _vulkan_layers_finalize
