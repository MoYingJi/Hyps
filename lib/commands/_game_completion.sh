#!/hint/bash

[[ -n "${__GAME_COMPLETION_SH_LOADED:-}" ]] && return 0
__GAME_COMPLETION_SH_LOADED=1

#shellcheck source=_cli.sh
source "$SCRIPT_DIR/commands/_cli.sh"
#shellcheck source=../utils/game_script.sh
source "$SCRIPT_DIR/utils/game_script.sh"

complete_emit_game() {
    local game="$1" kind="$2" label="" state
    game_name_valid "$game" || return 0
    game_script_display_name "$game" label
    if [[ "$kind" == example ]]; then
        state=未配置
        [[ ! -f "$CONFIG_DIR/games/$game.conf" ]] || state=已配置
        label="${label:+$label · }$state"
    fi
    complete_emit "$game" "$label" game
}

complete_games() {
    (( ${#COMPLETE_POSITIONALS[@]} == 0 )) && [[ "$COMPLETE_CURRENT" != -* ]] || return 0
    #shellcheck source=../config.sh
    source "$SCRIPT_DIR/config.sh" || return 1
    local scope="$1" filter="${2:-}" game
    load_bootstrap_config >/dev/null || return 1
    while IFS= read -r game; do
        [[ -z "$filter" ]] || "$filter" "$game" || continue
        complete_emit_game "$game" "$scope"
    done < <(game_names "$scope")
}
