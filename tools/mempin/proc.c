// 目标进程的访问，接口见 proc.h
// 读写内存与 maps 解析沿用 everything411/fpsunlock 的做法 (process_vm_readv / process_vm_writev)

#define _GNU_SOURCE  // NOLINT(bugprone-reserved-identifier)

#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/syscall.h>
#include <sys/uio.h>
#include <unistd.h>

#include "proc.h"

struct proc {
    pid_t pid;
    int pid_fd;
    char *maps_buf;      // 整个 maps 文件的内容，mapping_t.path 指向这里
    mapping_t *mappings;
    int mapping_count;
    bool maps_loaded;
    int last_io_errno;
};

// 取路径末段，分隔符同时接受正斜杠和反斜杠
static const char *path_basename(const char *path) {
    const char *base = path;
    for (const char *p = path; *p; ++p) {
        if (*p == '/' || *p == '\\') base = p + 1;
    }
    return base;
}

static bool same_basename(const char *path, const char *name) {
    return strcmp(path_basename(path), name) == 0;
}

bool proc_cmdline_matches(pid_t pid, const char *exe) {
    if (pid < 1 || exe == nullptr) return false;

    char path[64];
    snprintf(path, sizeof(path), "/proc/%d/cmdline", pid);
    FILE *fp = fopen(path, "rb");
    if (!fp) return false;

    char cmdline[4096] = {};
    const size_t n = fread(cmdline, 1, sizeof(cmdline) - 1, fp);
    fclose(fp);
    if (n == 0) return false;

    // cmdline 以 NUL 分隔各个参数，第一个参数是可执行文件路径
    return same_basename(cmdline, exe);
}

// 读取进程启动时间 (/proc/<pid>/stat 第 22 个字段)，失败返回 0
static unsigned long long process_starttime(pid_t pid) {
    char path[64];
    snprintf(path, sizeof(path), "/proc/%d/stat", pid);
    FILE *fp = fopen(path, "r");
    if (!fp) return 0;

    char *line = nullptr;
    size_t cap = 0;
    unsigned long long start = 0;
    if (getline(&line, &cap, fp) != -1) {
        // comm 可能含空格和括号，去掉 "pid (comm) " 前缀后字段才能对齐
        const char *close_paren = strrchr(line, ')');
        if (close_paren != nullptr) {
            int field = 3;
            const char *p = close_paren + 2;
            while (*p != '\0' && field < 22) {
                if (*p == ' ') ++field;
                ++p;
            }
            if (field == 22) start = strtoull(p, nullptr, 10);
        }
    }
    free(line);
    fclose(fp);
    return start;
}

size_t proc_find_by_name(const char *exe, pid_t *pids, unsigned long long *starttimes, size_t max) {
    DIR *const dir = opendir("/proc");
    if (dir == nullptr) return 0;

    size_t count = 0;
    struct dirent *entry = readdir(dir);
    while (entry != nullptr && count < max) {
        // 目录名不是纯数字时不是进程
        char *end;
        const long value = strtol(entry->d_name, &end, 10);
        const bool matches = entry->d_name[0] >= '0' && *end == '\0';
        if (matches) {
            const pid_t pid = (pid_t)value;
            if (proc_cmdline_matches(pid, exe)) {
                pids[count] = pid;
                if (starttimes != nullptr) starttimes[count] = process_starttime(pid);
                ++count;
            }
        }
        entry = readdir(dir);
    }
    closedir(dir);
    return count;
}

proc_err_t proc_open(proc_t **out, const char *exe, pid_t pid) {
    *out = nullptr;
    if (!proc_cmdline_matches(pid, exe)) return PROC_NOT_MATCH;

    proc_t *proc = calloc(1, sizeof(*proc));
    if (proc == nullptr) return PROC_NO_MEMORY;
    proc->pid = pid;
    // 内核不支持 pidfd 时返回 -1，之后退回定时轮询
    const long fd = syscall(SYS_pidfd_open, pid, 0);
    proc->pid_fd = fd == -1 ? -1 : (int)fd;

    *out = proc;
    return PROC_OK;
}

void proc_close(proc_t *proc) {
    if (proc == nullptr) return;
    if (proc->pid_fd >= 0) close(proc->pid_fd);
    free(proc->maps_buf);
    free(proc->mappings);
    free(proc);
}

int proc_pid_fd(const proc_t *proc) {
    return proc->pid_fd;
}

bool proc_read(const proc_t *proc, uintptr_t addr, void *buf, size_t size) {
    const struct iovec local = { .iov_base = buf, .iov_len = size };
    const struct iovec remote = { .iov_base = (void *)addr, .iov_len = size };
    const ssize_t n = process_vm_readv(proc->pid, &local, 1, &remote, 1, 0);
    ((proc_t *)proc)->last_io_errno = n == (ssize_t)size ? 0 : (n < 0 ? errno : EIO);

    return n == (ssize_t)size;
}

