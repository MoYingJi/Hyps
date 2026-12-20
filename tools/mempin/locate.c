// 定位策略共享模块读取，各自解析候选，全部扫描完成后再决定是否采信。
#include "locate.h"

#include <stdio.h>
#include <stdlib.h>

#include "profile.h"
#include "scan.h"

// 每个策略通常只得到几个不同的地址
// 限制异常匹配的开销，超限时禁止使用截断的集合
static constexpr size_t MAX_ADDRESSES = 256;

typedef struct {
    uintptr_t items[MAX_ADDRESSES];
    size_t count;
} address_set_t;

static bool contains(const address_set_t *set, uintptr_t address) {
    for (size_t i = 0; i < set->count; ++i) {
        if (set->items[i] == address) return true;
    }
    return false;
}

static void intersect(address_set_t *common, const address_set_t *other) {
    size_t kept = 0;
    for (size_t i = 0; i < common->count; ++i) {
        if (contains(other, common->items[i])) common->items[kept++] = common->items[i];
    }
    common->count = kept;
}

typedef struct {
    const strategy_t *strategy;
    const module_t *module;
    bool debug;
    size_t hits;
    size_t valid;
    address_set_t addresses;
    const char *rejection;
    const char *failure;
} candidates_t;

static bool collect(const proc_t *proc, uintptr_t section_start, uintptr_t hit, void *user) {
    candidates_t *set = user;
    ++set->hits;
    // 单个策略失败后仍完成其他策略的诊断，不中断共享扫描。
    if (set->failure) return true;
    const match_t match = {proc, set->module, section_start, hit};
    const candidate_t candidate = set->strategy->resolve(&match);
    if (!candidate.address) {
        const char *reason = candidate.reason ? candidate.reason : "候选地址为空";
        if (candidate.failed) set->failure = reason;
        else set->rejection = reason;
        if (set->debug) fprintf(stderr, "[debug] %s 匹配点 RVA=0x%lx: %s\n", set->strategy->id,
                                (unsigned long)(hit - set->module->start), reason);
        return true;
    }
    ++set->valid;
    address_set_t *addresses = &set->addresses;
    if (contains(addresses, candidate.address)) return true;
    if (addresses->count == MAX_ADDRESSES) {
        set->failure = "不同候选地址过多，无法完整求交集";
        return true;
    }
    addresses->items[addresses->count++] = candidate.address;
    return true;
}

static bool scan_batch(const proc_t *proc, const module_t *module, strategy_list_t strategies,
                       bool debug, candidates_t *sets, scan_job_t *jobs) {
    for (size_t i = 0; i < strategies.count; ++i) {
        const strategy_t *s = strategies.items[i];
        sets[i] = (candidates_t){.strategy = s, .module = module, .debug = debug};
        jobs[i] = (scan_job_t){.pattern = s->pattern, .on_hit = collect, .user = &sets[i]};
    }
    return scan_module_many(proc, module, jobs, strategies.count);
}

static void print_rvas(const address_set_t *set, uintptr_t base) {
    fputc('{', stderr);
    for (size_t i = 0; i < set->count; ++i) {
        fprintf(stderr, "%s0x%lx", i ? ", " : "", (unsigned long)(set->items[i] - base));
    }
    fputc('}', stderr);
}

static void report(const candidates_t *set) {
    fprintf(stderr, "[debug] %s 匹配=%zu 通过校验=%zu 不同地址=%zu RVA=",
            set->strategy->id, set->hits, set->valid, set->addresses.count);
    print_rvas(&set->addresses, set->module->start);
    if (set->failure) fprintf(stderr, " 失败=%s", set->failure);
    else if (!set->valid) fprintf(stderr, " %s", set->rejection ? set->rejection : "未找到特征码");
    fputc('\n', stderr);
}

static const char *find_module(const profile_t *profile, const proc_t *proc, module_t *module) {
    if (profile->module) return proc_module(proc, profile->module, module) ? profile->module : nullptr;
    for (size_t i = 0; i < profile->procs.count; ++i) {
        const char *name = profile->procs.items[i];
        if (proc_module(proc, name, module)) return name;
    }
    return nullptr;
}

