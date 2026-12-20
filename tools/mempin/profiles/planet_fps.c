// 星布谷地帧率
// UnityPlayer.dll 中的 Application.targetFrameRate
// 构建表仅用于核对和消歧

#include <stdint.h>

#include "../common.h"
#include "../profile.h"
#include "../proc.h"
#include "../scan.h"
#include "all.h"

static const char *const PROCS[] = {"PetitPlanet.exe", nullptr};

// 写入 targetFrameRate 的指令: mov [rip+disp], ecx; ret
static constexpr int16_t SETTER_PATTERN[] = {0x89, 0x0D, WILD, WILD, WILD, WILD, 0xC3};
static constexpr size_t SETTER_PATTERN_LEN = ARRAY_LEN(SETTER_PATTERN);

// 读取 targetFrameRate 的指令: mov eax, [rip+disp]; ret
static constexpr int16_t GETTER_PATTERN[] = {0x8B, 0x05, WILD, WILD, WILD, WILD, 0xC3};
static constexpr size_t GETTER_PATTERN_LEN = ARRAY_LEN(GETTER_PATTERN);

// 设置访问器与读取访问器之间的最大距离
static constexpr uintptr_t MAX_ACCESSOR_DISTANCE = 32;

// 同一函数的两条分支加载同一整数，将其转为浮点数并与零、另一上限比较
// 两次 movd 都有独立的 RIP 位移，不能直接比较位移字节
static constexpr int16_t LIMIT_PATTERN[] = {
    0x66, 0x0F, 0x6E, 0x05, WILD, WILD, WILD, WILD,
    0x0F, 0x5B, 0xC0,
    0x0F, 0x2F, 0xC6,
    0x76, WILD,
    0x0F, 0x2F, 0xC8,
    0x77, WILD,
    0x0F, 0x28, 0xC1,
    0xEB, WILD,
    0x66, 0x0F, 0x6E, 0x05, WILD, WILD, WILD, WILD,
    0x0F, 0x5B, 0xC0,
    0x0F, 0x2F, 0xF0,
};

// mov eax,[rip+disp] 加载帧率
// 中间的统计代码不修改 eax，随后判断正值并计算 1.0f / fps
static constexpr int16_t INTERVAL_PATTERN[] = {
    0x8B, 0x05, WILD, WILD, WILD, WILD,
    0x0F, 0x5B, 0xC9,
    0xF3, 0x0F, 0x59, 0x0D, WILD, WILD, WILD, WILD,
    0xF3, 0x0F, 0x58, 0xC8,
    0xF3, 0x0F, 0x11, 0x4B, WILD,
    0x85, 0xC0,
    0x7E, WILD,
    0xF3, 0x0F, 0x10, 0x0D, WILD, WILD, WILD, WILD,
    0x66, 0x0F, 0x6E, 0xC0,
    0x0F, 0x5B, 0xC0,
    0xF3, 0x0F, 0x5E, 0xC8,
    0x0F, 0x2F, 0xE1,
};

// 已知构建表: 按 UnityPlayer.dll 的 PE 头字段记录 targetFrameRate 的 RVA
typedef struct {
    uint32_t timestamp;
    uint32_t size_of_image;
    uint32_t variable_rva;
} known_build_t;

static constexpr known_build_t KNOWN_BUILDS[] = {
    // Unity 2022.3.43f1，星布谷地 1.0.0 自带
    {0x6AF445C6, 0x020B6000, 0x01E01E60},
};

// 读到的当前值若不像帧率，说明地址可能已失效。
// 帧率是小正数，-1 表示不限制；用 10 位无符号上界（<1024）判合理性：
// 指针、填充(0xCC..)、负数（除 -1）都会落在界外，而 240/360 等常见取值仍在界内
static bool plausible(int32_t value) {
    return value == -1 || (uint32_t)value < 1024u;
}

static uintptr_t known_address(const module_t *module) {
    for (size_t i = 0; i < ARRAY_LEN(KNOWN_BUILDS); ++i) {
        const known_build_t *build = &KNOWN_BUILDS[i];
        if (build->timestamp == module->timestamp && build->size_of_image == module->end - module->start)
            return module->start + build->variable_rva;
    }
    return 0;
}

