// 灵感来源于 everything411 的 kill-genshin.c
// https://gist.github.com/everything411/a4ebb2e3479711bd6529e58bff553a34

// 编译: 参考项目的 lib/shared/xwin_watch.sh
//
// 主循环通过 ppoll 等待窗口事件
// -a 只限制首次出现的等待时间
// 窗口每次消失时，-g 都从头计时，期间窗口重现则取消本次倒计时
// Wayland 与 X11 都通过统一的 window_backend_t 接口接入，可同时启用互为兜底

#define _GNU_SOURCE

#include <errno.h>
#include <getopt.h>
#include <limits.h>
#include <locale.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

#include "backends.h"
#include "common.h"
#include "watch.h"

typedef struct {
    window_filter_t filter;
    int appear_timeout;
    int close_grace_period;
    bool watch_closed;
} options_t;

static bool (*const openers[])(window_backend_t *) = {
#ifdef HAVE_WAYLAND
    wayland_open,
#endif
#ifdef HAVE_X11
    x11_open,
#endif
#if !defined(HAVE_WAYLAND) && !defined(HAVE_X11)
    nullptr,
#endif
};

static constexpr size_t BACKEND_COUNT = ARRAY_LEN(openers);

typedef struct {
    window_backend_t backends[BACKEND_COUNT];
    struct pollfd fds[BACKEND_COUNT];
    bool pending;
} backend_set_t;

static volatile sig_atomic_t received_signal;

static void signal_handler(int signum) {
    received_signal = signum;
}

static void print_usage(const char *program_name) {
    fprintf(stderr, "\n用法: \n");
    fprintf(stderr, "    %s [选项]\n", program_name);
    fprintf(stderr, "\n选项: \n");
    fprintf(stderr, "    -w <窗口名称>       监控的窗口名称，必填\n");
    fprintf(stderr, "    -a <窗口出现超时>   窗口出现的超时时间（秒），超时后输出 failed 事件并退出，默认为 0（无限制），正数最大为 %d 秒\n",
            INT_MAX / 1000);
    fprintf(stderr, "    -c                  窗口出现后继续监控，窗口关闭时输出 closed 事件；不指定则窗口出现后立即退出\n");
    fprintf(stderr, "    -g <关闭宽限期>     配合 -c，窗口连续消失指定秒数才确认关闭，默认 0（立即确认），最大 %d 秒\n",
            INT_MAX / 1000);
    fprintf(stderr, "\n事件通过 stdout 逐行输出: exists / closed / failed，其余日志输出到 stderr\n");
}

static bool parse_arguments(const int argc, char *argv[], options_t *opts) {
    int opt;
    while ((opt = getopt(argc, argv, "w:a:cg:")) != -1) {
        switch (opt) {
            case 'w': {
                opts->filter.title = optarg;
                break;
            }
            case 'a':
            case 'g': {
                char *endptr;
                errno = 0;
                const long timeout = strtol(optarg, &endptr, 10);
                if (endptr == optarg || *endptr != '\0' || errno == ERANGE ||
                    timeout < (opt == 'g' ? 0 : INT_MIN) || timeout > INT_MAX / 1000) {
                    fprintf(stderr, "错误: 无效的%s（最大 %d 秒）: %s\n",
                            opt == 'g' ? "关闭宽限期" : "窗口出现超时时间", INT_MAX / 1000, optarg);
                    return false;
                }
                if (opt == 'g') {
                    opts->close_grace_period = (int)timeout;
                } else {
                    opts->appear_timeout = (int)timeout;
                }
                break;
            }
            case 'c': {
                opts->watch_closed = true;
                break;
            }
            default: {
                print_usage(argv[0]);
                return false;
            }
        }
    }

    // 检查参数是否完整
    if (!opts->filter.title) {
        fprintf(stderr, "错误: 缺少必要参数\n");
        print_usage(argv[0]);
        return false;
    }

    return true;
}

// 输出带时间戳的日志到 stderr，不干扰 stdout 上的事件流
static void log_timestamped(const char *fmt, ...) {
    const time_t now = time(nullptr);
    const struct tm *tm_info = localtime(&now);
    char time_str[64];
    strftime(time_str, sizeof(time_str), "%H:%M:%S", tm_info);
    fprintf(stderr, "[%s] ", time_str);

    va_list args;
    va_start(args, fmt);
    vfprintf(stderr, fmt, args);
    va_end(args);
    fputc('\n', stderr);
}

// 向 stdout 输出一行事件 (exists/closed/failed)，供调用方读取分发
static void emit_event(const char *event) {
    printf("%s\n", event);
    fflush(stdout);
}

static int64_t monotonic_ms() {
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    return (int64_t)now.tv_sec * 1000 + now.tv_nsec / 1000000;
}

// 在检查退出标志和进入 ppoll 之间屏蔽信号，避免错过最后一次唤醒
static int wait_events(struct pollfd *fds, size_t count, int timeout_ms) {
    sigset_t blocked, previous;
    sigemptyset(&blocked);
    sigaddset(&blocked, SIGINT);
    sigaddset(&blocked, SIGTERM);
    if (sigprocmask(SIG_BLOCK, &blocked, &previous) < 0) return -1;

    const struct timespec timeout = {
        .tv_sec = timeout_ms / 1000,
        .tv_nsec = (timeout_ms % 1000) * 1000000L,
    };
    const int rc = received_signal ? 0 : ppoll(fds, count, timeout_ms < 0 ? nullptr : &timeout, &previous);
    const int error = errno;
    if (sigprocmask(SIG_SETMASK, &previous, nullptr) < 0) return -1;
    errno = error;
    return rc;
}

