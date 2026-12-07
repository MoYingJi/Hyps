#!/hint/bash

#shellcheck source=../libs.sh
source "$SCRIPT_DIR/libs.sh"

#shellcheck source=../config/environment.sh
source "$SCRIPT_DIR/config/environment.sh"
#shellcheck source=../launch/plan.sh
source "$SCRIPT_DIR/launch/plan.sh"

#shellcheck disable=SC2034 # 通过 nameref 写回调用方
_wrappers_default_systemd_unit() {
    local -n _default_out="$1"
    local -A dependency=()
    config_resolve game.name dependency "$2" || return 1
    _default_out["state"]="${dependency[state]}"
    _default_out["reason"]="${dependency[reason]}"
    [[ "${dependency[state]}" == resolved ]] || return 0
    require_commands wrappers "生成默认单元名需要 systemd-escape，请安装该命令或显式设置 systemd_run.unit" \
        systemd-escape || return 1
    local escaped
    escaped="$(systemd-escape -- "hyps-${dependency[value]}")" || return 1
    _default_out["value"]="app-hyps-$escaped"
}

_wrappers_validate_resolution() {
    [[ -z "$1" || "$1" =~ ^0*[1-9][0-9]*x0*[1-9][0-9]*$ ]]
}

_wrappers_validate_systemd_properties() {
    local property
    local -a properties=()
    parse_array "$1" properties || return 1
    for property in "${properties[@]}"; do
        [[ "$property" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]] || return 1
    done
}

_wrappers_validate_taskset_mask() {
    [[ "$1" =~ ^(0x)?[0-9A-Fa-f]+(,[0-9A-Fa-f]+)*$ && "$1" =~ [1-9A-Fa-f] ]]
}

