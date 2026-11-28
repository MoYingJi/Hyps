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

feat_dxvk_env_load_config() {
    local key
    while IFS= read -r key; do
        [[ "$key" != nvapi.* ]] || die 1 dxvk-config "配置项 '$key' 已迁移到 'dxvk.nvapi.*'，请更新配置"
    done < <(printf '%s\n' "${!CONFIG[@]}")
}

env_bind dxvk.nvapi.drs.settings DXVK_NVAPI_DRS_SETTINGS --encode nvapi_drs
env_bind dxvk.nvapi.vkreflex DXVK_NVAPI_VKREFLEX --encode bool01
env_bind dxvk.nvapi.gpu_arch DXVK_NVAPI_GPU_ARCH

register_hook load_config feat_dxvk_env_load_config
