// 原神帧率 profile
//
// 定位算法与特征码来自 https://github.com/everything411/fpsunlock
//
// 步骤:
//   1. 在游戏主模块的可执行段里找「mov ecx, 60; call」开头的特征码
//   2. 沿 call 链前进，直到不是跳转指令
//   3. 链尾应是 mov [rip+disp], ecx，它写入的变量就是帧率上限
// 特征码里的 call 位移是通配符，所以不依赖调用目标的布局

#include <stdint.h>
#include <stdio.h>

#include "../profile.h"
#include "../proc.h"
#include "../scan.h"
#include "all.h"

// 目标进程名，同时是进程白名单
static const char *const PROCS[] = {"YuanShen.exe", "GenshinImpact.exe", nullptr};

// mov ecx, 60; call rel32; 下一条指令以 80 开头
static constexpr int16_t SETTER_PATTERN[] = {0xB9, 0x3C, 0x00, 0x00, 0x00, 0xE8,
                                         SCAN_ANY, SCAN_ANY, SCAN_ANY, SCAN_ANY, 0x80};
static constexpr size_t SETTER_PATTERN_LEN = sizeof(SETTER_PATTERN) / sizeof(SETTER_PATTERN[0]);

// 最多追踪的跳转次数，避免指令恰好都是跳转时无限循环
static constexpr int MAX_HOPS = 5;

static bool unique_setter(const proc_t *proc, uintptr_t section_start, uintptr_t addr, void *user) {
    (void)proc;
    (void)section_start;
    uintptr_t *setter = user;
    if (*setter != 0) return false;
    *setter = addr;
    return true;
}

static uintptr_t locate(const proc_t *proc, bool debug, locate_status_t *status, char *err, size_t err_len) {
    *status = LOCATE_FAILED;
    module_t module;
    const char *name = nullptr;
    for (size_t index = 0; PROCS[index] != nullptr; ++index) {
        if (!proc_module(proc, PROCS[index], &module)) continue;
        name = PROCS[index];
        break;
    }
    if (name == nullptr) {
        snprintf(err, err_len, "无法确认游戏主模块范围");
        return 0;
    }
    if (debug) fprintf(stderr, "[debug] 主模块 %s: 0x%lx-0x%lx\n", name,
                       (unsigned long)module.start, (unsigned long)module.end);

    uintptr_t setter = 0;
    if (!scan_module(proc, &module, SETTER_PATTERN, SETTER_PATTERN_LEN, unique_setter, &setter)) {
        snprintf(err, err_len, "主模块扫描不完整或帧率设置函数的特征码不唯一");
        return 0;
    }
    if (setter == 0) {
        snprintf(err, err_len, "未找到帧率设置函数的特征码");
        return 0;
    }
    if (debug) fprintf(stderr, "[debug] 特征码 @0x%lx，跟踪 call 链\n", (unsigned long)setter);

    // 沿 call 链前进到真正写入帧率的函数
    const uintptr_t target = scan_follow_jumps(proc, setter + 5, MAX_HOPS);
    if (target == 0) {
        snprintf(err, err_len, "call 链超过 %d 层仍未结束", MAX_HOPS);
        return 0;
    }
    if (debug) fprintf(stderr, "[debug] call 链尾 @0x%lx\n", (unsigned long)target);

    // 链尾必须是 mov [rip+disp], ecx，它的目标就是帧率变量
    uint8_t opcode[2];
    if (!proc_read(proc, target, opcode, sizeof(opcode)) || opcode[0] != 0x89 || opcode[1] != 0x0D) {
        snprintf(err, err_len, "call 链尾不是预期的 mov [rip+disp], ecx 指令");
        return 0;
    }
    uintptr_t variable = 0;
    if (!scan_rip_operand(proc, target, 6, &variable) || !proc_writable_value(proc, &module, variable)) {
        snprintf(err, err_len, "无法确认帧率变量位于主模块的可写段");
        return 0;
    }

    // 每一步都有结构校验，地址可信
    *status = LOCATE_STRUCTURAL;
    return variable;
}

const profile_t profile_genshin_fps = {
    .name = "genshin-fps",
    .desc = "原神帧率上限",
    .procs = PROCS,
    .locate = locate,
};
