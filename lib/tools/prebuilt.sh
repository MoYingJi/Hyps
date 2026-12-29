#!/hint/bash

[[ -n "${__TOOLS_PREBUILT_SH_LOADED:-}" ]] && return 0

#shellcheck source=spec.sh
source "$SCRIPT_DIR/tools/spec.sh" || return $?
#shellcheck source=../core/log.sh
source "$SCRIPT_DIR/core/log.sh" || return $?
#shellcheck source=../utils/cache.sh
source "$SCRIPT_DIR/utils/cache.sh" || return $?
#shellcheck source=../utils/command.sh
source "$SCRIPT_DIR/utils/command.sh" || return $?
#shellcheck source=../utils/path.sh
source "$SCRIPT_DIR/utils/path.sh" || return $?

__TOOLS_PREBUILT_SH_LOADED=1

_prebuilt_get() {
    curl -q --fail --silent --show-error --location --proto '=https' \
        --connect-timeout 10 --max-time 90 --max-filesize 67108864 "$1"
}

# 此模式信任官方 Release 元数据，仅核对归档完整性
_prebuilt_check_digest() {
    local repo="$1" archive="$2" digest hash
    digest="$(_prebuilt_get "https://api.github.com/repos/$repo/releases/tags/prebuilt-tools" |
        jq -er --arg name "${archive##*/}" '.assets[] | select(.name == $name and .state == "uploaded") | .digest')" || return 1
    [[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]] || return 1
    hash="$(sha256sum < "$archive")" || return 1
    [[ "${hash%% *}" == "${digest#sha256:}" ]]
}

# 同一源码哈希可跨提交复用
# 证明可能同时签署多个工具，名称和摘要必须匹配同一条目
_prebuilt_check_attestation() {
    local repo="$1" file="$2" hash
    hash="$(sha256sum < "$file")" || return 1
    gh attestation verify "$file" -R "$repo" \
        --source-ref refs/heads/main --signer-workflow "$repo/.github/workflows/tools.yml" \
        --deny-self-hosted-runners --format json |
        jq -e --arg file "${file##*/}" --arg hash "${hash%% *}" \
            'any(.[].verificationResult.statement.subject[]; .name == $file and .digest.sha256 == $hash)' >/dev/null
}

# 只提取正式产物，不还原归档中的路径、链接或权限
_prebuilt_unpack() {
    local repo="$1" archive="$2" verify="$3" output="$4"
    case "$verify" in
        digest) _prebuilt_check_digest "$repo" "$archive" || return 1 ;;
        attestation) _prebuilt_check_attestation "$repo" "$archive" || return 1 ;;
        none) log_warn "$TOOLSPEC_NAME" "跳过预构建包验证: ${archive##*/}" ;;
        *) return 1 ;;
    esac
    tar -xOzf - -- "$TOOLSPEC_OUTPUT" < "$archive" > "$output" && [[ -s "$output" ]]
}

# 在 toolspec_resolve 后调用。直接安装不读写缓存
toolspec_install_prebuilt() {
    _prebuilt_install "$1" "${2-digest}" install
}

# toolspec_ensure_prebuilt <输出路径> [digest|attestation|none]
toolspec_ensure_prebuilt() {
    _prebuilt_install "$1" "${2-digest}" ensure
}

# toolspec_import_prebuilt <本地包> [digest|attestation|none]
# 显式导入始终按指定策略处理本地包，不因已有缓存而跳过
toolspec_import_prebuilt() {
    local destination
    [[ -f "$1" ]] || { log_error "$TOOLSPEC_NAME" "预构建包不存在: $1"; return 1; }
    destination="$(cache_bin_path "$TOOLSPEC_OUTPUT")" || return 1
    _prebuilt_install "$destination" "${2-digest}" import "$1"
}

_prebuilt_install() (
    set -o pipefail
    local output="$1" verify="$2" mode="$3" repo=MoYingJi/Hyps
    local dir work archive file build_hash binary_hash
    local origin="prebuilt-$verify"
    local -a origins=(prebuilt-attestation)
    toolspec_prebuilt_names || return 1
    case "$verify" in
        attestation) ;;
        digest) origins+=(prebuilt-digest) ;;
        none)
            origin=prebuilt-unverified
            origins+=(prebuilt-digest "$origin")
            ;;
        *) log_error "$TOOLSPEC_NAME" "未知的预构建验证方式: $verify"; return 1 ;;
    esac
    if [[ $mode != install ]]; then
        # 归档名包含目标平台、后端与源码哈希，不受本机编译配置影响
        build_hash="$(cache_build_hash printf '%s' "$TOOLSPEC_RESULT_ARCHIVE")" || return 1
        if [[ $mode != import && -s "$output" && -f "$output" && ! -L "$output" ]] &&
            cache_matches "$TOOLSPEC_NAME" "$output" "$build_hash" "${origins[@]}"; then
            return 0
        fi
        [[ $mode != check ]] || return 1
    fi

    require_commands "$TOOLSPEC_NAME" "处理预构建工具需要 tar 和 sha256sum" tar sha256sum || return 1
    if [[ "$verify" != none ]]; then
        require_commands "$TOOLSPEC_NAME" "验证预构建包需要 jq" jq || return 1
    fi
    if [[ "$verify" == attestation ]]; then
        require_commands "$TOOLSPEC_NAME" "验证 GitHub 构建证明需要 gh" gh || return 1
    fi
    if [[ $mode != import || $verify == digest ]]; then
        require_commands "$TOOLSPEC_NAME" "下载预构建包或查询归档摘要需要 curl" curl || return 1
    fi

    path_dirname "$output" dir
    mkdir_if_missing "$dir" || return 1
    work="$(mktemp -d -- "$dir/.prebuilt.XXXXXXXX")" || return 1
    trap 'rm -rf -- "$work"' EXIT
    archive="$work/$TOOLSPEC_RESULT_ARCHIVE"
    file="$work/product"
    ulimit -f 65536 || return 1
    if [[ $mode == import ]]; then
        # 固定输入副本，验证和提取使用相同内容
        cat < "$4" > "$archive" || return 1
    else
        log_info "$TOOLSPEC_NAME" "下载预构建工具 ($verify): $TOOLSPEC_RESULT_ARCHIVE"
        _prebuilt_get "https://github.com/$repo/releases/download/prebuilt-tools/$TOOLSPEC_RESULT_ARCHIVE" > "$archive" || return 1
    fi
    _prebuilt_unpack "$repo" "$archive" "$verify" "$file" || {
        log_error "$TOOLSPEC_NAME" "验证或解包失败 ($verify): $TOOLSPEC_RESULT_ARCHIVE"
        return 1
    }
    if [[ $mode != install ]]; then
        # 在私有目录内取摘要，不能把并发替换的产物标成已验证
        binary_hash="$(cache_binary_hash "$file")" || return 1
    fi
    chmod 755 "$file" && mv -fT -- "$file" "$output" || return 1
    if [[ $mode != install ]]; then
        cache_record "$TOOLSPEC_NAME" "$build_hash" "$binary_hash" "$origin"
    fi
)