static candidate_t resolve_pair(const match_t *match) {
    const uintptr_t setter = match->hit;
    uintptr_t variable;
    if (!scan_rip_operand(match->proc, setter, SETTER_PATTERN_LEN - 1, &variable))
        return fail_match("读取 setter 位移失败");

    const uintptr_t from = setter - match->section_start > MAX_ACCESSOR_DISTANCE
                               ? setter - MAX_ACCESSOR_DISTANCE : match->section_start;
    for (uintptr_t addr = from; addr + GETTER_PATTERN_LEN <= setter; ++addr) {
        uint8_t code[GETTER_PATTERN_LEN];
        if (!proc_read(match->proc, addr, code, sizeof(code))) return fail_match("读取 getter 失败");
        if (!scan_matches(code, GETTER_PATTERN, GETTER_PATTERN_LEN)) continue;
        uintptr_t other;
        if (!scan_rip_operand(match->proc, addr, GETTER_PATTERN_LEN - 1, &other))
            return fail_match("读取 getter 位移失败");
        if (other == variable) return (candidate_t){.address = variable};
    }
    return reject_match("附近没有读取同一变量的 getter");
}

static candidate_t frame_variable(const match_t *match, uintptr_t variable) {
    if (!proc_writable_value(match->proc, match->module, variable)) return reject_match("目标不在模块可写段");
    return (candidate_t){.address = variable};
}

static candidate_t resolve_limit(const match_t *match) {
    static constexpr size_t SECOND_LOAD = 26;
    uintptr_t first, second;
    if (!scan_rip_operand(match->proc, match->hit, 8, &first) ||
        !scan_rip_operand(match->proc, match->hit + SECOND_LOAD, 8, &second))
        return fail_match("读取帧率上限分支的位移失败");
    if (first != second) return reject_match("两个分支读取了不同的变量");
    return frame_variable(match, first);
}

static candidate_t resolve_interval(const match_t *match) {
    static constexpr size_t NUMERATOR_LOAD = 30;
    uintptr_t variable, numerator;
    if (!scan_rip_operand(match->proc, match->hit, 6, &variable) ||
        !scan_rip_operand(match->proc, match->hit + NUMERATOR_LOAD, 8, &numerator))
        return fail_match("读取帧间隔计算的位移失败");
    if (numerator < match->module->start || numerator >= match->module->end ||
        match->module->end - numerator < sizeof(float)) return reject_match("分子地址超出模块范围");
    float value;
    if (!proc_read(match->proc, numerator, &value, sizeof(value))) return fail_match("读取帧间隔分子失败");
    if (value != 1.0f) return reject_match("帧间隔分子不是 1.0f");
    return frame_variable(match, variable);
}

static const strategy_t ACCESSOR_PAIR = {
    "accessor-pair-1.0", SETTER_PATTERN, SETTER_PATTERN_LEN, 0, resolve_pair,
};

static const strategy_t FRAME_LIMIT = {
    "frame-limit-1.0", LIMIT_PATTERN, ARRAY_LEN(LIMIT_PATTERN), 9, resolve_limit,
};

static const strategy_t FRAME_INTERVAL = {
    "frame-interval-1.0", INTERVAL_PATTERN, ARRAY_LEN(INTERVAL_PATTERN), 47, resolve_interval,
};

static const strategy_t *const STRATEGIES[] = {
    &ACCESSOR_PAIR,
    &FRAME_LIMIT,
    &FRAME_INTERVAL,
};

const profile_t profile_planet_fps = {
    .name = "planet-fps",
    .desc = "星布谷地帧率上限 (Unity targetFrameRate)",
    .procs = PROCS,
    .module = "UnityPlayer.dll",
    .known_address = known_address,
    .valid_value = plausible,
    .strategies = STRATEGIES,
    .strategy_count = ARRAY_LEN(STRATEGIES),
};
