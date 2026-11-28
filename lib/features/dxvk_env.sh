#!/hint/bash

#shellcheck source=../libs.sh
source "$SCRIPT_DIR/libs.sh"

#shellcheck source=../config/environment.sh
source "$SCRIPT_DIR/config/environment.sh"
#shellcheck source=../environment.sh
source "$SCRIPT_DIR/environment.sh"

# NVAPI 由 dxvk-nvapi 提供，D3D11 与 D3D12 都会用到
# 历史配置根 nvapi.* 已迁移到 dxvk.nvapi.*
config_declare_namespace dxvk.nvapi.drs string --description "NVAPI DRS 设置，成员名对应驱动设置名"
config_declare dxvk.nvapi.drs.settings array --default '[]'
config_declare dxvk.nvapi.vkreflex bool
config_declare dxvk.nvapi.gpu_arch string

# dxvk.config 成员名直接对应 dxvk.conf 的键，聚合到 DXVK_CONFIG
config_declare_namespace dxvk.config string --description "DXVK 配置项，成员名对应 dxvk.conf 的键，如 dxgi.customDeviceDesc"
config_declare dxvk.config.file path --description "dxvk.conf 文件路径，接受宿主路径，运行时转为 Wine Z: 路径"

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

# 汇总 dxvk.config.* 命名空间成员到 DXVK_CONFIG
# 显式 env.DXVK_CONFIG 或启动时已导出的 DXVK_CONFIG 优先级更高
dxvk_config_finalize() {
    local key value line entry
    local -a lines=()
    while IFS= read -r key; do
        [[ "$key" == dxvk.config.* ]] || continue
        [[ "$key" != dxvk.config.file ]] || continue
        config_read "$key" value || continue
        _dxvk_config_option_line "${key#dxvk.config.}" "$value" line
        lines+=("$line")
    done < <(printf '%s\n' "${!CONFIG[@]}" | LC_ALL=C sort)

    (( ${#lines[@]} )) || return 0
    if [[ -n "${ENV_PRIORITY[DXVK_CONFIG]+exists}" ]] && (( ENV_PRIORITY[DXVK_CONFIG] >= 20 )); then
        return 0
    fi

    local joined=""
    for entry in "${lines[@]}"; do
        joined+="${joined:+; }$entry"
    done
    ENV_OUTPUT[DXVK_CONFIG]="$joined"
    ENV_SOURCE[DXVK_CONFIG]="dxvk.config.*"
    ENV_PRIORITY[DXVK_CONFIG]=20
    ENV_CHECK[DXVK_CONFIG]=""
}

feat_dxvk_env_load_config() {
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
register_hook load_config feat_dxvk_env_load_config
