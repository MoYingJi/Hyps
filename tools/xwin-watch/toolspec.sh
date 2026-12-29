#!/hint/bash
# shellcheck disable=SC2034 # 构建系统读取声明

# 窗口监控，按后端选择源文件和链接库

# 协议文件保留上游的版权和许可声明
TOOLSPEC_LICENSES=(
    licenses/GPL-3.0-only.txt
    licenses/LGPL-2.1-or-later.txt
    tools/xwin-watch/protocols/ext-foreign-toplevel-list-v1.xml
    tools/xwin-watch/protocols/plasma-window-management.xml
    tools/xwin-watch/protocols/wlr-foreign-toplevel-management-unstable-v1.xml
)
TOOLSPEC_PREBUILT_LIBS=(libX11.so.6 libwayland-client.so.0)

TOOLSPEC_SOURCES=(xwin-watch.c watch.c)
TOOLSPEC_INCLUDES=(.)
TOOLSPEC_DEPS=(
    backends.h
    common.h
    watch.h
    window.h
    backends/wayland/wayland.h
    generated/wlr-foreign-toplevel-management-unstable-v1.h
    generated/ext-foreign-toplevel-list-v1.h
    generated/plasma-window-management.h
)
TOOLSPEC_BACKENDS=(x11 wayland)

TOOLSPEC_BACKEND_x11_PKG=x11
TOOLSPEC_BACKEND_x11_SOURCES=(backends/x11.c)
TOOLSPEC_BACKEND_x11_DEFINES=(HAVE_X11)
TOOLSPEC_BACKEND_x11_LIBS=(-lX11)

TOOLSPEC_BACKEND_wayland_PKG=wayland-client
TOOLSPEC_BACKEND_wayland_SOURCES=(
    backends/wayland/wayland.c
    backends/wayland/wlr.c
    generated/wlr-foreign-toplevel-management-unstable-v1.c
    backends/wayland/ext.c
    generated/ext-foreign-toplevel-list-v1.c
    backends/wayland/plasma.c
    generated/plasma-window-management.c
)
TOOLSPEC_BACKEND_wayland_DEFINES=(HAVE_WAYLAND HAVE_WLR HAVE_EXT HAVE_PLASMA)
TOOLSPEC_BACKEND_wayland_LIBS=(-lwayland-client)
