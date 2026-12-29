#!/hint/bash

[[ -n "${__CONFIG_BUILD_SH_LOADED:-}" ]] && return 0
__CONFIG_BUILD_SH_LOADED=1

#shellcheck source=schema.sh
source "$SCRIPT_DIR/config/schema.sh"
#shellcheck source=access.sh
source "$SCRIPT_DIR/config/access.sh"
#shellcheck source=../core/log.sh
source "$SCRIPT_DIR/core/log.sh"
#shellcheck source=../utils/string.sh
source "$SCRIPT_DIR/utils/string.sh"
#shellcheck source=../utils/array.sh
source "$SCRIPT_DIR/utils/array.sh"

# 编译器属于机器，不属于游戏: 同一份工具产物被多个游戏共用，按游戏配置会导致同一工具因游戏而异
config_declare compile.provider enum --in global --choices auto,local,prebuilt --default auto
config_declare compile.prebuilt.verify enum --in global --choices digest,attestation,none --default digest
declare -ga BUILD_DEFAULT_CFLAGS=(-O2 -Wall -Wextra)
config_declare compile.CC args --in global --default 'auto'
config_declare compile.CFLAGS args --in global --default "(${BUILD_DEFAULT_CFLAGS[*]})"
config_declare compile.mingw.CC args --in global --default 'auto'
config_declare compile.mingw.CFLAGS args --in global --default "(${BUILD_DEFAULT_CFLAGS[*]})"

# 只按目录名声明，不在加载配置时执行各工具的 ToolSpec
_build_declare_tools() {
    local spec name
    for spec in "$PROJECT_ROOT"/tools/*/toolspec.sh; do
        [[ -f "$spec" ]] || continue
        name="${spec%/*}"
        name="${name##*/}"
        config_declare "compile.tool.$name.provider" enum --in global --choices auto,local,prebuilt --default '"${compile.provider}"'
        config_declare "compile.tool.$name.prebuilt.verify" enum --in global --choices digest,attestation,none --default '"${compile.prebuilt.verify}"'
        config_declare "compile.tool.$name.CC" args --in global
        config_declare "compile.tool.$name.CFLAGS" args --in global
    done
}
_build_declare_tools

# build_read_args <工具名，空值表示工具链默认设置> <工具链> <CC|CFLAGS> <输出数组>
# HYPS_* 始终优先，工具级配置独立覆盖宿主环境变量和工具链配置
build_read_args() {
    local tool="$1" chain="$2" field="$3" output_name="$4"
    local config_key="compile.$field" input_source status=0
    local -a env_names=("HYPS_$field")
    if [[ "$chain" == mingw ]]; then
        config_key="compile.mingw.$field"
        env_names=("HYPS_MINGW_$field")
    fi
    if [[ -n "$tool" ]] && config_is_explicit "compile.tool.$tool.$field"; then
        config_key="compile.tool.$tool.$field"
    elif [[ "$chain" == host ]]; then
        env_names+=("$field")
    fi

    read_env_args "$output_name" input_source "${env_names[@]}" || status=$?
    case "$status" in
        0)
            if config_is_explicit "$config_key"; then
                log_debug build "$input_source 已设置，$config_key 配置项将被忽略"
            fi
            ;;
        1) config_read_array "$config_key" "$output_name" ;;
        *) die 1 build "环境变量 '$input_source' 格式无效，请使用 args 字符串或 Bash 索引数组" ;;
    esac

    local -n output_args="$output_name"
    log_debug build "应用内构建参数 [$config_key，来源 ${input_source:-配置}]: $(quote_args "${output_args[@]}")"
}
