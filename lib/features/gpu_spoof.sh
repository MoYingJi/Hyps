#!/hint/bash

#shellcheck source=../libs.sh
source "$SCRIPT_DIR/libs.sh"

#shellcheck source=../config/environment.sh
source "$SCRIPT_DIR/config/environment.sh"
#shellcheck source=../environment.sh
source "$SCRIPT_DIR/environment.sh"
#shellcheck source=../utils/cache.sh
source "$SCRIPT_DIR/utils/cache.sh"
#shellcheck source=../utils/toolspec_build.sh
source "$SCRIPT_DIR/utils/toolspec_build.sh"

# gpu-spoof: 让原生 Vulkan 游戏看到另一块显卡，详见 docs/gpu-spoof.md
#
# Vulkan 侧只能靠层（注册表、DXVK 配置、Mesa 环境变量都不参与），所以随仓库带一个层；
# DXGI/D3D9 必须报回真实卡，否则 Qt 登录界面（走 D3D9/ANGLE）会崩在 d3d9。

GPU_SPOOF_TOOL="$PROJECT_ROOT/tools/gpu-spoof"
GPU_SPOOF_LIBRARY="libVkLayer_gpuspoof.so"

config_declare features.gpu_spoof.enabled bool --default false \
    --description "伪装 Vulkan 游戏看到的显卡"
config_declare features.gpu_spoof.layer_name string --default "VkLayer_gpuspoof" \
    --when features.gpu_spoof.enabled --description "层名，与清单里的 name 一致"
config_declare features.gpu_spoof.layer_dir path --default-fn gpu_spoof_default_layer_dir \
    --when features.gpu_spoof.enabled --description "层清单目录，默认 loader 会扫描的 XDG 目录"
config_declare features.gpu_spoof.target string --default "nvidia" \
    --when features.gpu_spoof.enabled \
    --description "GPUSPOOF_TARGET：nvidia / nvidia-5090 / amd / intel"
config_declare features.gpu_spoof.name string --when features.gpu_spoof.enabled \
    --description "GPUSPOOF_NAME：只改设备名"
config_declare features.gpu_spoof.vendor_id string --when features.gpu_spoof.enabled \
    --description "GPUSPOOF_VENDOR_ID"
config_declare features.gpu_spoof.device_id string --when features.gpu_spoof.enabled \
    --description "GPUSPOOF_DEVICE_ID"
config_declare features.gpu_spoof.driver_name string --when features.gpu_spoof.enabled \
    --description "GPUSPOOF_DRIVER_NAME"
config_declare features.gpu_spoof.driver_version string --when features.gpu_spoof.enabled \
    --description "GPUSPOOF_DRIVER_VERSION"
config_declare features.gpu_spoof.driver_id uint --when features.gpu_spoof.enabled \
    --description "GPUSPOOF_DRIVER_ID：4 = NVIDIA 专有"
config_declare features.gpu_spoof.proc args --default '[]' --when features.gpu_spoof.enabled \
    --description "GPUSPOOF_PROC：只对匹配的进程生效，空 = 全部"
config_declare features.gpu_spoof.log path --when features.gpu_spoof.enabled \
    --default '"${path.data}/gpu-spoof/gpuspoof.log"' \
    --description "层日志，必须放在 home 下"
config_declare features.gpu_spoof.dxvk_report_real bool --default true \
    --when features.gpu_spoof.enabled \
    --description "DXGI/D3D9 报回真实卡，保住 D3D9 的登录界面"
config_declare features.gpu_spoof.real_vendor_id string --when features.gpu_spoof.enabled \
    --description "真实 vendorID，留空自动探测"
config_declare features.gpu_spoof.real_device_id string --when features.gpu_spoof.enabled \
    --description "真实 deviceID，留空自动探测"
config_declare features.gpu_spoof.real_name string --when features.gpu_spoof.enabled \
    --description "真实设备名，留空自动探测"

gpu_spoof_default_layer_dir() {
    local -n result="$1"
    result="${XDG_DATA_HOME:-$HOME/.local/share}/vulkan/explicit_layer.d"
}

# 输出 "vendor device name"，vendor/device 为不带 0x 的十六进制
gpu_spoof_probe_real_gpu() {
    command -v vulkaninfo >/dev/null 2>&1 || return 1
    local summary vendor device name
    summary="$(vulkaninfo --summary 2>/dev/null)" || return 1
    # 锚定行首，vulkaninfo 的层列表里也有 vendorID / deviceID 字样
    vendor="$(printf '%s\n' "$summary" | awk -F' = ' '/^[[:space:]]*vendorID[[:space:]]*=/ {print $2; exit}')"
    device="$(printf '%s\n' "$summary" | awk -F' = ' '/^[[:space:]]*deviceID[[:space:]]*=/ {print $2; exit}')"
    name="$(printf '%s\n' "$summary" | awk -F' = ' '/^[[:space:]]*deviceName[[:space:]]*=/ {print $2; exit}')"
    [[ -n "$vendor" && -n "$device" ]] || return 1
    printf '%s %s %s\n' "${vendor#0x}" "${device#0x}" "${name:-unknown}"
}

