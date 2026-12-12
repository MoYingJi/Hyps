#pragma once

// profile 接口: 一个 profile 描述目标进程和 32 位整数的定位方式
// 引擎 (mempin.c) 不认识任何游戏，只按这里的接口驱动
//
// 新增 profile 时在 profiles/ 下新增文件，实现一个 profile_t 并登记到 profiles/all.h
// 定位逻辑优先用 scan.h 的原语拼装，原语不够时再在 profile 文件里写

#include <stdint.h>

#include "proc.h"

// 定位依据的来源
// STRUCTURAL/BUILD_TABLE 只表示按什么依据找到地址，不代表可信度高低
typedef enum {
    LOCATE_STRUCTURAL = 0,  // 仅凭运行时结构证据唯一确定，未依赖版本或构建表
    LOCATE_BUILD_TABLE,     // 结构证据不唯一，靠 PE 构建身份查已知构建表消歧
    LOCATE_FAILED,          // 未能定位
} locate_status_t;

typedef struct {
    const char *name;   // 用户可见的名称，如 "genshin-fps"
    const char *desc;   // 一句话说明，用于 --list
    // 目标进程的可执行文件名列表，以 nullptr 结束
    // 既是查找 PID 的依据，也是进程白名单
    const char *const *procs;
    // 解析目标地址。status 表示定位依据的来源，失败时返回 0 并把原因写入 err
    // debug 为真时把定位/扫描细节写到 stderr
    uintptr_t (*locate)(const proc_t *proc, bool debug, locate_status_t *status, char *err, size_t err_len);
} profile_t;

const profile_t *profile_find(const char *name);
