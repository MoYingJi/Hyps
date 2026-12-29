#!/hint/bash
# shellcheck disable=SC2034 # 构建系统读取声明

# 终末地的 Windows 替身父进程

TOOLSPEC_TOOLCHAIN=mingw
TOOLSPEC_PREBUILT=true
TOOLSPEC_LICENSES=(licenses/GPL-3.0-only.txt)
TOOLSPEC_OUTPUT=gryph-surrogate.exe
TOOLSPEC_SOURCES=(gryph-surrogate.c)
TOOLSPEC_CFLAGS=(-municode -mwindows -static)