static window_presence_t query_windows(backend_set_t *set, const window_filter_t *filter) {
    window_presence_t result = WINDOW_ABSENT;
    set->pending = false;
    for (size_t i = 0; i < BACKEND_COUNT; ++i) {
        window_backend_t *backend = &set->backends[i];
        struct pollfd *fd = &set->fds[i];
        if (fd->fd < 0) continue;
        if (fd->revents & (POLLERR | POLLHUP | POLLNVAL)) {
            log_timestamped("%s 连接异常", backend->name);
            return WINDOW_UNKNOWN;
        }
        const window_presence_t presence = backend->query(backend, fd->revents, filter);
        if (presence == WINDOW_UNKNOWN) {
            log_timestamped("%s 查询窗口失败", backend->name);
            return WINDOW_UNKNOWN;
        }
        if (presence == WINDOW_PRESENT) result = WINDOW_PRESENT;
        fd->events = backend->events;
        if (backend->pending) set->pending = true;
    }
    return result;
}

static int run_loop(const options_t *opts, backend_set_t *set) {
    const int64_t start = monotonic_ms();
    watch_t watch = watch_start(start, opts->appear_timeout > 0 ? opts->appear_timeout * 1000 : 0,
                                opts->close_grace_period * 1000);
    // 首轮直接检查已有窗口，之后由窗口事件或截止时间唤醒
    while (!received_signal) {
        const window_presence_t presence = query_windows(set, &opts->filter);
        if (received_signal) break;
        if (presence == WINDOW_UNKNOWN) {
            emit_event("failed");
            return EXIT_FAILURE;
        }
        const int64_t now = monotonic_ms();
        switch (watch_update(&watch, presence == WINDOW_PRESENT, now)) {
            case WATCH_EXISTS:
                log_timestamped("窗口出现 (等待 %ld 秒)", (long)((now - start) / 1000));
                emit_event("exists");
                if (!opts->watch_closed) return EXIT_SUCCESS;
                break;
            case WATCH_GRACE_STARTED:
                log_timestamped("窗口消失，等待 %d 秒确认关闭", opts->close_grace_period);
                break;
            case WATCH_RESTORED:
                log_timestamped("窗口重新出现，取消关闭倒计时");
                break;
            case WATCH_CLOSED:
                log_timestamped("窗口已关闭，监测结束");
                emit_event("closed");
                return EXIT_SUCCESS;
            case WATCH_TIMEOUT:
                log_timestamped("窗口出现超时 (%d 秒)，退出", opts->appear_timeout);
                emit_event("failed");
                return EXIT_FAILURE;
            case WATCH_NONE:
                break;
        }

        int rc;
        do {
            const int timeout = set->pending ? 0 : watch_timeout_ms(&watch, monotonic_ms());
            rc = wait_events(set->fds, BACKEND_COUNT, timeout);
        } while (rc < 0 && errno == EINTR && !received_signal);
        if (received_signal) break;
        if (rc < 0) {
            perror("等待窗口事件失败");
            emit_event("failed");
            return EXIT_FAILURE;
        }
    }
    // 主动停止监控不能触发窗口关闭回调
    log_timestamped("收到信号 %d，停止监控", received_signal);
    if (watch.state == WATCH_WAITING) emit_event("failed");
    return received_signal;
}

int main(int argc, char *argv[]) {
    setlocale(LC_ALL, "");
    options_t opts = {};
    if (!parse_arguments(argc, argv, &opts)) return EXIT_FAILURE;
    fprintf(stderr, "窗口名称: %s\n", opts.filter.title);
    if (opts.appear_timeout > 0) fprintf(stderr, "窗口出现超时: %d 秒\n", opts.appear_timeout);

    struct sigaction sa = {.sa_handler = signal_handler};
    sigemptyset(&sa.sa_mask);
    if (sigaction(SIGINT, &sa, nullptr) < 0 || sigaction(SIGTERM, &sa, nullptr) < 0) {
        perror("安装信号处理器失败");
        return EXIT_FAILURE;
    }

    backend_set_t set = {};
    bool available = false;
    for (size_t i = 0; i < BACKEND_COUNT; ++i) {
        window_backend_t *backend = &set.backends[i];
        set.fds[i].fd = -1;
        if (!openers[i] || !openers[i](backend)) continue;
        set.fds[i].fd = backend->fd;
        fprintf(stderr, "窗口检测: %s\n", backend->name);
        available = true;
    }
    if (!available) {
        fprintf(stderr, "无法打开 X Display 或 Wayland Display\n");
        return EXIT_FAILURE;
    }
    const int result = run_loop(&opts, &set);
    for (size_t i = 0; i < BACKEND_COUNT; ++i) {
        window_backend_t *backend = &set.backends[i];
        if (backend->close) backend->close(backend->data);
    }
    return result;
}
