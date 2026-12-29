#!/hint/bash
# shellcheck disable=SC2034 # 构建系统读取声明

# 通过 Vulkan 层修改应用看到的显卡信息

TOOLSPEC_TOOLCHAIN=host
TOOLSPEC_LICENSES=(licenses/GPL-3.0-only.txt)
TOOLSPEC_OUTPUT=libVkLayer_gpuspoof.so
TOOLSPEC_SOURCES=(vk_gpuspoof.c)
TOOLSPEC_CFLAGS=(-fPIC -shared -pthread)
TOOLSPEC_REQUIRED_HEADERS=(vulkan/vulkan.h vulkan/vk_layer.h)
