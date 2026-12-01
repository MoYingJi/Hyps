/*
 * VkLayer_gpuspoof — 只改「报出去的显卡身份」，不碰真实渲染路径。
 *
 * 改写 vkGetPhysicalDeviceProperties(2) 报出的设备和驱动字段
 *
 * 运行时只读取 Hyps 已解析的字段
 *   GPUSPOOF_NAME       设备名，空值保留原值
 *   GPUSPOOF_VENDOR_ID  四位十六进制 PCI 厂商 ID，带 0x 前缀
 *   GPUSPOOF_DEVICE_ID  四位十六进制 PCI 设备 ID，带 0x 前缀
 *   GPUSPOOF_SELECT_VENDOR_ID / GPUSPOOF_SELECT_DEVICE_ID
 *                       只伪装真实 PCI ID 与之匹配的设备，成对设置，空值伪装全部设备
 *   GPUSPOOF_DRIVER_NAME     驱动名
 *   GPUSPOOF_DRIVER_ID       十进制 VkDriverId 数值
 *   GPUSPOOF_DRIVER_VERSION  十进制 Vulkan 驱动版本原始数值
 *   GPUSPOOF_PROC       以换行分隔的进程文件名
 *   GPUSPOOF_LOG        stdout、stderr 或绝对文件路径，空值关闭
 *
 * 三条 loader 硬约束（违反会 205 条 Bad destination 或段错误）：
 *   1. 协商里 pfnGetDeviceProcAddr 必须给 nullptr；
 *   2. 不要导出老式 vkGetInstanceProcAddr / vkGetDeviceProcAddr 符号；
 *   3. 属性钩子挂 vkGetInstanceProcAddr，物理设备函数查询也沿对应实例的层链转发。
 */

// 为了使用 getdelim，严格 -std=c23 下也需要
#define _GNU_SOURCE  // NOLINT(bugprone-reserved-identifier)
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>
#include <vulkan/vulkan.h>
#include <vulkan/vk_layer.h>

#ifndef VK_LAYER_EXPORT
#define VK_LAYER_EXPORT __attribute__((visibility("default")))
#endif

#define GPUSPOOF_ENV_PREFIX "GPUSPOOF_"

typedef struct SpoofInstance {
    const void *key;
    VkInstance instance;
    PFN_vkGetInstanceProcAddr next_gipa;
    PFN_GetPhysicalDeviceProcAddr next_pdpa;
    struct SpoofInstance *next;
} SpoofInstance;

static SpoofInstance *g_instances;
static pthread_mutex_t g_instances_lock = PTHREAD_MUTEX_INITIALIZER;

typedef struct {
    bool enabled;
    bool has_pci_ids;
    bool has_select;
    bool has_driver_version;
    uint32_t vendor_id, device_id;
    uint32_t select_vendor_id, select_device_id;
    uint32_t driver_version;
    VkDriverId driver_id;
    char name[VK_MAX_PHYSICAL_DEVICE_NAME_SIZE];
    char driver_name[VK_MAX_DRIVER_NAME_SIZE];
    FILE *log;
} SpoofConfig;

static SpoofConfig g_cfg;
static pthread_once_t g_cfg_once = PTHREAD_ONCE_INIT;

static void str_copy(char *dst, size_t cap, const char *src)
{
    if (cap == 0)
        return;
    snprintf(dst, cap, "%s", src ? src : "");
}

static bool parse_pci_id(const char *value, uint32_t *out)
{
    if (strlen(value) != 6 || value[0] != '0' || value[1] != 'x' ||
        strspn(value + 2, "0123456789abcdefABCDEF") != 4)
        return false;
    *out = (uint32_t)strtoul(value + 2, nullptr, 16);
    return true;
}

static bool parse_uint32(const char *value, uint32_t *out)
{
    size_t digits = strspn(value, "0123456789");
    if (digits == 0 || digits > 10 || value[digits])
        return false;
    unsigned long long number = strtoull(value, nullptr, 10);
    if (number > UINT32_MAX)
        return false;
    *out = (uint32_t)number;
    return true;
}

static unsigned char ascii_lower(unsigned char ch)
{
    return ch >= 'A' && ch <= 'Z' ? ch + ('a' - 'A') : ch;
}