bool proc_write(const proc_t *proc, uintptr_t addr, const void *buf, size_t size) {
    const struct iovec local = { .iov_base = (void *)buf, .iov_len = size };
    const struct iovec remote = { .iov_base = (void *)addr, .iov_len = size };
    const ssize_t n = process_vm_writev(proc->pid, &local, 1, &remote, 1, 0);
    ((proc_t *)proc)->last_io_errno = n == (ssize_t)size ? 0 : (n < 0 ? errno : EIO);

    return n == (ssize_t)size;
}

int proc_last_io_errno(const proc_t *proc) {
    return proc->last_io_errno;
}

bool proc_probe_readable(const proc_t *proc) {
    const mapping_t *mappings;
    const int count = proc_mappings(proc, &mappings);
    if (count <= 0) {
        ((proc_t *)proc)->last_io_errno = errno == ENOENT ? ESRCH : errno;
        return false;
    }
    for (int i = 0; i < count; ++i) {
        if (mappings[i].perms[0] != 'r') continue;
        uint8_t byte;
        return proc_read(proc, mappings[i].start, &byte, 1);
    }
    ((proc_t *)proc)->last_io_errno = EIO;
    return false;
}

// 解析一行 maps，字段依次为 起始地址 结束地址 权限 文件偏移 设备号 inode 路径
// 路径可以不存在，解析后 mapping->path 指向 line 内部
static bool parse_mapping_line(char *line, mapping_t *mapping) {
    char *cursor = line;
    char *endptr;

    errno = 0;
    unsigned long long value = strtoull(cursor, &endptr, 16);
    if (endptr == cursor || errno == ERANGE || value > UINTPTR_MAX || *endptr != '-') return false;
    mapping->start = (uintptr_t)value;
    cursor = endptr + 1;

    errno = 0;
    value = strtoull(cursor, &endptr, 16);
    if (endptr == cursor || errno == ERANGE || value > UINTPTR_MAX || value < mapping->start) return false;
    mapping->end = (uintptr_t)value;
    cursor = endptr;

    while (isspace((unsigned char)*cursor)) ++cursor;
    // 权限固定为 4 个字符
    for (int i = 0; i < 4; ++i) {
        if (cursor[i] == '\0' || isspace((unsigned char)cursor[i])) return false;
        mapping->perms[i] = cursor[i];
    }
    mapping->perms[4] = '\0';
    if (!isspace((unsigned char)cursor[4])) return false;
    cursor += 5;

    // 跳过文件偏移、设备号和 inode
    for (int i = 0; i < 3; ++i) {
        while (isspace((unsigned char)*cursor)) ++cursor;
        if (*cursor == '\0' || isspace((unsigned char)*cursor)) return false;
        if (i == 0) {
            // 第一个字段是文件偏移，模块基址所在映射的偏移为 0
            errno = 0;
            mapping->offset = strtoull(cursor, &endptr, 16);
            if (endptr == cursor || errno == ERANGE) return false;
            cursor = endptr;
        } else {
            while (*cursor != '\0' && !isspace((unsigned char)*cursor)) ++cursor;
        }
    }

    while (isspace((unsigned char)*cursor)) ++cursor;
    line[strcspn(line, "\n")] = '\0';
    mapping->path = cursor;
    return true;
}

