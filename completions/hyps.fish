function __hyps_complete
    set -l words (commandline -opc)
    set -l current (commandline -ct)
    "$__hyps_executable" __complete $words[2..] "$current" 2>/dev/null | string replace -r '\t[^\t]+$' ''
end

complete -c hyps -f -a '(__hyps_complete)'
complete -c _Hyps -f -a '(__hyps_complete)'
