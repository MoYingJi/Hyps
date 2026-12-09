#!/hint/bash

# shellcheck source=../libs.sh
source "$SCRIPT_DIR/libs.sh"

# 需要检测的文件系统与展示名，新增文件系统时记得补下面的默认严重度
declare -gA FEAT_FS_DETECT_LABEL=(
    [ntfs]=NTFS
    [exfat]=exFAT
    [vfat]="FAT 文件系统"
)

# 各文件系统的代码默认严重度，取 die / warn / ignore
# 键为「检查类型.文件系统」，用户通过 force / quiet 覆盖
declare -gA FEAT_FS_DETECT_SEVERITY=(
    [prefix.ntfs]=die
    [prefix.exfat]=die
    [prefix.vfat]=die
    [game.ntfs]=warn
    [game.exfat]=warn
    [game.vfat]=warn
)

config_declare features.fs_detect.enabled bool --default true
config_declare features.fs_detect.force bool --default false --when features.fs_detect.enabled
config_declare features.fs_detect.quiet bool --default false --when features.fs_detect.enabled

feat_fs_detect_get_blkfs() {
    local path="$1"
    [ -n "$path" ] || return 1
    while [ ! -e "$path" ] && [ "$path" != "/" ]; do
        path_dirname "$path" path
    done

    local source_devs source_dev blkfs
    source_devs="$(findmnt -no SOURCE -T "$path")" || return 1
    [ -n "$source_devs" ] || return 1
    while IFS= read -r source_dev; do
        [ -n "$source_dev" ] || continue
        source_dev="${source_dev%%\[*}"   # /dev/sda1[/@] -> /dev/sda1
        source_dev="${source_dev%%,*}"    # /dev/sda1,/dev/sdb1 -> /dev/sda1
        blkfs="$(lsblk -no FSTYPE "$source_dev" 2>/dev/null)" || continue
        [ -n "$blkfs" ] || continue
        printf '%s\n' "$blkfs"
        return 0
    done <<< "$source_devs"
    return 1
}

# 代码默认严重度合并用户覆盖，得到最终动作: die / warn / ignore
feat_fs_detect_action() {
    local default_severity="$1"
    local action="$default_severity"
    if [ "$action" = die ] && config_is_true features.fs_detect.force; then
        action=warn
    fi
    if [ "$action" = warn ] && config_is_true features.fs_detect.quiet; then
        action=ignore
    fi
    printf '%s' "$action"
}

# 生成某检查项的提示文案: <类型> <展示名> <输出数组>
feat_fs_detect_messages() {
    local kind="$1" label="$2"
    local -n _messages="$3"
    case "$kind" in
        game)
            if [ "${GAME_FS[overlay_enabled]:-0}" = "1" ]; then
                _messages=(
                    "游戏运行时的写入目录（overlay upper）在 $label 上！"
                    "游戏对游戏目录的写入会落到该分区，可能在双系统时导致 $label 分区出现问题"
                    "推荐把 overlay.dir（或 overlay.upper）放到 ext4/btrfs，并将游戏本体所在的 $label 保持只读"
                )
            else
                _messages=(
                    "游戏正运行在 $label 上！这可能会导致游戏文件损坏或双系统时出现 Bug"
                    "推荐使用 Overlay，并将游戏本体所在的 $label 保持只读"
                )
            fi
            ;;
        prefix)
            _messages=(
                "Wine Prefix 在 $label 上！这很可能导致兼容层无法正常工作！"
                "推荐将其设置到其他文件系统上 (如 ext4 / btrfs)"
            )
            ;;
        *) die 1 fs-detect "未知的文件系统检测类型 '$kind'" ;;
    esac
}

# 按最终动作输出提示: <类型> <展示名> <默认严重度> <最终动作>
feat_fs_detect_report() {
    local kind="$1" label="$2" default_severity="$3" action="$4"
    local line hint
    local -a messages=()

    feat_fs_detect_messages "$kind" "$label" messages
    if [ "$action" = die ]; then
        for line in "${messages[@]}"; do
            log_error fs-detect "$line"
        done
        log_error fs-detect "要忽视这条错误强行运行，使用 'features.fs_detect.force = true'"
        die 1
    else
        if [ "$default_severity" = die ]; then
            hint="已按 features.fs_detect.force 降级为警告，继续运行"
        else
            hint="要抑制这条警告，使用 'features.fs_detect.quiet = true'"
        fi
        for line in "${messages[@]}"; do
            log_warn fs-detect "$line"
        done
        log_warn fs-detect "$hint"
    fi
}

# 命中关注的文件系统时按类型处理，其余返回 1
feat_fs_detect_apply() {
    local blkfs="$1" kind="$2"
    local label="${FEAT_FS_DETECT_LABEL[$blkfs]:-}"
    local default_severity="${FEAT_FS_DETECT_SEVERITY[$kind.$blkfs]:-}"
    local action
    [ -n "$label" ] || return 1
    [ -n "$default_severity" ] || return 1
    action="$(feat_fs_detect_action "$default_severity")"
    [ "$action" != ignore ] || return 0
    feat_fs_detect_report "$kind" "$label" "$default_severity" "$action"
}

feat_fs_detect_pre_start() {
    config_is_true features.fs_detect.enabled || return 0
    if ! command_exists findmnt || ! command_exists lsblk; then
        log_warn fs-detect "文件系统检测需要 findmnt 和 lsblk（util-linux），已跳过游戏目录和 Wine Prefix 检测"
        return 0
    fi

    local writable game_blkfs
    if [ "${GAME_FS[install_ok]:-0}" = "1" ]; then
        # 检测 writable：游戏实际会写入的文件系统
        # overlay 开启时是 upper，关闭时是安装目录
        if ! writable="$(game_fs_root writable)"; then
            log_debug fs-detect "无法获取游戏写入目录，跳过游戏文件系统检测"
        elif ! game_blkfs="$(feat_fs_detect_get_blkfs "$writable")"; then
            log_debug fs-detect "无法获取游戏写入目录所在的文件系统: '$writable'"
        else
            feat_fs_detect_apply "$game_blkfs" game \
                || log_debug fs-detect "游戏写入目录所在的文件系统: $game_blkfs"
        fi
    else
        log_debug fs-detect "install 视图不可用，跳过游戏目录检测"
    fi

    local prefix_dir="${GAME_FS[prefix]}" prefix_blkfs
    if prefix_blkfs="$(feat_fs_detect_get_blkfs "$prefix_dir")"; then
        feat_fs_detect_apply "$prefix_blkfs" prefix \
            || log_debug fs-detect "Wine Prefix 所在的文件系统: $prefix_blkfs"
    else
        log_debug fs-detect "无法获取 Wine Prefix 所在的文件系统: '$prefix_dir'"
    fi

    return 0
}

register_hook pre_start feat_fs_detect_pre_start
