// 原神帧率
// 多个策略共享扫描，各自收集可写变量，按地址取交集
// 定位算法来自 https://github.com/everything411/fpsunlock

#include <stdint.h>

#include "../common.h"
#include "../profile.h"
#include "../proc.h"
#include "../scan.h"
#include "profiles/all.h"

// 目标进程名，同时是进程白名单
static const char *const PROCS[] = {"YuanShen.exe", "GenshinImpact.exe", nullptr};

// https://github.com/Rukkhadevata123/hutao-minhook-ng/commit/6c3696c8263176f25264853bc6d20c4af8388ea8
// SetFrameCount 调用点: call; call; cmp eax, 0x1f; setl byte [rip+disp], al; mov rax, [rip+disp]
static constexpr int16_t FRAME_SET[] = {
    0xE8, WILD, WILD, WILD, WILD,
    0xE8, WILD, WILD, WILD, WILD,
    0x83, 0xF8, 0x1F,
    0x0F, 0x9C, 0x05, WILD, WILD, WILD, WILD,
    0x48, 0x8B, 0x05,
};

// GetFrameCount 调用点，7.3 的读取路径与 setter 独立
// https://github.com/Rukkhadevata123/hutao-minhook-ng/commit/23a7009872a092befc93297bec636114fe10bfe2
static constexpr int16_t FRAME_GET[] = {
    0xE8, WILD, WILD, WILD, WILD,
    0x0F, 0x57, 0xC0,
    0xF3, 0x0F, 0x2A, 0xC0,
    0xF3, 0x0F, 0x10, 0x35,
};

// https://github.com/everything411/fpsunlock/commit/91401580f86520380448f3fa4a90807764d01c8a
// CN 7.3: mov ecx, 60; call; 两次 RIP 相对读取; add ecx, -2
static constexpr int16_t FPS60_PAIR[] = {
    0xB9, 0x3C, 0x00, 0x00, 0x00,
    0xE8, WILD, WILD, WILD, WILD,
    0x8B, 0x0D, WILD, WILD, WILD, WILD,
    0x48, 0x8B, 0x15, WILD, WILD, WILD, WILD,
    0x83, 0xC1, 0xFE,
};

static candidate_t follow_call(const match_t *match, uintptr_t call) {
    static constexpr unsigned MAX_HOPS = 5;

    uintptr_t tail;
    const scan_chain_status_t chain = scan_follow_jumps(match->proc, call, MAX_HOPS, &tail);
    if (chain == SCAN_CHAIN_IO) return fail_match("读取跳转链失败");
    if (chain == SCAN_CHAIN_LIMIT) return reject_match("跳转链超过追踪上限");
    if (!tail) return reject_match("跳转链指向空地址");
    return (candidate_t){.address = tail};
}

static candidate_t operand(const match_t *match, uintptr_t accessor) {
    uintptr_t variable;
    if (!scan_rip_operand(match->proc, accessor, 6, &variable)) return fail_match("读取访问器位移失败");
    if (!proc_writable_value(match->proc, match->module, variable)) return reject_match("目标不在模块可写段");
    return (candidate_t){.address = variable};
}

static candidate_t read_getter(const match_t *match, uintptr_t getter) {
    uint8_t code[7];
    if (!proc_read(match->proc, getter, code, sizeof(code))) return fail_match("读取 getter 失败");
    if (code[0] != 0x8B || code[1] != 0x05) return reject_match("未找到预期的 getter");
    if (code[6] != 0xC3) return reject_match("getter 缺少返回指令");
    return operand(match, getter);
}

static candidate_t read_setter(const match_t *match, uintptr_t setter) {
    uint8_t op[2];
    if (!proc_read(match->proc, setter, op, sizeof(op))) return fail_match("读取 setter 失败");
    if (op[0] != 0x89 || op[1] != 0x0D) return reject_match("未找到预期的 setter");
    return operand(match, setter);
}

static candidate_t frame_set(const match_t *match) {
    const candidate_t tail = follow_call(match, match->hit);
    return tail.address ? read_setter(match, tail.address) : tail;
}

static candidate_t frame_get(const match_t *match) {
    const candidate_t tail = follow_call(match, match->hit);
    return tail.address ? read_getter(match, tail.address) : tail;
}

static candidate_t fps60_pair(const match_t *match) {
    const candidate_t tail = follow_call(match, match->hit + 5);
    if (!tail.address) return tail;
    const uintptr_t setter = tail.address;
    if (setter < match->module->start + 16 || setter >= match->module->end || match->module->end - setter < 7)
        return reject_match("访问器超出模块范围");

    const candidate_t setter_result = read_setter(match, setter);
    if (!setter_result.address) return setter_result;
    uint8_t ret;
    if (!proc_read(match->proc, setter + 6, &ret, sizeof(ret))) return fail_match("读取 setter 返回指令失败");
    if (ret != 0xC3) return reject_match("setter 缺少返回指令");
    const candidate_t getter_result = read_getter(match, setter - 16);
    if (!getter_result.address) return getter_result;
    if (getter_result.address != setter_result.address) return reject_match("getter 和 setter 指向不同变量");
    return setter_result;
}

static const strategy_t FRAME_SET_STRATEGY = {
    "frame-set-classic", FRAME_SET, ARRAY_LEN(FRAME_SET), 14, frame_set,
};

static const strategy_t FRAME_GET_STRATEGY = {
    "frame-get-7.3", FRAME_GET, ARRAY_LEN(FRAME_GET), 10, frame_get,
};

static const strategy_t FPS60_PAIR_STRATEGY = {
    "fps60-pair-7.3", FPS60_PAIR, ARRAY_LEN(FPS60_PAIR), 1, fps60_pair,
};

static const strategy_t *const STRATEGIES[] = {
    &FRAME_SET_STRATEGY,
    &FRAME_GET_STRATEGY,
    &FPS60_PAIR_STRATEGY,
};

const profile_t profile_genshin_fps = {
    .name = "genshin-fps",
    .desc = "原神帧率上限",
    .procs = PROCS,
    .strategies = STRATEGIES,
    .strategy_count = ARRAY_LEN(STRATEGIES),
};
