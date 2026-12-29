#!/hint/bash

[[ -n "${__TOOLS_PREBUILT_SH_LOADED:-}" ]] && return 0

#shellcheck source=spec.sh
source "$SCRIPT_DIR/tools/spec.sh" || return $?
#shellcheck source=../core/log.sh
source "$SCRIPT_DIR/core/log.sh" || return $?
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

_prebuilt_download() {
    local repo="$1" archive="$2" verify="$3"
    local base="https://github.com/$repo/releases/download/prebuilt-tools"
    _prebuilt_get "$base/$TOOLSPEC_RESULT_ARCHIVE" > "$archive" || return 1
    if [[ "$verify" == digest ]]; then
        _prebuilt_check_digest "$repo" "$archive"
    else
        _prebuilt_check_attestation "$repo" "$archive"
    fi
}

# toolspec_install_prebuilt <输出路径> [attestation|digest]
# 在 toolspec_resolve 后调用
# 只安装已验证的产物，缓存记录由调用方维护
toolspec_install_prebuilt() (
    set -o pipefail
    local output="$1" verify="${2-digest}" repo=MoYingJi/Hyps
    local dir work archive file
    toolspec_prebuilt_names || return 1
    case "$verify" in
        attestation) require_commands "$TOOLSPEC_NAME" "验证 GitHub 构建证明需要 gh" gh || return 1 ;;
        digest) ;;
        *) log_error "$TOOLSPEC_NAME" "未知的预构建验证方式: $verify"; return 1 ;;
    esac
    require_commands "$TOOLSPEC_NAME" "下载预构建工具需要 curl、tar、jq 和 sha256sum" curl tar jq sha256sum || return 1

    path_dirname "$output" dir
    mkdir_if_missing "$dir" || return 1
    work="$(mktemp -d -- "$dir/.prebuilt.XXXXXXXX")" || return 1
    trap 'rm -rf -- "$work"' EXIT
    archive="$work/$TOOLSPEC_RESULT_ARCHIVE"
    file="$work/$TOOLSPEC_OUTPUT"
    _prebuilt_download "$repo" "$archive" "$verify" || {
        log_error "$TOOLSPEC_NAME" "下载或验证预构建包失败 ($verify): $TOOLSPEC_RESULT_ARCHIVE"
        return 1
    }
    # 仅提取正式产物，不还原归档中的路径、链接或权限
    ulimit -f 65536 || return 1
    tar -xOzf "$archive" -- "$TOOLSPEC_OUTPUT" > "$file" && [[ -s "$file" ]] || return 1
    chmod 755 "$file" && mv -fT -- "$file" "$output"
)
