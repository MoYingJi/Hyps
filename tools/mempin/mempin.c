// mempin - 把另一个进程内存里的一个值钉在目标值上
//
// 按 profile 描述目标进程和定位方式，见 profile.h 和 profiles/ 目录
//
// 基于 https://github.com/everything411/fpsunlock 修改
// 以 MIT 许可分发，见 licenses/MIT-mempin.txt
//
// 编译:
//   gcc -o mempin mempin.c proc.c scan.c locate.c profiles.c profiles/*.c -std=gnu23 -Wall -Wextra -I.
//
// 无需 sudo 运行 (仅需设置一次):
//   sudo setcap cap_sys_ptrace+ep ./mempin
//
// 用法:
//   mempin --list
//   mempin <profile> [--strategy ID] [--pid PID] [--interval MS] [--fifo PATH | --dry-run] [--verbose] [--debug] [--] [值]
//
// 省略 PID 时按 profile 声明的进程名查找
// --dry-run 始终只读；省略值时初始只读，可通过 FIFO 设置目标值

#define _GNU_SOURCE  // NOLINT(bugprone-reserved-identifier)

#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <getopt.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include "proc.h"
#include "locate.h"
#include "profile.h"
#include "profiles/all.h"

static constexpr size_t ERR_LEN = 256;
static constexpr size_t MAX_CANDIDATES = 16;

typedef enum {
    EXIT_OK = 0,
    EXIT_USAGE = 1,
    EXIT_TARGET = 2,
    EXIT_PERMISSION = 3,
    EXIT_LOCATE = 4,
    EXIT_IO = 5,
} exit_status_t;

typedef struct {
    const profile_t *profile;
    const strategy_t *strategy;
    pid_t pid;
    int32_t target;
    bool has_target;
    int32_t interval;
    const char *fifo_path;
    bool verbose;
    bool debug;
} options_t;

typedef struct {
    proc_t *proc;
    uintptr_t addr;
    int32_t target;
    bool has_target;
    int32_t interval;
    int fifo_fd;
    bool verbose;
    // 行缓冲，用于解析 FIFO 里的每一行
    char line[64];
    size_t line_len;
    bool discarding_line;
    int32_t last_value;  // 上次看到的当前值
    bool observed;       // 是否已观测过（不能用 -1 当哨兵，-1 是合法值）
} ctx_t;

static volatile sig_atomic_t received_signal = 0;

static void print_profiles() {
    printf("可用的 profile:\n");
    for (size_t i = 0; i < MEMPIN_PROFILES.count; ++i) {
        const profile_t *p = MEMPIN_PROFILES.items[i];
        printf("  %-16s %s (进程: ", p->name, p->desc);
        for (size_t j = 0; j < p->procs.count; ++j) {
            printf("%s%s", j > 0 ? ", " : "", p->procs.items[j]);
        }
        printf(")\n");
        for (size_t j = 0; j < p->strategies.count; ++j) {
            printf("      %s\n", p->strategies.items[j]->id);
        }
    }
}

static void print_usage(const char *program) {
    fprintf(stderr, "用法: %s <profile> [--strategy ID] [--pid PID] [--interval MS] [--fifo PATH | --dry-run] [--verbose] [--debug] [--] [值]\n",
            program);
    fprintf(stderr, "默认同时扫描全部策略，取非空候选集的交集，必要时用已知构建表消歧。\n");
    fprintf(stderr, "      --strategy ID  仅使用指定策略，跳过其他策略的交叉验证，ID 见 --list\n");
    fprintf(stderr, "      --pid PID     目标进程，省略时按 profile 的进程名查找\n");
    fprintf(stderr, "      --interval    轮询间隔 (毫秒)，0 表示只执行一次，默认 5000\n");
    fprintf(stderr, "      --fifo PATH   每行一个整数开始或更新写入，空行切回只读\n");
    fprintf(stderr, "      --verbose     打印值的首次观测、外部变化与本程序写入\n");
    fprintf(stderr, "      --dry-run     全程只读，与 --fifo 互斥\n");
    fprintf(stderr, "      --debug       把定位/扫描细节输出到 stderr\n");
    fprintf(stderr, "      值            32 位有符号整数（含 0），负数前加 --，省略时初始只读\n");
    fprintf(stderr, "      --list        列出所有 profile\n");
    fprintf(stderr, "      -h, --help    显示本帮助\n");
    fprintf(stderr, "退出码: 0 正常结束，1 参数错误，2 目标不可用，3 权限不足，4 定位失败，5 I/O 错误\n");
    fprintf(stderr, "\n提示: 运行一次 'sudo setcap cap_sys_ptrace+ep %s' 后即可无需 sudo 运行\n", program);
}