feat_gpu_spoof_load_config() {
    config_is_true features.gpu_spoof.enabled || return 0

    local layer_name target log_path
    config_read features.gpu_spoof.layer_name layer_name
    config_read features.gpu_spoof.target target
    config_read features.gpu_spoof.log log_path

    vulkan_layer_add "$layer_name"

    [[ -n "$log_path" ]] && config_set env.GPUSPOOF_LOG "$log_path"
    [[ -n "$target" ]] && config_set env.GPUSPOOF_TARGET "$target"

    local key value
    for key in name vendor_id device_id driver_name driver_version driver_id; do
        config_read "features.gpu_spoof.$key" value
        [[ -n "$value" ]] || continue
        case "$key" in
            name) config_set env.GPUSPOOF_NAME "$value" ;;
            vendor_id) config_set env.GPUSPOOF_VENDOR_ID "$value" ;;
            device_id) config_set env.GPUSPOOF_DEVICE_ID "$value" ;;
            driver_name) config_set env.GPUSPOOF_DRIVER_NAME "$value" ;;
            driver_version) config_set env.GPUSPOOF_DRIVER_VERSION "$value" ;;
            driver_id) config_set env.GPUSPOOF_DRIVER_ID "$value" ;;
        esac
    done

    local -a procs=()
    config_read_array features.gpu_spoof.proc procs
    if [[ "${#procs[@]}" -gt 0 ]]; then
        local IFS=,
        config_set env.GPUSPOOF_PROC "${procs[*]}"
    fi

    # DXGI/D3D9 报回真实卡：DXVK 选项交给 dxvk.config 汇总，用户写 dxvk.config.* 可覆盖
    if config_is_true features.gpu_spoof.dxvk_report_real; then
        local vendor device name probe
        config_read features.gpu_spoof.real_vendor_id vendor
        config_read features.gpu_spoof.real_device_id device
        config_read features.gpu_spoof.real_name name
        if [[ -z "$vendor" || -z "$device" ]]; then
            if probe="$(gpu_spoof_probe_real_gpu)"; then
                vendor="${probe%% *}"
                probe="${probe#* }"
                device="${probe%% *}"
                name="${probe#* }"
            else
                log_warn gpu-spoof "探测不到真实显卡，DXGI/D3D9 解耦未启用"
            fi
        fi
        if [[ -n "$vendor" && -n "$device" ]]; then
            dxvk_config_add_option dxgi.customVendorId "${vendor#0x}"
            dxvk_config_add_option dxgi.customDeviceId "${device#0x}"
            dxvk_config_add_option dxgi.customDeviceDesc "${name:-unknown}"
            dxvk_config_add_option d3d9.customVendorId "${vendor#0x}"
            dxvk_config_add_option d3d9.customDeviceId "${device#0x}"
            dxvk_config_add_option d3d9.customDeviceDesc "${name:-unknown}"
        fi
    fi

    if ! config_is_true gamescope.enabled; then
        log_warn gpu-spoof "gamescope 未启用：本层在 X11/XWayland 路径上会让游戏卡在 GfxDevice: creating device client，要么保留 gamescope，要么关掉伪装"
    fi

    register_hook prepare feat_gpu_spoof_prepare
    log_info gpu-spoof "伪装显卡: ${target:-自定义}（层 $layer_name）"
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

# 清单只能落在 loader 默认扫描的目录：pressure-vessel 会改写 VK_LAYER_PATH、丢掉 VK_ADD_LAYER_PATH
gpu_spoof_write_manifest() {
    local dir="$1" name="$2" library="$3" manifest
    manifest="$dir/$name.json"
    cat > "$manifest" <<EOF
{
    "file_format_version": "1.1.2",
    "layer": {
        "name": "$name",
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
    log_debug gpu-spoof "写入层清单：$manifest"
}

feat_gpu_spoof_prepare() {
    local layer_name layer_dir log_path library
    config_read features.gpu_spoof.layer_name layer_name
    config_read features.gpu_spoof.layer_dir layer_dir
    config_read features.gpu_spoof.log log_path

    library="$(cache_bin_path "$GPU_SPOOF_LIBRARY")"
    check_cache_and_compile "gpu-spoof" "$library" \
        gpu_spoof_all_source gpu_spoof_verify_output gpu_spoof_compile

    mkdir -p "$layer_dir" || die 1 gpu-spoof "无法创建层目录：$layer_dir"
    gpu_spoof_write_manifest "$layer_dir" "$layer_name" "$library"

    if [[ -n "$log_path" ]]; then
        mkdir -p "$(dirname -- "$log_path")" || die 1 gpu-spoof "无法创建日志目录：$log_path"
    fi
}
