#pragma once

#include "proc.h"

// 定位依据的来源
// STRUCTURAL/BUILD_TABLE 只表示按什么依据找到地址，不代表可信度高低
typedef enum {
    LOCATE_STRUCTURAL = 0,  // 仅凭运行时结构证据唯一确定，未依赖版本或构建表
    LOCATE_BUILD_TABLE,     // 结构证据不唯一，靠 PE 构建身份查已知构建表消歧
    LOCATE_FAILED,          // 扫描不完整或存在歧义，禁止使用其他结果
} locate_status_t;

// 每次匹配独立解析
// 结构失配可跳过，读取失败则整次定位失败
typedef struct {
    const proc_t *proc;
    const module_t *module;
    uintptr_t section_start;
    uintptr_t hit;
} match_t;

typedef struct {
    uintptr_t address;
    const char *reason;
    bool failed;
} candidate_t;

static inline candidate_t reject_match(const char *reason) {
    return (candidate_t){.reason = reason};
}

static inline candidate_t fail_match(const char *reason) {
    return (candidate_t){.reason = reason, .failed = true};
}

typedef struct {
    const char *id;
    const int16_t *pattern;
    size_t len;
    size_t anchor;
    candidate_t (*resolve)(const match_t *match);
} strategy_t;

struct profile;
uintptr_t profile_locate(const struct profile *profile, const strategy_t *only, const proc_t *proc,
                         bool debug, locate_status_t *status, char *err, size_t err_len);