static uintptr_t known_address(build_table_t table, const module_t *module) {
    for (size_t i = 0; i < table.count; ++i) {
        const known_build_t *build = &table.items[i];
        if (build->timestamp == module->timestamp && build->size_of_image == module->end - module->start)
            return module->start + build->variable_rva;
    }
    return 0;
}

// 失配的策略不提供约束
// 参与求交的集合一旦相交为空，后续策略不能恢复它
static uintptr_t select_address(candidates_t *sets, size_t count, uintptr_t known, bool debug,
                                locate_status_t *source, char *err, size_t err_len) {
    address_set_t *common = nullptr;
    size_t participating = 0;
    for (size_t i = 0; i < count; ++i) {
        candidates_t *set = &sets[i];
        if (set->failure) {
            snprintf(err, err_len, "%s: %s", set->strategy->id, set->failure);
            return 0;
        }
        if (!set->addresses.count) continue;
        ++participating;
        // 扫描及诊断已完成，可复用第一个非空集合的存储
        if (!common) common = &set->addresses;
        else intersect(common, &set->addresses);
    }
    if (!common) {
        if (count == 1) {
            snprintf(err, err_len, "%s: %s", sets->strategy->id,
                     sets->rejection ? sets->rejection : "未找到特征码");
        } else {
            snprintf(err, err_len, "所有策略均未找到有效候选，使用 --debug 查看各策略原因");
        }
        return 0;
    }
    if (debug) {
        fprintf(stderr, "[debug] %zu/%zu 条策略参与，交集 RVA=", participating, count);
        print_rvas(common, sets->module->start);
        if (known) fprintf(stderr, " 构建表 RVA=0x%lx", (unsigned long)(known - sets->module->start));
        fputc('\n', stderr);
    }
    if (!common->count) {
        snprintf(err, err_len, "策略的候选地址没有交集");
        return 0;
    }
    if (known && !contains(common, known)) {
        snprintf(err, err_len, "候选交集与已知构建表不符");
        return 0;
    }
    if (common->count == 1) return common->items[0];
    if (known) {
        *source = LOCATE_BUILD_TABLE;
        return known;
    }
    snprintf(err, err_len, "交集仍有 %zu 个候选地址，无法唯一定位", common->count);
    return 0;
}

uintptr_t profile_locate(const profile_t *profile, const strategy_t *only, const proc_t *proc,
                         bool debug, locate_status_t *status, char *err, size_t err_len) {
    *status = LOCATE_FAILED;
    module_t module;
    const char *name = find_module(profile, proc, &module);
    if (!name) {
        snprintf(err, err_len, "无法确认模块范围: %s", profile->module ? profile->module : profile->name);
        return 0;
    }
    if (debug) fprintf(stderr, "[debug] %s 0x%lx-0x%lx timestamp=%#x\n", name,
                       (unsigned long)module.start, (unsigned long)module.end, module.timestamp);

    const strategy_list_t strategies = only ? (strategy_list_t){.items = &only, .count = 1} : profile->strategies;
    const size_t count = strategies.count;
    candidates_t *sets = calloc(count, sizeof(*sets));
    scan_job_t *jobs = calloc(count, sizeof(*jobs));
    locate_status_t source = LOCATE_STRUCTURAL;
    uintptr_t address = 0;
    if (!sets || !jobs) {
        snprintf(err, err_len, "无法分配定位任务");
    } else if (!scan_batch(proc, &module, strategies, debug, sets, jobs)) {
        snprintf(err, err_len, "%s 模块扫描不完整", name);
    } else {
        if (debug) {
            for (size_t i = 0; i < count; ++i) report(&sets[i]);
        }
        const uintptr_t known = known_address(profile->builds, &module);
        address = select_address(sets, count, known, debug, &source, err, err_len);
    }
    free(jobs);
    free(sets);
    if (!address) return 0;
    if (!proc_writable_value(proc, &module, address)) {
        snprintf(err, err_len, "定位到的地址不在模块可写段");
        return 0;
    }
    if (profile->valid_value) {
        int32_t value;
        if (!proc_read(proc, address, &value, sizeof(value))) {
            snprintf(err, err_len, "读取定位地址的当前值失败");
            return 0;
        }
        if (!profile->valid_value(value)) {
            snprintf(err, err_len, "当前值 %d 未通过 %s 校验", value, profile->name);
            return 0;
        }
    }
    *status = source;
    return address;
}
