#pragma once

#include "profile.h"

// 定位依据的来源
// STRUCTURAL/BUILD_TABLE 只表示按什么依据找到地址，不代表可信度高低
typedef enum {
    LOCATE_STRUCTURAL = 0,  // 仅凭运行时结构证据唯一确定，未依赖版本或构建表
    LOCATE_BUILD_TABLE,     // 结构证据不唯一，靠 PE 构建身份查已知构建表消歧
    LOCATE_FAILED,          // 扫描不完整或存在歧义，禁止使用其他结果
} locate_status_t;

uintptr_t profile_locate(const profile_t *profile, const strategy_t *only, const proc_t *proc,
                         bool debug, locate_status_t *status, char *err, size_t err_len);
