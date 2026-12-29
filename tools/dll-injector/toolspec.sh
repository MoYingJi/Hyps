#!/hint/bash
# shellcheck disable=SC2034 # 构建系统读取声明

# Windows DLL 注入器，位数须与目标进程一致

TOOLSPEC_TOOLCHAIN=mingw
TOOLSPEC_PREBUILT=true
TOOLSPEC_LICENSES=(licenses/GPL-3.0-only.txt)
TOOLSPEC_OUTPUT=dll-injector.exe
TOOLSPEC_SOURCES=(dll-injector.c)
TOOLSPEC_CFLAGS=(-municode -mwindows -static)
