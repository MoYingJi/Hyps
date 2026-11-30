#!/hint/bash

[[ -n "${__SHARED_GRAPHICS_ENV_SH_LOADED:-}" ]] && return 0
__SHARED_GRAPHICS_ENV_SH_LOADED=1

#shellcheck source=../config/environment.sh
source "$SCRIPT_DIR/config/environment.sh"
#shellcheck source=../core/lifecycle.sh
source "$SCRIPT_DIR/core/lifecycle.sh"
#shellcheck source=../utils/wine.sh
source "$SCRIPT_DIR/utils/wine.sh"

declare -ga _GPU_PRESET_KEYS=()
declare -gA _GPU_PRESETS=()

_gpu_preset_declare() {
    local key="$1"
    _GPU_PRESET_KEYS+=("$key")
    _GPU_PRESETS["$key.name"]="$2"
    _GPU_PRESETS["$key.vendor_id"]="$3"
    _GPU_PRESETS["$key.device_id"]="$4"
}

#                   预设键        设备名                                  厂商 ID  设备 ID
_gpu_preset_declare rtx-4090      "NVIDIA GeForce RTX 4090"               0x10de   0x2684
_gpu_preset_declare rtx-5090      "NVIDIA GeForce RTX 5090"               0x10de   0x2b85
_gpu_preset_declare rtx-4070m     "NVIDIA GeForce RTX 4070 Laptop GPU"    0x10de   0x2860
_gpu_preset_declare rx-7900-xtx   "AMD Radeon RX 7900 XTX"                0x1002   0x744c
_gpu_preset_declare arc-a770      "Intel(R) Arc(TM) A770 Graphics"        0x8086   0x56a0

gpu_preset_choices() {
    local IFS=,
    printf '%s' "${_GPU_PRESET_KEYS[*]}"
}

gpu_preset_read() {
    local -n _gpu_preset_out="$2"
    _gpu_preset_out=()
    [[ -n "${_GPU_PRESETS[$1.name]+exists}" ]] || return 1
    _gpu_preset_out["name"]="${_GPU_PRESETS[$1.name]}"
    _gpu_preset_out["vendor_id"]="${_GPU_PRESETS[$1.vendor_id]}"
    _gpu_preset_out["device_id"]="${_GPU_PRESETS[$1.device_id]}"
}

# NVAPI 由 dxvk-nvapi 提供，D3D11 与 D3D12 都会用到
# 历史配置根 nvapi.* 已迁移到 dxvk.nvapi.*
config_declare_namespace dxvk.nvapi.drs string --description "NVAPI DRS 设置，成员名对应驱动设置名"
config_declare dxvk.nvapi.drs.settings array --default '[]'
config_declare dxvk.nvapi.vkreflex bool
config_declare dxvk.nvapi.gpu_arch string

# dxvk.config 成员名直接对应 dxvk.conf 的键，聚合到 DXVK_CONFIG
config_declare_namespace dxvk.config string --description "DXVK 配置项，成员名对应 dxvk.conf 的键，如 dxgi.customDeviceDesc"
config_declare dxvk.config.file path --description "dxvk.conf 文件路径，接受宿主路径，运行时转为 Wine Z: 路径"
config_declare dxvk.gpu_identity.dxgi.preset enum --in game-instance \
    --choices "$(gpu_preset_choices)" --description "DXVK 的 DXGI 报告的显卡身份预设"
config_declare dxvk.gpu_identity.d3d9.preset enum --in game-instance \
    --choices "$(gpu_preset_choices)" --description "DXVK 的 D3D9 报告的显卡身份预设"
env_declare DXVK_CONFIG string

declare -gA _DXVK_OPTION_LINES=() _DXVK_OPTION_SOURCES=() _DXVK_OPTION_CONFLICTS=()

env_encode_nvapi_drs() {
    local key drs_value
    local -n result="$2"
    local -a drs_settings=() keys=()
    config_keys keys explicit dxvk.nvapi.drs
    config_read_array dxvk.nvapi.drs.settings drs_settings

    while IFS= read -r key; do
        if [[ "$key" == dxvk.nvapi.drs.* ]]; then
            [[ "$key" == dxvk.nvapi.drs.settings ]] && continue
            config_read "$key" drs_value
            drs_settings+=("${key#dxvk.nvapi.drs.}=$drs_value")
        fi
    done < <(printf '%s\n' "${keys[@]}" | LC_ALL=C sort)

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
    [[ "$1" != file ]] && config_is_explicit "dxvk.config.$1"
}

