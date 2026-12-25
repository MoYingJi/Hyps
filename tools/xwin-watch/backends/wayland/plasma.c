#ifdef HAVE_PLASMA

#include "generated/plasma-window-management.h"
#include "wayland.h"

static void plasma_handle_title(void *data, struct org_kde_plasma_window *window, const char *title) {
    (void)window;
    wayland_window_title(data, title);
}

static void plasma_handle_unmapped(void *data, struct org_kde_plasma_window *window) {
    org_kde_plasma_window_destroy(window);
    wayland_window_remove(data);
}

static void plasma_noop(void *data, struct org_kde_plasma_window *window) {
    (void)data;
    (void)window;
}

static void plasma_noop_str(void *data, struct org_kde_plasma_window *window, const char *value) {
    (void)data;
    (void)window;
    (void)value;
}

static void plasma_noop_state(void *data, struct org_kde_plasma_window *window, uint32_t flags) {
    (void)data;
    (void)window;
    (void)flags;
}

static void plasma_noop_vdesk(void *data, struct org_kde_plasma_window *window, int32_t number) {
    (void)data;
    (void)window;
    (void)number;
}

static void plasma_noop_geometry(void *data, struct org_kde_plasma_window *window, int32_t x, int32_t y,
                                uint32_t width, uint32_t height) {
    (void)data;
    (void)window;
    (void)x;
    (void)y;
    (void)width;
    (void)height;
}

static void plasma_noop_parent(void *data, struct org_kde_plasma_window *window, struct org_kde_plasma_window *parent) {
    (void)data;
    (void)window;
    (void)parent;
}

static void plasma_noop_menu(void *data, struct org_kde_plasma_window *window, const char *service_name,
                             const char *object_path) {
    (void)data;
    (void)window;
    (void)service_name;
    (void)object_path;
}

static const struct org_kde_plasma_window_listener plasma_window_listener = {
    .title_changed = plasma_handle_title,
    .app_id_changed = plasma_noop_str,
    .state_changed = plasma_noop_state,
    .virtual_desktop_changed = plasma_noop_vdesk,
    .themed_icon_name_changed = plasma_noop_str,
    .unmapped = plasma_handle_unmapped,
    .initial_state = plasma_noop,
    .parent_window = plasma_noop_parent,
    .geometry = plasma_noop_geometry,
    .icon_changed = plasma_noop,
    .pid_changed = plasma_noop_state,
    .virtual_desktop_entered = plasma_noop_str,
    .virtual_desktop_left = plasma_noop_str,
    .application_menu = plasma_noop_menu,
    .activity_entered = plasma_noop_str,
    .activity_left = plasma_noop_str,
    .resource_name_changed = plasma_noop_str,
    .client_geometry = plasma_noop_geometry,
};

static void plasma_add_window(wayland_windows_t *windows, struct org_kde_plasma_window *window) {
    wayland_window_t *node = wayland_window_add(windows, window);
    if (node && org_kde_plasma_window_add_listener(window, &plasma_window_listener, node) < 0) {
        windows->failed = true;
    }
}

static void plasma_wm_window(void *data, struct org_kde_plasma_window_management *wm, uint32_t id) {
    plasma_add_window(data, org_kde_plasma_window_management_get_window(wm, id));
}

static void plasma_wm_window_with_uuid(void *data, struct org_kde_plasma_window_management *wm, uint32_t id,
                                       const char *uuid) {
    (void)id;
    plasma_add_window(data, org_kde_plasma_window_management_get_window_by_uuid(wm, uuid));
}

static void plasma_wm_noop(void *data, struct org_kde_plasma_window_management *wm) {
    (void)data;
    (void)wm;
}

static void plasma_wm_noop_state(void *data, struct org_kde_plasma_window_management *wm, uint32_t state) {
    (void)data;
    (void)wm;
    (void)state;
}

static void plasma_wm_noop_order(void *data, struct org_kde_plasma_window_management *wm, struct wl_array *ids) {
    (void)data;
    (void)wm;
    (void)ids;
}

static void plasma_wm_noop_order_str(void *data, struct org_kde_plasma_window_management *wm, const char *uuids) {
    (void)data;
    (void)wm;
    (void)uuids;
}

static const struct org_kde_plasma_window_management_listener plasma_wm_listener = {
    .show_desktop_changed = plasma_wm_noop_state,
    .window = plasma_wm_window,
    .stacking_order_changed = plasma_wm_noop_order,
    .stacking_order_uuid_changed = plasma_wm_noop_order_str,
    .window_with_uuid = plasma_wm_window_with_uuid,
    .stacking_order_changed_2 = plasma_wm_noop,
};

static int plasma_listen(void *manager, wayland_windows_t *windows) {
    return org_kde_plasma_window_management_add_listener(manager, &plasma_wm_listener, windows);
}

const wayland_extension_t plasma_extension = {
    .interface = &org_kde_plasma_window_management_interface,
    .max_version = 18,
    .listen = plasma_listen,
};
#endif
