/*
 * VkLayer_gpuspoof — 只改「报出去的显卡身份」，不碰真实渲染路径。
 *
 * 拦截：
 *   vkGetPhysicalDeviceProperties    -> deviceName / vendorID / deviceID / driverVersion
 *   vkGetPhysicalDeviceProperties2   -> 同上 + pNext 链里的
 *                                       VkPhysicalDeviceDriverProperties(KHR/1.2)
 *   vkEnumeratePhysicalDevices       -> 记录 pd -> instance 映射（Properties2 需要拿回 next 层入口）
 *
 * 配置（env 优先，其次配置文件，两者都没有就完全不动作）：
 *   GPUSPOOF_TARGET        nvidia | amd | intel
 *   GPUSPOOF_NAME          设备名，覆盖 preset
 *   GPUSPOOF_VENDOR_ID     0x10de 之类
 *   GPUSPOOF_DEVICE_ID     0x2684 之类
 *   GPUSPOOF_DRIVER_NAME   驱动名（VkPhysicalDeviceDriverProperties.driverName）
 *   GPUSPOOF_DRIVER_VERSION  "580.65.06"（NVIDIA 编码）或裸整数
 *   GPUSPOOF_DRIVER_ID     驱动 ID 枚举值，十六进制或十进制
 *   GPUSPOOF_CONFIG        配置文件路径（默认 ~/.config/gpuspoof.conf）
 *
 * 构建：Hyps 用 toolspec 编译（tools/gpu-spoof/toolspec.sh），产物落到 $CACHE_DIR/bin；
 *       手动等价命令：gcc -O2 -fPIC -shared -Wall -Wextra -o libVkLayer_gpuspoof.so vk_gpuspoof.c
 *
 * 三条 loader 硬约束（违反会 205 条 Bad destination 或段错误）：
 *   1. 协商里 pfnGetDeviceProcAddr 必须给 NULL；
 *   2. 不要导出老式 vkGetInstanceProcAddr / vkGetDeviceProcAddr 符号；
 *   3. 属性钩子挂 vkGetInstanceProcAddr，vkGetPhysicalDeviceProcAddr 只透传（实例级函数别塞进去）。
 *
 * 另外：伪装成 N 卡时 DXGI/D3D9 必须报回真实卡（Qt 登录界面走 D3D9/ANGLE），
 * 这一半由 Hyps 的 features.gpu_spoof 生成 dxvk 配置解决。
 */

#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>
#include <vulkan/vulkan.h>
#include <vulkan/vk_layer.h>

#ifndef VK_LAYER_EXPORT
#define VK_LAYER_EXPORT __attribute__((visibility("default")))
#endif

#define GPUSPOOF_MAX_INSTANCES 8
#define GPUSPOOF_MAX_PHYSDEVS 32
#define GPUSPOOF_ENV_PREFIX "GPUSPOOF_"

typedef struct {
    VkInstance instance;
    PFN_vkGetInstanceProcAddr next_gipa;
    PFN_vkGetDeviceProcAddr next_gdpa;
} SpoofInstance;

typedef struct {
    VkPhysicalDevice pd;
    VkInstance instance;
} SpoofPhysDev;

static SpoofInstance g_instances[GPUSPOOF_MAX_INSTANCES];
static int g_instance_count;
static SpoofPhysDev g_physdevs[GPUSPOOF_MAX_PHYSDEVS];
static int g_physdev_count;

typedef struct {
    int enabled;
    int has_vendor, has_device, has_name, has_driver_version, has_driver_id, has_driver_name;
    uint32_t vendor_id, device_id;
    char name[VK_MAX_PHYSICAL_DEVICE_NAME_SIZE];
    uint32_t driver_version;
    int32_t driver_id;
    char driver_name[VK_MAX_DRIVER_NAME_SIZE];
    int has_driver_info;
    char driver_info[VK_MAX_DRIVER_INFO_SIZE];
} SpoofConfig;

static SpoofConfig g_cfg;
static int g_cfg_loaded;

static void str_copy(char *dst, size_t cap, const char *src)
{
    if (cap == 0)
        return;
    snprintf(dst, cap, "%s", src ? src : "");
}

static const char *trim(char *s)
{
    char *end;
    while (*s && isspace((unsigned char)*s))
        s++;
    end = s + strlen(s);
    while (end > s && isspace((unsigned char)end[-1]))
        *--end = '\0';
    return s;
}