_dxvk_gpu_identity_read() {
    local api="$1" preset key="dxvk.gpu_identity.$1.preset"
    [[ "$api" == dxgi || "$api" == d3d9 ]] || return 1
    config_is_explicit "$key" || return 1
    local -A preset_result=()
    config_resolve "$key" preset_result || return 2
    [[ "${preset_result[state]}" == resolved ]] || {
        log_error config "${preset_result[reason]}"
        return 2
    }
    preset="${preset_result[value]}"
    if [[ $# -eq 3 ]]; then
        local -n _dxvk_gpu_source_out="$3"
        _dxvk_gpu_source_out="${preset_result[source]}"
    fi
    local -A identity=()
    gpu_preset_read "$preset" identity || return $?

    local -n _dxvk_gpu_identity_out="$2"
    _dxvk_gpu_identity_out=()
    _dxvk_gpu_identity_out["customVendorId"]="${identity[vendor_id]#0x}"
    _dxvk_gpu_identity_out["customDeviceId"]="${identity[device_id]#0x}"
    _dxvk_gpu_identity_out["customDeviceDesc"]="${identity[name]}"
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
    local -A option_result=()
    if ! config_is_explicit "$_dxvk_result_key"; then
        if _dxvk_config_has_user_option "$1"; then
            _dxvk_result_key="dxvk.config.$1"
            config_resolve "$_dxvk_result_key" option_result || return 1
            _dxvk_result_value="${option_result[value]}"
            _dxvk_result_source="${option_result[source]}"
        else
            local _dxvk_result_api="${1%%.*}" _dxvk_result_option="${1#*.}"
            local -A _dxvk_result_identity=()
            local preset_rc=0
            _dxvk_gpu_identity_read "$_dxvk_result_api" _dxvk_result_identity _dxvk_result_source || preset_rc=$?
            [[ "$preset_rc" -ne 1 ]] || return 0
            [[ "$preset_rc" -eq 0 ]] || return 1
            [[ -n "${_dxvk_result_identity[$_dxvk_result_option]+exists}" ]] || return 0
            _dxvk_result_key="dxvk.gpu_identity.$_dxvk_result_api.preset"
            _dxvk_result_value="${_dxvk_result_identity[$_dxvk_result_option]}"
        fi
        _dxvk_result_out["value"]="$_dxvk_result_value"
    else
        config_resolve "$_dxvk_result_key" option_result || return 1
        _dxvk_result_source="${option_result[source]}"
    fi
    if [[ "${option_result[state]:-resolved}" != resolved ]]; then
        log_error config "${option_result[reason]}"
        return 1
    fi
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
    local key option value line api field preset_used source="" registered_source=""
    local -A options=() preset_options=()
    local -a keys=()
    config_keys keys explicit dxvk.config
    for key in "${keys[@]}"; do
        [[ "$key" == dxvk.config.* ]] || continue
        [[ "$key" != dxvk.config.file ]] || continue
        config_read "$key" value || continue
        option="${key#dxvk.config.}"
        _dxvk_config_option_line "$option" "$value" line
        options["$option"]="$line"
        source="dxvk.config.*"
    done

    if [[ -n "${ENV_PRIORITY[DXVK_CONFIG]+exists}" ]] && (( ENV_PRIORITY[DXVK_CONFIG] >= 20 )); then
        return 0
    fi

    for api in dxgi d3d9; do
        local preset_rc=0
        _dxvk_gpu_identity_read "$api" preset_options || preset_rc=$?
        [[ "$preset_rc" -ne 1 ]] || continue
        [[ "$preset_rc" -eq 0 ]] || return 1
        preset_used=false
        for field in "${!preset_options[@]}"; do
            option="$api.$field"
            [[ -z "${options[$option]+exists}" ]] || continue
            _dxvk_config_option_line "$option" "${preset_options[$field]}" line
            options["$option"]="$line"
            preset_used=true
        done
        if [[ "$preset_used" == true ]]; then
            source+="${source:+、}dxvk.gpu_identity.$api.preset"
        fi
    done

    for option in "${!_DXVK_OPTION_LINES[@]}"; do
        [[ -z "${options[$option]+exists}" ]] || continue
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
    local -a keys=()
    config_keys keys explicit nvapi
    for key in "${keys[@]}"; do
        [[ "$key" != nvapi.* ]] || die 1 dxvk-config "配置项 '$key' 已迁移到 'dxvk.nvapi.*'，请更新配置"
    done
    if config_is_explicit dxvk.config.file; then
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