// 解析十进制整数，允许结尾有空白
static bool parse_int(const char *text, int32_t minimum, int32_t *value) {
    errno = 0;
    char *end;
    const long long parsed = strtoll(text, &end, 10);
    if (end == text || errno == ERANGE || parsed < minimum || parsed > INT32_MAX) return false;
    while (isspace((unsigned char)*end)) ++end;
    if (*end != '\0') return false;
    *value = (int32_t)parsed;
    return true;
}

static bool parse_options(int argc, char **argv, options_t *opts) {
    const char *interval_text = nullptr;
    const char *pid_text = nullptr;
    const char *strategy_id = nullptr;
    bool dry_run = false;
    static const struct option long_options[] = {
        {"strategy", required_argument, nullptr, 's'},
        {"pid", required_argument, nullptr, 'p'},
        {"interval", required_argument, nullptr, 'i'},
        {"fifo", required_argument, nullptr, 'f'},
        {"verbose", no_argument, nullptr, 'v'},
        {"dry-run", no_argument, nullptr, 'd'},
        {"debug", no_argument, nullptr, 'D'},
        {"list", no_argument, nullptr, 'L'},
        {"help", no_argument, nullptr, 'h'},
        {nullptr, 0, nullptr, 0},
    };
    memset(opts, 0, sizeof(*opts));
    // 不使用 + 前缀: 允许选项出现在 profile 之后，getopt 会把选项排到非选项参数前面
    int opt;
    while ((opt = getopt_long(argc, argv, "s:p:i:f:vdLDh", long_options, nullptr)) != -1) {
        const char **slot;
        switch (opt) {
            case 's': slot = &strategy_id; break;
            case 'p': slot = &pid_text; break;
            case 'i': slot = &interval_text; break;
            case 'f': slot = &opts->fifo_path; break;
            case 'v': opts->verbose = true; continue;
            case 'd': dry_run = true; continue;
            case 'D': opts->debug = true; continue;
            case 'h':
                print_usage(argv[0]);
                exit(0);
            case 'L':
                print_profiles();
                exit(0);
            default:
                print_usage(argv[0]);
                return false;
        }
        // 同一个选项只能指定一次
        if (*slot != nullptr) {
            fprintf(stderr, "错误: 选项重复指定\n");
            return false;
        }
        *slot = optarg;
    }

    if (dry_run && opts->fifo_path != nullptr) {
        fprintf(stderr, "错误: --dry-run 与 --fifo 不能同时使用\n");
        return false;
    }

    // getopt 重排后，非选项参数依次是 profile 和可选的值
    if (argc - optind < 1 || argc - optind > 2) {
        print_usage(argv[0]);
        return false;
    }
    opts->profile = profile_find(argv[optind]);
    if (opts->profile == nullptr) {
        fprintf(stderr, "错误: 未知的 profile: %s\n", argv[optind]);
        print_profiles();
        return false;
    }
    if (strategy_id) {
        opts->strategy = profile_strategy(opts->profile, strategy_id);
        if (!opts->strategy) {
            fprintf(stderr, "错误: %s 没有策略 %s，可用策略见 --list\n", opts->profile->name, strategy_id);
            return false;
        }
    }
    opts->has_target = !dry_run && argc - optind == 2;
    if (opts->has_target && !parse_int(argv[optind + 1], INT32_MIN, &opts->target)) {
        fprintf(stderr, "错误: 无效的 32 位整数: %s\n", argv[optind + 1]);
        return false;
    }

    int32_t parsed = 0;
    if (pid_text != nullptr && !parse_int(pid_text, 1, &parsed)) {
        fprintf(stderr, "错误: PID 无效: %s\n", pid_text);
        return false;
    }
    opts->pid = pid_text != nullptr ? (pid_t)parsed : 0;

    opts->interval = 5000;
    if (interval_text != nullptr && !parse_int(interval_text, 0, &opts->interval)) {
        fprintf(stderr, "错误: 轮询间隔无效: %s\n", interval_text);
        return false;
    }
    return true;
}

