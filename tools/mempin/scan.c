// 定位原语，接口见 scan.h

#define _GNU_SOURCE  // NOLINT(bugprone-reserved-identifier)

#include "scan.h"

#include <stdlib.h>
#include <string.h>

// 每次 process_vm_readv 读取的块大小
static constexpr size_t CHUNK_SIZE = 64 * 1024;

bool scan_matches(const uint8_t *buf, const pattern_t *pattern) {
    for (size_t index = 0; index < pattern->count; ++index) {
        if (pattern->items[index] != WILD && pattern->items[index] != buf[index]) return false;
    }
    return true;
}

// 用模块首个可执行块估计字节频率，各特征码选择最少见的固定字节预筛
// 频率相同时保留最靠前的下标，全通配模式仍逐位置匹配
static void select_anchors(const uint8_t *buf, size_t size, const scan_job_t *jobs, size_t count,
                           size_t *anchors) {
    size_t frequency[UINT8_MAX + 1] = {};
    for (size_t i = 0; i < size; ++i) ++frequency[buf[i]];

    for (size_t i = 0; i < count; ++i) {
        const pattern_t *pattern = &jobs[i].pattern;
        size_t best = SIZE_MAX;
        anchors[i] = 0;
        for (size_t j = 0; j < pattern->count; ++j) {
            const int byte = pattern->items[j];
            if (byte == WILD || frequency[(uint8_t)byte] >= best) continue;
            anchors[i] = j;
            best = frequency[(uint8_t)byte];
        }
    }
}

// 非末块只处理前 step 个起点，重叠区留给下一块，避免短特征重复命中
static bool scan_range(const proc_t *proc, uintptr_t start, uintptr_t end,
                       const scan_job_t *jobs, size_t count, size_t longest,
                       size_t *anchors, bool sample) {
    uint8_t buf[CHUNK_SIZE];
    const size_t step = sizeof(buf) - longest + 1;
    for (uintptr_t pos = start; pos < end; pos += step) {
        const size_t size = end - pos < sizeof(buf) ? end - pos : sizeof(buf);
        const bool last = size == end - pos;
        if (!proc_read(proc, pos, buf, size)) return false;
        if (sample && pos == start) select_anchors(buf, size, jobs, count, anchors);
        for (size_t i = 0; i < count; ++i) {
            const scan_job_t *job = &jobs[i];
            const pattern_t *pattern = &job->pattern;
            if (size < pattern->count) continue;
            const size_t limit = last ? size - pattern->count + 1 : step;
            const size_t anchor = anchors[i];
            const int byte = pattern->items[anchor];
            size_t offset = 0;
            while (offset < limit) {
                if (byte != WILD) {
                    const uint8_t *hit = memchr(buf + offset + anchor, byte, limit - offset);
                    if (!hit) break;
                    offset = (size_t)(hit - buf) - anchor;
                }
                if (scan_matches(buf + offset, pattern) &&
                    !job->on_hit(proc, start, pos + offset, job->user)) return false;
                ++offset;
            }
        }
        if (last) break;
    }
    return true;
}

bool scan_module_many(const proc_t *proc, const module_t *module, const scan_job_t *jobs, size_t count) {
    size_t longest = 0;
    for (size_t i = 0; i < count; ++i) {
        const pattern_t *pattern = &jobs[i].pattern;
        if (!pattern->count || pattern->count > CHUNK_SIZE) return false;
        if (pattern->count > longest) longest = pattern->count;
    }
    if (!longest) return false;
    const mapping_t *mappings;
    const int n = proc_mappings(proc, &mappings);
    if (n < 0) return false;
    size_t *anchors = calloc(count, sizeof(*anchors));
    if (!anchors) return false;
    bool sample = true;
    bool ok = true;
    for (int index = 0; index < n; ++index) {
        const mapping_t *mapping = &mappings[index];
        if (mapping->start < module->start || mapping->start >= module->end || mapping->perms[2] != 'x') continue;
        const uintptr_t end = mapping->end < module->end ? mapping->end : module->end;
        if (end <= mapping->start) continue;
        if (!scan_range(proc, mapping->start, end, jobs, count, longest, anchors, sample)) {
            ok = false;
            break;
        }
        sample = false;
    }
    free(anchors);
    return ok;
}

bool scan_module(const proc_t *proc, const module_t *module, const pattern_t *pattern,
                 scan_hit_fn on_hit, void *user) {
    const scan_job_t job = {.pattern = *pattern, .on_hit = on_hit, .user = user};
    return scan_module_many(proc, module, &job, 1);
}

scan_chain_status_t scan_follow_jumps(const proc_t *proc, uintptr_t addr, unsigned max_hops, uintptr_t *tail) {
    for (unsigned hops = 0;; ++hops) {
        uint8_t op;
        if (!proc_read(proc, addr, &op, sizeof(op))) return SCAN_CHAIN_IO;
        if (op != 0xE8 && op != 0xE9) {
            *tail = addr;
            return SCAN_CHAIN_OK;
        }
        if (hops == max_hops) return SCAN_CHAIN_LIMIT;
        if (!scan_rip_operand(proc, addr, 5, &addr)) return SCAN_CHAIN_IO;
    }
}

bool scan_rip_operand(const proc_t *proc, uintptr_t addr, size_t inst_len, uintptr_t *operand) {
    // RIP 相对寻址的位移从下一条指令的地址开始计算
    int32_t disp;
    if (!proc_read(proc, addr + inst_len - sizeof(disp), &disp, sizeof(disp))) return false;
    *operand = (uintptr_t)((intptr_t)addr + (intptr_t)inst_len + disp);
    return true;
}