static bool proc_name_equal(const char *base, const char *entry, size_t length)
{
    for (size_t i = 0; i < length; ++i) {
        if (ascii_lower(base[i]) != ascii_lower(entry[i]))
            return false;
    }
    return true;
}

static bool proc_matches(const char *list)
{
    char *argv0 = nullptr;
    size_t capacity = 0;
    bool matches = false;

    if (!list || !*list)
        return false;
    FILE *file = fopen("/proc/self/cmdline", "rb");
    if (!file)
        return false;
    ssize_t length = getdelim(&argv0, &capacity, '\0', file);
    fclose(file);

    if (length > 0) {
        const char *base = argv0;
        for (const char *ch = argv0; *ch; ++ch) {
            if (*ch == '/' || *ch == '\\')
                base = ch + 1;
        }

        size_t base_length = strlen(base);
        while (*list) {
            size_t entry_length = strcspn(list, "\n");
            if (entry_length != 0 && entry_length == base_length &&
                proc_name_equal(base, list, entry_length)) {
                matches = true;
                break;
            }
            list += entry_length;
            if (*list == '\n')
                ++list;
        }
    }

    free(argv0);
    return matches;
}

static void load_config()
{
    const char *name = getenv(GPUSPOOF_ENV_PREFIX "NAME");
    const char *vendor = getenv(GPUSPOOF_ENV_PREFIX "VENDOR_ID");
    const char *device = getenv(GPUSPOOF_ENV_PREFIX "DEVICE_ID");
    const char *driver_name = getenv(GPUSPOOF_ENV_PREFIX "DRIVER_NAME");
    const char *driver_id = getenv(GPUSPOOF_ENV_PREFIX "DRIVER_ID");
    const char *driver_version = getenv(GPUSPOOF_ENV_PREFIX "DRIVER_VERSION");
    const char *select_vendor = getenv(GPUSPOOF_ENV_PREFIX "SELECT_VENDOR_ID");
    const char *select_device = getenv(GPUSPOOF_ENV_PREFIX "SELECT_DEVICE_ID");
    bool has_vendor = vendor && *vendor;
    bool has_device = device && *device;
    bool has_select_vendor = select_vendor && *select_vendor;
    bool has_select_device = select_device && *select_device;

    if (!proc_matches(getenv(GPUSPOOF_ENV_PREFIX "PROC")))
        return;
    if (has_vendor != has_device)
        return;
    if (has_vendor && (!parse_pci_id(vendor, &g_cfg.vendor_id) ||
                       !parse_pci_id(device, &g_cfg.device_id)))
        return;
    if (has_select_vendor != has_select_device)
        return;
    if (has_select_vendor && (!parse_pci_id(select_vendor, &g_cfg.select_vendor_id) ||
                              !parse_pci_id(select_device, &g_cfg.select_device_id)))
        return;
    g_cfg.has_select = has_select_vendor;
    if (name && strlen(name) >= sizeof(g_cfg.name))
        return;
    if (driver_name && strlen(driver_name) >= sizeof(g_cfg.driver_name))
        return;
    if (driver_id && *driver_id) {
        uint32_t id;
        if (!parse_uint32(driver_id, &id) || id == 0 || id >= VK_DRIVER_ID_MAX_ENUM)
            return;
        g_cfg.driver_id = (VkDriverId)id;
    }
    if (driver_version && *driver_version) {
        if (!parse_uint32(driver_version, &g_cfg.driver_version))
            return;
        g_cfg.has_driver_version = true;
    }
    if (!has_vendor && (!name || !*name) && (!driver_name || !*driver_name) &&
        !g_cfg.driver_id && !g_cfg.has_driver_version)
        return;

    const char *log_target = getenv(GPUSPOOF_ENV_PREFIX "LOG");
    if (log_target) {
        if (!strcmp(log_target, "stdout"))
            g_cfg.log = stdout;
        else if (!strcmp(log_target, "stderr"))
            g_cfg.log = stderr;
        else if (*log_target == '/')
            g_cfg.log = fopen(log_target, "a");
    }

    g_cfg.has_pci_ids = has_vendor;
    str_copy(g_cfg.name, sizeof(g_cfg.name), name);
    str_copy(g_cfg.driver_name, sizeof(g_cfg.driver_name), driver_name);
    g_cfg.enabled = true;
}