// 省略 PID 时按 profile 声明的进程名查找
// 打印所选 PID；多个候选时取启动时间最新的，并列出全部
static bool select_pid(const options_t *opts, const profile_t *profile, pid_t *pid) {
    if (opts->pid != 0) {
        *pid = opts->pid;
        return true;
    }

    pid_t pids[MAX_CANDIDATES + 1];
    unsigned long long starttimes[MAX_CANDIDATES + 1];
    size_t count = 0;
    for (size_t index = 0; index < profile->procs.count; ++index) {
        count += proc_find_by_name(profile->procs.items[index], pids + count, starttimes + count,
                                   MAX_CANDIDATES + 1 - count);
        if (count > MAX_CANDIDATES) {
            fprintf(stderr, "错误: 候选进程过多，请用 --pid 指定\n");
            return false;
        }
    }
    if (count == 0) {
        fprintf(stderr, "错误: 没有找到 %s 的进程，请确认游戏正在运行，或用 --pid 指定\n",
                profile->procs.count ? profile->procs.items[0] : profile->name);
        return false;
    }

    size_t best = 0;
    for (size_t index = 0; index < count; ++index) {
        if (starttimes[index] == 0) {
            fprintf(stderr, "错误: 无法确认候选进程的启动时间，请用 --pid 指定\n");
            return false;
        }
        if (starttimes[index] > starttimes[best]) best = index;
    }
    *pid = pids[best];
    if (count > 1) {
        fprintf(stderr, "找到 %zu 个候选进程:", count);
        for (size_t i = 0; i < count; ++i) fprintf(stderr, " %d", pids[i]);
        fprintf(stderr, "\n自动选择启动时间最新的 PID %d\n", pids[best]);
    } else {
        fprintf(stderr, "自动选择 PID %d\n", pids[best]);
    }
    return true;
}

static void print_timestamp() {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    printf("[%lld.%09ld] ", (long long)ts.tv_sec, ts.tv_nsec);
}

static void log_event(const ctx_t *ctx, const char *what, int32_t before, int32_t after) {
    if (!ctx->verbose) return;
    print_timestamp();
    printf("%s: %d -> %d\n", what, before, after);
    fflush(stdout);
}

static void print_current(int32_t value) {
    printf("当前值: %d\r", value);
    fflush(stdout);
}

// 检查一次当前值，需要时写入目标值
// 返回 false 表示目标进程已退出或不可写
static bool sync_once(ctx_t *ctx) {
    int32_t current;

    if (!proc_read(ctx->proc, ctx->addr, &current, sizeof(current))) return false;

    if (!ctx->has_target) {
        print_current(current);
        return true;
    }

    if (!ctx->observed) {
        ctx->observed = true;
        if (ctx->verbose) {
            print_timestamp();
            printf("首次观测: %d\n", current);
            fflush(stdout);
        }
    } else if (current != ctx->last_value) {
        log_event(ctx, "值变化", ctx->last_value, current);
    }

    // 只在当前值不等于目标值时写入
    if (current != ctx->target) {
        if (!proc_write(ctx->proc, ctx->addr, &ctx->target, sizeof(ctx->target))) return false;
        log_event(ctx, "写入", current, ctx->target);
    }

    ctx->last_value = ctx->target;
    return true;
}

// 解析 FIFO 里的一行并更新目标值
// 收到新值时开始写入，收到空行时回到只读模式，无法解析的内容被忽略
static void apply_fifo_line(ctx_t *ctx) {
    ctx->line[ctx->line_len] = '\0';
    if (ctx->line_len == 0) {
        ctx->has_target = false;
        ctx->observed = false;
        printf("已切换到只读模式\n");
        return;
    }

    if (!parse_int(ctx->line, INT32_MIN, &ctx->target)) {
        fprintf(stderr, "错误: 忽略无法解析的值: %s\n", ctx->line);
    } else {
        ctx->has_target = true;
        printf("目标值已更新为: %d\n", ctx->target);
    }
}

