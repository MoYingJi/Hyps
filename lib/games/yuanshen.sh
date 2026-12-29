#!/hint/bash
#shellcheck disable=SC2034 # 游戏元数据由通用模块读取

#shellcheck source=../libs.sh
source "$SCRIPT_DIR/libs.sh"
#shellcheck source=../utils/cache.sh
source "$SCRIPT_DIR/utils/cache.sh"
#shellcheck source=../tools/spec.sh
source "$SCRIPT_DIR/tools/spec.sh"
#shellcheck source=../tools/build.sh
source "$SCRIPT_DIR/tools/build.sh"

#shellcheck source=../shared/xwin_watch.sh
source "$SCRIPT_DIR/shared/xwin_watch.sh"

#shellcheck source=../integrations/hyp.sh
source "$SCRIPT_DIR/integrations/hyp.sh"

# 游戏元数据

GAME_DISPLAY_NAME="原神"
GAME_PATH_NAME="YuanShen"
GAME_DAILY_RESET="04:00 Asia/Shanghai"

# 游戏安装根与可执行文件

game_install_dir() {
    local game_exe="$1"
    local game_dir
    path_dirname "$game_exe" game_dir
    printf '%s\n' "$game_dir"
}

game_executable() {
    local install_dir="$1"
    local server
    if integration_hyp_read_server_from_game_config "$install_dir/config.ini" server 2>/dev/null; then
        [ "$server" = "global" ] || { printf '%s\n' "$install_dir/YuanShen.exe"; return; }
        printf '%s\n' "$install_dir/GenshinImpact.exe"
        return
    fi
    if [ -f "$install_dir/GenshinImpact.exe" ] && [ ! -f "$install_dir/YuanShen.exe" ]; then
        printf '%s\n' "$install_dir/GenshinImpact.exe"
    else
        printf '%s\n' "$install_dir/YuanShen.exe"
    fi
}

# 游戏路径声明

game_paths() {
    local dir

    path_plan_declare userdata:screenshot runtime "ScreenShot"
    # 国服目录为 原神，国际服目录为 Genshin Impact（后者未经本机验证），两者都尝试清除
    for dir in "原神" "Genshin Impact"; do
        path_plan_declare shader-cache userprofile "AppData/LocalLow/miHoYo/$dir/d3d12PSOcache"
    done
}

# 游戏版本

game_version_local() {
    integration_hyp_get_game_version_local "$@"
}

game_version_variant_human_readable() {
    integration_hyp_variant_human_readable "$1"
}

game_version_remote() {
    integration_hyp_get_game_version_remote "genshin" "$@"
}

# FPS 解锁

GI_FPS_UNLOCK_TOOL="$PROJECT_ROOT/tools/fpsunlock"
GI_FPS_UNLOCK_BIN=""

gi_fps_unlock_default_fifo() {
    local -n _default_out="$1"
    _default_out["value"]="$TEMP_DIR/fpsunlock_fifo"
}

gi_fps_unlock_validate_sleep() {
    [[ "$1" == "-" || "$1" =~ ^[0-9]+$ ]]
}

config_declare gi.fps_unlock.enabled bool --in game-instance --default false
config_declare gi.fps_unlock.val uint --in game-instance --default 120 --when gi.fps_unlock.enabled
config_declare gi.fps_unlock.interval uint --in game-instance --default 5000 --when gi.fps_unlock.enabled
config_declare gi.fps_unlock.fifo path --in game-instance --default-fn gi_fps_unlock_default_fifo --when gi.fps_unlock.enabled
config_declare gi.fps_unlock.sleep string --in game-instance --default "-" --validate gi_fps_unlock_validate_sleep --when gi.fps_unlock.enabled
config_declare gi.fps_unlock.prog string --in game-instance --when gi.fps_unlock.enabled

gi_fps_unlock_load_config() {
    config_is_true gi.fps_unlock.enabled || return 0

    local sleep
    config_read gi.fps_unlock.sleep sleep
    if [[ "$sleep" == "-" ]]; then
        config_override features.xwin_watch.enabled true
    fi

    register_hook prepare gi_fps_unlock_prepare
}

register_hook load_config gi_fps_unlock_load_config 50 before:feat_xwin_watch_load_config

