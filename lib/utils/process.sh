#!/hint/bash

[[ -n "${__UTILS_PROCESS_SH_LOADED:-}" ]] && return 0
__UTILS_PROCESS_SH_LOADED=1

# cmdline 中名称需作为路径末段或独立参数出现，避免前缀相同的其他进程被误匹配
_process_cmdline_has_exe() {
    local pid="$1" name="$2"
    local cmd escaped re

    [[ -r "/proc/$pid/cmdline" ]] || return 1
    cmd="$(tr '\0' ' ' < "/proc/$pid/cmdline")"
    escaped="${name//./\\.}"
    re="(^|[/\\\\\" ])${escaped}([\" ]|\$)"
    [[ "$cmd" =~ $re ]]
}

# 判断指定 PID 的进程名是否与 name 匹配
# 短名比对 comm，长名（内核截断到 15 字节）再核对 cmdline
process_matches_name() {
    local pid="$1" name="$2" comm
    local comm_max=15

    [[ -r "/proc/$pid/comm" ]] || return 1
    { IFS= read -r comm < "/proc/$pid/comm"; } 2>/dev/null || return 1

    if [[ "${#name}" -le "$comm_max" ]]; then
        [[ "$comm" == "$name" ]]
        return
    fi

    [[ "$comm" == "${name:0:comm_max}" ]] || return 1
    _process_cmdline_has_exe "$pid" "$name"
}

# 读取进程启动时间（/proc/<pid>/stat 第 22 个字段），用于身份校验和选择最新进程
process_starttime() {
    local stat
    local -a fields

    IFS= read -r stat < "/proc/$1/stat" 2>/dev/null || { echo 0; return; }
    # comm 可能含空格和括号，去掉 "pid (comm) " 前缀后字段才能对齐
    stat="${stat##*) }"
    read -ra fields <<< "$stat"
    echo "${fields[19]:-0}"
}

# PID 可能复用，需要同时校验启动时间
# 僵尸进程已释放文件系统资源
process_is_running() {
    local pid="$1" expected_starttime="${2:-}" stat
    local -a fields

    [[ "$pid" =~ ^[1-9][0-9]*$ ]] || return 1
    { IFS= read -r stat < "/proc/$pid/stat"; } 2>/dev/null || return 1
    stat="${stat##*) }"
    read -ra fields <<< "$stat"
    [[ "${fields[0]}" != Z && "${fields[0]}" != X ]] || return 1
    [[ -z "$expected_starttime" || "${fields[19]}" = "$expected_starttime" ]]
}
