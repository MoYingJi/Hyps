#pragma once

#include <stdint.h>

// 定位时用经验范围排除可疑的当前值，保留 -1、0 等特殊值
// 这里只校验读到的帧率，不限制用户输入
static inline bool fps_plausible(int32_t value) {
    return value >= -1 && value < 1024;
}