static int parse_u32(const char *s, uint32_t *out)
{
    char *end = NULL;
    unsigned long long v;
    if (!s || !*s)
        return 0;
    v = strtoull(s, &end, 0);
    if (end == s)
        return 0;
    *out = (uint32_t)v;
    return 1;
}

static uint32_t encode_nv_version(unsigned major, unsigned minor, unsigned sub, unsigned patch)
{
    return ((major & 0x3ffu) << 22) | ((minor & 0xffu) << 14) | ((sub & 0xffu) << 6) | (patch & 0x3fu);
}

static int parse_driver_version(const char *s, uint32_t *out)
{
    unsigned a = 0, b = 0, c = 0, d = 0;
    if (!s || !*s)
        return 0;
    if (sscanf(s, "%u.%u.%u.%u", &a, &b, &c, &d) >= 2) {
        *out = encode_nv_version(a, b, c, d);
        return 1;
    }
    return parse_u32(s, out);
}

static void apply_preset(const char *target)
{
    if (!target || !*target)
        return;
    if (!strcmp(target, "nvidia")) {
        g_cfg.has_vendor = g_cfg.has_device = g_cfg.has_name = 1;
        g_cfg.vendor_id = 0x10DE;
        g_cfg.device_id = 0x2684;
        str_copy(g_cfg.name, sizeof(g_cfg.name), "NVIDIA GeForce RTX 4090");
    } else if (!strcmp(target, "nvidia-5090") || !strcmp(target, "rtx5090") ||
               !strcmp(target, "nvidia50")) {
        g_cfg.has_vendor = g_cfg.has_device = g_cfg.has_name = 1;
        g_cfg.has_driver_name = g_cfg.has_driver_id = g_cfg.has_driver_version = 1;
        g_cfg.vendor_id = 0x10DE;   /* NVIDIA */
        g_cfg.device_id = 0x2B85;   /* GB202 -- GeForce RTX 5090 */
        str_copy(g_cfg.name, sizeof(g_cfg.name), "NVIDIA GeForce RTX 5090");
        str_copy(g_cfg.driver_name, sizeof(g_cfg.driver_name), "NVIDIA");
        str_copy(g_cfg.driver_info, sizeof(g_cfg.driver_info), "590.48.01");
        g_cfg.has_driver_info = 1;
        g_cfg.driver_version = encode_nv_version(590, 48, 1, 0);
        g_cfg.driver_id = VK_DRIVER_ID_NVIDIA_PROPRIETARY;
    } else if (!strcmp(target, "amd")) {
        g_cfg.has_vendor = g_cfg.has_device = g_cfg.has_name = 1;
        g_cfg.vendor_id = 0x1002;
        g_cfg.device_id = 0x744C;
        str_copy(g_cfg.name, sizeof(g_cfg.name), "AMD Radeon RX 7900 XTX");
    } else if (!strcmp(target, "intel")) {
        g_cfg.has_vendor = g_cfg.has_device = g_cfg.has_name = 1;
        g_cfg.vendor_id = 0x8086;
        g_cfg.device_id = 0x56A0;
        str_copy(g_cfg.name, sizeof(g_cfg.name), "Intel(R) Arc(TM) A770 Graphics");
    }
}

/* 一个 key=value 处理器，env 与配置文件共用 */
static void apply_kv(const char *key, const char *value)
{
    uint32_t u = 0;

    if (!key || !value)
        return;

    if (!strcmp(key, "target")) {
        apply_preset(value);
    } else if (!strcmp(key, "name")) {
        str_copy(g_cfg.name, sizeof(g_cfg.name), value);
        g_cfg.has_name = 1;
    } else if (!strcmp(key, "vendor_id")) {
        if (parse_u32(value, &u)) {
            g_cfg.vendor_id = u;
            g_cfg.has_vendor = 1;
        }
    } else if (!strcmp(key, "device_id")) {
        if (parse_u32(value, &u)) {
            g_cfg.device_id = u;
            g_cfg.has_device = 1;
        }
    } else if (!strcmp(key, "driver_name")) {
        str_copy(g_cfg.driver_name, sizeof(g_cfg.driver_name), value);
        g_cfg.has_driver_name = 1;
    } else if (!strcmp(key, "driver_version")) {
        if (parse_driver_version(value, &u)) {
            g_cfg.driver_version = u;
            g_cfg.has_driver_version = 1;
        }
    } else if (!strcmp(key, "driver_info")) {
        str_copy(g_cfg.driver_info, sizeof(g_cfg.driver_info), value);
        g_cfg.has_driver_info = 1;
    } else if (!strcmp(key, "driver_id")) {
        if (parse_u32(value, &u)) {
            g_cfg.driver_id = (int32_t)u;
            g_cfg.has_driver_id = 1;
        }
    }
}

