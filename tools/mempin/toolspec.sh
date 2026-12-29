#!/hint/bash
# shellcheck disable=SC2034 # 构建系统读取声明

# 按进程配置定位并固定内存中的值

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
