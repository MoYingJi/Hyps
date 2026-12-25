#pragma once

#include <stdint.h>

// 只处理已确认的窗口状态，调用方负责后端错误、计时和事件输出
typedef enum {
    WATCH_WAITING,
    WATCH_PRESENT,
    WATCH_CLOSING,
} watch_state_t;

typedef enum {
    WATCH_NONE,
    WATCH_EXISTS,
    WATCH_GRACE_STARTED,
    WATCH_RESTORED,
    WATCH_CLOSED,
    WATCH_TIMEOUT,
} watch_event_t;

typedef struct {
    watch_state_t state;
    int64_t deadline_ms; // 单调时钟，0 表示无限等待
    int grace_ms;
} watch_t;

watch_t watch_start(int64_t now_ms, int appear_ms, int grace_ms);
watch_event_t watch_update(watch_t *watch, bool present, int64_t now_ms);
// -1 表示无限等待，0 表示需要立即复查
int watch_timeout_ms(const watch_t *watch, int64_t now_ms);
