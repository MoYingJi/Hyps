#!/hint/bash

#shellcheck source=../libs.sh
source "$SCRIPT_DIR/libs.sh"

config_declare features.pfx_link bool --default false

feat_pfx_link_prepare() {
    config_is_true features.pfx_link || return 0

    local prefix
    config_read game.prefix prefix

    if [ ! -d "$prefix" ]; then
        [ -e "$prefix" ] && die 1 pfx-link "游戏前缀路径 '$prefix' 已存在，但不是目录"
        mkdir -p "$prefix" || die 1 pfx-link "无法创建游戏前缀目录 '$prefix'"
    fi

    if [ -L "$prefix/pfx" ]; then
        if [ "$(readlink -f "$prefix/pfx")" = "$(readlink -f "$prefix")" ]; then
            log_debug pfx-link "'$prefix/pfx' 已存在，指向正确的目标"
            return 0
        else
            die 1 pfx-link "'$prefix/pfx' 已存在，指向错误的目标"
        fi
    fi

    if [ -e "$prefix/pfx" ] && [ ! -d "$prefix/pfx" ]; then
        die 1 pfx-link "'$prefix/pfx' 已存在，但不是目录"
    fi

    if [ -d "$prefix/pfx" ]; then
        if [ -d "$prefix/dosdevices" ] && [ -d "$prefix/pfx/dosdevices" ]; then
            die 1 pfx-link "'$prefix' 和 '$prefix/pfx' 处都存在 Wine 前缀，无法创建链接"
        fi

        if [ -d "$prefix/pfx/dosdevices" ]; then
            log_warn pfx-link "'$prefix/pfx' 是一个 Wine 前缀，移动其内容到 '$prefix' 并创建链接"
            move_dir_contents "$prefix/pfx" "$prefix" || die 1 pfx-link "无法移动 '$prefix/pfx' 中的内容到 '$prefix'"
            rmdir -- "$prefix/pfx" || die 1 pfx-link "无法删除移动后的 '$prefix/pfx'"
            ln -s . "$prefix/pfx" || die 1 pfx-link "无法创建前缀链接 '$prefix/pfx'"
            return 0
        fi

        log_warn pfx-link "'$prefix/pfx' 已存在，备份它到 '$prefix/pfx.bak' 并创建链接"
        mv -- "$prefix/pfx" "$prefix/pfx.bak" || die 1 pfx-link "无法备份 '$prefix/pfx' 到 '$prefix/pfx.bak'"
        ln -s . "$prefix/pfx" || die 1 pfx-link "无法创建前缀链接 '$prefix/pfx'"
        return 0
    fi

    ln -s . "$prefix/pfx" || die 1 pfx-link "无法创建前缀链接 '$prefix/pfx'"
}

register_hook prepare feat_pfx_link_prepare 10
