#!/hint/bash

#shellcheck source=../libs.sh
source "$SCRIPT_DIR/libs.sh"

#shellcheck source=../environment.sh
source "$SCRIPT_DIR/environment.sh"
#shellcheck source=../shared/graphics_env.sh
source "$SCRIPT_DIR/shared/graphics_env.sh"
#shellcheck source=../utils/cache.sh
source "$SCRIPT_DIR/utils/cache.sh"
#shellcheck source=../utils/host_integrations.sh
source "$SCRIPT_DIR/utils/host_integrations.sh"
#shellcheck source=../utils/toolspec_build.sh
source "$SCRIPT_DIR/utils/toolspec_build.sh"

GPU_SPOOF_TOOL="$PROJECT_ROOT/tools/gpu-spoof"
GPU_SPOOF_LIBRARY="libVkLayer_gpuspoof.so"
GPU_SPOOF_LAYER_NAME="VkLayer_gpuspoof"

config_declare features.gpu_spoof.enabled bool --in game-instance --default false \
    --validate feat_gpu_spoof_validate_enabled \
    --description "伪装 Vulkan 游戏看到的显卡"
config_declare features.gpu_spoof.preset enum --in game-instance --when features.gpu_spoof.enabled \
    --choices "$(gpu_preset_choices)" --description "可选的显卡型号预设"
config_declare features.gpu_spoof.name string --in game-instance --when features.gpu_spoof.enabled \
    --validate feat_gpu_spoof_validate_name --description "设备名，覆盖预设中的名称"
config_declare features.gpu_spoof.vendor_id string --in game-instance --when features.gpu_spoof.enabled \
    --validate feat_gpu_spoof_validate_pci_id --description "PCI 厂商 ID，与 device_id 成对设置"
config_declare features.gpu_spoof.device_id string --in game-instance --when features.gpu_spoof.enabled \
    --validate feat_gpu_spoof_validate_pci_id --description "PCI 设备 ID，与 vendor_id 成对设置"
config_declare features.gpu_spoof.select_vendor_id string --in game-instance --when features.gpu_spoof.enabled \
    --validate feat_gpu_spoof_validate_pci_id --description "只伪装该真实 PCI 厂商 ID 的显卡，与 select_device_id 成对设置"
config_declare features.gpu_spoof.select_device_id string --in game-instance --when features.gpu_spoof.enabled \
    --validate feat_gpu_spoof_validate_pci_id --description "只伪装该真实 PCI 设备 ID 的显卡，与 select_vendor_id 成对设置"
config_declare features.gpu_spoof.driver_name string --in game-instance --when features.gpu_spoof.enabled \
    --validate feat_gpu_spoof_validate_name --description "高级选项，覆盖 Vulkan 驱动名称"
config_declare features.gpu_spoof.driver_id uint --in game-instance --when features.gpu_spoof.enabled \
    --validate feat_gpu_spoof_validate_driver_id --description "高级选项，覆盖 Vulkan 驱动 ID"
config_declare features.gpu_spoof.driver_version uint --in game-instance --when features.gpu_spoof.enabled \
    --validate feat_gpu_spoof_validate_driver_version --description "高级选项，覆盖 Vulkan 报告的驱动版本原始数值"
config_declare features.gpu_spoof.proc array --in game-instance --when features.gpu_spoof.enabled \
    --validate feat_gpu_spoof_validate_proc --description "允许改写显卡身份的进程文件名，未设置时使用 game.exe 的文件名"
config_declare features.gpu_spoof.log enum --in game-instance --when features.gpu_spoof.enabled \
    --choices stderr,stdout,file,off --default stderr --description "层日志输出目标"
config_declare features.gpu_spoof.log_file path --in game-instance --when features.gpu_spoof.enabled \
    --default '"${path.data}/gpu-spoof/gpuspoof.log"' --description "log 为 file 时的日志路径"
config_declare features.gpu_spoof.dxvk_report_real bool --in game-instance --when features.gpu_spoof.enabled \
    --default false --description "探测唯一可见的 Vulkan GPU，将其真实身份传给 DXGI 和 D3D9"