// 把整个 maps 读进一块缓冲区并逐行解析，结果缓存在 proc_t 中
static int load_mappings(proc_t *proc) {
    char path[64];
    snprintf(path, sizeof(path), "/proc/%d/maps", proc->pid);
    FILE *fp = fopen(path, "r");
    if (fp == nullptr) return -1;

    // 先把整个 maps 读进一块缓冲区，必须全部读完再解析
    // mapping_t.path 指向这块缓冲区，若边读边 realloc，缓冲区搬移后之前保存的 path 就变成野指针
    char *content = nullptr;
    size_t len = 0;
    size_t cap = 0;
    char *line = nullptr;
    size_t line_cap = 0;
    ssize_t n;
    while ((n = getline(&line, &line_cap, fp)) >= 0) {
        if ((size_t)n >= SIZE_MAX - len) {
            free(line);
            free(content);
            fclose(fp);
            errno = EOVERFLOW;
            return -1;
        }
        const size_t need = len + (size_t)n + 1;
        if (content == nullptr || need > cap) {
            size_t new_cap = cap == 0 ? 4096 : cap;
            while (new_cap < need) new_cap = new_cap > SIZE_MAX / 2 ? need : new_cap * 2;
            char *const grown = realloc(content, new_cap);
            if (grown == nullptr) {
                free(line);
                free(content);
                fclose(fp);
                return -1;
            }
            content = grown;
            cap = new_cap;
        }
        // getline 的缓冲区以 NUL 结尾，连同它一起复制，最终 content 是一串以 NUL 分隔的行
        memcpy(content + len, line, (size_t)n + 1);
        len += (size_t)n + 1;
    }
    const int read_error = feof(fp) ? 0 : (errno ? errno : EIO);
    free(line);
    fclose(fp);
    if (read_error || len == 0) {
        free(content);
        errno = read_error ? read_error : ESRCH;
        return -1;
    }

    // 缓冲区已稳定，逐行就地解析，path 指针可安全指向其中
    int count = 0;
    int capacity = 256;
    mapping_t *mappings = malloc((size_t)capacity * sizeof(*mappings));
    if (mappings == nullptr) {
        free(content);
        return -1;
    }
    const char *end_buf = content + len;
    for (char *p = content; p < end_buf; ) {
        const size_t line_len = strlen(p);
        if (line_len == 0) {
            ++p;
            continue;
        }
        if (count == capacity) {
            const int new_capacity = capacity * 2;
            mapping_t *const grown = realloc(mappings, (size_t)new_capacity * sizeof(*mappings));
            if (grown == nullptr) {
                free(content);
                free(mappings);
                return -1;
            }
            mappings = grown;
            capacity = new_capacity;
        }
        if (parse_mapping_line(p, &mappings[count])) ++count;
        p += line_len + 1;
    }

    if (count == 0) {
        free(content);
        free(mappings);
        errno = EIO;
        return -1;
    }
    proc->maps_buf = content;
    proc->mappings = mappings;
    proc->mapping_count = count;
    proc->maps_loaded = true;
    return count;
}

int proc_mappings(const proc_t *proc, const mapping_t **out) {
    // 缓存只在第一次调用时建立，对外保持 const
    proc_t *const writable = (proc_t *)proc;
    if (!writable->maps_loaded) {
        const int count = load_mappings(writable);
        if (count < 0) return -1;
    }
    *out = proc->mappings;
    return proc->mapping_count;
}

bool proc_module(const proc_t *proc, const char *name, module_t *module) {
    const mapping_t *mappings;
    const int count = proc_mappings(proc, &mappings);
    int first = 0;
    while (first < count && (mappings[first].offset != 0 || !same_basename(mappings[first].path, name))) {
        ++first;
    }
    if (first >= count) return false;

    const uintptr_t base = mappings[first].start;
    const size_t header_size = mappings[first].end - base;
    uint8_t dos[64];
    if (header_size < sizeof(dos) || !proc_read(proc, base, dos, sizeof(dos)) || memcmp(dos, "MZ", 2)) return false;

    uint32_t pe_offset;
    memcpy(&pe_offset, dos + 0x3C, sizeof(pe_offset));
    uint8_t header[4 + 20 + 60];
    if (pe_offset > header_size || header_size - pe_offset < sizeof(header)) return false;
    if (!proc_read(proc, base + pe_offset, header, sizeof(header)) || memcmp(header, "PE\0\0", 4)) return false;
    uint16_t magic;
    memcpy(&magic, header + 24, sizeof(magic));
    if (magic != 0x20B) return false;

    uint32_t timestamp, image_size;
    memcpy(&timestamp, header + 8, sizeof(timestamp));
    memcpy(&image_size, header + 24 + 56, sizeof(image_size));
    if (image_size < header_size || image_size > UINTPTR_MAX - base) return false;
    const uintptr_t end = base + image_size;
    uintptr_t mapped_end = mappings[first].end;
    for (int index = first + 1; index < count && mapped_end < end; ++index) {
        if (mappings[index].start != mapped_end) return false;
        mapped_end = mappings[index].end;
    }
    if (mapped_end < end) return false;
    *module = (module_t){.start = base, .end = end, .timestamp = timestamp};
    return true;
}

bool proc_writable_value(const proc_t *proc, const module_t *module, uintptr_t addr) {
    if (addr < module->start || addr >= module->end || module->end - addr < sizeof(int32_t)) return false;
    const mapping_t *mappings;
    const int count = proc_mappings(proc, &mappings);
    for (int index = 0; index < count; ++index) {
        const mapping_t *mapping = &mappings[index];
        if (addr < mapping->start || addr >= mapping->end) continue;
        return mapping->perms[1] == 'w' && mapping->end - addr >= sizeof(int32_t);
    }
    return false;
}