static void load_config_file(const char *path)
{
    FILE *f;
    char line[512];

    if (!path || !*path)
        return;
    f = fopen(path, "r");
    if (!f)
        return;
    while (fgets(line, sizeof(line), f)) {
        char *eq;
        const char *k, *v;
        char *hash = strchr(line, '#');
        if (hash)
            *hash = '\0';
        eq = strchr(line, '=');
        if (!eq)
            continue;
        *eq = '\0';
        k = trim(line);
        v = trim(eq + 1);
        if (*k)
            apply_kv(k, v);
    }
    fclose(f);
}

/* GPUSPOOF_PROC="Games.exe,Endfield.exe"：只对这些可执行文件生效（逗号/分号分隔，
   大小写不敏感的子串匹配）。Wine 前缀里 explorer.exe / xalia.exe 等辅助进程也各自
   建 Vulkan 实例，不设白名单会把它们一起骗掉。 */
static int proc_matches(void)
{
    const char *pat = getenv(GPUSPOOF_ENV_PREFIX "PROC");
    char cmdline[2048];
    size_t n, len, i;
    const char *base = NULL;
    FILE *f;

    if (!pat || !*pat)
        return 1;
    f = fopen("/proc/self/cmdline", "rb");
    if (!f)
        return 1;
    n = fread(cmdline, 1, sizeof(cmdline) - 1, f);
    fclose(f);
    if (n == 0)
        return 1;
    cmdline[n] = '\0';
    len = strnlen(cmdline, n);
    for (i = 0; i < len; i++) {
        if (cmdline[i] == '\\' || cmdline[i] == '/')
            base = cmdline + i + 1;
    }
    if (!base)
        base = cmdline;

    for (i = 0; pat[i];) {
        char tok[128];
        size_t t = 0;
        while (pat[i] == ' ' || pat[i] == ',' || pat[i] == ';')
            i++;
        while (pat[i] && pat[i] != ',' && pat[i] != ';' && t + 1 < sizeof(tok))
            tok[t++] = pat[i++];
        tok[t] = '\0';
        if (t && strcasestr(base, tok))
            return 1;
    }
    return 0;
}

static void config_load_once(void)
{
    static const char *const keys[] = {
        "TARGET", "NAME", "VENDOR_ID", "DEVICE_ID",
        "DRIVER_NAME", "DRIVER_VERSION", "DRIVER_ID", "DRIVER_INFO",
    };
    static const char *const names[] = {
        "target", "name", "vendor_id", "device_id",
        "driver_name", "driver_version", "driver_id", "driver_info",
    };
    char env_key[64], conf_path[1024] = {0};
    const char *cfg_env;
    size_t i;

    if (g_cfg_loaded)
        return;
    g_cfg_loaded = 1;

    for (i = 0; i < sizeof(keys) / sizeof(keys[0]); i++) {
        const char *v;
        snprintf(env_key, sizeof(env_key), GPUSPOOF_ENV_PREFIX "%s", keys[i]);
        v = getenv(env_key);
        if (v && *v)
            apply_kv(names[i], v);
    }

    cfg_env = getenv(GPUSPOOF_ENV_PREFIX "CONFIG");
    if (cfg_env && *cfg_env) {
        load_config_file(cfg_env);
    } else {
        const char *home = getenv("HOME");
        if (home && *home) {
            snprintf(conf_path, sizeof(conf_path), "%s/.config/gpuspoof.conf", home);
            load_config_file(conf_path);
        }
    }

    g_cfg.enabled = g_cfg.has_vendor || g_cfg.has_device || g_cfg.has_name ||
                    g_cfg.has_driver_version || g_cfg.has_driver_id || g_cfg.has_driver_name ||
                    g_cfg.has_driver_info;

    if (g_cfg.enabled && !proc_matches())
        g_cfg.enabled = 0;
}

static SpoofInstance *find_instance(VkInstance instance)
{
    int i;
    for (i = 0; i < g_instance_count; i++) {
        if (g_instances[i].instance == instance)
            return &g_instances[i];
    }
    return g_instance_count > 0 ? &g_instances[0] : NULL;
}

static VkInstance instance_for_pd(VkPhysicalDevice pd)
{
    int i;
    for (i = 0; i < g_physdev_count; i++) {
        if (g_physdevs[i].pd == pd)
            return g_physdevs[i].instance;
    }
    return g_instance_count > 0 ? g_instances[0].instance : VK_NULL_HANDLE;
}

