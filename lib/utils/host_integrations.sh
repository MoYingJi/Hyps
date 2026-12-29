#!/hint/bash

[[ -n "${__UTILS_HOST_INTEGRATIONS_SH_LOADED:-}" ]] && return 0
__UTILS_HOST_INTEGRATIONS_SH_LOADED=1

#shellcheck source=command.sh
source "$SCRIPT_DIR/utils/command.sh"
#shellcheck source=path.sh
source "$SCRIPT_DIR/utils/path.sh"

declare -ga HOST_INTEGRATION_PATHS=()
declare -ga HOST_INTEGRATION_MATCHERS=()
declare -ga HOST_INTEGRATION_REFRESHERS=()

# 依次登记路径解析函数、归属检查函数和可选的删除后刷新函数
# 第二个参数指定的函数接收待检查的绝对路径
# 该函数返回 0 表示归属字段匹配，1 表示无法确认归属，2 表示校验失败
host_integration_declare() {
    HOST_INTEGRATION_PATHS+=("$1")
    HOST_INTEGRATION_MATCHERS+=("$2")
    HOST_INTEGRATION_REFRESHERS+=("${3:-}")
}

# 写入和删除共用目标父目录的锁，避免 Hyps 在复核和删除之间替换文件
# 子 shell 退出时关闭目录文件描述符并释放锁
host_integration_with_lock() (
    local path="$1" lock_fd
    shift
    require_commands host-integration "写入和清理宿主集成文件需要 flock（util-linux）" flock || return 1
    exec {lock_fd}<"${path%/*}" || return 1
    if ! flock -x "$lock_fd"; then
        log_error host-integration "无法锁定宿主集成目录：${path%/*}"
        return 1
    fi
    "$@"
)

# host_integration_ensure <路径> <更新后刷新函数或空串> <内容函数> [参数...]
host_integration_ensure() {
    local path="$1"
    shift
    mkdir_parent "$path" || return 1
    host_integration_with_lock "$path" _host_integration_write_locked "$path" "$@"
}

_host_integration_write_locked() (
    local path="$1" refresh="$2" temporary
    shift 2
    temporary="$(mktemp -- "${path}.XXXXXX")" || return 1
    trap 'rm -f -- "$temporary"' EXIT
    "$@" > "$temporary" || return 1
    if [[ -f "$path" && ! -L "$path" ]] && cmp -s -- "$temporary" "$path"; then
        return 0
    fi
    mv -fT -- "$temporary" "$path" || return 1
    [[ -z "$refresh" ]] || "$refresh"
)
