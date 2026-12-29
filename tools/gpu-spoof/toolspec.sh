#!/hint/bash
# shellcheck disable=SC2034 # 由 lib/utils/toolspec.sh 读取

# gpu-spoof: Vulkan 层，改写 vkGetPhysicalDeviceProperties(2) 报出去的显卡身份
# 编译共享库，使用 pthread_once 初始化层的配置

TOOLSPEC_TOOLCHAIN=host
TOOLSPEC_LICENSES=(licenses/GPL-3.0-only.txt)
TOOLSPEC_OUTPUT=libVkLayer_gpuspoof.so
TOOLSPEC_SOURCES=(vk_gpuspoof.c)
TOOLSPEC_CFLAGS=(-fPIC -shared -pthread)
TOOLSPEC_REQUIRED_HEADERS=(vulkan/vulkan.h vulkan/vk_layer.h)
