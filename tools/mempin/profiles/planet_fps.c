// 星布谷地帧率
// UnityPlayer.dll 中的 Application.targetFrameRate
// 构建表仅用于核对和消歧

#include <stdint.h>

#include "../common.h"
#include "../profile.h"
#include "profiles/all.h"
#include "strategies/all.h"

// 读到的当前值若不像帧率，说明地址可能已失效。
// 帧率是小正数，-1 表示不限制；用 10 位无符号上界（<1024）判合理性：
// 指针、填充(0xCC..)、负数（除 -1）都会落在界外，而 240/360 等常见取值仍在界内
static bool plausible(int32_t value) {
    return value == -1 || (uint32_t)value < 1024u;
}

const profile_t profile_planet_fps = {
    .name = "planet-fps",
    .desc = "星布谷地帧率上限 (Unity targetFrameRate)",
    .procs = ARRAY_VIEW_OF(const char *const, "PetitPlanet.exe"),
    .module = "UnityPlayer.dll",
    .builds = ARRAY_VIEW_OF(const known_build_t,
        // Unity 2022.3.43f1，星布谷地 1.0.0 自带
        {0x6AF445C6, 0x020B6000, 0x01E01E60},
    ),
    .valid_value = plausible,
    .strategies = ARRAY_VIEW_OF(const strategy_t *const,
        &unity_fps_accessor_pair,
        &unity_fps_frame_limit,
        &unity_fps_frame_interval,
    ),
};
