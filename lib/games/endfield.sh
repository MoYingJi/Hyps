#!/hint/bash
#shellcheck disable=SC2034 # 游戏元数据由通用模块读取

#shellcheck source=../libs.sh
source "$SCRIPT_DIR/libs.sh"

#shellcheck source=../integrations/gryph.sh
source "$SCRIPT_DIR/integrations/gryph.sh"

# 游戏元数据

GAME_DISPLAY_NAME="明日方舟：终末地"
GAME_PATH_NAME="Endfield"
GAME_DAILY_RESET="04:00 Asia/Shanghai"

# 游戏安装根与可执行文件

game_install_dir() {
    local game_exe="$1"
    local game_dir
    path_dirname "$game_exe" game_dir
    printf '%s\n' "$game_dir"
}

game_executable() {
    printf '%s\n' "$1/Endfield.exe"
}

# 游戏路径声明

game_paths() {
    local dir file

    path_plan_declare userdata:screenshot userprofile "Pictures/ENDFIELD"
    # 国服目录为 Hypergryph，国际服目录为 Gryphline（后者未经本机验证），两者都尝试清除
    for dir in Hypergryph Gryphline; do
        for file in vulkan_pso_cache.bin dx11_pso_cache.bin; do
            path_plan_declare shader-cache userprofile "AppData/LocalLow/$dir/Endfield/$file"
        done
    done
    path_plan_note shader-cache "登录预编译还会检查游戏的注册表状态，清除 PSO 文件后可能仍跳过"
    path_plan_note shader-cache "国服如需重试，请完全退出游戏。若对应 Wine 前缀的 HKCU\\Software\\Hypergryph\\Endfield 中存在 hg_warm_up_once_h4266117278 和 hg_warmup_unfinished_count_h434629107，可移除这两个值后重启游戏"
    path_plan_note shader-cache "如果 Player.log 中 Invalid vulkan pipeline cache header 的 deviceID 不一致，请关闭 Vulkan 显卡伪装或只伪装设备名，再正常启动和退出一次"
}

# 游戏版本

game_version_local() {
    integration_gryph_get_game_version_local "endfield" "$@"
}

game_version_variant_human_readable() {
    integration_gryph_variant_human_readable "$1"
}

game_version_remote() {
    integration_gryph_get_game_version_remote "endfield" "$@"
}

# 鹰角通用替身父进程工具（详见 tools/gryph-surrogate/gryph-surrogate.c 头部注释）

GRYPH_SURROGATE_TOOL="$PROJECT_ROOT/tools/gryph-surrogate"
declare -ga GRYPH_SURROGATE_ARGS=()  # load_config 写入，endfield_surrogate_handler 读取
# -g: 本文件在 hyps_main 等函数作用域内被 source，普通 declare 会把数组限制在该作用域，
# 命令替换等其它上下文将看不到

gryph_surrogate_exe_path() {
    cache_bin_path gryph-surrogate.exe
}

endfield_surrogate_launcher_validate_path() {
    local launcher_path="$1"
    local filename

    launcher_path="$(realpath -m -- "$launcher_path")"
    filename="${launcher_path##*/}"
    if [[ -d "$launcher_path" ]]; then
        printf '%s\n' "$launcher_path"
    elif [[ -f "$launcher_path" && "${filename,,}" == *.exe ]]; then
        printf '%s\n' "$launcher_path"
    else
        die 1 config "配置项 'endfield.surrogate.mode = launcher' 时 'endfield.surrogate.launcher' 必须是启动器目录或 exe 文件：'$launcher_path'"
    fi
}

endfield_surrogate_validate_file() {
    local file_path="$1"
    local filename

    file_path="$(realpath -m -- "$file_path")"
    filename="${file_path##*/}"
    if [[ -f "$file_path" && "${filename,,}" == *.exe ]]; then
        printf '%s\n' "$file_path"
    else
        die 1 config "配置项 'endfield.surrogate.launcher' 必须是已有签名的 exe 文件：'$file_path'"
    fi
}

endfield_surrogate_validate_exit_after() {
    [[ "$1" =~ ^[1-9][0-9]*$ ]]
}