static void log_patch(VkPhysicalDeviceProperties *before, const VkPhysicalDeviceProperties *after)
{
    static FILE *log;
    static int tried;
    static struct {
        char name[VK_MAX_PHYSICAL_DEVICE_NAME_SIZE];
        uint32_t vendor, device, driver;
    } seen[8];
    static int seen_count;
    const char *path = getenv(GPUSPOOF_ENV_PREFIX "LOG");
    int i;

    if (!path || !*path)
        return;
    /* 去重：同一份伪装结果只写一次，避免游戏每帧查询 properties 刷爆日志 */
    for (i = 0; i < seen_count; i++) {
        if (seen[i].vendor == after->vendorID && seen[i].device == after->deviceID &&
            seen[i].driver == after->driverVersion && !strcmp(seen[i].name, after->deviceName))
            return;
    }
    if (seen_count < (int)(sizeof(seen) / sizeof(seen[0]))) {
        str_copy(seen[seen_count].name, sizeof(seen[seen_count].name), after->deviceName);
        seen[seen_count].vendor = after->vendorID;
        seen[seen_count].device = after->deviceID;
        seen[seen_count].driver = after->driverVersion;
        seen_count++;
    }
    if (!tried) {
        tried = 1;
        log = fopen(path, "a");
    }
    if (!log)
        return;
    fprintf(log,
            "[gpuspoof] deviceName '%s' -> '%s' | vendorID 0x%04x -> 0x%04x | deviceID 0x%04x -> 0x%04x"
            " | driverVersion 0x%08x -> 0x%08x\n",
            before->deviceName, after->deviceName,
            before->vendorID, after->vendorID,
            before->deviceID, after->deviceID,
            before->driverVersion, after->driverVersion);
    fflush(log);
}

static void patch_properties(VkPhysicalDeviceProperties *props)
{
    VkPhysicalDeviceProperties before = *props;

    config_load_once();
    if (!g_cfg.enabled)
        return;
    if (g_cfg.has_name)
        str_copy(props->deviceName, sizeof(props->deviceName), g_cfg.name);
    if (g_cfg.has_vendor)
        props->vendorID = g_cfg.vendor_id;
    if (g_cfg.has_device)
        props->deviceID = g_cfg.device_id;
    if (g_cfg.has_driver_version)
        props->driverVersion = g_cfg.driver_version;
    log_patch(&before, props);
}

static void patch_pnext_chain(void *pnext)
{
    VkBaseOutStructure *s;

    config_load_once();
    if (!g_cfg.enabled)
        return;

    for (s = (VkBaseOutStructure *)pnext; s; s = s->pNext) {
        if (s->sType == VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRIVER_PROPERTIES ||
            s->sType == VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_PROPERTIES) {
            if (g_cfg.has_driver_id) {
                if (s->sType == VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRIVER_PROPERTIES) {
                    ((VkPhysicalDeviceDriverProperties *)s)->driverID = (VkDriverId)g_cfg.driver_id;
                } else {
                    ((VkPhysicalDeviceVulkan12Properties *)s)->driverID = (VkDriverId)g_cfg.driver_id;
                }
            }
            if (g_cfg.has_driver_name) {
                if (s->sType == VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRIVER_PROPERTIES) {
                    VkPhysicalDeviceDriverProperties *d = (VkPhysicalDeviceDriverProperties *)s;
                    str_copy(d->driverName, sizeof(d->driverName), g_cfg.driver_name);
                } else {
                    VkPhysicalDeviceVulkan12Properties *d = (VkPhysicalDeviceVulkan12Properties *)s;
                    str_copy(d->driverName, sizeof(d->driverName), g_cfg.driver_name);
                }
            }
            if (g_cfg.has_driver_info) {
                if (s->sType == VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRIVER_PROPERTIES) {
                    VkPhysicalDeviceDriverProperties *d = (VkPhysicalDeviceDriverProperties *)s;
                    str_copy(d->driverInfo, sizeof(d->driverInfo), g_cfg.driver_info);
                } else {
                    VkPhysicalDeviceVulkan12Properties *d = (VkPhysicalDeviceVulkan12Properties *)s;
                    str_copy(d->driverInfo, sizeof(d->driverInfo), g_cfg.driver_info);
                }
            }
        }
    }
}

