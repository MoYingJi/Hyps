#pragma once

// profile 接口: 一个 profile 描述目标进程和 32 位整数的定位方式
// 引擎 (mempin.c) 不认识任何游戏，只按这里的接口驱动
//
// 新增 profile 时在 profiles/ 下实现 profile_t，并在 profiles/all.h 和 profiles.c 登记
// 私有策略留在 profile 文件中，共享策略从 strategies/ 引用

#include "strategy.h"

// PE 时间戳和映像大小用于筛选已知构建，不能唯一标识模块
typedef struct {
    uint32_t timestamp;
    uint32_t size_of_image;
    uint32_t variable_rva;
} known_build_t;

typedef struct {
    const known_build_t *items;
    size_t count;
} build_table_t;

typedef struct {
    const char *const *items;
    size_t count;
} proc_list_t;

typedef struct {
    const strategy_t *const *items;
    size_t count;
} strategy_list_t;

typedef struct profile {
    const char *name;            // 用户可见的名称，如 "genshin-fps"
    const char *desc;            // 一句话说明，用于 --list
    proc_list_t procs;           // 查找 PID 的可执行文件名列表，同时用作进程白名单
    strategy_list_t strategies;  // 按需组合私有和共享策略
    const char *module;          // 留空时按 procs 查找主模块
    build_table_t builds;        // 仅用于核对和消歧，不能替代结构匹配
    bool (*valid_value)(int32_t value);// 可选的最终值校验
} profile_t;

const profile_t *profile_find(const char *name);
const strategy_t *profile_strategy(const profile_t *profile, const char *id);
