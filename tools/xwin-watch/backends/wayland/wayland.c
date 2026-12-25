#ifdef HAVE_WAYLAND
#include <errno.h>
#include <stdlib.h>
#include <string.h>

#include "backends.h"
#include "common.h"
#include "wayland.h"

static const wayland_extension_t *const extensions[] = {
#ifdef HAVE_PLASMA
    &plasma_extension,
#endif
#ifdef HAVE_WLR
    &wlr_extension,
#endif
#ifdef HAVE_EXT
    &ext_extension,
#endif
};

static constexpr size_t EXTENSION_COUNT = ARRAY_LEN(extensions);

typedef struct {
    struct wl_display *display;
    struct wl_registry *registry;
    struct {
        struct wl_proxy *manager;
        uint32_t name;
    } bindings[EXTENSION_COUNT];
    wayland_windows_t windows;
} wayland_t;

struct wayland_window {
    struct wl_list link;
    wayland_windows_t *owner;
    struct wl_proxy *handle;
    char *title;
};

wayland_window_t *wayland_window_add(wayland_windows_t *windows, void *handle) {
    wayland_window_t *window = handle ? calloc(1, sizeof(*window)) : nullptr;
    if (!window) {
        windows->failed = true;
        if (handle) wl_proxy_destroy(handle);
        return nullptr;
    }
    window->owner = windows;
    window->handle = handle;
    wl_list_insert(&windows->items, &window->link);
    return window;
}

void wayland_window_title(wayland_window_t *window, const char *title) {
    char *copy = strdup(title);
    if (!copy) {
        window->owner->failed = true;
        return;
    }
    free(window->title);
    window->title = copy;
}

void wayland_window_remove(wayland_window_t *window) {
    wl_list_remove(&window->link);
    free(window->title);
    free(window);
}

static void registry_global(void *data, struct wl_registry *registry, uint32_t name,
                            const char *interface, uint32_t version) {
    wayland_t *ctx = data;
    for (size_t i = 0; i < EXTENSION_COUNT; ++i) {
        const wayland_extension_t *ext = extensions[i];
        if (ctx->bindings[i].manager || strcmp(interface, ext->interface->name) != 0) continue;

        const uint32_t supported = version < ext->max_version ? version : ext->max_version;
        struct wl_proxy *manager = wl_registry_bind(registry, name, ext->interface, supported);
        ctx->bindings[i].manager = manager;
        ctx->bindings[i].name = name;
        if (!manager || ext->listen(manager, &ctx->windows) < 0) ctx->windows.failed = true;
        return;
    }
}

static void registry_global_remove(void *data, struct wl_registry *registry, uint32_t name) {
    (void)registry;
    wayland_t *ctx = data;
    for (size_t i = 0; i < EXTENSION_COUNT; ++i) {
        if (ctx->bindings[i].manager && ctx->bindings[i].name == name) ctx->windows.failed = true;
    }
}

static const struct wl_registry_listener registry_listener = {
    .global = registry_global,
    .global_remove = registry_global_remove,
};

static window_presence_t wayland_query(window_backend_t *self, short revents, const window_filter_t *filter) {
    wayland_t *ctx = self->data;
    // 该连接只有主循环一个读者，只在可读时读取，避免其他后端的事件触发同步往返
    if (revents & POLLIN) {
        while (wl_display_prepare_read(ctx->display) < 0) {
            if (wl_display_dispatch_pending(ctx->display) < 0) return WINDOW_UNKNOWN;
        }
        if (wl_display_read_events(ctx->display) < 0) return WINDOW_UNKNOWN;
    }
    if (wl_display_dispatch_pending(ctx->display) < 0 || ctx->windows.failed) return WINDOW_UNKNOWN;

    // KWin 的 get_window_by_uuid 等请求需要主动发出，写满时等下一次可写事件
    self->events = POLLIN;
    if (wl_display_flush(ctx->display) < 0) {
        if (errno != EAGAIN) return WINDOW_UNKNOWN;
        self->events |= POLLOUT;
    }

    wayland_window_t *window;
    wl_list_for_each(window, &ctx->windows.items, link) {
        const window_info_t info = {.title = window->title};
        if (window_matches(&info, filter)) return WINDOW_PRESENT;
    }
    return WINDOW_ABSENT;
}

static void wayland_close(void *data) {
    wayland_t *ctx = data;
    // 整条连接即将断开，只释放本地代理，不再向已失效的服务端发送请求
    wayland_window_t *window, *next;
    wl_list_for_each_safe(window, next, &ctx->windows.items, link) {
        wl_proxy_destroy(window->handle);
        wayland_window_remove(window);
    }
    for (size_t i = 0; i < EXTENSION_COUNT; ++i) {
        if (ctx->bindings[i].manager) wl_proxy_destroy(ctx->bindings[i].manager);
    }
    if (ctx->registry) wl_registry_destroy(ctx->registry);
    if (ctx->display) wl_display_disconnect(ctx->display);
    free(ctx);
}

bool wayland_open(window_backend_t *backend) {
    wayland_t *ctx = calloc(1, sizeof(*ctx));
    if (!ctx) return false;
    wl_list_init(&ctx->windows.items);
    ctx->display = wl_display_connect(nullptr);
    if (ctx->display) ctx->registry = wl_display_get_registry(ctx->display);
    if (!ctx->registry || wl_registry_add_listener(ctx->registry, &registry_listener, ctx) < 0 ||
        wl_display_roundtrip(ctx->display) < 0 || ctx->windows.failed) {
        wayland_close(ctx);
        return false;
    }

    for (size_t i = 0; i < EXTENSION_COUNT; ++i) {
        if (!ctx->bindings[i].manager) continue;
        *backend = (window_backend_t){
            .name = "Wayland",
            .data = ctx,
            .fd = wl_display_get_fd(ctx->display),
            .events = POLLIN,
            .query = wayland_query,
            .close = wayland_close,
        };
        return true;
    }
    wayland_close(ctx);
    return false;
}
#endif
