#!/hint/bash
# shellcheck disable=SC2034 # 由 lib/utils/toolspec.sh 读取

# mempin
# 把另一个进程内存里的一个值钉在目标值上的工具 (见 mempin.c 头部注释)
# 每个 profile 描述一个游戏的进程名和地址定位方式
# 咕咕咕中 计划取代 tools/fpsunlock

TOOLSPEC_LICENSES=(licenses/MIT-mempin.txt)
TOOLSPEC_SOURCES=(
    mempin.c
    proc.c
    scan.c
    locate.c
    profiles.c
    'profiles/*.c'
    'strategies/*.c'
)
TOOLSPEC_INCLUDES=(.)
TOOLSPEC_DEPS=('*.h' 'profiles/*.h' 'strategies/*.h')