/* 同一实例和它的物理设备共用 loader 分发表，其他层可在应用枚举前查询设备属性 */
static const void *instance_key(const void *handle)
{
    const void *key;
    memcpy(&key, handle, sizeof(key));
    return key;
}

static SpoofInstance find_instance(const void *handle)
{
    SpoofInstance found = {};
    if (!handle)
        return found;

    const void *key = instance_key(handle);
    pthread_mutex_lock(&g_instances_lock);
    for (const SpoofInstance *entry = g_instances; entry; entry = entry->next) {
        if (entry->key == key) {
            found = *entry;
            break;
        }
    }
    pthread_mutex_unlock(&g_instances_lock);
    return found;
}

static void log_patch(const VkPhysicalDeviceProperties *before, const VkPhysicalDeviceProperties *after)
{
    static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
    static struct {
        char name[VK_MAX_PHYSICAL_DEVICE_NAME_SIZE];
        uint32_t vendor, device, driver;
    } seen[8];
    static int seen_count;
    FILE *log = g_cfg.log;

    if (!log)
        return;
    pthread_mutex_lock(&lock);
    /* 去重：同一份伪装结果只写一次，避免游戏每帧查询 properties 刷爆日志 */
    for (int i = 0; i < seen_count; i++) {
        if (seen[i].vendor == after->vendorID && seen[i].device == after->deviceID &&
            seen[i].driver == after->driverVersion && !strcmp(seen[i].name, after->deviceName))
            goto unlock;
    }
    if (seen_count < (int)(sizeof(seen) / sizeof(seen[0]))) {
        str_copy(seen[seen_count].name, sizeof(seen[seen_count].name), after->deviceName);
        seen[seen_count].vendor = after->vendorID;
        seen[seen_count].device = after->deviceID;
        seen[seen_count].driver = after->driverVersion;
        seen_count++;
    }
    fprintf(log,
            "[gpuspoof] deviceName '%s' -> '%s' | vendorID 0x%04x -> 0x%04x | deviceID 0x%04x -> 0x%04x"
            " | driverVersion 0x%08x -> 0x%08x\n",
            before->deviceName, after->deviceName,
            before->vendorID, after->vendorID,
            before->deviceID, after->deviceID,
            before->driverVersion, after->driverVersion);
    fflush(log);
unlock:
    pthread_mutex_unlock(&lock);
}

/* 必须在改写前调用：选择条件比对的是驱动报出的真实 PCI ID */
static bool is_target_device(const VkPhysicalDeviceProperties *props)
{
    pthread_once(&g_cfg_once, load_config);
    return g_cfg.enabled && (!g_cfg.has_select ||
                             (props->vendorID == g_cfg.select_vendor_id &&
                              props->deviceID == g_cfg.select_device_id));
}

static void patch_properties(VkPhysicalDeviceProperties *props)
{
    VkPhysicalDeviceProperties before = *props;

    if (g_cfg.name[0])
        str_copy(props->deviceName, sizeof(props->deviceName), g_cfg.name);
    if (g_cfg.has_pci_ids) {
        props->vendorID = g_cfg.vendor_id;
        props->deviceID = g_cfg.device_id;
    }
    if (g_cfg.has_driver_version)
        props->driverVersion = g_cfg.driver_version;
    log_patch(&before, props);
}

static void patch_driver_properties(void *pnext)
{
    if (!g_cfg.enabled || (!g_cfg.driver_name[0] && !g_cfg.driver_id))
        return;
    for (VkBaseOutStructure *entry = pnext; entry; entry = entry->pNext) {
        VkDriverId *id;
        char *name;
        if (entry->sType == VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRIVER_PROPERTIES) {
            VkPhysicalDeviceDriverProperties *properties = (VkPhysicalDeviceDriverProperties *)entry;
            id = &properties->driverID;
            name = properties->driverName;
        } else if (entry->sType == VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_PROPERTIES) {
            VkPhysicalDeviceVulkan12Properties *properties = (VkPhysicalDeviceVulkan12Properties *)entry;
            id = &properties->driverID;
            name = properties->driverName;
        } else {
            continue;
        }
        if (g_cfg.driver_id)
            *id = g_cfg.driver_id;
        if (g_cfg.driver_name[0])
            str_copy(name, VK_MAX_DRIVER_NAME_SIZE, g_cfg.driver_name);
    }
}

