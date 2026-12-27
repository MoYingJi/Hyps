#!/hint/bash

[[ -n "${__UTILS_FS_SH_LOADED:-}" ]] && return 0
__UTILS_FS_SH_LOADED=1

#shellcheck source=../core/log.sh
source "$SCRIPT_DIR/core/log.sh"
#shellcheck source=path.sh
source "$SCRIPT_DIR/utils/path.sh"

# load_config 等阶段只登记目录，由 prepare 阶段的 flush_pending_mkdirs 统一创建
declare -ga PENDING_MKDIRS=()

defer_mkdir() {
    PENDING_MKDIRS+=("$1")
}

flush_pending_mkdirs() {
    local dir
    for dir in "${PENDING_MKDIRS[@]}"; do
        mkdir_if_missing "$dir" || die 1 utils "无法创建目录: '$dir'"
    done
}

# 临时文件后缀；上次运行被打断时可能遗留 "$dst$FILE_ATOMIC_TMP_SUFFIX"
FILE_ATOMIC_TMP_SUFFIX=".hyps-tmp"

# 先复制到同目录的临时文件，再 mv 覆盖，替换是原子的；失败时不留下半个文件
file_replace_atomic() {
    local src="$1"
    local dst="$2"
    local tmp="$dst$FILE_ATOMIC_TMP_SUFFIX"

    if [ -e "$tmp" ]; then
        log_warn "发现上次遗留的临时文件，已删除: '$tmp'"
        rm -f "$tmp" || return 1
    fi

    if ! cp "$src" "$tmp" || ! mv -f "$tmp" "$dst"; then
        rm -f "$tmp"
        return 1
    fi
}

# 把 src 内的条目移动到 dst，存在同名条目时不做任何移动并返回 1
# 同名目录不递归合并，避免在目标里套出同名层
move_dir_contents() {
    local src="$1"
    local dst="$2"
    local entry name
    local -a entries=()

    shopt -s dotglob nullglob
    entries=("$src"/*)
    shopt -u dotglob nullglob
    [ "${#entries[@]}" -gt 0 ] || return 0

    for entry in "${entries[@]}"; do
        name="${entry##*/}"
        if [ -e "$dst/$name" ] || [ -L "$dst/$name" ]; then
            log_warn "无法移动 '$entry': '$dst/$name' 已存在"
            return 1
        fi
    done

    if ! mv -- "${entries[@]}" "$dst"/; then
        log_warn "无法移动 '$src' 中的内容到 '$dst'"
        return 1
    fi
}

try_link_dir() {
    local src="$1"
    local dst="$2"

    log_info "尝试创建链接: '$dst' -> '$src'"

    if [ ! -d "$src" ]; then
        if [ -e "$src" ]; then
            log_warn "源目录 '$src' 不是目录，无法创建链接"
            return 1
        else
            mkdir -p "$src"
        fi
    fi

    if [ -L "$dst" ]; then
        if [ "$(readlink -f "$dst")" = "$(readlink -f "$src")" ]; then
            return 0
        else
            log_warn "'$dst' -> '$(readlink -f "$dst")' 已存在，指向错误的目标"
            log_warn "'$dst' -> '$src' 修复到期望的目标"
            ln -sfn "$src" "$dst" || log_warn "无法修复 '$dst' 的链接"
            return 0
        fi
    fi

    if [ -d "$dst" ] && [ ! -L "$dst" ]; then
        if [ "$(ls -A "$dst")" ]; then
            move_dir_contents "$dst" "$src" || return 1
        fi

        if ! rmdir -- "$dst"; then
            log_warn "无法删除目录 '$dst'"
            return 1
        fi
    fi

    mkdir_parent "$dst" || return 1
    if ! ln -sn "$src" "$dst"; then
        log_warn "无法创建链接 '$dst' -> '$src'"
        return 1
    fi
}

# 输出目录占用的磁盘字节数，目录不存在时输出 0
# 不跨文件系统，避免把挂载点内容算进来
path_size() {
    local path="$1"
    local bytes

    [ -n "$path" ] && [ "$path" != "/" ] && [ -d "$path" ] || {
        printf '0\n'
        return 0
    }

    bytes="$(du -s --block-size=1 --one-file-system -- "$path" 2>/dev/null | cut -f1)"
    printf '%s\n' "${bytes:-0}"
}

# 路径展示缩写：家目录替换为 ~，超过最大长度时保留首尾并中间省略
# 用法: path_shorten <路径> [最大字符数]
path_shorten() {
    local path="$1"
    local max="${2:-0}"
    local home="${HOME:-}"

    if [ -n "$home" ]; then
        case "$path" in
            "$home") path="~" ;;
            "$home"/*) path="~${path#"$home"}" ;;
        esac
    fi

    # max 太小时省略号本身就占满，退化成只显示省略号
    if [ "$max" -gt 0 ] && [ "${#path}" -gt "$max" ]; then
        local keep=$(( (max - 1) / 2 ))
        if [ "$keep" -gt 0 ]; then
            path="${path:0:keep}…${path: -keep}"
        else
            path="…"
        fi
    fi

    printf '%s\n' "$path"
}
