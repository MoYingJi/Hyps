#pragma once

#include "proc.h"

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