static VKAPI_ATTR VkResult VKAPI_CALL spoof_CreateInstance(const VkInstanceCreateInfo *ci,
                                                          const VkAllocationCallbacks *alloc,
                                                          VkInstance *out)
{
    VkLayerInstanceCreateInfo *lci = (VkLayerInstanceCreateInfo *)ci->pNext;

    while (lci && !(lci->sType == VK_STRUCTURE_TYPE_LOADER_INSTANCE_CREATE_INFO &&
                    lci->function == VK_LAYER_LINK_INFO)) {
        lci = (VkLayerInstanceCreateInfo *)lci->pNext;
    }
    if (!lci || !lci->u.pLayerInfo)
        return VK_ERROR_INITIALIZATION_FAILED;

    const VkLayerInstanceLink *link = lci->u.pLayerInfo;
    PFN_vkGetInstanceProcAddr next_gipa = link->pfnNextGetInstanceProcAddr;
    PFN_GetPhysicalDeviceProcAddr next_pdpa = link->pfnNextGetPhysicalDeviceProcAddr;
    PFN_vkCreateInstance next_create = (PFN_vkCreateInstance)next_gipa(nullptr, "vkCreateInstance");
    if (!next_create)
        return VK_ERROR_INITIALIZATION_FAILED;

    SpoofInstance *entry = malloc(sizeof(*entry));
    if (!entry)
        return VK_ERROR_OUT_OF_HOST_MEMORY;

    lci->u.pLayerInfo = link->pNext;
    VkResult res = next_create(ci, alloc, out);
    if (res != VK_SUCCESS) {
        free(entry);
        return res;
    }

    entry->key = instance_key(*out);
    entry->instance = *out;
    entry->next_gipa = next_gipa;
    entry->next_pdpa = next_pdpa;
    pthread_mutex_lock(&g_instances_lock);
    entry->next = g_instances;
    g_instances = entry;
    pthread_mutex_unlock(&g_instances_lock);
    return VK_SUCCESS;
}

static VKAPI_ATTR void VKAPI_CALL spoof_DestroyInstance(VkInstance instance,
                                                       const VkAllocationCallbacks *alloc)
{
    if (!instance)
        return;

    const void *key = instance_key(instance);
    pthread_mutex_lock(&g_instances_lock);
    SpoofInstance **slot = &g_instances;
    while (*slot && (*slot)->key != key)
        slot = &(*slot)->next;
    SpoofInstance *entry = *slot;
    if (entry)
        *slot = entry->next;
    pthread_mutex_unlock(&g_instances_lock);

    if (!entry)
        return;
    PFN_vkDestroyInstance next = (PFN_vkDestroyInstance)entry->next_gipa(instance, "vkDestroyInstance");
    free(entry);
    if (next)
        next(instance, alloc);
}

static VKAPI_ATTR void VKAPI_CALL spoof_GetPhysicalDeviceProperties(VkPhysicalDevice pd,
                                                                 VkPhysicalDeviceProperties *props)
{
    SpoofInstance si = find_instance(pd);
    if (!si.next_gipa)
        return;
    PFN_vkGetPhysicalDeviceProperties next =
        (PFN_vkGetPhysicalDeviceProperties)si.next_gipa(si.instance, "vkGetPhysicalDeviceProperties");
    if (!next)
        return;
    next(pd, props);
    if (is_target_device(props))
        patch_properties(props);
}

