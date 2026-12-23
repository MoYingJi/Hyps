#!/usr/bin/bash

#shellcheck source=_cli.sh
source "$SCRIPT_DIR/commands/_cli.sh"
#shellcheck source=_game_completion.sh
source "$SCRIPT_DIR/commands/_game_completion.sh"

#shellcheck source=../modules.sh
source "$SCRIPT_DIR/modules.sh"

#shellcheck source=../init/check.sh
source "$SCRIPT_DIR/init/check.sh"

#shellcheck source=../init/setup.sh
source "$SCRIPT_DIR/init/setup.sh"

INIT_GLOBAL_LOADED=0

help_init() {
    cli_usage "初始化配置和检查环境" "[选项] [游戏名]" "不指定游戏时交互选择。"
    cli_option --check "只检查环境，等同于 init check"
    cli_option --list "列出游戏示例，等同于 init list"
    cli_option --no-game "初始化基础配置，跳过游戏选择"
    cli_option --force "覆盖已有游戏配置前先备份" -f
    cli_example "./hyps init"
    cli_example "./hyps init endfield"
    cli_example "./hyps init --check"
}

help_init_check() {
    cli_usage "仅检查环境，不写入配置"
}

help_init_list() {
    cli_usage "列出游戏示例和配置状态"
}

help_init_config() {
    cli_usage "只初始化基础配置"
}

help_init_game() {
    cli_usage "初始化基础配置和指定游戏" "<游戏名> [--force]"
    cli_option --force "覆盖已有游戏配置前先备份" -f
    cli_example "./hyps init game endfield"
}

_init_load_global_config() {
    [[ "$INIT_GLOBAL_LOADED" -eq 1 ]] && return 0
    hyps_load_modules || return $?
    load_global_config || return $?
    INIT_GLOBAL_LOADED=1
}

_init_run_check() {
    init_check_all
    init_check_report
    init_check_ok
}

_init_print_manual_hint() {
    printf '\n  下一步:\n'
    printf '    1. ./hyps init <游戏名>    # 复制示例配置\n'
    printf '    2. 编辑 %s/games/<游戏名>.conf\n' "$CONFIG_DIR"
    printf '        修改 game.exe 与 runner.name\n'
    printf '    3. ./hyps run <游戏名>     # 启动游戏\n'
}

command_init() {
    [[ "$UID" -ne 0 ]] || die 1 init "请以普通用户运行，不要使用 root"

    local do_check=0 do_list=0 no_game=0 force=0
    local game=""

    while [[ "$#" -gt 0 ]]; do
        case "$1" in
            --check)    do_check=1 ;;
            --list)     do_list=1 ;;
            --no-game)  no_game=1 ;;
            --force|-f) force=1 ;;
            -*)         die 2 init "未知选项: '$1'（使用 -h 查看用法）" ;;
            *)
                [[ -z "$game" ]] || die 2 init "一次只能指定一个游戏名（多余: '$1'）"
                game_name_valid "$1" || die 2 init "无效的游戏名 '$1'"
                game="$1"
                ;;
        esac
        shift
    done

    if (( do_check + do_list + no_game > 1 )); then
        die 2 init "--check、--list、--no-game 只能选一个"
    fi
    if (( do_check || do_list || no_game )) && [[ -n "$game" || "$force" == 1 ]]; then
        die 2 init "--check、--list、--no-game 不能与游戏名或 --force 一起使用"
    fi

    _init_load_global_config || return $?

    if [[ "$do_list" -eq 1 ]]; then
        command_init_list "$@"
        return
    fi
    if [[ "$do_check" -eq 1 ]]; then
        _init_run_check
        return
    fi

    _init_run_check
    local check_status=$?
    if [[ "$check_status" -ne 0 ]]; then
        printf '\n%s\n' "$(style_quote red "存在必需项缺失，配置仍会生成，但请先处理 [✗] 项")"
    fi

    init_setup_all

    if [[ -n "$game" ]]; then
        init_setup_game "$game" "$force"
    elif [[ "$no_game" -eq 1 ]]; then
        printf '\n  已跳过游戏配置（--no-game）\n'
        _init_print_manual_hint
    elif [[ -t 0 ]]; then
        _init_select_games "$force"
    else
        printf '\n  非交互环境：使用 ./hyps init <游戏名> 复制对应的示例配置\n'
        _init_print_manual_hint
    fi

    printf '\n%s\n' "$(style_quote bold "[Hyps] 完成")"
    printf '  配置目录: %s\n' "$CONFIG_DIR"
    printf '  查看状态: ./hyps game list\n'

    return "$check_status"
}

