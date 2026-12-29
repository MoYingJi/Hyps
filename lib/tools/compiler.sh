#!/hint/bash

[[ -n "${__TOOLS_COMPILER_SH_LOADED:-}" ]] && return 0
__TOOLS_COMPILER_SH_LOADED=1

# 用最小程序检查编译和链接，不运行产物。MinGW 链接器需要普通输出文件
_toolspec_probe_cc() (
    local chain="$1" source_code="$2" probe_dir
    shift 2
    probe_dir="$(mktemp -d)" || return 1
    trap 'rm -rf -- "$probe_dir"' EXIT
    if [[ "$chain" == mingw ]]; then
        source_code+=$'\n#include <windows.h>\nint wmain(void);\nint wmain(void) { return 0; }'
    fi
    source_code+=$'\nint main(void) { return 0; }'
    "$@" -x c - -o "$probe_dir/probe.exe" <<< "$source_code" && [[ -s "$probe_dir/probe.exe" ]]
)

# toolspec_select_cc <工具链> <配置数组名> <输出数组名> <头文件数组名> [编译和链接参数...]
# 只在构建或环境检查时调用，保留指纹里的 auto，避免缓存命中依赖编译器
toolspec_select_cc() {
    local chain="$1" candidate includes="" reason
    local -n _requested="$2" _selected="$3" _headers="$4"
    shift 4
    local -a candidates=() failures=()
    if (( ${#_headers[@]} )); then
        printf -v includes '#include <%s>\n' "${_headers[@]}"
    fi
    if [[ ${#_requested[@]} -ne 1 || ${_requested[0]:-} != auto ]]; then
        [[ -n "${_requested[0]:-}" ]] || { echo "编译器命令为空" >&2; return 1; }
        _toolspec_probe_cc "$chain" "$includes" "${_requested[@]}" "$@" || return 1
        _selected=("${_requested[@]}")
        return 0
    fi

    case "$chain" in
        host) candidates=(gcc clang cc) ;;
        mingw) candidates=(x86_64-w64-mingw32-gcc x86_64-w64-mingw32-clang) ;;
        *) echo "未知工具链: $chain" >&2; return 1 ;;
    esac
    for candidate in "${candidates[@]}"; do
        if ! type -P -- "$candidate" >/dev/null; then
            failures+=("$candidate 未安装")
        elif reason="$(_toolspec_probe_cc "$chain" "$includes" "$candidate" "$@" 2>&1)"; then
            _selected=("$candidate")
            return 0
        else
            failures+=("$candidate: ${reason:-未生成产物}")
        fi
    done
    printf '%s\n' "${failures[@]}" >&2
    return 1
}
