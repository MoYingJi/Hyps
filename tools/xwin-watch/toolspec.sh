#!/hint/bash
# shellcheck disable=SC2034 # 由 lib/utils/toolspec.sh 读取

# xwin-watch: 窗口监控工具 (见 lib/shared/xwin_watch.sh)
# 后端由运行时配置或 pkg-config 决定; 这里只描述每个后端的输入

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
