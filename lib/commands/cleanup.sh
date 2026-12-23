#!/usr/bin/bash

#shellcheck source=_cli.sh
source "$SCRIPT_DIR/commands/_cli.sh"

#shellcheck source=../modules.sh
source "$SCRIPT_DIR/modules.sh"
#shellcheck source=../utils/host_integrations.sh
source "$SCRIPT_DIR/utils/host_integrations.sh"

help_cleanup() {
    cli_usage "清理宿主集成" "<子命令>"
}

help_cleanup_host_integrations() {
    cli_usage "清理 Hyps 生成的桌面条目和 Vulkan 层清单" "[--dry-run]" "执行前需要确认。"
    cli_option --dry-run "仅预览待清理的文件"
}

_cleanup_host_integration_inspect() {
    local path="$1" matcher="$2"
    [[ ! -L "$path" ]] || return 1
    [[ -e "$path" ]] || return 3
    [[ -f "$path" ]] || return 1
    [[ -r "$path" ]] || return 2
    "$matcher" "$path"
}

_cleanup_host_integration_snapshot() {
    stat -c '%d:%i:%s:%y:%z' -- "$1"
}

_cleanup_host_integration_remove() {
    local path="$1" snapshot="$2" matcher="$3" refresh="$4" current status

    _cleanup_host_integration_inspect "$path" "$matcher"
    status=$?
    [ "$status" -ne 3 ] || return 0
    if [ "$status" -ne 0 ] || ! current="$(_cleanup_host_integration_snapshot "$path")" ||
        [[ "$current" != "$snapshot" ]]; then
        printf '跳过（确认后文件已变化或无法验证）：%s\n' "$path" >&2
        return 1
    fi

    rm -- "$path" || return 1
    printf '已删除：%s\n' "$path"
    if [[ -n "$refresh" ]]; then
        "$refresh"
    fi
}

command_cleanup_host_integrations() {
    local dry_run=0
    if [ "$#" -eq 1 ] && [[ "$1" == --dry-run ]]; then
        dry_run=1
    elif [ "$#" -ne 0 ]; then
        cli_usage_error cleanup host-integrations
        return
    fi

    hyps_load_modules || return $?

    local -a paths=() snapshots=()
    local i path snapshot status answer failed=0
    for i in "${!HOST_INTEGRATION_PATHS[@]}"; do
        path="$("${HOST_INTEGRATION_PATHS[$i]}")" || return 1
        if [[ "$path" != /* ]]; then
            printf '宿主集成路径应为绝对路径：%s\n' "$path" >&2
            return 1
        fi
        _cleanup_host_integration_inspect "$path" "${HOST_INTEGRATION_MATCHERS[$i]}"
        status=$?
        case "$status" in
            0)
                if snapshot="$(_cleanup_host_integration_snapshot "$path")"; then
                    paths[i]="$path"
                    snapshots[i]="$snapshot"
                    printf '将删除：%s\n' "$path"
                else
                    failed=1
                fi
                ;;
            1) printf '跳过（无法确认由 Hyps 生成）：%s\n' "$path" >&2 ;;
            3) ;;
            *)
                printf '无法完成归属检查：%s\n' "$path" >&2
                failed=1
                ;;
        esac
    done

    if [ "${#paths[@]}" -eq 0 ]; then
        printf '%s\n' "没有可清理的宿主集成文件"
        return "$failed"
    fi
    [ "$dry_run" -eq 0 ] || return "$failed"

    printf '%s' "删除以上宿主集成文件？[y/N] " >&2
    read -r answer || answer=""
    if [[ ! "$answer" =~ ^[Yy]$ ]]; then
        printf '%s\n' "已取消"
        return "$failed"
    fi

    for i in "${!paths[@]}"; do
        path="${paths[$i]}"
        if ! host_integration_with_lock "$path" _cleanup_host_integration_remove \
            "$path" "${snapshots[$i]}" "${HOST_INTEGRATION_MATCHERS[$i]}" "${HOST_INTEGRATION_REFRESHERS[$i]}"; then
            failed=1
        fi
    done
    return "$failed"
}