static void get_properties2(VkPhysicalDevice pd, VkPhysicalDeviceProperties2 *props, const char *name)
{
    SpoofInstance si = find_instance(pd);
    if (!si.next_gipa)
        return;
    PFN_vkGetPhysicalDeviceProperties2 next2 =
        (PFN_vkGetPhysicalDeviceProperties2)si.next_gipa(si.instance, name);
    if (next2) {
        next2(pd, props);
    } else {
        PFN_vkGetPhysicalDeviceProperties next1 =
            (PFN_vkGetPhysicalDeviceProperties)si.next_gipa(si.instance, "vkGetPhysicalDeviceProperties");
        if (!next1)
            return;
        next1(pd, &props->properties);
    }
    if (!is_target_device(&props->properties))
        return;
    patch_properties(&props->properties);
    patch_driver_properties(props->pNext);
}

static VKAPI_ATTR void VKAPI_CALL spoof_GetPhysicalDeviceProperties2(VkPhysicalDevice pd,
                                                                  VkPhysicalDeviceProperties2 *props)
{
    get_properties2(pd, props, "vkGetPhysicalDeviceProperties2");
}

static VKAPI_ATTR void VKAPI_CALL spoof_GetPhysicalDeviceProperties2KHR(VkPhysicalDevice pd,
                                                                     VkPhysicalDeviceProperties2 *props)
{
    get_properties2(pd, props, "vkGetPhysicalDeviceProperties2KHR");
}

static VKAPI_ATTR PFN_vkVoidFunction VKAPI_CALL spoof_GetPhysicalDeviceProcAddr(VkInstance instance,
                                                                             const char *name)
{
    if (!name)
        return nullptr;

    if (!strcmp(name, "vkGetPhysicalDeviceProperties"))
        return (PFN_vkVoidFunction)spoof_GetPhysicalDeviceProperties;
    if (!strcmp(name, "vkGetPhysicalDeviceProperties2"))
        return (PFN_vkVoidFunction)spoof_GetPhysicalDeviceProperties2;
    if (!strcmp(name, "vkGetPhysicalDeviceProperties2KHR"))
        return (PFN_vkVoidFunction)spoof_GetPhysicalDeviceProperties2KHR;

    SpoofInstance si = find_instance(instance);
    return si.next_pdpa ? si.next_pdpa(instance, name) : nullptr;
}

static VKAPI_ATTR PFN_vkVoidFunction VKAPI_CALL spoof_GetInstanceProcAddr(VkInstance instance,
                                                                       const char *name)
{
    if (!name)
        return nullptr;

    if (!strcmp(name, "vkGetInstanceProcAddr"))
        return (PFN_vkVoidFunction)spoof_GetInstanceProcAddr;
    if (!strcmp(name, "vkCreateInstance"))
        return (PFN_vkVoidFunction)spoof_CreateInstance;
    if (!strcmp(name, "vkDestroyInstance"))
        return (PFN_vkVoidFunction)spoof_DestroyInstance;
    if (!strcmp(name, "vk_layerGetPhysicalDeviceProcAddr"))
        return (PFN_vkVoidFunction)spoof_GetPhysicalDeviceProcAddr;
    if (!strcmp(name, "vkGetPhysicalDeviceProperties"))
        return (PFN_vkVoidFunction)spoof_GetPhysicalDeviceProperties;
    if (!strcmp(name, "vkGetPhysicalDeviceProperties2"))
        return (PFN_vkVoidFunction)spoof_GetPhysicalDeviceProperties2;
    if (!strcmp(name, "vkGetPhysicalDeviceProperties2KHR"))
        return (PFN_vkVoidFunction)spoof_GetPhysicalDeviceProperties2KHR;

    SpoofInstance si = find_instance(instance);
    return si.next_gipa ? si.next_gipa(instance, name) : nullptr;
}

VK_LAYER_EXPORT VKAPI_ATTR VkResult VKAPI_CALL
vkNegotiateLoaderLayerInterfaceVersion(VkNegotiateLayerInterface *pvi)
{
    if (!pvi)
        return VK_ERROR_INITIALIZATION_FAILED;
    if (pvi->loaderLayerInterfaceVersion > 2)
        pvi->loaderLayerInterfaceVersion = 2;
    pvi->pfnGetInstanceProcAddr = spoof_GetInstanceProcAddr;
    pvi->pfnGetDeviceProcAddr = nullptr;
    pvi->pfnGetPhysicalDeviceProcAddr = spoof_GetPhysicalDeviceProcAddr;
    return VK_SUCCESS;
}
