# shellcheck shell=bash
__hyps_complete() {
    local current="${2-${COMP_WORDS[COMP_CWORD]}}" value rest
    COMPREPLY=()
    # shellcheck disable=SC2154 # 路径由 hyps completion 写入
    while IFS=$'\t' read -r value rest; do
        [[ "$value" != "$current"* ]] || COMPREPLY+=("$value")
    done < <("$__hyps_executable" __complete "${COMP_WORDS[@]:1:COMP_CWORD-1}" "$current" 2>/dev/null)
}

complete -F __hyps_complete hyps _Hyps
