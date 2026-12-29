#!/hint/bash

[[ -n "${__UTILS_CACHE_SH_LOADED:-}" ]] && return 0
__UTILS_CACHE_SH_LOADED=1

#shellcheck source=../core/log.sh
source "$SCRIPT_DIR/core/log.sh"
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

# cache_matches <名称> <产物路径> <构建哈希> <允许的来源...>
# 调用方另行检查产物类型、权限等要求。旧版两列记录均来自本地构建
cache_matches() {
    local name="$1" output_file="$2" build_hash="$3"
    shift 3
    local record="$CACHE_DIR/checksums/$name.sha256sum"
    local cached_build cached_binary origin binary_hash allowed
    if [[ ! -f "$record" ]] || ! read -r cached_build cached_binary origin < "$record"; then
        log_debug utils "[$name] 无法读取缓存校验和"
        return 1
    fi
    if [[ "$build_hash" != "$cached_build" ]]; then
        log_debug utils "[$name] 构建输入已变化"
        return 1
    fi
    origin="${origin:-local}"
    for allowed in "$@"; do
        [[ "$origin" == "$allowed" ]] || continue
        if ! binary_hash="$(cache_binary_hash "$output_file")" || [[ "$binary_hash" != "$cached_binary" ]]; then
            log_debug utils "[$name] 产物校验失败"
            return 1
        fi
        log_debug utils "[$name] 构建输入和产物校验通过 ($origin)"
        return 0
    done
    log_debug utils "[$name] 缓存来源不符合要求 ($origin)"
    return 1
}

# cache_record <名称> <构建哈希> <产物哈希> <来源>
# 整行替换，避免写入中断留下可被当成旧版记录的前两列
cache_record() (
    local record="$CACHE_DIR/checksums/$1.sha256sum" tmp
    mkdir_parent "$record" || return 1
    tmp="$(mktemp -- "$record.XXXXXXXX")" || return 1
    trap 'rm -f -- "$tmp"' EXIT
    printf '%s %s %s\n' "$2" "$3" "$4" > "$tmp" && mv -fT -- "$tmp" "$record"
)

check_cache_and_compile() {
    local name="$1"
    local output_file="$2"
    local fingerprint_fn="$3"
    local verify_output_fn="$4"
    local compile_fn="$5"
    local log_level="${6:-INFO}"

    local build_hash binary_hash
    build_hash="$(cache_build_hash "$fingerprint_fn" "$output_file")" || die 1 utils "[$name] 计算构建哈希失败"

    if isy "$HYPS_FORCE_RECOMPILE"; then
        log "$log_level" utils "[$name] 强制重新编译 (HYPS_FORCE_RECOMPILE=1)"
    elif [ ! -e "$output_file" ]; then
        log_debug utils "[$name] 输出文件不存在"
    elif ! "$verify_output_fn" "$output_file"; then
        log_debug utils "[$name] 输出文件验证失败"
    elif cache_matches "$name" "$output_file" "$build_hash" local; then
        return 0
    fi

    log "$log_level" utils "[$name] 重新编译"
    mkdir_parent "$output_file" || die 1 utils "[$name] 无法创建输出目录"
    "$compile_fn" "$output_file" || die 1 utils "[$name] 编译失败"
    "$verify_output_fn" "$output_file" || die 1 utils "[$name] 编译后验证失败"

    binary_hash="$(cache_binary_hash "$output_file")" || die 1 utils "[$name] 计算产物哈希失败"
    cache_record "$name" "$build_hash" "$binary_hash" local || die 1 utils "[$name] 无法写入缓存校验和"
}
