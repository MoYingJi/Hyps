// 星布谷地帧率
// UnityPlayer.dll 中的 Application.targetFrameRate
// 构建表仅用于核对和消歧

#include <stdint.h>

#include "../common.h"
#include "../profile.h"
#include "profiles/all.h"
#include "strategies/all.h"

static const char *const PROCS[] = {"PetitPlanet.exe", nullptr};

// 已知构建表: 按 UnityPlayer.dll 的 PE 头字段记录 targetFrameRate 的 RVA
typedef struct {
    uint32_t timestamp;
    uint32_t size_of_image;
    uint32_t variable_rva;
} known_build_t;

static constexpr known_build_t KNOWN_BUILDS[] = {
    // Unity 2022.3.43f1，星布谷地 1.0.0 自带
    {0x6AF445C6, 0x020B6000, 0x01E01E60},
};

// 读到的当前值若不像帧率，说明地址可能已失效。
// 帧率是小正数，-1 表示不限制；用 10 位无符号上界（<1024）判合理性：
// 指针、填充(0xCC..)、负数（除 -1）都会落在界外，而 240/360 等常见取值仍在界内
static bool plausible(int32_t value) {
    return value == -1 || (uint32_t)value < 1024u;
}

static uintptr_t known_address(const module_t *module) {
    for (size_t i = 0; i < ARRAY_LEN(KNOWN_BUILDS); ++i) {
        const known_build_t *build = &KNOWN_BUILDS[i];
        if (build->timestamp == module->timestamp && build->size_of_image == module->end - module->start)
            return module->start + build->variable_rva;
    }
    return 0;
}

static const strategy_t *const STRATEGIES[] = {
    &unity_fps_accessor_pair,
    &unity_fps_frame_limit,
    &unity_fps_frame_interval,
};

const profile_t profile_planet_fps = {
    .name = "planet-fps",
    .desc = "星布谷地帧率上限 (Unity targetFrameRate)",
    .procs = PROCS,
    .module = "UnityPlayer.dll",
    .known_address = known_address,
    .valid_value = plausible,
    .strategies = STRATEGIES,
    .strategy_count = ARRAY_LEN(STRATEGIES),
};
