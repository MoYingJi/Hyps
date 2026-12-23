#!/usr/bin/bash

#shellcheck source=_cli.sh
source "$SCRIPT_DIR/commands/_cli.sh"

help_completion() {
    cli_usage "输出 Shell 补全脚本" "<bash|zsh|fish>"
}

command_completion() {
    if (( $# != 1 )); then
        cli_usage_error completion
        return
    fi
    # 绑定生成脚本的项目，按 Tab 时不执行当前目录下的同名文件
    local executable="$PROJECT_ROOT/hyps"
    case "$1" in
        bash|zsh)
            printf '__hyps_executable=%q\n' "$executable"
            ;;
        fish)
            executable="${executable//\\/\\\\}"
            executable="${executable//\'/\\\'}"
            printf "set -g __hyps_executable '%s'\n" "$executable"
            ;;
        *) cli_usage_error completion; return $? ;;
    esac
    cat "$PROJECT_ROOT/completions/hyps.$1"
}

complete_completion() {
    (( ! $# )) && [[ "$COMPLETE_CURRENT" != -* ]] || return 0
    complete_emit bash Bash shell
    complete_emit zsh Zsh shell
    complete_emit fish Fish shell
}