config_declare endfield.surrogate.mode enum --in game-instance --choices launcher,hardlink,copy,hardlink-or-copy
config_declare endfield.surrogate.launcher path --in game-instance
config_declare endfield.surrogate.keep bool --in game-instance
config_declare endfield.surrogate.show_info bool --in game-instance
config_declare endfield.surrogate.exit_after uint --in game-instance --validate endfield_surrogate_validate_exit_after
for surrogate_key in dir target hardlink_dir hardlink_target copy_dir copy_target; do
    config_declare "endfield.surrogate.$surrogate_key" path --in game-instance
done
unset surrogate_key

endfield_surrogate_add_exit_after() {
    local -n _exit_after_args=$1
    local exit_after
    config_read endfield.surrogate.exit_after exit_after
    _exit_after_args+=(--launcher-exit-after "$((exit_after * 1000))")
}

endfield_surrogate_add_target() {
    local -n _target_args=$1
    local prefix="$2"
    local flag="$3"
    local mode="$4"
    local dir_key="endfield.surrogate.${prefix}dir"
    local file_key="endfield.surrogate.${prefix}target"
    local has_dir=false has_file=false
    local target_path

    config_is_explicit "$dir_key" && has_dir=true
    config_is_explicit "$file_key" && has_file=true

    if [[ $prefix == hardlink_ && $mode == copy ]] || [[ $prefix == copy_ && $mode == hardlink ]]; then
        if $has_dir || $has_file; then
            die 1 config "配置项 '$dir_key' / '$file_key' 不能用于 'endfield.surrogate.mode = $mode'"
        fi
        return 0
    fi

    if $has_dir && $has_file; then
        die 1 config "配置项 '$dir_key' 与 '$file_key' 不能同时设置"
    fi

    if $has_dir; then
        # 目录形式，文件名固定 Games.exe 以命中游戏侧校验
        config_read "$dir_key" target_path
        [[ -n $target_path ]] || die 1 config "配置项 '$dir_key' 不能为空"
        target_path="$(realpath -m -- "$target_path")"
        defer_mkdir "$target_path"
        _target_args+=("$flag" "$(wine_unix_path_to_windows "$target_path")\Games.exe")
    elif $has_file; then
        # 完整文件路径，文件名由用户决定
        config_read "$file_key" target_path
        [[ -n $target_path ]] || die 1 config "配置项 '$file_key' 不能为空"
        target_path="$(realpath -m -- "$target_path")"
        _target_args+=("$flag" "$(wine_unix_path_to_windows "$target_path")")
    fi
}

