#pragma once

#include "../strategy.h"

// UnityPlayer.dll 的 targetFrameRate 定位策略，由各 profile 显式选择
extern const strategy_t unity_fps_accessor_pair;
extern const strategy_t unity_fps_frame_limit;
extern const strategy_t unity_fps_frame_interval;
