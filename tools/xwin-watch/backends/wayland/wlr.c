#ifdef HAVE_WLR

#include "generated/wlr-foreign-toplevel-management-unstable-v1.h"
#include "wayland.h"

static void wlr_handle_title(void *data, struct zwlr_foreign_toplevel_handle_v1 *handle, const char *title) {
    (void)handle;
    wayland_window_title(data, title);
}

static void wlr_noop(void *data, struct zwlr_foreign_toplevel_handle_v1 *handle) {
    (void)data;
    (void)handle;
}

static void wlr_noop_appid(void *data, struct zwlr_foreign_toplevel_handle_v1 *handle, const char *value) {
    (void)data;
    (void)handle;
    (void)value;
}

static void wlr_noop_output(void *data, struct zwlr_foreign_toplevel_handle_v1 *handle, struct wl_output *output) {
    (void)data;
    (void)handle;
    (void)output;
}

static void wlr_noop_state(void *data, struct zwlr_foreign_toplevel_handle_v1 *handle, struct wl_array *state) {
    (void)data;
    (void)handle;
    (void)state;
}

static void wlr_noop_parent(void *data, struct zwlr_foreign_toplevel_handle_v1 *handle,
                            struct zwlr_foreign_toplevel_handle_v1 *parent) {
    (void)data;
    (void)handle;
    (void)parent;
}

static void wlr_handle_closed(void *data, struct zwlr_foreign_toplevel_handle_v1 *handle) {
    zwlr_foreign_toplevel_handle_v1_destroy(handle);
    wayland_window_remove(data);
}

static const struct zwlr_foreign_toplevel_handle_v1_listener wlr_handle_listener = {
    .title = wlr_handle_title,
    .app_id = wlr_noop_appid,
    .output_enter = wlr_noop_output,
    .output_leave = wlr_noop_output,
    .state = wlr_noop_state,
    .done = wlr_noop,
    .closed = wlr_handle_closed,
    .parent = wlr_noop_parent,
};

static void wlr_manager_toplevel(void *data, struct zwlr_foreign_toplevel_manager_v1 *manager,
                                 struct zwlr_foreign_toplevel_handle_v1 *toplevel) {
    (void)manager;
    wayland_windows_t *windows = data;
    wayland_window_t *node = wayland_window_add(windows, toplevel);
    if (node && zwlr_foreign_toplevel_handle_v1_add_listener(toplevel, &wlr_handle_listener, node) < 0) {
        windows->failed = true;
    }
}

static void wlr_manager_finished(void *data, struct zwlr_foreign_toplevel_manager_v1 *manager) {
    (void)manager;
    wayland_windows_t *windows = data;
    windows->failed = true;
}

static const struct zwlr_foreign_toplevel_manager_v1_listener wlr_manager_listener = {
    .toplevel = wlr_manager_toplevel,
    .finished = wlr_manager_finished,
};

static int wlr_listen(void *manager, wayland_windows_t *windows) {
    return zwlr_foreign_toplevel_manager_v1_add_listener(manager, &wlr_manager_listener, windows);
}

const wayland_extension_t wlr_extension = {
    .interface = &zwlr_foreign_toplevel_manager_v1_interface,
    .max_version = 1,
    .listen = wlr_listen,
};
#endif