feat_endfield_surrogate_load_config() {
    local surrogate_mode
    local surrogate_src=""
    local launcher_path
    local overlay_enabled=0
    local skip_hardlink_target=0
    local -a surrogate_args=("$(gryph_surrogate_exe_path)")

    config_is_true overlay.enabled && overlay_enabled=1

    if ! config_is_explicit endfield.surrogate.mode; then
        for key in launcher keep exit_after show_info dir target hardlink_dir hardlink_target copy_dir copy_target; do
            if config_is_explicit "endfield.surrogate.$key"; then
                die 1 config "配置 'endfield.surrogate.$key' 时，必须显式设置 'endfield.surrogate.mode'"
            fi
        done
        return 0
    fi

    config_read endfield.surrogate.mode surrogate_mode
    case "$surrogate_mode" in
        launcher)
            for key in keep dir target hardlink_dir hardlink_target copy_dir copy_target; do
                if config_is_explicit "endfield.surrogate.$key"; then
                    die 1 config "配置项 'endfield.surrogate.$key' 只能用于替身模式，不能和 'endfield.surrogate.mode = launcher' 一起使用"
                fi
            done

            if ! config_is_explicit endfield.surrogate.launcher; then
                die 1 config "'endfield.surrogate.mode = launcher' 时必须设置 'endfield.surrogate.launcher'"
            fi

            config_read endfield.surrogate.launcher launcher_path
            launcher_path="$(endfield_surrogate_launcher_validate_path "$launcher_path")" || return 1
            config_override endfield.surrogate.launcher "$launcher_path"
            surrogate_args+=(--launcher "$(wine_unix_path_to_windows "$launcher_path")")
            ;;
        hardlink | copy | hardlink-or-copy)
            if [ "$overlay_enabled" -eq 1 ]; then
                case "$surrogate_mode" in
                    hardlink-or-copy)
                        if config_is_explicit endfield.surrogate.hardlink_dir || config_is_explicit endfield.surrogate.hardlink_target; then
                            log_warn endfield-surrogate "overlay 下 hardlink-or-copy 按 copy 执行，忽略 hardlink 目标配置"
                        fi
                        log_info endfield-surrogate "overlay 下 hardlink-or-copy 按 copy 执行，避免游戏 exe copy-up"
                        surrogate_mode="copy"
                        skip_hardlink_target=1
                        ;;
                    hardlink)
                        log_warn endfield-surrogate "overlay 下 hardlink 会触发游戏 exe copy-up，且要求 upper 与目标同文件系统，失败时由 surrogate 报错"
                        ;;
                esac
            fi

            if config_is_explicit endfield.surrogate.launcher; then
                # 可选: 显式指定替身源文件 (默认游戏 exe 自身) 对应 CLI 的 --launcher
                config_read endfield.surrogate.launcher surrogate_src
                surrogate_src="$(endfield_surrogate_validate_file "$surrogate_src")" || return 1
                surrogate_args+=(--launcher "$(wine_unix_path_to_windows "$surrogate_src")")
            fi

            endfield_surrogate_add_target surrogate_args "" --target "$surrogate_mode"
            if [ "$skip_hardlink_target" -eq 0 ]; then
                endfield_surrogate_add_target surrogate_args hardlink_ --hardlink-target "$surrogate_mode"
            fi
            endfield_surrogate_add_target surrogate_args copy_ --copy-target "$surrogate_mode"

            if [[ $surrogate_mode != hardlink ]] \
                && ! config_is_explicit endfield.surrogate.copy_dir \
                && ! config_is_explicit endfield.surrogate.copy_target \
                && ! config_is_explicit endfield.surrogate.dir \
                && ! config_is_explicit endfield.surrogate.target; then
                # 默认复制到临时目录，不在游戏目录或其他盘上写文件
                surrogate_args+=(--copy-target "$(wine_unix_path_to_windows "$TEMP_DIR/Games.exe")")
            fi

            if config_is_true endfield.surrogate.keep; then
                # 可选: 游戏退出后保留替身文件和新建的目录，默认删除
                surrogate_args+=(--keep-surrogate)
            fi
            ;;
        *) die 1 config "配置项 'endfield.surrogate.mode' 只能是 launcher / hardlink / copy / hardlink-or-copy：'$surrogate_mode'" ;;
    esac

    if config_is_explicit endfield.surrogate.exit_after; then
        endfield_surrogate_add_exit_after surrogate_args
    fi

    if config_is_true endfield.surrogate.show_info; then
        # 可选: 通过信息框显示替身的 info 日志
        surrogate_args+=(--show-info)
    fi

    surrogate_args+=(--mode "$surrogate_mode")

    GRYPH_SURROGATE_ARGS=("${surrogate_args[@]}")
    launch_plan_register_game_handler gryph-surrogate endfield_surrogate_handler
    register_hook prepare feat_endfield_surrogate_prepare
}

endfield_surrogate_handler() {
    local -n _out="$1"
    local -a game_args=()
    local game_exe
    launch_plan_args_get game_args
    game_exe="$(launch_plan_get_game_exe)"
    _out=("${GRYPH_SURROGATE_ARGS[@]}" "$(wine_unix_path_to_windows "$game_exe")" "${game_args[@]}")
}

gryph_surrogate_all_source() {
    toolspec_runtime_fingerprint "$GRYPH_SURROGATE_TOOL"
}

gryph_surrogate_verify_output() {
    [ -f "$1" ]
}

gryph_surrogate_compile() {
    toolspec_runtime_build "$GRYPH_SURROGATE_TOOL" "$1"
}

feat_endfield_surrogate_prepare() {
    check_cache_and_compile "gryph-surrogate" \
        "$(gryph_surrogate_exe_path)" \
        gryph_surrogate_all_source \
        gryph_surrogate_verify_output \
        gryph_surrogate_compile
}

register_hook load_config feat_endfield_surrogate_load_config
