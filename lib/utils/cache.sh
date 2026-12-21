#!/hint/bash

[[ -n "${__UTILS_CACHE_SH_LOADED:-}" ]] && return 0
__UTILS_CACHE_SH_LOADED=1

#shellcheck source=string.sh
source "$SCRIPT_DIR/utils/string.sh"
#shellcheck source=path.sh
source "$SCRIPT_DIR/utils/path.sh"

# 编译产物统一放在 $CACHE_DIR/bin 下
cache_bin_path() {
    echo "$CACHE_DIR/bin/$1"
}

# cache_build_hash <指纹函数> [参数...]
# 指纹可能还包含本机集成配置，生成失败时不能缓存部分输入的摘要
cache_build_hash() (
    set -o pipefail
    local digest
    digest="$("$@" | sha256sum)" || return 1
    printf '%s\n' "${digest%% *}"
)

# 只校验产物内容，文件名和权限不参与
cache_binary_hash() {
    local digest
    digest="$(sha256sum < "$1")" || return 1
    printf '%s\n' "${digest%% *}"
}

check_cache_and_compile() {
    local name="$1"
    local output_file="$2"
    local fingerprint_fn="$3"
    local verify_output_fn="$4"
    local compile_fn="$5"
    local log_level="${6:-INFO}"

    local sha256sum_dir="$CACHE_DIR/checksums"
    mkdir_if_missing "$sha256sum_dir" || die 1 utils "[$name] 无法创建校验和目录"
    local sha256sum_file="$sha256sum_dir/${name}.sha256sum"
    local build_hash binary_hash cached_build cached_binary
    build_hash="$(cache_build_hash "$fingerprint_fn" "$output_file")" || die 1 utils "[$name] 计算构建哈希失败"

    if isy "$HYPS_FORCE_RECOMPILE"; then
        log "$log_level" utils "[$name] 强制重新编译 (HYPS_FORCE_RECOMPILE=1)"
    elif [ ! -e "$output_file" ]; then
        log_debug utils "[$name] 输出文件不存在"
    elif ! "$verify_output_fn" "$output_file"; then
        log_debug utils "[$name] 输出文件验证失败"
    elif [[ ! -f "$sha256sum_file" ]] || ! read -r cached_build cached_binary < "$sha256sum_file"; then
        log_debug utils "[$name] 无法读取缓存校验和"
    elif [[ "$build_hash" != "$cached_build" ]]; then
        log_debug utils "[$name] 构建输入已变化"
    elif ! binary_hash="$(cache_binary_hash "$output_file")" || [[ "$binary_hash" != "$cached_binary" ]]; then
        log_debug utils "[$name] 产物校验失败"
    else
        log_debug utils "[$name] 构建输入和产物校验通过"
        return 0
    fi

    log "$log_level" utils "[$name] 重新编译"
    mkdir_parent "$output_file" || die 1 utils "[$name] 无法创建输出目录"
    "$compile_fn" "$output_file" || die 1 utils "[$name] 编译失败"
    "$verify_output_fn" "$output_file" || die 1 utils "[$name] 编译后验证失败"

    binary_hash="$(cache_binary_hash "$output_file")" || die 1 utils "[$name] 计算产物哈希失败"
    printf '%s %s\n' "$build_hash" "$binary_hash" > "$sha256sum_file" || die 1 utils "[$name] 无法写入缓存校验和"
}
