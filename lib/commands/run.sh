#!/usr/bin/bash

#shellcheck source=_cli.sh
source "$SCRIPT_DIR/commands/_cli.sh"
#shellcheck source=_game_completion.sh
source "$SCRIPT_DIR/commands/_game_completion.sh"

help_run() {
    cli_usage "启动游戏" "<游戏名>" "使用 games/<游戏名>.conf 启动游戏"
}

command_run() {
    if [ "$#" -ne 1 ]; then
        cli_usage_error run
        return
    fi

    #shellcheck source=../utils/game_script.sh
    source "$SCRIPT_DIR/utils/game_script.sh" || return $?
    game_name_valid "$1" || { printf '无效的游戏名: %s\n' "$1" >&2; return 2; }
    GAME_NAME="$1"
    #shellcheck source=../common.sh
    source "$SCRIPT_DIR/common.sh" || return $?
    hyps_main
}

complete_run() {
    complete_games configured
}
