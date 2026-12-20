#pragma once

// 定位原语: 特征码扫描、跳转指令解码、RIP 相对寻址解码
// profile 用这些原语拼装出自己的定位逻辑，原语本身不含任何游戏知识

#include <stdint.h>

#include "proc.h"

// 特征码中的通配字节，匹配任意值
static constexpr int16_t WILD = INT16_MIN;

typedef bool (*scan_hit_fn)(const proc_t *proc, uintptr_t section_start, uintptr_t addr, void *user);

// anchor 指定用于快速筛选的固定字节下标，完整匹配仍检查所有非通配字节
typedef struct {
    const int16_t *bytes;
    size_t len;
    size_t anchor;
} pattern_t;

// 在文件作用域使用，匿名数组具有静态存储期，sizeof 只计算长度
#define PATTERN(index, ...) {                                         \
    .bytes = (const int16_t[]){__VA_ARGS__},                          \
    .len = sizeof((const int16_t[]){__VA_ARGS__}) / sizeof(int16_t),  \
    .anchor = (index),                                                \
}

typedef struct {
    pattern_t pattern;
    scan_hit_fn on_hit;
    void *user;
} scan_job_t;

bool scan_module_many(const proc_t *proc, const module_t *module, const scan_job_t *jobs, size_t count);
bool scan_matches(const uint8_t *buf, const pattern_t *pattern);
bool scan_module(const proc_t *proc, const module_t *module, const pattern_t *pattern,
                 scan_hit_fn on_hit, void *user);

// 区分结构不匹配和读取失败，后者意味着扫描不完整
typedef enum {
    SCAN_CHAIN_OK,
    SCAN_CHAIN_LIMIT,
    SCAN_CHAIN_IO,
} scan_chain_status_t;

// 跟随最多 max_hops 条连续的 call/jmp，成功时写出第一条非跳转指令地址
scan_chain_status_t scan_follow_jumps(const proc_t *proc, uintptr_t addr, unsigned max_hops, uintptr_t *tail);

// addr 处是「RIP 相对寻址的 32 位操作数」指令时，计算操作数地址
// inst_len 为指令长度，操作数位于指令末尾的 4 字节
// 例如 mov [rip+d], ecx (89 0D d32) 的 inst_len 为 6
bool scan_rip_operand(const proc_t *proc, uintptr_t addr, size_t inst_len, uintptr_t *operand);