// 读取 FIFO 中已到达的数据，返回 false 表示 FIFO 不可读
static bool handle_fifo(ctx_t *ctx) {
    char chunk[128];

    while (!received_signal) {
        const ssize_t n = read(ctx->fifo_fd, chunk, sizeof(chunk));
        if (n == -1) {
            if (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK) return true;
            perror("读取 FIFO 失败");
            return false;
        }
        if (n == 0) return true;

        for (ssize_t i = 0; i < n; ++i) {
            const char ch = chunk[i];
            if (ctx->discarding_line) {
                if (ch == '\n') ctx->discarding_line = false;
                continue;
            }
            if (ch == '\0') {
                fprintf(stderr, "错误: 忽略从 FIFO 收到的含空字符的值\n");
                ctx->line_len = 0;
                ctx->discarding_line = true;
                continue;
            }
            if (ch != '\n') {
                if (ctx->line_len == sizeof(ctx->line) - 1) {
                    fprintf(stderr, "错误: 忽略从 FIFO 收到的超长行\n");
                    ctx->line_len = 0;
                    ctx->discarding_line = true;
                } else {
                    ctx->line[ctx->line_len++] = ch;
                }
                continue;
            }
            apply_fifo_line(ctx);
            ctx->line_len = 0;
        }
    }
    return true;
}

static bool remove_owned_fifo(const char *path, const struct stat *created) {
    struct stat current;
    if (lstat(path, &current) == -1) return errno == ENOENT;
    if (created->st_dev != current.st_dev || created->st_ino != current.st_ino) return true;
    return unlink(path) == 0 || errno == ENOENT;
}

static int open_fifo(const char *path, struct stat *created) {
    const bool owned = mkfifo(path, 0600) == 0;
    if (!owned && errno != EEXIST) {
        perror("创建 FIFO 失败");
        return -1;
    }

    struct stat entry;
    if (lstat(path, &entry) == -1 || !S_ISFIFO(entry.st_mode) || entry.st_uid != getuid()) {
        fprintf(stderr, "错误: 路径必须是当前用户拥有的 FIFO: %s\n", path);
        return -1;
    }
    const int fd = open(path, O_RDWR | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC);
    struct stat opened;
    if (fd == -1) {
        perror("打开 FIFO 失败");
    } else if (fstat(fd, &opened) == -1 || opened.st_dev != entry.st_dev || opened.st_ino != entry.st_ino) {
        fprintf(stderr, "错误: 打开时 FIFO 已变更: %s\n", path);
    } else if (flock(fd, LOCK_EX | LOCK_NB) == -1) {
        perror("无法独占 FIFO");
        close(fd);
        return -1;
    } else {
        if (owned) *created = opened;
        return fd;
    }
    if (owned && !remove_owned_fifo(path, &entry)) perror("清理 FIFO 失败");
    if (fd != -1) close(fd);
    return -1;
}

static void signal_handler(int sig) {
    received_signal = sig;
}

static exit_status_t io_error(int error) {
    if (error == ESRCH) return EXIT_TARGET;
    if (error == EPERM || error == EACCES) return EXIT_PERMISSION;
    return EXIT_IO;
}

static exit_status_t run_loop(ctx_t *ctx) {
    const struct timespec timeout = {
        .tv_sec = ctx->interval / 1000,
        .tv_nsec = (ctx->interval % 1000) * 1000000L,
    };
    struct pollfd fds[] = {
        {.fd = proc_pid_fd(ctx->proc), .events = POLLIN},
        {.fd = ctx->fifo_fd, .events = POLLIN},
    };
    sigset_t blocked, previous;
    sigemptyset(&blocked);
    sigaddset(&blocked, SIGINT);
    sigaddset(&blocked, SIGTERM);

    while (!received_signal) {
        if (!sync_once(ctx)) {
            const int error = proc_last_io_errno(ctx->proc);
            if (error == ESRCH) break;
            fprintf(stderr, "错误: 读写目标值失败: %s\n", strerror(error));
            return io_error(error);
        }
        if (ctx->interval == 0) break;

        if (sigprocmask(SIG_BLOCK, &blocked, &previous) == -1) return EXIT_IO;
        const int ready = received_signal ? 0 : ppoll(fds, 2, &timeout, &previous);
        const int poll_error = errno;
        if (sigprocmask(SIG_SETMASK, &previous, nullptr) == -1) return EXIT_IO;
        if (received_signal) break;
        if (ready == -1) {
            if (poll_error == EINTR) continue;
            fprintf(stderr, "错误: 等待事件失败: %s\n", strerror(poll_error));
            return EXIT_IO;
        }

        if (fds[0].revents & (POLLIN | POLLHUP)) {
            printf("目标进程已退出\n");
            break;
        }
        if ((fds[0].revents & (POLLERR | POLLNVAL)) || (fds[1].revents & (POLLERR | POLLHUP | POLLNVAL))) {
            fprintf(stderr, "错误: 进程或 FIFO 监听失败\n");
            return EXIT_IO;
        }
        if ((fds[1].revents & POLLIN) && !handle_fifo(ctx)) return EXIT_IO;
    }
    if (received_signal) printf("收到信号 %d，正在退出\n", received_signal);
    return EXIT_OK;
}

