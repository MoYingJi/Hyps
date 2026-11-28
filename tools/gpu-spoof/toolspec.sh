#!/hint/bash
# shellcheck disable=SC2034 # 由 lib/utils/toolspec.sh 读取

# gpu-spoof: Vulkan 层，改写 vkGetPhysicalDeviceProperties(2) 报出去的显卡身份
# 产物是 .so，所以 -fPIC -shared 是必须的，其余编译选项交给 compile.* 配置

TOOLSPEC_TOOLCHAIN=host
TOOLSPEC_SOURCES=(vk_gpuspoof.c)
TOOLSPEC_CFLAGS=(-fPIC -shared)
