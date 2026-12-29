#!/usr/bin/bash

# 生成 compile_commands.json
# 只用于 clangd, 不参与实际构建
# 为了让编辑器结果稳定可预测, 不读取 compile.* 配置或 HYPS_* / CC / CFLAGS 环境变量
# 编译器按 ToolSpec 的工具链固定, flags 固定为 -Wall -Wextra

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

TEMP="$(mktemp --suffix=.jsonl)"
OUTPUT="${2:-$ROOT/compile_commands.json}"

# 固定编译器与基础 flags, 不跟随用户构建配置
# shellcheck disable=SC2034 # 通过 resolve_cc 与 toolspec_resolve 的 nameref 读取
DB_CC=(gcc)
# shellcheck disable=SC2034
DB_MINGW_CC=(x86_64-w64-mingw32-gcc)
# shellcheck disable=SC2034
DB_CFLAGS=(-Wall -Wextra)

command -v jq >/dev/null 2>&1 || { echo "jq 未安装" >&2; exit 1; }

true > "$TEMP" || { echo "创建或清空临时文件失败: $TEMP" >&2; exit 1; }

cleanup() {
    rm -f "$TEMP"
}

trap cleanup EXIT

resolve_cc() {
    local -n compiler="$1"
    local executable="${compiler[0]:-}"
    compiler[0]="$(type -P -- "$executable")" || {
        echo "无法找到编译器: '$executable'" >&2
        return 1
    }
}

resolve_cc DB_CC || exit 1
resolve_cc DB_MINGW_CC || exit 1

record_compile() {
    local dir="$1"; shift
    local file="$1"; shift
    jq -n \
        --arg dir "$dir" \
        --arg file "$file" \
        --args \
        '$ARGS.positional as $arguments | {directory: $dir, arguments: $arguments, file: $file}' \
        -- "$@" >> "$TEMP"
}

output() {
    jq -s '.' "$TEMP" > "$OUTPUT"
}

#shellcheck source=../lib/tools/spec.sh
source "$ROOT/lib/tools/spec.sh" || exit 1
#shellcheck source=../lib/utils/path.sh
source "$ROOT/lib/utils/path.sh"

for spec in "$ROOT"/tools/*/toolspec.sh; do
    path_dirname "$spec" dir
    toolspec_load "$dir"

    if [[ "$TOOLSPEC_TOOLCHAIN" == mingw ]]; then
        cc_name=DB_MINGW_CC
    else
        cc_name=DB_CC
    fi

    backends=()
    for backend in "${TOOLSPEC_BACKENDS[@]}"; do
        if toolspec_backend_available "$backend"; then
            backends+=("$backend")
        elif ! command -v pkg-config >/dev/null 2>&1; then
            echo "警告：未安装 pkg-config，无法检测 $TOOLSPEC_NAME 的 $backend 后端" >&2
        else
            echo "警告：未检测到 $TOOLSPEC_NAME 的 $backend 后端依赖 (pkg-config 模块 $(toolspec_backend_pkg "$backend"))，跳过该后端" >&2
        fi
    done

    toolspec_resolve "$cc_name" DB_CFLAGS "${backends[@]}" || exit 1
    for src in "${TOOLSPEC_RESULT_SOURCES[@]}"; do
        record_compile \
            "$dir" \
            "$src" \
            "${TOOLSPEC_RESULT_CC[@]}" "${TOOLSPEC_RESULT_CFLAGS[@]}" "${TOOLSPEC_RESULT_LIBS[@]}" "$src"
    done
done

# 生成 compile_commands.json 文件

output