command_init_check() {
    [[ "$#" -eq 0 ]] || die 2 init "init check 不接受参数"

    _init_load_global_config || return $?
    _init_run_check
}

command_init_list() {
    [[ "$#" -eq 0 ]] || die 2 init "init list 不接受参数"

    _init_load_global_config || return $?

    local -a games=()
    mapfile -t games < <(init_list_example_games)
    if [[ "${#games[@]}" -eq 0 ]]; then
        die 1 init "没有找到任何示例配置（games.examples）"
    fi

    local slug state launcher
    {
        printf '游戏\t配置状态\t启动脚本\t名称\n'
        for slug in "${games[@]}"; do
            state="$(init_game_config_state "$slug")"
            if launcher="$(init_find_launcher_script "$slug")"; then
                launcher="$(_init_short_path "$launcher")"
            else
                launcher="-"
            fi
            printf '%s\t%s\t%s\t%s\n' "$slug" "$state" "$launcher" "$(init_game_label "$slug")"
        done
    } | print_table
}

command_init_config() {
    [[ "$#" -eq 0 ]] || die 2 init "init config 不接受参数"

    _init_load_global_config || return $?
    init_setup_all
}

command_init_game() {
    local force=0
    local game=""

    while [[ "$#" -gt 0 ]]; do
        case "$1" in
            --force|-f) force=1 ;;
            -*)         die 2 init "未知选项: '$1'" ;;
            *)
                [[ -z "$game" ]] || die 2 init "一次只能指定一个游戏名（多余: '$1'）"
                game_name_valid "$1" || die 2 init "无效的游戏名 '$1'"
                game="$1"
                ;;
        esac
        shift
    done

    [[ -n "$game" ]] || die 2 init "用法: init game <游戏名> [--force]"

    _init_load_global_config || return $?
    init_setup_all
    init_setup_game "$game" "$force"
}

_init_select_games() {
    local force="$1"
    local -a games=()
    mapfile -t games < <(init_list_example_games)

    if [[ "${#games[@]}" -eq 0 ]]; then
        printf '\n  没有找到任何示例配置（games.examples），仓库可能不完整\n'
        return 0
    fi

    printf '\n可选游戏:\n'
    local i slug state
    for i in "${!games[@]}"; do
        slug="${games[$i]}"
        state="$(init_game_config_state "$slug")"
        printf '  %2d) %-14s %s（%s）\n' "$(( i + 1 ))" "$slug" "$(init_game_label "$slug")" "$state"
    done

    local line
    printf '\n选择要初始化的游戏（编号或名称，空格分隔；回车跳过）: '
    if ! IFS= read -r line; then
        printf '\n'
        return 0
    fi
    [[ -z "$line" ]] && return 0

    local choice idx
    for choice in $line; do
        if [[ "$choice" =~ ^[0-9]+$ ]]; then
            idx=$(( choice - 1 ))
            if [[ "$idx" -lt 0 || "$idx" -ge "${#games[@]}" ]]; then
                printf '  [警告] 无效编号: %s\n' "$choice"
                continue
            fi
            slug="${games[$idx]}"
        else
            if ! grep -Fxq -- "$choice" < <(printf '%s\n' "${games[@]}"); then
                printf '  [警告] 未知游戏: %s\n' "$choice"
                continue
            fi
            slug="$choice"
        fi
        init_setup_game "$slug" "$force"
    done
}

complete_init() {
    if complete_has --check --list --no-game; then
        complete_hide --check --list --no-game --force
        return 0
    fi
    if (( ${#COMPLETE_POSITIONALS[@]} )) || complete_has --force; then
        complete_hide --check --list --no-game
    fi
    complete_init_game
}

complete_init_game() {
    (( ${#COMPLETE_POSITIONALS[@]} == 0 )) && [[ "$COMPLETE_CURRENT" != -* ]] || return 0
    load_bootstrap_config >/dev/null || return 1
    local game
    while IFS= read -r game; do
        complete_emit_game "$game" example
    done < <(init_list_example_games)
}