gi_fps_unlock_all_source() {
    toolspec_runtime_fingerprint "$GI_FPS_UNLOCK_TOOL"
}
gi_fps_unlock_verify_output() {
    local bin="$1"
    [ -f "$bin" ] || return 1
    [[ "$(stat -c %u "$bin")" -eq 0 ]] || return 1
    [[ "$(stat -c %a "$bin")" -eq 755 ]] || return 1
    [[ "$(getcap "$bin")" =~ cap_sys_ptrace=ep ]] || return 1
}
gi_fps_unlock_compile() {
    local output="$1"
    toolspec_runtime_build "$GI_FPS_UNLOCK_TOOL" "$output" || return 1
    gi_fps_unlock_verify_output "$output" && return 0
    gi_fps_unlock_grant_cap "$output"
}
# 路径经 argv 传入 root 子 shell，不拼接进脚本；检查必须与 chown 同在 root 下执行，避免符号链接跟随
gi_fps_unlock_grant_cap() {
    local bin="$1"
    local script='
        command -v setcap >/dev/null 2>&1 || {
            printf "%s\n" "[fpsunlock] 为原神帧率解锁器授予 cap_sys_ptrace 需要 setcap，当前提权环境找不到该命令，请检查系统的 capability 工具包和提权后的 PATH" >&2
            exit 1
        }
        [ -f "$1" ] && [ ! -L "$1" ] || exit 1
        chown root:root "$1" &&
        chmod 755 "$1" &&
        setcap cap_sys_ptrace+ep "$1"
    '
    sudo_request "设置 fps 解锁器的所有者、权限和能力" sh -c "$script" sh "$bin"
}

gi_fps_unlock_prepare() {
    # 已授权的缓存可以直接复用，setcap 在实际授权时用提权后的 PATH 检查
    require_commands fpsunlock "原神帧率解锁需要 getcap 检查 cap_sys_ptrace，请安装系统的 capability 工具包" getcap || exit 1

    local bin
    toolspec_load "$GI_FPS_UNLOCK_TOOL" || return 1
    bin="$(cache_bin_path "$TOOLSPEC_OUTPUT")"

    check_cache_and_compile "fpsunlock" \
        "$bin" \
        gi_fps_unlock_all_source \
        gi_fps_unlock_verify_output \
        gi_fps_unlock_compile

    GI_FPS_UNLOCK_BIN="$bin"
    local sleep
    config_read gi.fps_unlock.sleep sleep
    if [[ "$sleep" != "-" ]]; then
        register_hook post_start gi_fps_unlock_post_start
    else
        xwin_watch_on exists gi_fps_unlock_start
    fi
}

gi_fps_unlock_post_start() {
    local sleep
    config_read gi.fps_unlock.sleep sleep
    log_info gi-fps-unlock "等待 $sleep 秒以确保游戏已启动"
    sleep "$sleep"
    gi_fps_unlock_start
}

# 在 Launch Plan 的进程树里按名称找游戏进程，取启动时间最新的一个
gi_fps_unlock_find_pid() {
    local prog="$1"
    local -a targets=()
    local entry pid starttime best="" best_start=0

    launch_plan_process_collect targets
    for entry in "${targets[@]}"; do
        pid="${entry%%$'\t'*}"
        starttime="${entry#*$'\t'}"
        process_matches_name "$pid" "$prog" || continue
        if [[ -z "$best" || "$starttime" -gt "$best_start" ]]; then
            best="$pid"
            best_start="$starttime"
        fi
    done
    [[ -n "$best" ]] || return 1
    printf '%s\n' "$best"
}

gi_fps_unlock_start() {
    local bin="$GI_FPS_UNLOCK_BIN"
    local fps interval fifo

    config_read gi.fps_unlock.val fps
    config_read gi.fps_unlock.interval interval
    config_read gi.fps_unlock.fifo fifo

    local prog
    if config_is_explicit gi.fps_unlock.prog; then
        config_read gi.fps_unlock.prog prog
    else
        local game
        config_read game.exe game
        prog="${game##*/}"
    fi

    local pid
    if ! pid="$(gi_fps_unlock_find_pid "$prog")"; then
        log_warn gi-fps-unlock "在游戏进程树中未找到进程: $prog"
        return 1
    fi

    local args=(--interval "$interval" --fifo "$fifo")

    if [[ "$LOG_LEVEL" == DEBUG ]]; then
        args+=(--verbose)
    fi

    log_info gi-fps-unlock "PID: $pid"
    "$bin" "${args[@]}" "$pid" "$fps" &
}

