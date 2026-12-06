#!/hint/bash

[[ -n "${__BOOTSTRAP_SH_LOADED:-}" ]] && return 0

[ "$UID" -ne 0 ] || { echo "你个小天才是怎么想到用 root 运行的（" >&2; return 1; }

HYPS_MIN_BASH_VERSION=4.4
if (( BASH_VERSINFO[0] < ${HYPS_MIN_BASH_VERSION%.*} ||
    (BASH_VERSINFO[0] == ${HYPS_MIN_BASH_VERSION%.*} && BASH_VERSINFO[1] < ${HYPS_MIN_BASH_VERSION#*.}) )); then
    printf 'Hyps 需要 Bash %s 或更新版本，当前为 %s\n' "$HYPS_MIN_BASH_VERSION" "$BASH_VERSION" >&2
    return 1
fi

SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)" || return 1
PROJECT_ROOT="${SCRIPT_DIR%/*}"
PROJECT_ROOT="${PROJECT_ROOT:-/}"
#shellcheck disable=SC2034
SCRIPTS_DIR="${PROJECT_ROOT%/}/scripts"

cd -- "$PROJECT_ROOT" || return 1
__BOOTSTRAP_SH_LOADED=1
