#pragma once

#include <string.h>

// 窗口信息借用后端的存储，仅在匹配期间有效
typedef struct {
    const char *title;
} window_info_t;

typedef struct {
    const char *title;
} window_filter_t;

static inline bool window_matches(const window_info_t *window, const window_filter_t *filter) {
    return window->title && strcmp(window->title, filter->title) == 0;
}