static VKAPI_ATTR VkResult VKAPI_CALL spoof_CreateInstance(const VkInstanceCreateInfo *ci,
                                                          const VkAllocationCallbacks *alloc,
                                                          VkInstance *out)
{
    VkLayerInstanceCreateInfo *lci = (VkLayerInstanceCreateInfo *)ci->pNext;
    PFN_vkCreateInstance next_create;
    PFN_vkGetInstanceProcAddr next_gipa;
    VkResult res;

    while (lci && !(lci->sType == VK_STRUCTURE_TYPE_LOADER_INSTANCE_CREATE_INFO &&
                    lci->function == VK_LAYER_LINK_INFO)) {
        lci = (VkLayerInstanceCreateInfo *)lci->pNext;
    }
    if (!lci) {
        /* 没拿到 loader 链，直接走系统 loader 兜底（正常不会走到） */
        return VK_ERROR_INITIALIZATION_FAILED;
    }

    next_gipa = lci->u.pLayerInfo->pfnNextGetInstanceProcAddr;
    lci->u.pLayerInfo = lci->u.pLayerInfo->pNext;

    next_create = (PFN_vkCreateInstance)next_gipa(NULL, "vkCreateInstance");
    if (!next_create)
        return VK_ERROR_INITIALIZATION_FAILED;

    res = next_create(ci, alloc, out);
    if (res == VK_SUCCESS && g_instance_count < GPUSPOOF_MAX_INSTANCES) {
        SpoofInstance *si = &g_instances[g_instance_count++];
        si->instance = *out;
        si->next_gipa = next_gipa;
        si->next_gdpa = (PFN_vkGetDeviceProcAddr)next_gipa(*out, "vkGetDeviceProcAddr");
    }
    return res;
}

static VKAPI_ATTR VkResult VKAPI_CALL spoof_EnumeratePhysicalDevices(VkInstance instance,
                                                                   uint32_t *count,
                                                                   VkPhysicalDevice *devices)
{
    SpoofInstance *si = find_instance(instance);
    PFN_vkEnumeratePhysicalDevices next;
    VkResult res;
    uint32_t i;

    if (!si || !si->next_gipa)
        return VK_ERROR_INITIALIZATION_FAILED;
    next = (PFN_vkEnumeratePhysicalDevices)si->next_gipa(instance, "vkEnumeratePhysicalDevices");
    if (!next)
        return VK_ERROR_INITIALIZATION_FAILED;

    res = next(instance, count, devices);
    if ((res == VK_SUCCESS) && devices) {
        for (i = 0; i < *count && g_physdev_count < GPUSPOOF_MAX_PHYSDEVS; i++) {
            g_physdevs[g_physdev_count].pd = devices[i];
            g_physdevs[g_physdev_count].instance = instance;
            g_physdev_count++;
        }
    }
    return res;
}

static VKAPI_ATTR void VKAPI_CALL spoof_GetPhysicalDeviceProperties(VkPhysicalDevice pd,
                                                                 VkPhysicalDeviceProperties *props)
{
    VkInstance instance = instance_for_pd(pd);
    SpoofInstance *si = find_instance(instance);
    PFN_vkGetPhysicalDeviceProperties next;

    if (!si || !si->next_gipa)
        return;
    next = (PFN_vkGetPhysicalDeviceProperties)si->next_gipa(instance, "vkGetPhysicalDeviceProperties");
    if (!next)
        return;
    next(pd, props);
    patch_properties(props);
}

static VKAPI_ATTR void VKAPI_CALL spoof_GetPhysicalDeviceProperties2(VkPhysicalDevice pd,
                                                                  VkPhysicalDeviceProperties2 *props)
{
    VkInstance instance = instance_for_pd(pd);
    SpoofInstance *si = find_instance(instance);
    PFN_vkGetPhysicalDeviceProperties2 next2;
    PFN_vkGetPhysicalDeviceProperties next1;

    if (!si || !si->next_gipa)
        return;
    next2 = (PFN_vkGetPhysicalDeviceProperties2)si->next_gipa(instance, "vkGetPhysicalDeviceProperties2");
    if (next2) {
        next2(pd, props);
    } else {
        next1 = (PFN_vkGetPhysicalDeviceProperties)si->next_gipa(instance, "vkGetPhysicalDeviceProperties");
        if (!next1)
            return;
        next1(pd, &props->properties);
    }
    patch_properties(&props->properties);
    patch_pnext_chain(props->pNext);
}

