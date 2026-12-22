#!/hint/bash

[[ -n "${__CONFIG_ENVIRONMENT_SH_LOADED:-}" ]] && return 0
__CONFIG_ENVIRONMENT_SH_LOADED=1

#shellcheck source=../environment.sh
source "$SCRIPT_DIR/environment.sh"
#shellcheck source=core.sh
source "$SCRIPT_DIR/config/core.sh"
#shellcheck source=../utils/wine.sh
source "$SCRIPT_DIR/utils/wine.sh"

config_declare_namespace env string --in global,runner,game-instance --description "传给 runner 的原始环境变量，只接受字符串"

config_declare vkd3d.config array --in global,runner,game-instance --description "用逗号连接的 VKD3D_CONFIG 选项"
env_bind vkd3d.config VKD3D_CONFIG --encode comma
config_declare pressure_vessel.filesystems_rw array --in global,runner,game-instance --description "允许 Pressure Vessel 读写的路径列表"
env_bind pressure_vessel.filesystems_rw PRESSURE_VESSEL_FILESYSTEMS_RW --encode colon

config_declare wine.dll_overrides array --in global,runner,game-instance
env_bind wine.dll_overrides WINEDLLOVERRIDES --encode semicolon

# MangoHud
config_declare mangohud.config array --in global,runner,game-instance
env_bind mangohud.config MANGOHUD_CONFIG --encode comma
config_declare mangohud.configfile path --in global,runner,game-instance
env_bind mangohud.configfile MANGOHUD_CONFIGFILE --check file
config_declare mangohud.presetsfile path --in global,runner,game-instance
env_bind mangohud.presetsfile MANGOHUD_PRESETSFILE --check file

# OBS Game Capture
config_declare obs_vkcapture.env bool
env_bind obs_vkcapture.env OBS_VKCAPTURE --encode bool01
config_declare obs_vkcapture.name string
env_bind obs_vkcapture.name OBS_VKCAPTURE_NAME

env_bind runner.steam_client_path STEAM_COMPAT_CLIENT_INSTALL_PATH --check dir
env_bind runner.protonpath PROTONPATH --encode protonpath
env_bind game.umu_id GAMEID
env_bind game.umu_id UMU_ID

# 将宿主路径经 Z: 盘映射传入 Wine，保留空值
env_encode_wine_unix_path() {
    local -n _env_wine_out="$2"
    if [[ -z "$1" ]]; then
        _env_wine_out=""
        return 0
    fi
    _env_wine_out="$(wine_unix_path_to_windows "$1")"
}

env_encode_protonpath() {
    local -n _env_proton_out="$2"
    [[ -n "$1" ]] || die 1 environment "配置项 '$3' 不能为空"
    if [[ -d "$1" ]]; then
        _env_proton_out="$(realpath -- "$1")"
    else
        _env_proton_out="$(find_proton_by_name "$1")" ||
            die 4 environment "未找到 Proton: '$1' ($3)"
    fi
}

runner_environment_collect() {
    # 部分 Proton 默认显示编译状态
    environment_offer_value DXVK_HUD 0 "Hyps 默认值" default
    # prefix 变量名由 runner 决定
    local prefix_var
    config_read runner.prefix_var prefix_var
    environment_offer game.prefix "$prefix_var"
}

# GAMEID 与 UMU_ID 是同一标识，按最终来源优先级统一
runner_environment_finalize() {
    local chosen other
    if [[ -n "${ENV_OUTPUT[GAMEID]+exists}" ]]; then
        chosen=GAMEID
    elif [[ -n "${ENV_OUTPUT[UMU_ID]+exists}" ]]; then
        chosen=UMU_ID
    else
        return 0
    fi
    if [[ -n "${ENV_OUTPUT[GAMEID]+exists}" && -n "${ENV_OUTPUT[UMU_ID]+exists}" ]]; then
        if [[ "${ENV_PRIORITY[GAMEID]}" -eq "${ENV_PRIORITY[UMU_ID]}" ]]; then
            [[ "${ENV_OUTPUT[GAMEID]}" == "${ENV_OUTPUT[UMU_ID]}" ]] ||
                die 1 environment "GAMEID 与 UMU_ID 的同级来源不一致 (${ENV_SOURCE[GAMEID]}、${ENV_SOURCE[UMU_ID]})"
        elif [[ "${ENV_PRIORITY[UMU_ID]}" -gt "${ENV_PRIORITY[GAMEID]}" ]]; then
            chosen=UMU_ID
        fi
    fi
    [[ -n "${ENV_OUTPUT[$chosen]}" ]] ||
        die 1 environment "UMU 游戏标识不能为空 (${ENV_SOURCE[$chosen]})"
    for other in GAMEID UMU_ID; do
        [[ "$other" != "$chosen" ]] || continue
        ENV_OUTPUT["$other"]="${ENV_OUTPUT[$chosen]}"
        ENV_SOURCE["$other"]="统一自 $chosen：${ENV_SOURCE[$chosen]}"
        ENV_PRIORITY["$other"]="${ENV_PRIORITY[$chosen]}"
        ENV_CHECK["$other"]=""
    done
}

environment_register_provider runner_environment_collect
environment_register_finalizer runner_environment_finalize