_wrappers_validate_taskset_cpus() {
    local entry range first last stride
    local -a cpus=() ranges=()
    # util-linux 将 CPU 编号和步长转为 32 位无符号整数，超出范围会截断
    local -r uint32_max=$(( 2 ** 32 - 1 ))
    local number="0*[0-9]{1,${#uint32_max}}"
    local pattern="^($number)(-($number)(:($number))?)?$"

    parse_array "$1" cpus || return 1
    (( ${#cpus[@]} )) || return 1
    for entry in "${cpus[@]}"; do
        [[ -n "$entry" && "$entry" != *, && "$entry" != *$'\n'* ]] || return 1
        IFS=, read -r -a ranges <<< "$entry"
        for range in "${ranges[@]}"; do
            [[ "$range" =~ $pattern ]] || return 1
            first=$(( 10#${BASH_REMATCH[1]} ))
            last=$(( 10#${BASH_REMATCH[3]:-${BASH_REMATCH[1]}} ))
            stride=$(( 10#${BASH_REMATCH[5]:-1} ))
            (( first <= last && last <= uint32_max && stride > 0 && stride <= uint32_max )) || return 1
        done
    done
}

_wrappers_validate_inhibit_what() {
    local operation
    local -a operations=()
    if [[ "$2" == array ]]; then
        parse_array "$1" operations || return 1
    else
        [[ -n "$1" && "$1" != *: && "$1" != *$'\n'* ]] || return 1
        IFS=: read -r -a operations <<< "$1"
    fi
    (( ${#operations[@]} )) || return 1
    for operation in "${operations[@]}"; do
        [[ -n "$operation" && "$operation" != *[[:space:][:cntrl:]:]* ]] || return 1
    done
}

_wrappers_validate_preload_libs() {
    local lib
    local -a libs=()
    parse_array "$1" libs || return 1
    for lib in "${libs[@]}"; do
        [[ -n "$lib" && "$lib" != *' '* && "$lib" != *:* ]] || return 1
    done
}

config_declare mangohud.enabled bool --default false \
    --description "显示 MangoHud 性能覆盖层，启用 Gamescope 时使用 --mangoapp"
config_declare mangohud.exe string --default mangohud --when mangohud.enabled \
    --description "独立 MangoHud wrapper 的命令名或可执行文件路径"

config_declare gamescope.enabled bool --default false --description "通过 Gamescope 启动游戏"
config_declare gamescope.exe string --default gamescope --when gamescope.enabled --required \
    --description "Gamescope 的命令名或可执行文件路径"
config_declare gamescope.args args --default '[]' --when gamescope.enabled \
    --description "传给 Gamescope 的额外参数，排在分辨率参数之后"
config_declare gamescope.game_resolution string --when gamescope.enabled \
    --validate _wrappers_validate_resolution --description "游戏看到的分辨率，如 1920x1080"
config_declare gamescope.output_resolution string --when gamescope.enabled \
    --validate _wrappers_validate_resolution --description "Gamescope 输出分辨率，如 2560x1440"

config_declare obs_vkcapture.wrapper.enabled bool --default false \
    --description "通过 OBS Game Capture wrapper 为游戏启用 Vulkan/OpenGL 捕获"
config_declare obs_vkcapture.wrapper.exe string --default obs-gamecapture --when obs_vkcapture.wrapper.enabled \
    --required --description "OBS Game Capture wrapper 的命令名或可执行文件路径"

config_declare taskset.enabled bool --default false \
    --description "限制游戏进程可运行的逻辑 CPU，需从 taskset.cpus、taskset.mask、taskset.args 三选一"
config_declare taskset.exe string --default taskset --when taskset.enabled --required \
    --description "taskset 的命令名或可执行文件路径"
config_declare taskset.args args --when taskset.enabled \
    --description "直接传给 taskset 的参数，需包含 CPU 列表或掩码，例如 [\"--cpu-list\", \"0,2\"]"
config_declare taskset.cpus array --when taskset.enabled --validate _wrappers_validate_taskset_cpus \
    --description "从 0 开始的逻辑 CPU 列表，支持范围和步长，例如 [0, 2-6:2]"
config_declare taskset.mask string --when taskset.enabled --validate _wrappers_validate_taskset_mask \
    --description "非零十六进制 CPU 掩码，最低位对应 CPU 0，例如 0x5 选中 CPU 0 和 2"

config_declare gamemode.wrapper.enabled bool --default false --description "通过 gamemoderun 为游戏请求 GameMode"
config_declare gamemode.wrapper.exe string --default gamemoderun --when gamemode.wrapper.enabled --required \
    --description "GameMode wrapper 的命令名或可执行文件路径"
config_declare gamemode.ld_preload.enabled bool --default false \
    --description "通过 LD_PRELOAD 为游戏加载 GameMode 库"
config_declare gamemode.ld_preload.libs array --default '[libgamemode.so, libgamemodeauto.so]' \
    --when gamemode.ld_preload.enabled --validate _wrappers_validate_preload_libs \
    --description "写入 LD_PRELOAD 的库，每项为一个库名或路径，不能含空格或冒号"

config_declare inhibit.enabled bool --default false --description "游戏运行期间持有 systemd inhibitor 锁"
config_declare inhibit.exe string --default systemd-inhibit --when inhibit.enabled --required \
    --description "systemd-inhibit 的命令名或可执行文件路径"
config_declare inhibit.what 'string|array' --default idle:sleep --when inhibit.enabled \
    --validate _wrappers_validate_inhibit_what \
    --description "传给 --what 的锁类型，如 [idle, sleep] 或 idle:sleep。支持的类型由当前系统的 logind 决定"
config_declare inhibit.why string --default '"Hyps Game ${game.name}"' --when inhibit.enabled \
    --description "传给 --why 的说明，供查询 inhibitor 锁时显示"
config_declare inhibit.args args --default '[]' --when inhibit.enabled \
    --description "传给 systemd-inhibit 的额外参数，例如 [\"--who=Hyps\"]"

config_declare systemd_run.enabled bool --default false \
    --description "把游戏启动链放在 systemd 用户实例的临时 scope 中"
config_declare systemd_run.exe string --default systemd-run --when systemd_run.enabled --required \
    --description "systemd-run 的命令名或可执行文件路径"
config_declare systemd_run.unit string --default-fn _wrappers_default_systemd_unit --when systemd_run.enabled \
    --required --description "游戏 scope 的基本名称，Hyps 会在末尾附加本次启动进程的 PID"
config_declare systemd_run.args args --default '[]' --when systemd_run.enabled \
    --description "传给 systemd-run 的额外参数，排在 Hyps 生成的 scope 参数之后"
config_declare systemd_run.slice string --when systemd_run.enabled --description "游戏 scope 所属的 slice"
config_declare systemd_run.properties array --when systemd_run.enabled \
    --validate _wrappers_validate_systemd_properties --description "scope 属性列表，每项为 Name=Value"

_wrappers_read_gamescope_args() {
    local -n _gamescope_args="$1"
    local game_resolution output_resolution
    local -a extra_args=()

    config_read gamescope.game_resolution game_resolution
    config_read gamescope.output_resolution output_resolution
    config_read_array gamescope.args extra_args

    _gamescope_args=()
    if [[ -n "$game_resolution" ]]; then
        _gamescope_args+=(-w "${game_resolution%x*}" -h "${game_resolution#*x}")
    fi
    if [[ -n "$output_resolution" ]]; then
        _gamescope_args+=(-W "${output_resolution%x*}" -H "${output_resolution#*x}")
    fi
    _gamescope_args+=("${extra_args[@]}")
}

_wrappers_prepend_executable() {
    local key="$1" exe
    shift
    config_require "$key" executable
    config_read "$key" exe
    launch_plan_runner_wrapper_prepend "$exe" "$@"
}

_wrappers_prepend_taskset() {
    config_require taskset.exe executable
    local key selected="" exe mask
    local -a args=() cpus=()

    for key in taskset.args taskset.cpus taskset.mask; do
        config_is_explicit "$key" || continue
        [[ -z "$selected" ]] || die 1 wrappers "taskset.args、taskset.cpus、taskset.mask 不能同时设置"
        selected="$key"
    done

    case "$selected" in
        taskset.args)
            config_read_array taskset.args args
            [[ -n "${args[0]:-}" ]] || die 1 wrappers "taskset.args 必须包含 CPU 列表或掩码"
            ;;
        taskset.cpus)
            config_read_array taskset.cpus cpus
            args=(--cpu-list "$(IFS=,; printf '%s' "${cpus[*]}")")
            ;;
        taskset.mask)
            config_read taskset.mask mask
            args=(-- "$mask")
            ;;
        *) die 1 wrappers "taskset.enabled 为 true 时，必须设置 taskset.args、taskset.cpus、taskset.mask 任选其一" ;;
    esac

    config_read taskset.exe exe
    launch_plan_runner_wrapper_prepend "$exe" "${args[@]}"
}

_wrappers_prepend_inhibit() {
    config_require inhibit.exe executable
    local exe what why
    local -a args=()
    local -A what_config=()
    config_read_array inhibit.args args
    config_resolve inhibit.what what_config || return 1
    [[ "${what_config[state]}" == resolved ]] || die 1 wrappers "${what_config[reason]}"
    what="${what_config[value]}"
    if [[ "${what_config[kind]}" == array ]]; then
        local -a operations=()
        parse_array "$what" operations || return 1
        what="$(IFS=:; printf '%s' "${operations[*]}")"
    fi
    config_read inhibit.why why
    config_read inhibit.exe exe
    launch_plan_runner_wrapper_prepend "$exe" "${args[@]}" "--what=$what" "--why=$why" --
}

_wrappers_prepend_systemd_run() {
    config_require systemd_run.exe executable
    local exe unit slice property
    local -a args=() properties=() extra_args=()
    config_read_array systemd_run.args extra_args
    config_read systemd_run.unit unit
    config_read systemd_run.slice slice
    config_read_array systemd_run.properties properties
    config_read systemd_run.exe exe

    args=(--user --scope "--unit=$unit-$$" --collect)
    if [[ -n "$slice" ]]; then
        args+=("--slice=$slice")
    fi
    for property in "${properties[@]}"; do
        args+=("--property=$property")
    done
    launch_plan_runner_wrapper_prepend "$exe" "${args[@]}" "${extra_args[@]}" --
}

wrappers_load_config() {
    local -a gamescope_args=()
    if config_is_true gamescope.enabled; then
        _wrappers_read_gamescope_args gamescope_args
        if config_is_true mangohud.enabled; then
            log_warn wrappers "Gamescope 搭配 MangoHud 使用，换用 '--mangoapp' 参数"
            gamescope_args+=(--mangoapp)
            config_override mangohud.enabled false
        fi
    fi

    # 从内到外组装 runner wrapper 链
    if config_is_true mangohud.enabled; then
        _wrappers_prepend_executable mangohud.exe
    fi

    if config_is_true obs_vkcapture.wrapper.enabled; then
        log_warn wrappers "OBS Game Capture 不推荐使用 wrapper 模式。如果你知道你在做什么，请忽略此警告"
        log_warn wrappers "推荐禁用 'obs_vkcapture.wrapper.enabled' 并使用 'obs_vkcapture.env = true'"
        _wrappers_prepend_executable obs_vkcapture.wrapper.exe
    fi

    if config_is_true gamescope.enabled; then
        _wrappers_prepend_executable gamescope.exe "${gamescope_args[@]}" --
    fi

    if config_is_true taskset.enabled; then
        _wrappers_prepend_taskset
    fi

    if config_is_true gamemode.wrapper.enabled; then
        _wrappers_prepend_executable gamemode.wrapper.exe
    fi

    if config_is_true gamemode.ld_preload.enabled; then
        local -a gamemode_libs=()
        config_read_array gamemode.ld_preload.libs gamemode_libs
        launch_plan_ld_preload_append "${gamemode_libs[@]}"
    fi

    if config_is_true inhibit.enabled; then
        _wrappers_prepend_inhibit || return $?
    fi

    if config_is_true systemd_run.enabled; then
        _wrappers_prepend_systemd_run
    fi

    local -a wrapper_chain=()
    launch_plan_runner_wrapper_chain_get wrapper_chain
    log_debug wrappers "游戏启动器包装器链 $(quote_args "${wrapper_chain[@]}")"
}

register_hook load_config wrappers_load_config
