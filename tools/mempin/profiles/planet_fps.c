// 星布谷地帧率 profile
//
// 游戏是 Unity (IL2CPP)，帧率上限保存在 UnityPlayer.dll 的 Application.targetFrameRate 变量中
// 改变它的函数只有一条 mov [rip+disp], ecx; ret，这是 Unity 对这个属性的设置访问器
//
// 定位分两级，先松后紧:
//   1. 结构校验: 在 UnityPlayer.dll 的可执行段里找设置访问器
//      设置访问器前面 32 字节内有读取访问器 mov eax, [rip+disp]; ret，两者指向同一个变量
//      全模块只有一个这样的配对时直接采信，不依赖版本
//   2. 已知构建表: 上面得到多个候选时，按 UnityPlayer.dll 的构建身份查表取出变量地址
//      查到的地址同样要满足上面的配对关系才采信
// 两级都不满足时定位失败

#include <stdint.h>
#include <stdio.h>

#include "../profile.h"
#include "../proc.h"
#include "../scan.h"
#include "all.h"

static const char *const PROCS[] = {"PetitPlanet.exe", nullptr};

// 写入 targetFrameRate 的指令: mov [rip+disp], ecx; ret
static constexpr int16_t SETTER_PATTERN[] = {0x89, 0x0D, SCAN_ANY, SCAN_ANY, SCAN_ANY, SCAN_ANY, 0xC3};
static constexpr size_t SETTER_PATTERN_LEN = sizeof(SETTER_PATTERN) / sizeof(SETTER_PATTERN[0]);

// 读取 targetFrameRate 的指令: mov eax, [rip+disp]; ret
static constexpr int16_t GETTER_PATTERN[] = {0x8B, 0x05, SCAN_ANY, SCAN_ANY, SCAN_ANY, SCAN_ANY, 0xC3};
static constexpr size_t GETTER_PATTERN_LEN = sizeof(GETTER_PATTERN) / sizeof(GETTER_PATTERN[0]);

// 设置访问器与读取访问器之间的最大距离
static constexpr uintptr_t MAX_ACCESSOR_DISTANCE = 32;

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

typedef struct {
    uintptr_t known;
    uintptr_t first;
    size_t count;
    bool matched_known;
} candidates_t;

static bool collect_pair(const proc_t *proc, uintptr_t text_start, uintptr_t setter, void *user) {
    candidates_t *candidates = user;
    uintptr_t variable;
    if (!scan_rip_operand(proc, setter, SETTER_PATTERN_LEN - 1, &variable)) return false;

    const uintptr_t from = setter > text_start + MAX_ACCESSOR_DISTANCE ? setter - MAX_ACCESSOR_DISTANCE : text_start;
    for (uintptr_t addr = from; addr + GETTER_PATTERN_LEN <= setter; ++addr) {
        uint8_t code[GETTER_PATTERN_LEN];
        if (!proc_read(proc, addr, code, sizeof(code))) return false;
        if (!scan_matches(code, GETTER_PATTERN, GETTER_PATTERN_LEN)) continue;
        uintptr_t getter_variable;
        if (!scan_rip_operand(proc, addr, GETTER_PATTERN_LEN - 1, &getter_variable)) return false;
        if (getter_variable != variable) continue;
        if (candidates->count == 0) candidates->first = variable;
        if (variable == candidates->known) candidates->matched_known = true;
        ++candidates->count;
        break;
    }
    return true;
}

static uintptr_t locate(const proc_t *proc, bool debug, locate_status_t *status, char *err, size_t err_len) {
    *status = LOCATE_FAILED;
    module_t module;
    if (!proc_module(proc, "UnityPlayer.dll", &module)) {
        snprintf(err, err_len, "无法确认 UnityPlayer.dll 的范围");
        return 0;
    }
    candidates_t candidates = {};
    for (size_t index = 0; index < sizeof(KNOWN_BUILDS) / sizeof(KNOWN_BUILDS[0]); ++index) {
        const known_build_t *build = &KNOWN_BUILDS[index];
        if (build->timestamp == module.timestamp && build->size_of_image == module.end - module.start) {
            candidates.known = module.start + build->variable_rva;
            break;
        }
    }
    if (debug) {
        fprintf(stderr, "[debug] UnityPlayer.dll range=0x%lx-0x%lx timestamp=%#x\n",
                (unsigned long)module.start, (unsigned long)module.end, module.timestamp);
    }

    if (!scan_module(proc, &module, SETTER_PATTERN, SETTER_PATTERN_LEN, collect_pair, &candidates)) {
        snprintf(err, err_len, "UnityPlayer.dll 扫描不完整");
        return 0;
    }
    if (debug) fprintf(stderr, "[debug] 结构候选=%zu\n", candidates.count);

    uintptr_t result = 0;
    locate_status_t result_status = LOCATE_FAILED;
    if (candidates.known && !candidates.matched_known) {
        snprintf(err, err_len, "结构候选与已知构建表不符");
        return 0;
    }
    if (candidates.count == 1) {
        result = candidates.first;
        result_status = LOCATE_STRUCTURAL;
    } else if (candidates.known) {
        result = candidates.known;
        result_status = LOCATE_BUILD_TABLE;
    } else {
        snprintf(err, err_len, "结构校验得到 %zu 个候选，无法唯一定位", candidates.count);
        return 0;
    }
    // 变量必须落在可写段，否则说明偏移/定位不可信
    if (!proc_writable_value(proc, &module, result)) {
        snprintf(err, err_len, "定位到的地址不在可写段，可能已失效");
        return 0;
    }
    // 该地址当前值若不像帧率，说明可能定位到了别的变量
    int32_t current;
    if (!proc_read(proc, result, &current, sizeof(current))) {
        snprintf(err, err_len, "读取定位地址的当前值失败");
        return 0;
    }
    if (!plausible(current)) {
        if (debug) fprintf(stderr, "[debug] 当前值 %d 不像帧率，判定定位失效\n", current);
        snprintf(err, err_len, "定位到的地址当前值 %d 不像帧率，可能已失效", current);
        return 0;
    }
    *status = result_status;
    return result;
}

const profile_t profile_planet_fps = {
    .name = "planet-fps",
    .desc = "星布谷地帧率上限 (Unity targetFrameRate)",
    .procs = PROCS,
    .locate = locate,
};