int main(int argc, char **argv) {
    options_t opts;
    if (!parse_options(argc, argv, &opts)) return EXIT_USAGE;
    const profile_t *profile = opts.profile;

    struct sigaction sa = {.sa_handler = signal_handler};
    sigemptyset(&sa.sa_mask);
    sigaction(SIGINT, &sa, nullptr);
    sigaction(SIGTERM, &sa, nullptr);

    pid_t pid = 0;
    if (!select_pid(&opts, profile, &pid)) return EXIT_TARGET;

    // profile 声明的任意一个进程名都可以
    proc_t *proc = nullptr;
    bool opened = false;
    for (size_t i = 0; i < profile->procs.count && !opened; ++i) {
        const proc_err_t result = proc_open(&proc, profile->procs.items[i], pid);
        if (result == PROC_NO_MEMORY) {
            fprintf(stderr, "错误: 内存不足\n");
            return EXIT_IO;
        }
        opened = result == PROC_OK;
    }
    if (!opened) {
        fprintf(stderr, "错误: PID %d 不是 %s 的进程\n", pid, profile->name);
        return EXIT_TARGET;
    }

    // 提前探测读取权限：没有 cap_sys_ptrace 且目标不是本程序子进程时，
    // process_vm_readv 会失败，若不区分会被误报成「未找到特征码」
    if (!proc_probe_readable(proc)) {
        const int error = proc_last_io_errno(proc);
        fprintf(stderr, "错误: 无法读取目标进程内存 (%s)\n", strerror(error));
        if (io_error(error) == EXIT_PERMISSION) {
            fprintf(stderr, "请检查 cap_sys_ptrace 权限及可执行文件所在挂载点的 nosuid 选项\n");
        }
        proc_close(proc);
        return io_error(error);
    }

    locate_status_t status = LOCATE_FAILED;
    char err[ERR_LEN] = "";
    struct timespec begin, end;
    const bool timed = opts.debug && clock_gettime(CLOCK_MONOTONIC, &begin) == 0;
    uintptr_t addr = profile_locate(profile, opts.strategy, proc, opts.debug, &status, err, sizeof(err));
    if (timed && clock_gettime(CLOCK_MONOTONIC, &end) == 0) {
        const double ms = (end.tv_sec - begin.tv_sec) * 1000.0 + (end.tv_nsec - begin.tv_nsec) / 1e6;
        fprintf(stderr, "[debug] 定位耗时 %.2f ms\n", ms);
    }
    if (addr == 0) {
        fprintf(stderr, "错误: 无法定位目标值: %s\n", err);
        proc_close(proc);
        return EXIT_LOCATE;
    }
    printf("目标地址: 0x%lx (定位方式: %s)\n", (unsigned long)addr,
           status == LOCATE_STRUCTURAL ? "结构校验" : "构建表");

    // 未列出的字段由聚合初始化清零
    ctx_t ctx = {
        .proc = proc,
        .addr = addr,
        .target = opts.target,
        .has_target = opts.has_target,
        .interval = opts.interval,
        .fifo_fd = -1,
        .verbose = opts.verbose,
    };
    if (!ctx.has_target) printf("只读模式\n");

    struct stat created = {};
    if (opts.fifo_path != nullptr) {
        ctx.fifo_fd = open_fifo(opts.fifo_path, &created);
        if (ctx.fifo_fd == -1) {
            proc_close(proc);
            return EXIT_IO;
        }
    }

    exit_status_t result = run_loop(&ctx);
    if (S_ISFIFO(created.st_mode) && !remove_owned_fifo(opts.fifo_path, &created)) {
        perror("清理 FIFO 失败");
        result = EXIT_IO;
    }
    if (ctx.fifo_fd != -1) close(ctx.fifo_fd);
    proc_close(proc);
    return result;
}
