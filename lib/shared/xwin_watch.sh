#!/hint/bash

[[ -n "${__SHARED_XWIN_WATCH_SH_LOADED:-}" ]] && return 0
__SHARED_XWIN_WATCH_SH_LOADED=1

#shellcheck source=../config/access.sh
source "$SCRIPT_DIR/config/access.sh"
#shellcheck source=../core/lifecycle.sh
source "$SCRIPT_DIR/core/lifecycle.sh"
#shellcheck source=../core/log.sh
source "$SCRIPT_DIR/core/log.sh"
#shellcheck source=../utils/string.sh
source "$SCRIPT_DIR/utils/string.sh"
#shellcheck source=../utils/command.sh
source "$SCRIPT_DIR/utils/command.sh"
#shellcheck source=../utils/cache.sh
source "$SCRIPT_DIR/utils/cache.sh"
#shellcheck source=../utils/toolspec_build.sh
source "$SCRIPT_DIR/utils/toolspec_build.sh"
#shellcheck source=../utils/host_integrations.sh
source "$SCRIPT_DIR/utils/host_integrations.sh"

XWIN_WATCH_TOOL="$PROJECT_ROOT/tools/xwin-watch"
XWIN_WATCH_CMD=()

# poll 的超时以毫秒为单位，必须能放进有符号 32 位整数
_xwin_watch_validate_seconds() {
    (( ${#1} <= 7 && $1 <= 2147483 ))
}

config_declare features.xwin_watch.enabled bool --default false
config_declare features.xwin_watch.window_name string --required --when features.xwin_watch.enabled
config_declare features.xwin_watch.timeout uint --default 0 --when features.xwin_watch.enabled \
    --validate _xwin_watch_validate_seconds
config_declare features.xwin_watch.close_grace_period uint --default 5 --when features.xwin_watch.enabled \
    --validate _xwin_watch_validate_seconds \
    --description "窗口连续消失多少秒后确认关闭，期间重现则取消倒计时，0 表示立即确认"
# 后端开关: x11/wayland 可独立开启关闭 (默认 auto，按 pkg-config 自动检测)
config_declare features.xwin_watch.x11 enum --choices auto,true,false --default auto --when features.xwin_watch.enabled
config_declare features.xwin_watch.wayland enum --choices auto,true,false --default auto --when features.xwin_watch.enabled

feat_xwin_watch_load_config() {
    if ! config_is_true features.xwin_watch.enabled; then
        XWIN_WATCH_SKIPPED=1
        [ "${#XWIN_WATCH_CALLBACKS_EXISTS[@]}" -gt 0 ] ||
        [ "${#XWIN_WATCH_CALLBACKS_CLOSED[@]}" -gt 0 ] ||
        [ "${#XWIN_WATCH_CALLBACKS_FAILED[@]}" -gt 0 ] &&
            die 1 xwin-watch "xwin-watch 功能未启用，但已注册回调"
        return 0
    fi

    config_validate features.xwin_watch || return $?
    config_require features.xwin_watch.window_name

    register_hook pre_start feat_xwin_watch_prepare
}

register_hook load_config feat_xwin_watch_load_config

# KWin 只对声明了 org_kde_plasma_window_management 接口的客户端开放该协议
# 权限通过 .desktop 文件授予
# Exec 必须精确匹配客户端可执行文件的规范路径 且声明 X-KDE-Wayland-Interfaces
# 这里按 XWIN_WATCH_BIN 的实际路径生成并安装
feat_xwin_watch_kwin_permission_desktop() {
    local bin="$1"
    echo "[Desktop Entry]"
    echo "Type=Application"
    echo "Name=Hyps xwin-watch"
    echo "Exec=$bin"
    echo "X-KDE-Wayland-Interfaces=org_kde_plasma_window_management"
    echo "NoDisplay=true"
    echo "Terminal=false"
}

xwin_watch_kwin_desktop_path() {
    printf '%s\n' "${XDG_DATA_HOME:-$HOME/.local/share}/applications/hyps-xwin-watch.desktop"
}

xwin_watch_kwin_desktop_is_owned() {
    local path="$1"
    awk '
        { sub(/\r$/, "") }
        /^[[:blank:]]*\[/ {
            in_entry = /^[[:blank:]]*\[Desktop Entry\][[:blank:]]*$/
            if (in_entry) entry_count++
            next
        }
        !in_entry || /^[[:blank:]]*[#;]/ { next }
        {
            eq = index($0, "=")
            if (!eq) next
            key = substr($0, 1, eq - 1)
            gsub(/^[[:blank:]]+|[[:blank:]]+$/, "", key)
            if (key !~ /^(Name|Exec|X-KDE-Wayland-Interfaces)$/) next

            value = substr($0, eq + 1)
            gsub(/^[[:blank:]]+|[[:blank:]]+$/, "", value)
            if (key in fields) duplicate = 1
            fields[key] = value
        }
        END {
            exit !(entry_count == 1 && !duplicate &&
                index(fields["Name"], "Hyps") &&
                fields["Exec"] ~ /^\/.*\/bin\/xwin-watch$/ &&
                ("X-KDE-Wayland-Interfaces" in fields))
        }
    ' "$path"
    case "$?" in
        0) return 0 ;;
        1) return 1 ;;
        *) return 2 ;;
    esac
}

xwin_watch_refresh_desktop_cache() {
    command_exists kbuildsycoca6 && kbuildsycoca6 >/dev/null 2>&1 || true
}

host_integration_declare xwin_watch_kwin_desktop_path xwin_watch_kwin_desktop_is_owned xwin_watch_refresh_desktop_cache

# 后端开关解析: 输出 x11/wayland 是否启用 (true/false)
feat_xwin_watch_backend_enabled() {
    local backend="$1"
    local cfg
    config_read "features.xwin_watch.$backend" cfg
    if [[ "$cfg" == auto ]]; then
        toolspec_load "$XWIN_WATCH_TOOL"
        if toolspec_backend_available "$backend"; then
            echo true
        else
            echo false
        fi
    elif isy "$cfg"; then
        echo true
    else
        echo false
    fi
}

# 输出已启用的后端, 每行一个
feat_xwin_watch_enabled_backends() {
    toolspec_load "$XWIN_WATCH_TOOL"
    local backend
    for backend in "${TOOLSPEC_BACKENDS[@]}"; do
        isy "$(feat_xwin_watch_backend_enabled "$backend")" && echo "$backend"
    done
}

# 没有任何可用后端时逐个列出原因后退出
feat_xwin_watch_require_backend() {
    local -a backends=()
    mapfile -t backends < <(feat_xwin_watch_enabled_backends)
    [[ "${#backends[@]}" -gt 0 ]] && return 0

    toolspec_load "$XWIN_WATCH_TOOL"
    local backend cfg pkg hint="请将需要的 features.xwin_watch.<后端> 设为 auto 或 true"
    local msg="xwin-watch 没有可用的后端:"
    for backend in "${TOOLSPEC_BACKENDS[@]}"; do
        config_read "features.xwin_watch.$backend" cfg
        if [[ "$cfg" == auto ]]; then
            pkg="$(toolspec_backend_pkg "$backend")"
            if command_exists pkg-config; then
                msg+=$'\n'"  $backend: 未找到 pkg-config 模块 $pkg"
                hint="请安装至少一个 auto 后端所需的开发包"
            else
                msg+=$'\n'"  $backend: 自动检测模块 $pkg 需要 pkg-config"
                hint="请安装 pkg-config；若已确认后端的开发头文件和库可用，可将该后端设为 true"
            fi
        else
            msg+=$'\n'"  $backend: 已在配置中禁用 (features.xwin_watch.$backend=$cfg)"
        fi
    done
    die 1 xwin-watch "$msg"$'\n'"$hint"
}

feat_xwin_watch_all_source() {
    local output="$1"
    local -a backends=()
    mapfile -t backends < <(feat_xwin_watch_enabled_backends)

    toolspec_runtime_fingerprint "$XWIN_WATCH_TOOL" "${backends[@]}" || return 1
    command_exists kwin_wayland && feat_xwin_watch_kwin_permission_desktop "$output" || echo "kwin not found"
}

feat_xwin_watch_verify_output() {
    local output="$1" desktop_file
    [ -f "$output" ] || return 1
    [ -x "$output" ] || return 1
    if isy "$(feat_xwin_watch_backend_enabled wayland)" && command_exists kwin_wayland; then
        desktop_file="$(xwin_watch_kwin_desktop_path)"
        cmp -s -- <(feat_xwin_watch_kwin_permission_desktop "$output") "$desktop_file" || return 1
    fi
}
feat_xwin_watch_compile() {
    local output="$1" desktop_file

    feat_xwin_watch_require_backend
    local -a backends=()
    mapfile -t backends < <(feat_xwin_watch_enabled_backends)
    log_debug xwin-watch "启用后端: ${backends[*]}"

    if ! toolspec_runtime_build "$XWIN_WATCH_TOOL" "$output" "${backends[@]}"; then
        log_error xwin-watch "所选后端（${backends[*]}）需要对应的 X11 或 Wayland 客户端开发头文件和链接库"
        return 1
    fi
    ensure_executable "$output" "xwin-watch"

    if isy "$(feat_xwin_watch_backend_enabled wayland)" && command_exists kwin_wayland; then
        desktop_file="$(xwin_watch_kwin_desktop_path)"
        host_integration_write "$desktop_file" feat_xwin_watch_kwin_permission_desktop "$output" || return 1
        xwin_watch_refresh_desktop_cache
    fi
}


feat_xwin_watch_prepare() {
    local bin
    bin="$(cache_bin_path xwin-watch)"

    feat_xwin_watch_require_backend

    check_cache_and_compile "xwin-watch" \
        "$bin" \
        feat_xwin_watch_all_source \
        feat_xwin_watch_verify_output \
        feat_xwin_watch_compile

    local window_name xwin_timeout
    config_read features.xwin_watch.window_name window_name
    config_read features.xwin_watch.timeout xwin_timeout
    XWIN_WATCH_CMD+=("$bin")
    XWIN_WATCH_CMD+=("-w" "$window_name")
    XWIN_WATCH_CMD+=("-a" "$xwin_timeout")

    register_hook post_start feat_xwin_watch_post_start
}

feat_xwin_watch_post_start() {
    XWIN_WATCH_STARTED=1

    local callback_count=0
    callback_count=$((callback_count + ${#XWIN_WATCH_CALLBACKS_EXISTS[@]}))
    callback_count=$((callback_count + ${#XWIN_WATCH_CALLBACKS_CLOSED[@]}))
    callback_count=$((callback_count + ${#XWIN_WATCH_CALLBACKS_FAILED[@]}))
    if [ "$callback_count" -eq 0 ]; then
        log_debug xwin-watch "未注册任何回调，跳过启动 xwin-watch"
        return 0
    fi
    require_commands xwin-watch "创建窗口监控管道需要 mkfifo（coreutils）" mkfifo || return 1

    # 没有 closed 回调时无需常驻等待窗口关闭
    if [ "${#XWIN_WATCH_CALLBACKS_CLOSED[@]}" -gt 0 ]; then
        local close_grace_period
        config_read features.xwin_watch.close_grace_period close_grace_period
        XWIN_WATCH_CMD+=(-c -g "$close_grace_period")
    fi

    log_info xwin-watch "启动 xwin-watch 监控窗口: $(quote_args "${XWIN_WATCH_CMD[@]}")"
    XWIN_WATCH_FIFO="$(mktemp -u "$TEMP_DIR/xwin-watch-XXXXXX.fifo")" || return 1
    if ! mkfifo -- "$XWIN_WATCH_FIFO"; then
        log_error xwin-watch "无法创建窗口监控管道：'$XWIN_WATCH_FIFO'"
        return 1
    fi

    "${XWIN_WATCH_CMD[@]}" > "$XWIN_WATCH_FIFO" &
    XWIN_WATCH_PID="$!"

    feat_xwin_watch_dispatch_loop < "$XWIN_WATCH_FIFO" &
    XWIN_WATCH_DISPATCH_PID="$!"

    register_hook cleanup feat_xwin_watch_cleanup
}

feat_xwin_watch_dispatch_loop() {
    local event fn
    while IFS= read -r event; do
        local -n callback_list="XWIN_WATCH_CALLBACKS_${event^^}"
        for fn in "${callback_list[@]}"; do
            "$fn"
        done
    done
}

feat_xwin_watch_cleanup() {
    if [ -n "$XWIN_WATCH_PID" ]; then
        if kill -0 "$XWIN_WATCH_PID" 2>/dev/null; then
            log_debug xwin-watch "终止 xwin-watch 进程 PID: $XWIN_WATCH_PID"
            kill "$XWIN_WATCH_PID"
        else
            log_debug xwin-watch "终止 xwin-watch 进程 PID: $XWIN_WATCH_PID 不存在"
        fi
        wait "$XWIN_WATCH_PID" 2>/dev/null
    fi
    [ -n "$XWIN_WATCH_DISPATCH_PID" ] && wait "$XWIN_WATCH_DISPATCH_PID" 2>/dev/null
    [ -n "$XWIN_WATCH_FIFO" ] && rm -f "$XWIN_WATCH_FIFO"
    true
}



# 模块可能在加载函数内 source，回调列表必须在返回后仍然存在
declare -ga XWIN_WATCH_CALLBACKS_EXISTS
declare -ga XWIN_WATCH_CALLBACKS_CLOSED
declare -ga XWIN_WATCH_CALLBACKS_FAILED

xwin_watch_on() {
    local event="$1" # exists | closed | failed
    local fn="$2"
    local -n callback_list="XWIN_WATCH_CALLBACKS_${event^^}"

    if isy "$XWIN_WATCH_SKIPPED"; then
        die 1 xwin-watch "无法注册回调 '$fn'，xwin-watch 功能未启用"
    fi

    if isy "$XWIN_WATCH_STARTED"; then
        die 1 xwin-watch "无法注册回调 '$fn'，xwin-watch 已经启动"
    fi

    if declare -F "$fn" >/dev/null; then
        callback_list+=("$fn")
        log_debug xwin-watch "注册回调 '$fn' 到事件 '$event'"
    else
        log_warn xwin-watch "注册回调 '$fn' 失败，函数不存在"
    fi
}