# 整组传输变量由本次配置生成，空值用于清除继承的字段
env_bind env.GPUSPOOF_NAME GPUSPOOF_NAME --policy replace --when features.gpu_spoof.enabled
env_bind env.GPUSPOOF_VENDOR_ID GPUSPOOF_VENDOR_ID --policy replace --when features.gpu_spoof.enabled
env_bind env.GPUSPOOF_DEVICE_ID GPUSPOOF_DEVICE_ID --policy replace --when features.gpu_spoof.enabled
env_bind env.GPUSPOOF_SELECT_VENDOR_ID GPUSPOOF_SELECT_VENDOR_ID --policy replace --when features.gpu_spoof.enabled
env_bind env.GPUSPOOF_SELECT_DEVICE_ID GPUSPOOF_SELECT_DEVICE_ID --policy replace --when features.gpu_spoof.enabled
env_bind env.GPUSPOOF_DRIVER_NAME GPUSPOOF_DRIVER_NAME --policy replace --when features.gpu_spoof.enabled
env_bind env.GPUSPOOF_DRIVER_ID GPUSPOOF_DRIVER_ID --policy replace --when features.gpu_spoof.enabled
env_bind env.GPUSPOOF_DRIVER_VERSION GPUSPOOF_DRIVER_VERSION --policy replace --when features.gpu_spoof.enabled
env_bind env.GPUSPOOF_PROC GPUSPOOF_PROC --policy replace --when features.gpu_spoof.enabled
env_bind env.GPUSPOOF_LOG GPUSPOOF_LOG --policy replace --when features.gpu_spoof.enabled

feat_gpu_spoof_validate_enabled() {
    [[ "$1" == true ]] || return 0
    local has_vendor=false has_device=false
    config_is_explicit features.gpu_spoof.vendor_id && has_vendor=true
    config_is_explicit features.gpu_spoof.device_id && has_device=true
    if [[ "$has_vendor" != "$has_device" ]]; then
        log_error gpu-spoof "vendor_id 和 device_id 必须成对设置"
        return 1
    fi

    has_vendor=false
    has_device=false
    config_is_explicit features.gpu_spoof.select_vendor_id && has_vendor=true
    config_is_explicit features.gpu_spoof.select_device_id && has_device=true
    if [[ "$has_vendor" != "$has_device" ]]; then
        log_error gpu-spoof "select_vendor_id 和 select_device_id 必须成对设置"
        return 1
    fi

    local key
    for key in preset name vendor_id driver_name driver_id driver_version; do
        config_is_explicit "features.gpu_spoof.$key" && return 0
    done
    log_error gpu-spoof "请设置 preset、name、一对 PCI ID 或驱动字段"
    return 1
}

