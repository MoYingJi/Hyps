#!/hint/bash

# 运行时和独立的工具构建脚本共用，不依赖配置与日志
[[ -n "${__UTILS_PATH_SH_LOADED:-}" ]] && return 0
__UTILS_PATH_SH_LOADED=1

path_dirname() {
    local _path="$1"
    local -n _dir_out="$2"

    while [[ "$_path" == */ && "$_path" != "/" ]]; do
        _path="${_path%/}"
    done

    local _dir="${_path%/*}"
    [[ "$_dir" == "$_path" ]] && _dir="."
    [[ -z "$_dir" ]] && _dir="/"
    while [[ "$_dir" == */ && "$_dir" != "/" ]]; do
        _dir="${_dir%/}"
    done
    # shellcheck disable=SC2034 # nameref 输出参数
    _dir_out="$_dir"
}

path_basename() {
    local _path="$1"
    local -n _base_out="$2"

    while [[ "$_path" == */ && "$_path" != "/" ]]; do
        _path="${_path%/}"
    done
    # shellcheck disable=SC2034 # nameref 输出参数
    _base_out="${_path##*/}"
    [[ "$_path" != / ]] || _base_out=/
}

# 目录都已存在时不启动外部命令，缺失时一次创建所有目录
mkdir_if_missing() {
    local dir
    (( $# )) || return 1
    for dir in "$@"; do
        if [[ ! -d "$dir" ]]; then
            mkdir -p -- "$@"
            return
        fi
    done
}

# 接收文件路径，只创建父目录
mkdir_parent() {
    local parent
    path_dirname "$1" parent
    mkdir_if_missing "$parent"
}
