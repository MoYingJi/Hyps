#ifdef HAVE_EXT

#include "generated/ext-foreign-toplevel-list-v1.h"
#include "wayland.h"

static void ext_handle_title(void *data, struct ext_foreign_toplevel_handle_v1 *handle, const char *title) {
    (void)handle;
    wayland_window_title(data, title);
}

static void ext_handle_done(void *data, struct ext_foreign_toplevel_handle_v1 *handle) {
    (void)data;
    (void)handle;
}

static void ext_handle_closed(void *data, struct ext_foreign_toplevel_handle_v1 *handle) {
    ext_foreign_toplevel_handle_v1_destroy(handle);
    wayland_window_remove(data);
}

static void ext_handle_appid(void *data, struct ext_foreign_toplevel_handle_v1 *handle, const char *value) {
    (void)data;
    (void)handle;
    (void)value;
}

static const struct ext_foreign_toplevel_handle_v1_listener ext_handle_listener = {
    .closed = ext_handle_closed,
    .done = ext_handle_done,
    .title = ext_handle_title,
    .app_id = ext_handle_appid,
    .identifier = ext_handle_appid,
};

static void ext_list_toplevel(void *data, struct ext_foreign_toplevel_list_v1 *list,
                              struct ext_foreign_toplevel_handle_v1 *toplevel) {
    (void)list;
    wayland_windows_t *windows = data;
    wayland_window_t *node = wayland_window_add(windows, toplevel);
    if (node && ext_foreign_toplevel_handle_v1_add_listener(toplevel, &ext_handle_listener, node) < 0) {
        windows->failed = true;
    }
}

static void ext_list_finished(void *data, struct ext_foreign_toplevel_list_v1 *list) {
    (void)list;
    wayland_windows_t *windows = data;
    windows->failed = true;
}

static const struct ext_foreign_toplevel_list_v1_listener ext_list_listener = {
    .toplevel = ext_list_toplevel,
    .finished = ext_list_finished,
};

static int ext_listen(void *manager, wayland_windows_t *windows) {
    return ext_foreign_toplevel_list_v1_add_listener(manager, &ext_list_listener, windows);
}

const wayland_extension_t ext_extension = {
    .interface = &ext_foreign_toplevel_list_v1_interface,
    .max_version = 1,
    .listen = ext_listen,
};
#endif
