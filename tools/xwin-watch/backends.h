#pragma once

#include <poll.h>

#include "window.h"

typedef enum {
    WINDOW_ABSENT,
    WINDOW_PRESENT,
    WINDOW_UNKNOWN, // 查询失败，不能据此确认窗口关闭
} window_presence_t;

// open 成功后由主循环持有实例，退出时统一调用 close
// query 在启动、事件和超时时调用，处理就绪事件并返回当前匹配结果
typedef struct window_backend {
    const char *name;
    void *data;
    int fd;
    short events;
    bool pending; // 查询时又读到了事件，下一轮无需等待 fd
    window_presence_t (*query)(struct window_backend *self, short revents, const window_filter_t *filter);
    void (*close)(void *data);
} window_backend_t;

#ifdef HAVE_X11
bool x11_open(window_backend_t *backend);
#endif

#ifdef HAVE_WAYLAND
bool wayland_open(window_backend_t *backend);
#endif
