# 显卡身份伪装（gpu-spoof）

让原生 Vulkan 游戏「看到」另一块显卡，用来解锁需要按型号判断才出现的选项。

游戏走原生 Vulkan 时，注册表、`dxgi.customDeviceDesc`、Mesa 环境变量都不参与，只有
`vkGetPhysicalDeviceProperties(2)` 的返回值可改，所以随仓库带了一个 Vulkan 层 `VkLayer_gpuspoof`。

## 快速配置

```ini
features.gpu_spoof.enabled = true
#features.gpu_spoof.target = "nvidia"
```

`target` 可选 `nvidia`、`nvidia-5090`、`amd`、`intel`，默认 `nvidia`。想只改名字不动 vendorID，
把 `target` 写成空字符串，再填 `features.gpu_spoof.name`。

## 配置项

| 键 | 类型 | 默认 | 说明 |
| --- | --- | --- | --- |
| `features.gpu_spoof.enabled` | bool | `false` | 总开关 |
| `features.gpu_spoof.target` | string | `nvidia` | `GPUSPOOF_TARGET`，内置伪装身份 |
| `features.gpu_spoof.name` | string | — | `GPUSPOOF_NAME`，只改设备名 |
| `features.gpu_spoof.vendor_id` / `device_id` | string | — | `GPUSPOOF_VENDOR_ID` / `GPUSPOOF_DEVICE_ID` |
| `features.gpu_spoof.driver_id` / `driver_name` / `driver_version` | uint / string | — | 驱动信息覆盖，`driver_id` 4 为 NVIDIA 专有 |
| `features.gpu_spoof.proc` | args | `[]` | `GPUSPOOF_PROC`，只对匹配的进程名生效，空为全部 |
| `features.gpu_spoof.log` | path | `${path.data}/gpu-spoof/gpuspoof.log` | 层日志 |
| `features.gpu_spoof.layer_name` | string | `VkLayer_gpuspoof` | 层名，与清单里 `name` 一致 |
| `features.gpu_spoof.layer_dir` | path | `<XDG_DATA_HOME>/vulkan/explicit_layer.d` | 层清单目录 |
| `features.gpu_spoof.dxvk_report_real` | bool | `true` | 让 DXGI/D3D9 报回真实卡 |
| `features.gpu_spoof.real_vendor_id` / `real_device_id` / `real_name` | string | 自动探测 | 真实卡身份，供上一条使用 |

## 实现说明

- 层源码在 `tools/gpu-spoof/`，首次启用时由 toolspec 编到 `$CACHE_DIR/bin`，源码不变就不重编。
- 清单写进 loader 默认扫描的目录。`VK_LAYER_PATH` 会被 Steam Linux Runtime 的 pressure-vessel 改写，
  `VK_ADD_LAYER_PATH` 会被直接丢掉，只有 XDG 层目录能带进容器。
- 层名通过 `vulkan_layer_add` 登记，由共享模块汇总进 `VK_INSTANCE_LAYERS`。
- 伪装 `vendorID` 后，D3D9/ANGLE 也会跟着变，Qt 登录界面会崩在 `d3d9`。所以默认用
  `dxvk_config_add_option` 登记 `dxgi.*` / `d3d9.*` 的 `custom*` 选项，把这两条 API 报回真实卡；
  想自己接管，直接写 `dxvk.config.*` 覆盖即可。
- 日志要放在 home 下：容器里 `/run/user` 不可写，写在那儿 `fopen` 失败还不报错。

## 验证

```bash
# 配置能否通过检查
_Hyps config check <游戏名>

# 启动后确认层被调用
cat "${XDG_DATA_HOME:-$HOME/.local/share}/hypsc/gpu-spoof/gpuspoof.log"
# [gpuspoof] deviceName '...' -> 'NVIDIA GeForce RTX 4090' | vendorID 0x8086 -> 0x10de | ...
```

不进游戏也可以单独试层：

```bash
VK_INSTANCE_LAYERS=VkLayer_gpuspoof GPUSPOOF_TARGET=nvidia vulkaninfo --summary | grep -E 'deviceName|vendorID'
```

## 限制

- 只影响 Vulkan 属性查询。游戏若另外校验 PCI ID、注册表或 WMI，那部分不会跟着变。
- 伪装成 NVIDIA 会激活游戏里的 Streamline/NGX 路径。本机（Intel Arc A770 + Mesa）实测，终末地在
  logo 过后进不去登录界面，`Player.log` 里是 `Failed to initialize streamline (Result::eErrorNoPlugins)`。
  只想骗过按型号判断的开关，用 `target = ""` 加 `name` 更稳。
- 改身份后 `vulkan_pso_cache.bin` 头部对不上，游戏会报 `Vulkan PSO: Incompatible header found` 并重编，属正常。
- 层会出现在 `vulkaninfo` 的层列表里，介意就把开关关掉。
- 本机实测：挂上本层且**不开 gamescope** 时，游戏会卡在 `GfxDevice: creating device client`（`Player.log` 只有几行，
  永远不出窗口）。空转层、透传层、只导出老接口的变体都一样卡，换合规层名也一样，所以不是属性改写或 PDPA 的问题；
  不挂层时同一个游戏不开 gamescope 能正常起。换成 wine 原生 Wayland（`PROTON_ENABLE_WAYLAND=1`）能过图形设备初始化，
  但 swapchain 只能建 1 张图，之后仍然崩。结论：目前这条路上要么留 gamescope，要么别开伪装。
