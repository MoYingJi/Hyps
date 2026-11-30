#!/hint/bash

#shellcheck source=../libs.sh
source "$SCRIPT_DIR/libs.sh"

#shellcheck source=../shared/xwin_watch.sh
source "$SCRIPT_DIR/shared/xwin_watch.sh"

config_declare features.xwin_watch_kill.enabled bool --default false
config_declare features.xwin_watch_kill.sleep uint --default 5 --when features.xwin_watch_kill.enabled

feat_xwin_watch_kill_load_config() {
    config_is_true features.xwin_watch_kill.enabled || return 0

    # 目标进程来自 Launch Plan 记录的 LP_PID，无需配置进程名或 pgrep 参数
    config_validate features.xwin_watch_kill || return $?

    config_override features.xwin_watch.enabled true
    xwin_watch_on closed feat_xwin_watch_kill_on_closed
}

register_hook load_config feat_xwin_watch_kill_load_config 50 before:feat_xwin_watch_load_config

feat_xwin_watch_kill_on_closed() {
    local sleep
    config_read features.xwin_watch_kill.sleep sleep
    log_info xwin-watch-kill "等待 $sleep 秒后杀死进程"
    sleep "$sleep"

    # 只杀 launch plan 记录的进程及其子孙，不再按名称或 pgrep 猜测
    local -a targets=()
    launch_plan_process_collect targets
    if [[ "${#targets[@]}" -eq 0 ]]; then
        log_info xwin-watch-kill "没有找到要杀死的进程"
        return 0
    fi

    local entry pid starttime
    for entry in "${targets[@]}"; do
        pid="${entry%%$'\t'*}"
        starttime="${entry#*$'\t'}"
        if ! process_is_running "$pid" "$starttime"; then
            log_info xwin-watch-kill "进程已不存在: $pid"
            continue
        fi
        log_info xwin-watch-kill "正在杀死进程: $pid"
        if ! kill "$pid" 2>/dev/null; then
            if process_is_running "$pid" "$starttime"; then
                log_warn xwin-watch-kill "无法杀死进程: $pid"
            else
                log_info xwin-watch-kill "进程已不存在: $pid"
            fi
        fi
    done
}
