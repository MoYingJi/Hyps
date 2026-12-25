#pragma once

#include <wayland-client.h>

// 各协议负责绑定监听器、解析事件和发送协议规定的销毁请求
// 同一连接上的所有协议共享窗口集合，监听器的 data 指向集合或其中的节点
typedef struct {
    struct wl_list items;
    bool failed;
} wayland_windows_t;

typedef struct wayland_window wayland_window_t;

wayland_window_t *wayland_window_add(wayland_windows_t *windows, void *handle);
void wayland_window_title(wayland_window_t *window, const char *title);
void wayland_window_remove(wayland_window_t *window);

typedef struct {
    const struct wl_interface *interface;
    uint32_t max_version;
    int (*listen)(void *manager, wayland_windows_t *windows);
} wayland_extension_t;

#ifdef HAVE_PLASMA
extern const wayland_extension_t plasma_extension;
#endif
#ifdef HAVE_WLR
extern const wayland_extension_t wlr_extension;
#endif
#ifdef HAVE_EXT
extern const wayland_extension_t ext_extension;
#endif
