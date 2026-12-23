__hyps_complete() {
    local -a subcommands games flags values
    local line value description item
    local ret=1
    while IFS= read -r line; do
        value=${line%%$'\t'*}
        description=${line#*$'\t'}
        description=${description%$'\t'*}
        item="$value:$description"
        case ${line##*$'\t'} in
            command) subcommands+=("$item") ;;
            game) games+=("$item") ;;
            option) flags+=("$item") ;;
            *) values+=("$item") ;;
        esac
    done < <("$__hyps_executable" __complete "${(@)words[2,CURRENT-1]}" "$PREFIX" 2>/dev/null)

    (( $#subcommands )) && _describe -t commands '子命令' subcommands && ret=0
    (( $#games )) && _describe -t games '游戏' games && ret=0
    (( $#flags )) && _describe -O '选项' flags && ret=0
    (( $#values )) && _describe -t values '参数' values && ret=0
    return $ret
}

compdef __hyps_complete hyps _Hyps
