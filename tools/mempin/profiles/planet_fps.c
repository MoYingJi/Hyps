// 星布谷地帧率
// UnityPlayer.dll 中的 Application.targetFrameRate
// 构建表仅用于核对和消歧

#include "../common.h"
#include "../profile.h"
#include "../validate.h"
#include "profiles/all.h"
#include "strategies/all.h"

const profile_t profile_planet_fps = {
    .name = "planet-fps",
    .desc = "星布谷地帧率上限",
    .procs = ARRAY_VIEW_OF(const char *const, "PetitPlanet.exe"),
    .module = "UnityPlayer.dll",
    .builds = ARRAY_VIEW_OF(const known_build_t,
        // Unity 2022.3.43f1，星布谷地 1.0.0 自带
        {0x6AF445C6, 0x020B6000, 0x01E01E60},
    ),
    .valid_value = fps_plausible,
    .strategies = ARRAY_VIEW_OF(const strategy_t *const,
        &unity_fps_accessor_pair,
        &unity_fps_frame_limit,
        &unity_fps_frame_interval,
    ),
};