# 注册表 HDR

config_declare gi.reg_hdr.enabled bool --in game-instance --default false
config_declare gi.reg_hdr.path string --in game-instance --default 'HKEY_CURRENT_USER\Software\miHoYo\原神' --when gi.reg_hdr.enabled
config_declare gi.reg_hdr.key string --in game-instance --default WINDOWS_HDR_ON_h3132281285 --when gi.reg_hdr.enabled

gi_reg_hdr_load_config() {
    config_is_true gi.reg_hdr.enabled || return 0

    register_hook prepare gi_reg_hdr_prepare
}

register_hook load_config gi_reg_hdr_load_config

try_edit_prefix_reg() {
    if isy "$HYPS_GI_REG_HDR_FORCE_WINE_REG"; then
        log_debug gi-reg-hdr "强制使用 wine reg 设置注册表"
        return 1
    fi

    local prefix file key game_prefix

    config_read game.prefix game_prefix
    if ! prefix="$(find_wineprefix "$game_prefix")" || [ -z "$prefix" ]; then
        log_error gi-reg-hdr "无法找到 WINEPREFIX: '$game_prefix'"
        return 1
    fi

    file="$prefix/user.reg"
    config_read gi.reg_hdr.key key

    if [ ! -f  "$file" ]; then
        log_warn gi-reg-hdr "注册表文件 $file 不存在"
        return 0
    fi

    if [ ! -r "$file" ] || [ ! -w "$file" ]; then
        die 1 gi-reg-hdr "无法读写注册表文件 $file"
    fi

    if [ "$(grep -c "$key\"=dword:" "$file")" -eq 0 ]; then
        log_warn gi-reg-hdr "注册表文件中未找到目标键值"
        return 0
    fi

    ensure_no_wineserver "$prefix" "error" "gi-reg-hdr 需要修改注册表"
    sed -i "s/\"$key\"=dword:00000000/\"$key\"=dword:00000001/g" "$file"
}

gi_reg_hdr_prepare() {
    if try_edit_prefix_reg; then
        log_info gi-reg-hdr "已设置注册表"
    else
        log_warn gi-reg-hdr "设置注册表失败，将在尝试在游戏启动前通过 wine reg 设置注册表（若第一次使用此功能，这是正常情况）"
        local reg_path reg_key
        config_read gi.reg_hdr.path reg_path
        config_read gi.reg_hdr.key reg_key
        launch_plan_prepare_snippet_append "reg add \"$reg_path\" /v \"$reg_key\" /t REG_DWORD /d 1 /f"
    fi
}

# 强制 D3D12

config_declare gi.patch_d3d12.enabled bool --in game-instance --default false
config_declare gi.patch_d3d12.impl enum --in game-instance --choices unitypy,bytes --default unitypy --when gi.patch_d3d12.enabled

gi_patch_d3d12_load_config() {
    config_is_true gi.patch_d3d12.enabled || return 0

    # unitypy: 使用 UnityPy 重新序列化文件（默认）
    # bytes:   仅标准库，只改写 m_GraphicsAPIs 的 4 字节
    config_read gi.patch_d3d12.impl GI_PATCH_D3D12_IMPL
    case "$GI_PATCH_D3D12_IMPL" in
        unitypy) GI_PATCH_D3D12_PATCHER="patch-unitypy.py" ;;
        bytes) GI_PATCH_D3D12_PATCHER="patch-bytes.py" ;;
        *) die 1 gi-patch-d3d12 "未知的 gi.patch_d3d12.impl: $GI_PATCH_D3D12_IMPL（可选 unitypy 或 bytes）" ;;
    esac

    register_hook prepare_offline gi_patch_d3d12_prepare
}

register_hook load_config gi_patch_d3d12_load_config

