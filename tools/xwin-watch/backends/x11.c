#ifdef HAVE_X11
#include <X11/Xatom.h>
#include <X11/Xlib.h>
#include <X11/Xutil.h>
#include <limits.h>
#include <stdlib.h>

#include "backends.h"

typedef struct {
    Display *display;
    Atom client_list;
    bool had_list;
    window_presence_t last;
} x11_t;

// Xlib 的错误处理器没有用户数据，只在单线程查询期间临时安装
static int request_error;

static int x11_error_handler(Display *display, XErrorEvent *event) {
    (void)display;
    request_error = event->error_code;
    return 0;
}

static window_presence_t query_title(Display *display, Window id, const window_filter_t *filter) {
    XTextProperty prop = {};
    char **list = nullptr;
    int count = 0;
    window_presence_t result = WINDOW_ABSENT;

    request_error = 0;
    // 监听标题变化，避免窗口创建时尚未设置 WM_NAME 而一直等不到事件
    XSelectInput(display, id, PropertyChangeMask);
    const bool got_title = XGetTextProperty(display, id, &prop, XA_WM_NAME);
    if (request_error) {
        // 读取根窗口列表后，某个客户端可能已经退出
        if (request_error != BadWindow) result = WINDOW_UNKNOWN;
    } else if (got_title && prop.value && prop.nitems) {
        const int status = Xutf8TextPropertyToTextList(display, &prop, &list, &count);
        if (status == XNoMemory) {
            result = WINDOW_UNKNOWN;
        } else if (status == Success && count > 0 && list) {
            const window_info_t info = {.title = list[0]};
            if (window_matches(&info, filter)) result = WINDOW_PRESENT;
        }
    }
    if (list) XFreeStringList(list);
    if (prop.value) XFree(prop.value);
    return result;
}

static window_presence_t query_clients(x11_t *ctx, const window_filter_t *filter) {
    Display *display = ctx->display;
    Atom type;
    int format;
    unsigned long count, remaining;
    unsigned char *data = nullptr;
    request_error = 0;
    const XErrorHandler previous = XSetErrorHandler(x11_error_handler);
    const int status = XGetWindowProperty(display, DefaultRootWindow(display), ctx->client_list,
                                          0, INT_MAX / 4, False, XA_WINDOW,
                                          &type, &format, &count, &remaining, &data);

    window_presence_t result = WINDOW_UNKNOWN;
    if (status == Success && !request_error && type == XA_WINDOW && format == 32 && !remaining) {
        ctx->had_list = true;
        result = WINDOW_ABSENT;
        const Window *windows = (const Window *)data;
        for (unsigned long i = 0; i < count; ++i) {
            const window_presence_t match = query_title(display, windows[i], filter);
            if (match != WINDOW_ABSENT) result = match;
            if (result == WINDOW_PRESENT) break;
        }
    } else if (status == Success && !request_error && type == None && !ctx->had_list) {
        // 窗口管理器可能尚未发布客户端列表
        result = WINDOW_ABSENT;
    }
    XSetErrorHandler(previous);
    if (data) XFree(data);
    return result;
}

static bool drain_events(x11_t *ctx) {
    bool changed = false;
    while (XPending(ctx->display)) {
        XEvent event;
        XNextEvent(ctx->display, &event);
        if (event.type == PropertyNotify &&
            (event.xproperty.atom == ctx->client_list || event.xproperty.atom == XA_WM_NAME)) {
            changed = true;
        }
    }
    return changed;
}

static window_presence_t x11_query(window_backend_t *self, short revents, const window_filter_t *filter) {
    x11_t *ctx = self->data;
    // 首轮和超时复查时主动查询，忽略与窗口列表和标题无关的属性变化
    if (drain_events(ctx) || !revents) ctx->last = query_clients(ctx, filter);
    // 同步查询可能把后续事件读入 Xlib 队列，此时 fd 已经不再可读
    self->pending = XEventsQueued(ctx->display, QueuedAlready) > 0;
    return ctx->last;
}

static void x11_close(void *data) {
    x11_t *ctx = data;
    XCloseDisplay(ctx->display);
    free(ctx);
}

bool x11_open(window_backend_t *backend) {
    x11_t *ctx = calloc(1, sizeof(*ctx));
    if (!ctx) return false;
    ctx->display = XOpenDisplay(nullptr);
    if (!ctx->display) {
        free(ctx);
        return false;
    }
    ctx->client_list = XInternAtom(ctx->display, "_NET_CLIENT_LIST", False);
    XSelectInput(ctx->display, DefaultRootWindow(ctx->display), PropertyChangeMask);
    *backend = (window_backend_t){
        .name = "X11 (_NET_CLIENT_LIST)",
        .data = ctx,
        .fd = ConnectionNumber(ctx->display),
        .events = POLLIN,
        .query = x11_query,
        .close = x11_close,
    };
    return true;
}
#endif
