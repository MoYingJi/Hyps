#pragma once

// 目标进程的访问: 进程名匹配、按进程名找 PID、maps 解析、读写内存、退出感知
// 这一层不做任何与游戏有关的判断

#include <stdint.h>
#include <sys/types.h>

typedef struct {
    uintptr_t start;
    uintptr_t end;
    char perms[5];
    uint64_t offset;
    const char *path;  // 指向 maps 行缓冲区，随 proc_t 释放而失效
} mapping_t;

// 进程打开失败的原因
typedef enum {
    PROC_OK = 0,
    PROC_NOT_MATCH,   // 进程不存在，或可执行文件名不是 profile 声明的名字
    PROC_NO_MEMORY
} proc_err_t;

// 目标进程的句柄，字段只读，由引擎创建和释放
typedef struct proc proc_t;

// 进程 cmdline 的第一个参数 (可执行文件路径) 的末段是否为 exe
bool proc_cmdline_matches(pid_t pid, const char *exe);

// 在 /proc 中查找可执行文件名等于 exe 的进程
// 候选写入 pids，最多 max 个，返回找到的数量；每个候选的启动时间写入 starttimes (可为 nullptr)
size_t proc_find_by_name(const char *exe, pid_t *pids, unsigned long long *starttimes, size_t max);

// 打开/关闭目标进程句柄
proc_err_t proc_open(proc_t **out, const char *exe, pid_t pid);
void proc_close(proc_t *proc);

// 进程退出时变为可读的 fd，内核不支持 pidfd 时为 -1
int proc_pid_fd(const proc_t *proc);

// 以下函数需要 proc_open 成功后调用
bool proc_read(const proc_t *proc, uintptr_t addr, void *buf, size_t size);
bool proc_write(const proc_t *proc, uintptr_t addr, const void *buf, size_t size);

// 最近一次 proc_read/proc_write 失败的 errno，成功时为 0
int proc_last_io_errno(const proc_t *proc);
// 探测是否有权限读取目标进程内存：从第一段可读映射读 1 字节
bool proc_probe_readable(const proc_t *proc);

// 取目标进程的 maps，返回映射数量，失败返回 -1。结果缓存在 proc_t 内部，随 proc_t 释放而失效
int proc_mappings(const proc_t *proc, const mapping_t **out);

typedef struct {
    uintptr_t start;
    uintptr_t end;
    uint32_t timestamp;
} module_t;

bool proc_module(const proc_t *proc, const char *name, module_t *module);
bool proc_writable_value(const proc_t *proc, const module_t *module, uintptr_t addr);