gi_patch_d3d12_fingerprint() {
    printf '%s\n' "$GI_PATCH_D3D12_IMPL"
    md5sum "$PROJECT_ROOT/tools/genshin-d3d12/$GI_PATCH_D3D12_PATCHER" || return 1
    md5sum "$GI_PATCH_D3D12_OFFICIAL" || return 1
}

gi_patch_d3d12_verify_output() {
    [ -f "$1" ]
}

# 由 check_cache_and_compile 调用：从官方副本生成补丁副本
gi_patch_d3d12_compile() {
    local output="$1"

    cp "$GI_PATCH_D3D12_OFFICIAL" "$output" || die 1 gi-patch-d3d12 "无法创建补丁副本: $output"
    pushd "$PROJECT_ROOT/tools/genshin-d3d12" >/dev/null || die 1 gi-patch-d3d12 "无法进入工具目录"
    if [ "$GI_PATCH_D3D12_IMPL" = "bytes" ]; then
        require_commands gi-patch-d3d12 "bytes 实现需要 python3" python3 || exit 1
        python3 "$GI_PATCH_D3D12_PATCHER" "$output" --mode d3d12 || die 1 gi-patch-d3d12 "使用 bytes 实现更新缓存失败"
    elif command_exists uv; then
        # 只使用系统解释器：uv 默认可能选中 free-threaded 版 Python，而 UnityPy 的依赖 astc-encoder-py 在其上无法安装
        uv run --no-managed-python "$GI_PATCH_D3D12_PATCHER" "$output" --mode d3d12 || die 1 gi-patch-d3d12 "使用 uv 更新缓存失败"
    elif command_exists python3 && python3 -c "import UnityPy" 2>/dev/null; then
        log_debug gi-patch-d3d12 "未找到 uv，使用已安装 UnityPy 的系统 Python"
        python3 "$GI_PATCH_D3D12_PATCHER" "$output" --mode d3d12 || die 1 gi-patch-d3d12 "使用系统 Python 更新缓存失败"
    else
        die 1 gi-patch-d3d12 "更新缓存需要 uv，或已安装 UnityPy 的 python3，请先安装 uv"
    fi
    popd >/dev/null || die 1 gi-patch-d3d12 "无法返回原目录"
}

