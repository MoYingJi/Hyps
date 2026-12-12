// 定位原语，接口见 scan.h

#define _GNU_SOURCE  // NOLINT(bugprone-reserved-identifier)

#include "scan.h"

// 每次 process_vm_readv 读取的块大小
static constexpr size_t CHUNK_SIZE = 4096;

bool scan_matches(const uint8_t *buf, const int16_t *pattern, size_t len) {
    for (size_t index = 0; index < len; ++index) {
        if (pattern[index] != SCAN_ANY && pattern[index] != buf[index]) return false;
    }
    return true;
}

// 在 [start, end) 内分块扫描，每次匹配调用 on_hit
static bool scan_range(const proc_t *proc, uintptr_t start, uintptr_t end,
                       const int16_t *pattern, size_t len, scan_hit_fn on_hit, void *user) {
    uint8_t buf[CHUNK_SIZE];
    // 相邻两块之间保留 len - 1 字节的重叠，跨块的匹配才不会漏掉
    const size_t step = sizeof(buf) - (len - 1);
    uintptr_t offset = 0;
    const uintptr_t remaining = end - start;

    while (offset < remaining) {
        // 读取范围不越过 end，映射末尾不会读到相邻的映射
        const size_t want = remaining - offset < sizeof(buf) ? (size_t)(remaining - offset) : sizeof(buf);
        const bool is_last = offset + want >= remaining;
        if (!proc_read(proc, start + offset, buf, want)) return false;
        for (size_t index = 0; index + len <= want; ++index) {
            if (!scan_matches(buf + index, pattern, len)) continue;
            if (!on_hit(proc, start, start + offset + index, user)) return false;
        }

        if (is_last) break;
        offset += step;
    }
    return true;
}

bool scan_module(const proc_t *proc, const module_t *module, const int16_t *pattern, size_t len,
                 scan_hit_fn on_hit, void *user) {
    if (len == 0 || len > CHUNK_SIZE) return false;
    const mapping_t *mappings;
    const int count = proc_mappings(proc, &mappings);
    if (count < 0) return false;
    for (int index = 0; index < count; ++index) {
        const mapping_t *mapping = &mappings[index];
        if (mapping->start < module->start || mapping->start >= module->end || mapping->perms[2] != 'x') continue;
        const uintptr_t end = mapping->end < module->end ? mapping->end : module->end;
        if (!scan_range(proc, mapping->start, end, pattern, len, on_hit, user)) return false;
    }
    return true;
}

bool scan_rel_jump_target(const proc_t *proc, uintptr_t addr, uintptr_t *target) {
    // E8 是 call，E9 是 jmp，后面跟 4 字节相对位移
    uint8_t op;
    if (!proc_read(proc, addr, &op, 1)) return false;
    if (op != 0xE8 && op != 0xE9) return false;
    int32_t disp;
    if (!proc_read(proc, addr + 1, &disp, sizeof(disp))) return false;
    *target = (uintptr_t)((intptr_t)addr + 5 + disp);
    return true;
}

uintptr_t scan_follow_jumps(const proc_t *proc, uintptr_t addr, int max_hops) {
    uintptr_t current = addr;

    for (int i = 0; i < max_hops; ++i) {
        uintptr_t next;
        // 不是跳转指令时说明已经到达目标位置
        if (!scan_rel_jump_target(proc, current, &next)) return current;
        current = next;
    }
    return 0;
}

bool scan_rip_operand(const proc_t *proc, uintptr_t addr, size_t inst_len, uintptr_t *operand) {
    // RIP 相对寻址的位移从下一条指令的地址开始计算
    int32_t disp;
    if (!proc_read(proc, addr + inst_len - sizeof(disp), &disp, sizeof(disp))) return false;
    *operand = (uintptr_t)((intptr_t)addr + (intptr_t)inst_len + disp);
    return true;
}
