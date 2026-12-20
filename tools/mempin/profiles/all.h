#pragma once

// 所有 profile 的登记表
// 新增 profile 时在这里加一行 extern 声明，并在 profiles.c 的数组里登记
// profile 的实现放在各自的 profiles/<名称>.c 中
// 各 profile 的实现文件也包含本头文件，让定义与这里的 extern 声明对应

#include "../profile.h"

extern const profile_t profile_genshin_fps;
extern const profile_t profile_planet_fps;

typedef struct {
    const profile_t *const *items;
    size_t count;
} profile_list_t;

extern const profile_list_t MEMPIN_PROFILES;