# shellcheck disable=SC2153 # STATE_DIR / CACHE_DIR 由 config.sh 赋值
gi_patch_d3d12_prepare() {
    GI_PATCH_D3D12_MODE="" # overlay | in-place
    GI_PATCH_D3D12_TARGET_GGM="" # 本次运行中已替换的 globalgamemanagers，为空表示未替换

    local game game_dir data_dir ggm_path ggm_remote_path

    if [ "${GAME_FS[overlay_enabled]}" = "1" ]; then
        GI_PATCH_D3D12_MODE="overlay"
    else
        log_warn gi-patch-d3d12 "当前未开启 overlay，使用 in-place 模式！"
        GI_PATCH_D3D12_MODE="in-place"
    fi

    config_read game.exe game
    path_dirname "$game" game_dir

    for data_dir in "YuanShen_Data" "GenshinImpact_Data"; do
        if [ -d "$game_dir/$data_dir" ]; then
            ggm_path="$game_dir/$data_dir/globalgamemanagers"
            ggm_remote_path="$data_dir/globalgamemanagers"
            [ -f "$ggm_path" ] || die 1 gi-patch-d3d12 "未找到 globalgamemanagers 文件"
            break
        fi
    done
    [ -z "$ggm_path" ] && die 1 gi-patch-d3d12 "未找到 YuanShen_Data 或 GenshinImpact_Data 文件夹"

    local pkg_version_file="$game_dir/pkg_version"
    [ -f "$pkg_version_file" ] || die 1 gi-patch-d3d12 "未找到 pkg_version 文件"

    local state_dir="$STATE_DIR/gi-patch-d3d12"
    local cache_dir="$CACHE_DIR/gi-patch-d3d12"
    mkdir_if_missing "$state_dir" "$cache_dir" || die 1 gi-patch-d3d12 "无法创建状态或缓存目录"

    GI_PATCH_D3D12_OFFICIAL="$state_dir/globalgamemanagers_official"
    GI_PATCH_D3D12_MARKER="$state_dir/applied"
    local patched_cache="$cache_dir/globalgamemanagers_patched"

    # 旧版本把标记和官方副本放在缓存目录，清缓存后会丢失，这里一次性迁移到状态目录
    if [ -f "$cache_dir/applied" ] && [ ! -f "$GI_PATCH_D3D12_MARKER" ]; then
        mv "$cache_dir/applied" "$GI_PATCH_D3D12_MARKER" || die 1 gi-patch-d3d12 "无法迁移补丁状态记录"
        if [ -f "$cache_dir/globalgamemanagers_official" ]; then
            mv -f "$cache_dir/globalgamemanagers_official" "$GI_PATCH_D3D12_OFFICIAL" || die 1 gi-patch-d3d12 "无法迁移官方 globalgamemanagers 副本"
        fi
    fi

    # 上次异常退出可能遗留了补丁，必须先恢复，否则下面的校验会因 md5 不符而拒绝启动
    gi_patch_d3d12_recover "$GI_PATCH_D3D12_MARKER" "$GI_PATCH_D3D12_OFFICIAL"

    integration_hyp_verify_file_with_pkg_version "$pkg_version_file" "$ggm_remote_path" "$ggm_path" \
        || die 1 gi-patch-d3d12 "globalgamemanagers 文件校验失败，拒绝执行"

    # 校验通过后，官方副本与当前文件不一致时（如游戏更新）才刷新
    if [ ! -f "$GI_PATCH_D3D12_OFFICIAL" ] || ! cmp -s "$ggm_path" "$GI_PATCH_D3D12_OFFICIAL"; then
        log_info gi-patch-d3d12 "官方副本已过期，正在更新"
        file_replace_atomic "$ggm_path" "$GI_PATCH_D3D12_OFFICIAL" || die 1 gi-patch-d3d12 "无法更新官方 globalgamemanagers 副本"
    fi

    check_cache_and_compile "gi-patch-d3d12" "$patched_cache" \
        gi_patch_d3d12_fingerprint \
        gi_patch_d3d12_verify_output \
        gi_patch_d3d12_compile

    local target_ggm target_dir
    if [ "$GI_PATCH_D3D12_MODE" = "overlay" ]; then
        local ggm_rel_path
        ggm_rel_path="$(realpath -m --relative-to="${GAME_FS[install_dir]}" -- "$ggm_path")"
        case "$ggm_rel_path" in
            /* | ../* | ..) die 1 gi-patch-d3d12 "globalgamemanagers 不在 install 根内: $ggm_path" ;;
        esac
        # prepare_offline 阶段，挂载前写 upper
        target_ggm="$(game_fs_write_path writable "$ggm_rel_path")" \
            || die 1 gi-patch-d3d12 "无法解析 overlay 目标路径: $ggm_rel_path"
        [ -f "$target_ggm" ] && die 1 gi-patch-d3d12 "目标 globalgamemanagers 文件已存在: $target_ggm"
        path_dirname "$target_ggm" target_dir
        mkdir_if_missing "$target_dir" || die 1 gi-patch-d3d12 "无法创建 overlay 目标目录: $target_dir"
    elif [ "$GI_PATCH_D3D12_MODE" = "in-place" ]; then
        target_ggm="$ggm_path"
    else
        die 1 gi-patch-d3d12 "未知的 GI_PATCH_D3D12_MODE 模式: $GI_PATCH_D3D12_MODE"
    fi

    # 先登记 cleanup 并写入标记，再替换文件：替换中途失败也能被还原
    GI_PATCH_D3D12_TARGET_GGM="$target_ggm"
    register_hook cleanup_offline gi_patch_d3d12_cleanup

    local patched_md5 official_md5
    patched_md5="$(md5sum "$patched_cache")" || die 1 gi-patch-d3d12 "无法计算补丁副本 md5"
    patched_md5="${patched_md5%% *}"
    official_md5="$(md5sum "$GI_PATCH_D3D12_OFFICIAL")" || die 1 gi-patch-d3d12 "无法计算官方副本 md5"
    official_md5="${official_md5%% *}"

    printf '%s\t%s\t%s\t%s\n' "$GI_PATCH_D3D12_MODE" "$target_ggm" "$patched_md5" "$official_md5" > "$GI_PATCH_D3D12_MARKER.tmp" \
        || die 1 gi-patch-d3d12 "无法写入补丁状态记录: $GI_PATCH_D3D12_MARKER"
    mv -f "$GI_PATCH_D3D12_MARKER.tmp" "$GI_PATCH_D3D12_MARKER" || die 1 gi-patch-d3d12 "无法写入补丁状态记录: $GI_PATCH_D3D12_MARKER"

    file_replace_atomic "$patched_cache" "$target_ggm" || die 1 gi-patch-d3d12 "无法将补丁副本写入目标位置: $target_ggm"
}

# 恢复上次异常退出遗留的补丁状态。只处理标记文件记录的路径，且 in-place 仅在文件仍是我们写入的补丁版本时才还原。
gi_patch_d3d12_recover() {
    local marker="$1"
    local official="$2"

    [ -f "$marker" ] || return 0

    local prev_mode prev_target prev_md5 prev_official_md5
    IFS=$'\t' read -r prev_mode prev_target prev_md5 prev_official_md5 < "$marker" || true

    case "$prev_mode" in
        overlay)
            log_warn gi-patch-d3d12 "删除上次遗留的 overlay 文件: $prev_target"
            rm -f "$prev_target" || die 1 gi-patch-d3d12 "无法删除上次遗留的 overlay 文件: $prev_target"
            ;;
        in-place)
            rm -f "$prev_target$FILE_ATOMIC_TMP_SUFFIX"
            local current_md5=""
            if [ -f "$prev_target" ]; then
                current_md5="$(md5sum "$prev_target")"
                current_md5="${current_md5%% *}"
            fi
            if [ -n "$current_md5" ] && [ "$current_md5" = "$prev_md5" ]; then
                log_warn gi-patch-d3d12 "检测到上次异常退出遗留的补丁，正在还原: $prev_target"
                [ -f "$official" ] || die 1 gi-patch-d3d12 "官方 globalgamemanagers 副本不存在，无法还原: $official"
                file_replace_atomic "$official" "$prev_target" || die 1 gi-patch-d3d12 "无法还原上次遗留的补丁: $prev_target"
            elif [ -n "$current_md5" ] && [ "$current_md5" = "$prev_official_md5" ]; then
                log_debug gi-patch-d3d12 "游戏文件已是原版，只清理状态记录"
            else
                log_warn gi-patch-d3d12 "游戏文件与补丁记录不符（可能已更新或被外部修改），跳过还原: $prev_target"
            fi
            ;;
        *)
            log_warn gi-patch-d3d12 "无法识别的补丁状态记录，已忽略: $prev_mode"
            ;;
    esac

    rm -f "$marker"
}

gi_patch_d3d12_cleanup() {
    [ -n "$GI_PATCH_D3D12_TARGET_GGM" ] || return 0

    if [ "$GI_PATCH_D3D12_MODE" = "overlay" ]; then
        rm -f "$GI_PATCH_D3D12_TARGET_GGM" || { log_error gi-patch-d3d12 "无法删除 overlay 文件，下次启动时将自动清理: $GI_PATCH_D3D12_TARGET_GGM"; return 0; }
    elif [ "$GI_PATCH_D3D12_MODE" = "in-place" ]; then
        if [ ! -f "$GI_PATCH_D3D12_OFFICIAL" ]; then
            log_error gi-patch-d3d12 "官方 globalgamemanagers 副本不存在，无法还原: $GI_PATCH_D3D12_TARGET_GGM"
            return 0
        fi
        file_replace_atomic "$GI_PATCH_D3D12_OFFICIAL" "$GI_PATCH_D3D12_TARGET_GGM" || { log_error gi-patch-d3d12 "无法还原 globalgamemanagers，下次启动时将自动还原: $GI_PATCH_D3D12_TARGET_GGM"; return 0; }
    else
        log_error gi-patch-d3d12 "未知的 GI_PATCH_D3D12_MODE 模式: $GI_PATCH_D3D12_MODE"
        return 0
    fi

    rm -f "$GI_PATCH_D3D12_MARKER"
}
