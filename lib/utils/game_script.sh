#!/hint/bash

[[ -n "${__UTILS_GAME_SCRIPT_SH_LOADED:-}" ]] && return 0
__UTILS_GAME_SCRIPT_SH_LOADED=1

game_name_valid() {
    local LC_ALL=C
    # test 的字符串比较不受 nocasematch 影响
    [ "$1" = "${1,,}" ] && [[ "$1" =~ ^[a-z][a-z0-9-]*$ ]]
}

# 已配置游戏是启动候选，查询声明和完整列表时再加入未配置的内置游戏
game_names() {
    local scope="$1" file name
    for file in "$CONFIG_DIR"/games/*.conf; do
        [[ -f "$file" ]] || continue
        name="${file##*/}"
        name="${name%.conf}"
        game_name_valid "$name" || continue
        printf '%s\n' "$name"
    done
    [[ "$scope" == all ]] || return 0
    for file in "$SCRIPT_DIR"/games/*.sh; do
        [[ -f "$file" ]] || continue
        name="${file##*/}"
        name="${name%.sh}"
        game_name_valid "$name" || continue
        [[ ! -f "$CONFIG_DIR/games/$name.conf" ]] || continue
        printf '%s\n' "$name"
    done
}

# 只读游戏实现中的显示名字面量，避免为枚举候选逐个加载游戏
game_script_display_name() {
    local -n display_out="$2"
    local impl="$SCRIPT_DIR/games/$1.sh" line
    display_out=""
    game_name_valid "$1" && [[ -f "$impl" ]] || return 0
    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ "$line" == 'GAME_DISPLAY_NAME="'*'"' ]]; then
            line="${line#*\"}"
            #shellcheck disable=SC2034 # nameref 输出参数
            display_out="${line%\"}"
            break
        fi
    done < "$impl"
}

game_script_name() {
    local -n gsn_out="$2"
    local gsn_line
    gsn_out=""
    while IFS= read -r gsn_line || [[ -n $gsn_line ]]; do
        if [[ $gsn_line == 'GAME_NAME="'*'"' ]]; then
            gsn_line="${gsn_line#GAME_NAME=\"}"
            gsn_line="${gsn_line%\"}"
            game_name_valid "$gsn_line" || return 1
            #shellcheck disable=SC2034 # nameref 输出参数
            gsn_out="$gsn_line"
            return 0
        fi
    done < "$1"
    return 1
}

# 当前游戏实现的显示名，未设置或为空时回退到 GAME_NAME
game_meta_display_name() {
    local name="${GAME_DISPLAY_NAME:-}"

    if [ -z "$name" ]; then
        [ -n "${GAME_NAME:-}" ] || {
            log_error game-meta "GAME_NAME 为空，无法确定游戏显示名"
            return 1
        }
        log_debug game-meta "GAME_DISPLAY_NAME 未设置或为空，回退到 GAME_NAME: '$GAME_NAME'"
        name="$GAME_NAME"
    fi

    printf '%s\n' "$name"
}

# 当前游戏实现的路径友好名，未设置或为空时回退到 GAME_NAME
game_meta_path_name() {
    local name="${GAME_PATH_NAME:-}"

    if [ -z "$name" ]; then
        [ -n "${GAME_NAME:-}" ] || {
            log_error game-meta "GAME_NAME 为空，无法确定游戏路径名"
            return 1
        }
        log_debug game-meta "GAME_PATH_NAME 未设置或为空，回退到 GAME_NAME: '$GAME_NAME'"
        name="$GAME_NAME"
    fi

    case "$name" in
        . | ..)
            log_error game-meta "非法游戏路径名: '$name'"
            return 1
            ;;
    esac
    if [[ ! "$name" =~ ^[A-Za-z0-9._-]+$ ]]; then
        log_error game-meta "游戏路径名只能包含字母、数字、点、下划线和连字符: '$name'"
        return 1
    fi

    printf '%s\n' "$name"
}
