#pragma once

// 定位原语: 特征码扫描、跳转指令解码、RIP 相对寻址解码
// profile 用这些原语拼装出自己的定位逻辑，原语本身不含任何游戏知识

#include <stdint.h>

#include "proc.h"

// 特征码中的通配字节，匹配任意值
static constexpr int16_t SCAN_ANY = INT16_MIN;

typedef bool (*scan_hit_fn)(const proc_t *proc, uintptr_t section_start, uintptr_t addr, void *user);

bool scan_matches(const uint8_t *buf, const int16_t *pattern, size_t len);
bool scan_module(const proc_t *proc, const module_t *module, const int16_t *pattern, size_t len,
                 scan_hit_fn on_hit, void *user);

// addr 处是 call / jmp (E8 / E9) 时计算它的目标地址，否则返回 false
bool scan_rel_jump_target(const proc_t *proc, uintptr_t addr, uintptr_t *target);

// 沿 addr 处开始的连续 call / jmp 链前进，最多 max_hops 跳
// 返回链尾地址；任何一步读取失败或不是跳转指令时返回 0
uintptr_t scan_follow_jumps(const proc_t *proc, uintptr_t addr, int max_hops);

// addr 处是「RIP 相对寻址的 32 位操作数」指令时，计算操作数地址
// inst_len 为指令长度，操作数位于指令末尾的 4 字节
// 例如 mov [rip+d], ecx (89 0D d32) 的 inst_len 为 6
bool scan_rip_operand(const proc_t *proc, uintptr_t addr, size_t inst_len, uintptr_t *operand);