static VKAPI_ATTR void VKAPI_CALL spoof_GetPhysicalDeviceProperties2KHR(VkPhysicalDevice pd,
                                                                     VkPhysicalDeviceProperties2 *props)
{
    spoof_GetPhysicalDeviceProperties2(pd, props);
}

/* 故意不导出：协商里 pfnGetDeviceProcAddr 必须 NULL，这个实现只用于调试 */
__attribute__((unused))
static VKAPI_ATTR PFN_vkVoidFunction VKAPI_CALL spoof_GetDeviceProcAddr(VkDevice device,
                                                                      const char *name)
{
    int i;
    if (!name)
        return NULL;
    for (i = 0; i < g_instance_count; i++) {
        if (g_instances[i].next_gdpa)
            return g_instances[i].next_gdpa(device, name);
    }
    return NULL;
}

static VKAPI_ATTR PFN_vkVoidFunction VKAPI_CALL spoof_GetPhysicalDeviceProcAddr(VkInstance instance,
                                                                             const char *name)
{
    SpoofInstance *si = find_instance(instance);
    PFN_GetPhysicalDeviceProcAddr next_pdpa = NULL;
    PFN_vkVoidFunction res;

    if (!name)
        return NULL;

    if (!strcmp(name, "vkGetPhysicalDeviceProperties"))
        return (PFN_vkVoidFunction)spoof_GetPhysicalDeviceProperties;
    if (!strcmp(name, "vkGetPhysicalDeviceProperties2"))
        return (PFN_vkVoidFunction)spoof_GetPhysicalDeviceProperties2;
    if (!strcmp(name, "vkGetPhysicalDeviceProperties2KHR"))
        return (PFN_vkVoidFunction)spoof_GetPhysicalDeviceProperties2KHR;

    if (!si || !si->next_gipa)
        return NULL;
    next_pdpa = (PFN_GetPhysicalDeviceProcAddr)si->next_gipa(instance, "vkGetPhysicalDeviceProcAddr");
    if (next_pdpa) {
        res = next_pdpa(instance, name);
        if (res)
            return res;
    }
    return si->next_gipa(instance, name);
}

static VKAPI_ATTR PFN_vkVoidFunction VKAPI_CALL spoof_GetInstanceProcAddr(VkInstance instance,
                                                                       const char *name)
{
    SpoofInstance *si;
    PFN_vkGetInstanceProcAddr next_gipa;

    if (!name)
        return NULL;

    if (!strcmp(name, "vkGetInstanceProcAddr"))
        return (PFN_vkVoidFunction)spoof_GetInstanceProcAddr;
    if (!strcmp(name, "vkCreateInstance"))
        return (PFN_vkVoidFunction)spoof_CreateInstance;
    if (!strcmp(name, "vkEnumeratePhysicalDevices"))
        return (PFN_vkVoidFunction)spoof_EnumeratePhysicalDevices;
    if (!strcmp(name, "vkGetPhysicalDeviceProperties"))
        return (PFN_vkVoidFunction)spoof_GetPhysicalDeviceProperties;
    if (!strcmp(name, "vkGetPhysicalDeviceProperties2"))
        return (PFN_vkVoidFunction)spoof_GetPhysicalDeviceProperties2;
    if (!strcmp(name, "vkGetPhysicalDeviceProperties2KHR"))
        return (PFN_vkVoidFunction)spoof_GetPhysicalDeviceProperties2KHR;

    if (instance) {
        si = find_instance(instance);
        next_gipa = si ? si->next_gipa : NULL;
    } else {
        /* instance 为空时要拿到 loader 链的下一层：用任意已建实例的 gipa，
           否则退回 dlsym 系统 loader（仅用于 vkCreateInstance 之前的查询）。 */
        next_gipa = g_instance_count > 0 ? g_instances[0].next_gipa : NULL;
    }
    return next_gipa ? next_gipa(instance, name) : NULL;
}

VK_LAYER_EXPORT VKAPI_ATTR VkResult VKAPI_CALL
vkNegotiateLoaderLayerInterfaceVersion(VkNegotiateLayerInterface *pvi)
{
    if (!pvi)
        return VK_ERROR_INITIALIZATION_FAILED;
    if (pvi->loaderLayerInterfaceVersion > 2)
        pvi->loaderLayerInterfaceVersion = 2;
    pvi->pfnGetInstanceProcAddr = spoof_GetInstanceProcAddr;
    pvi->pfnGetDeviceProcAddr = NULL;
    pvi->pfnGetPhysicalDeviceProcAddr = spoof_GetPhysicalDeviceProcAddr;
    return VK_SUCCESS;
}
