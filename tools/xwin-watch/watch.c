#include "watch.h"

watch_t watch_start(int64_t now_ms, int appear_ms, int grace_ms) {
    return (watch_t){
        .state = WATCH_WAITING,
        .deadline_ms = appear_ms > 0 ? now_ms + appear_ms : 0,
        .grace_ms = grace_ms,
    };
}

int watch_timeout_ms(const watch_t *watch, int64_t now_ms) {
    if (!watch->deadline_ms) return -1;
    const int64_t remaining = watch->deadline_ms - now_ms;
    return remaining > 0 ? (int)remaining : 0;
}

watch_event_t watch_update(watch_t *watch, bool present, int64_t now_ms) {
    // 到期时以本轮查询为准，重建窗口不重复触发 exists
    if (present) {
        const watch_state_t previous = watch->state;
        watch->state = WATCH_PRESENT;
        watch->deadline_ms = 0;
        if (previous == WATCH_WAITING) return WATCH_EXISTS;
        if (previous == WATCH_CLOSING) return WATCH_RESTORED;
        return WATCH_NONE;
    }

    switch (watch->state) {
        case WATCH_WAITING:
            return watch_timeout_ms(watch, now_ms) == 0 ? WATCH_TIMEOUT : WATCH_NONE;
        case WATCH_PRESENT:
            if (watch->grace_ms == 0) return WATCH_CLOSED;
            watch->state = WATCH_CLOSING;
            watch->deadline_ms = now_ms + watch->grace_ms;
            return WATCH_GRACE_STARTED;
        case WATCH_CLOSING:
            return now_ms >= watch->deadline_ms ? WATCH_CLOSED : WATCH_NONE;
    }
    return WATCH_NONE;
}