feat_gpu_spoof_validate_name() {
    local LC_ALL=C
    [[ -n "$1" && ${#1} -lt 256 ]]
}

feat_gpu_spoof_validate_pci_id() {
    [[ "$1" =~ ^0[xX][0-9a-fA-F]{1,4}$ ]]
}

feat_gpu_spoof_validate_driver_id() {
    [[ ${#1} -le 10 ]] && (( $1 > 0 && $1 < 2147483647 ))
}

feat_gpu_spoof_validate_driver_version() {
    [[ ${#1} -le 10 ]] && (( $1 <= 4294967295 ))
}

feat_gpu_spoof_validate_proc() {
    local -a processes=()
    local process
    parse_array "$1" processes || return 1
    (( ${#processes[@]} > 0 )) || return 1
    for process in "${processes[@]}"; do
        [[ -n "$process" && "$process" != */* && "$process" != *\\* && "$process" != *[[:cntrl:]]* ]] || return 1
    done
}

feat_gpu_spoof_configure_dxvk() {
    if ! command -v vulkaninfo >/dev/null; then
        log_warn gpu-spoof "缺少 vulkaninfo，跳过 DXVK 真实显卡身份探测"
        return 0
    fi

    local summary
    # 排除启动环境中强制启用的层，保留宿主的设备选择环境
    if ! summary="$(LC_ALL=C env -u VK_INSTANCE_LAYERS -u VK_LOADER_LAYERS_ENABLE GPUSPOOF_PROC= vulkaninfo --summary 2>/dev/null)"; then
        log_warn gpu-spoof "vulkaninfo 探测失败，跳过 DXVK 真实显卡身份设置"
        return 0
    fi

    local -a gpus=()
    mapfile -t gpus < <(LC_ALL=C awk '
        function emit() {
            if (gpu["deviceType"] ~ /_GPU$/)
                printf "%s\t%s\t%s\n", gpu["vendorID"], gpu["deviceID"], gpu["deviceName"]
        }
        /^[[:space:]]*GPU[0-9]+:/ {
            emit()
            delete gpu
            in_gpu = 1
            next
        }
        in_gpu && /^[[:space:]]*(vendorID|deviceID|deviceType|deviceName)[[:space:]]*=/ {
            key = value = $0
            sub(/^[[:space:]]*/, "", key)
            sub(/[[:space:]]*=.*/, "", key)
            sub(/^[^=]*=[[:space:]]*/, "", value)
            sub(/[[:space:]]*$/, "", value)
            gpu[key] = value
        }
        END { emit() }
    ' <<< "$summary")

    # 配置了选择器时只在匹配的 GPU 中判断唯一性
    if config_is_explicit features.gpu_spoof.select_vendor_id; then
        local select_vendor_id select_device_id
        config_read features.gpu_spoof.select_vendor_id select_vendor_id
        config_read features.gpu_spoof.select_device_id select_device_id
        local -a matched=()
        local entry vendor_id device_id name
        for entry in "${gpus[@]}"; do
            IFS=$'\t' read -r vendor_id device_id name <<< "$entry"
            if [[ "${vendor_id,,}" == "${select_vendor_id,,}" && "${device_id,,}" == "${select_device_id,,}" ]]; then
                matched+=("$entry")
            fi
        done
        gpus=("${matched[@]}")
    fi
    if (( ${#gpus[@]} != 1 )); then
        log_warn gpu-spoof "宿主 Vulkan 中符合条件的 GPU 有 ${#gpus[@]} 张，无法唯一确定 DXVK 显卡身份，请用 dxvk.config.* 显式设置"
        return 0
    fi

    local vendor_id device_id name
    IFS=$'\t' read -r vendor_id device_id name <<< "${gpus[0]}"
    if ! feat_gpu_spoof_validate_pci_id "$vendor_id" || ! feat_gpu_spoof_validate_pci_id "$device_id"; then
        log_warn gpu-spoof "探测到的 GPU 缺少可用的 PCI ID，跳过 DXVK 真实显卡身份设置"
        return 0
    fi
    printf -v vendor_id '%04x' "$((16#${vendor_id:2}))"
    printf -v device_id '%04x' "$((16#${device_id:2}))"

    local -A options=([customVendorId]="$vendor_id" [customDeviceId]="$device_id") registration=()
    if [[ "$name" == *'"'* || "$name" == *';'* ]]; then
        log_warn gpu-spoof "真实 GPU 名称含 DXVK 配置分隔符，仅登记 PCI ID"
    elif [[ -n "$name" ]]; then
        options[customDeviceDesc]="$name"
    fi

    local api option value whole_override=""
    for api in dxgi d3d9; do
        for option in "${!options[@]}"; do
            value="${options[$option]}"
            dxvk_config_add_option "$api.$option" "$value" gpu-spoof registration
            [[ "${registration[status]}" == shadowed ]] || continue
            if [[ ! -v 'registration[value]' ]]; then
                whole_override="${registration[key]}（${registration[source]}）"
            elif [[ "${registration[value]}" != "$value" ]]; then
                log_warn gpu-spoof "自动显卡身份选项 $api.$option 由 ${registration[key]}（${registration[source]}）覆盖"
            fi
        done
    done
    if [[ -n "$whole_override" ]]; then
        log_warn gpu-spoof "自动显卡身份选项由 $whole_override 整串覆盖"
    fi
}

feat_gpu_spoof_load_config() {
    config_is_true features.gpu_spoof.enabled || return 0

    local preset name="" vendor_id="" device_id="" select_vendor_id="" select_device_id="" driver_name driver_id driver_version process_list log_target identity target_text=""
    local -a processes=()
    local -A preset_identity=()
    config_read features.gpu_spoof.preset preset
    if [[ -n "$preset" ]]; then
        gpu_preset_read "$preset" preset_identity || return $?
        name="${preset_identity[name]}"
        vendor_id="${preset_identity[vendor_id]}"
        device_id="${preset_identity[device_id]}"
    fi
    if config_is_explicit features.gpu_spoof.name; then
        config_read features.gpu_spoof.name name
    fi
    if config_is_explicit features.gpu_spoof.vendor_id; then
        config_read features.gpu_spoof.vendor_id vendor_id
        config_read features.gpu_spoof.device_id device_id
        printf -v vendor_id '0x%04x' "$((16#${vendor_id:2}))"
        printf -v device_id '0x%04x' "$((16#${device_id:2}))"
    fi
    if config_is_explicit features.gpu_spoof.select_vendor_id; then
        config_read features.gpu_spoof.select_vendor_id select_vendor_id
        config_read features.gpu_spoof.select_device_id select_device_id
        printf -v select_vendor_id '0x%04x' "$((16#${select_vendor_id:2}))"
        printf -v select_device_id '0x%04x' "$((16#${select_device_id:2}))"
        target_text="，仅伪装 PCI ID $select_vendor_id:$select_device_id"
    fi
    if config_is_explicit features.gpu_spoof.proc; then
        config_read_array features.gpu_spoof.proc processes
    else
        local game_exe
        game_exe="$(launch_plan_get_game_exe)"
        processes=("${game_exe##*/}")
    fi
    printf -v process_list '%s\n' "${processes[@]}"
    config_read features.gpu_spoof.driver_name driver_name
    config_read features.gpu_spoof.driver_id driver_id
    config_read features.gpu_spoof.driver_version driver_version
    config_read features.gpu_spoof.log log_target
    case "$log_target" in
        file)
            config_read features.gpu_spoof.log_file log_target
            [[ -n "$log_target" ]] || die 1 gpu-spoof "日志文件路径不能为空"
            ;;
        off) log_target="" ;;
    esac

    config_override env.GPUSPOOF_NAME "$name"
    config_override env.GPUSPOOF_VENDOR_ID "$vendor_id"
    config_override env.GPUSPOOF_DEVICE_ID "$device_id"
    config_override env.GPUSPOOF_SELECT_VENDOR_ID "$select_vendor_id"
    config_override env.GPUSPOOF_SELECT_DEVICE_ID "$select_device_id"
    config_override env.GPUSPOOF_DRIVER_NAME "$driver_name"
    config_override env.GPUSPOOF_DRIVER_ID "$driver_id"
    config_override env.GPUSPOOF_DRIVER_VERSION "$driver_version"
    config_override env.GPUSPOOF_PROC "${process_list%$'\n'}"
    config_override env.GPUSPOOF_LOG "$log_target"
    vulkan_layer_add "$GPU_SPOOF_LAYER_NAME"

    if config_is_true features.gpu_spoof.dxvk_report_real; then
        feat_gpu_spoof_configure_dxvk
    fi

    if ! config_is_true gamescope.enabled; then
        log_warn gpu-spoof "gamescope 未启用：本层在 X11/XWayland 路径上会让游戏卡在 GfxDevice: creating device client，要么保留 gamescope，要么关掉伪装"
    fi

    register_hook prepare feat_gpu_spoof_prepare
    identity="$name"
    if [[ -z "$identity" && -n "$vendor_id" ]]; then
        identity="$vendor_id:$device_id"
    fi
    log_info gpu-spoof "伪装显卡: ${identity:-驱动信息}$target_text，进程 ${processes[*]}（层 $GPU_SPOOF_LAYER_NAME）"
}

register_hook load_config feat_gpu_spoof_load_config

gpu_spoof_all_source() {
    toolspec_runtime_fingerprint "$GPU_SPOOF_TOOL"
}

gpu_spoof_verify_output() {
    [[ -f "$1" ]] && [[ -s "$1" ]]
}

gpu_spoof_compile() {
    toolspec_runtime_build "$GPU_SPOOF_TOOL" "$1"
}

# 清单只能落在 loader 默认扫描的目录，pressure-vessel 会改写 VK_LAYER_PATH、丢掉 VK_ADD_LAYER_PATH
gpu_spoof_manifest_path() {
    printf '%s\n' "${XDG_DATA_HOME:-$HOME/.local/share}/vulkan/explicit_layer.d/$GPU_SPOOF_LAYER_NAME.json"
}

gpu_spoof_manifest_content() {
    local library="$1"
    cat <<EOF
{
    "file_format_version": "1.1.2",
    "layer": {
        "name": "$GPU_SPOOF_LAYER_NAME",
        "type": "GLOBAL",
        "library_path": "$library",
        "api_version": "1.4.0",
        "implementation_version": "1",
        "description": "Hyps gpu-spoof: override reported GPU name / vendorID / deviceID",
        "functions": {
            "vkNegotiateLoaderLayerInterfaceVersion": "vkNegotiateLoaderLayerInterfaceVersion"
        }
    }
}
EOF
}

gpu_spoof_manifest_is_owned() {
    local path="$1"
    if ! command_exists jq; then
        log_error gpu-spoof "校验 Vulkan 层清单需要 jq"
        return 2
    fi

    jq -es --arg name "$GPU_SPOOF_LAYER_NAME" --arg suffix "/bin/$GPU_SPOOF_LIBRARY" '
        length == 1 and (
            .[0] | type == "object" and (
                .layer | type == "object" and .name == $name and (
                    .library_path | type == "string" and startswith("/") and
                    endswith($suffix) and length > ($suffix | length) and
                    (test("[\u0000-\u001f]") | not)
                )
            )
        )
    ' -- "$path" >/dev/null
    case "$?" in
        0) return 0 ;;
        1) return 1 ;;
        *) return 2 ;;
    esac
}

host_integration_declare gpu_spoof_manifest_path gpu_spoof_manifest_is_owned

feat_gpu_spoof_prepare() {
    local library manifest log_target
    library="$(cache_bin_path "$GPU_SPOOF_LIBRARY")"
    check_cache_and_compile "gpu-spoof" "$library" \
        gpu_spoof_all_source gpu_spoof_verify_output gpu_spoof_compile

    manifest="$(gpu_spoof_manifest_path)"
    host_integration_write "$manifest" gpu_spoof_manifest_content "$library" ||
        die 1 gpu-spoof "无法写入层清单：$manifest"
    log_debug gpu-spoof "写入层清单：$manifest"

    if environment_read GPUSPOOF_LOG log_target && [[ "$log_target" == /* ]]; then
        mkdir -p "$(dirname -- "$log_target")" || die 1 gpu-spoof "无法创建日志目录：$log_target"
    fi
}
