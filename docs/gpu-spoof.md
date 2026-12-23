# 显卡身份伪装（gpu-spoof）

让原生 Vulkan 游戏「看到」另一块显卡，用来解锁需要按型号判断才出现的选项。

游戏走原生 Vulkan 时，注册表、`dxgi.customDeviceDesc`、Mesa 环境变量都不参与，只有
`vkGetPhysicalDeviceProperties(2)` 的返回值可改，所以随仓库带了一个 Vulkan 层 `VkLayer_gpuspoof`。

## 快速配置

在 `games/<游戏名>.conf` 中启用功能。进程默认取 `game.exe` 的文件名；若实际进行 Vulkan 渲染的进程不同（如 Endfield 启动时的 `Games.exe` 代理），再用 `proc` 显式指定。下面的配置只改设备名。

```ini
features.gpu_spoof.enabled = true
features.gpu_spoof.name = "NVIDIA GeForce RTX 4090"
```

需要整组设备身份时，用 `features.gpu_spoof.preset` 选用共享图形模块维护的型号。预设提供设备名和一对 PCI ID，显式填写的 `name` 或一对 PCI ID 优先。启用后须至少提供预设、设备名、一对 PCI ID 或一个驱动字段。

## 多显卡

层会改写所有 Vulkan 物理设备的返回值，所以集显加独显时，游戏看到的两张卡都会变成伪装身份。填写 `select_vendor_id` 和 `select_device_id`，只伪装指定的那张卡。填的是它的真实 PCI ID，可用 `lspci -nn` 或 `vulkaninfo --summary` 查看：

```ini
features.gpu_spoof.select_vendor_id = "0x10de"
features.gpu_spoof.select_device_id = "0x2860"
```

匹配以驱动报出的真实 ID 为准，不匹配的设备原样返回。`dxvk_report_real` 探测时也只看匹配的卡。两张型号完全相同的卡无法用 PCI ID 区分。

## 配置项

| 键 | 类型 | 默认 | 说明 |
| --- | --- | --- | --- |
| `features.gpu_spoof.enabled` | bool | `false` | 总开关 |
| `features.gpu_spoof.proc` | array | `game.exe` 的文件名 | 非空的进程文件名列表，显式设置时覆盖默认值。匹配完整文件名，ASCII 字母忽略大小写 |
| `features.gpu_spoof.preset` | enum | — | 内置显卡型号预设，可选值用 `./hyps config schema` 查看 |
| `features.gpu_spoof.name` | string | 预设提供或保留真实值 | 非空设备名，最多 255 字节 |
| `features.gpu_spoof.vendor_id` / `device_id` | string | 预设提供或保留真实值 | 成对填写，格式为带 `0x` 前缀的一至四位十六进制数 |
| `features.gpu_spoof.select_vendor_id` / `select_device_id` | string | 伪装全部设备 | 成对填写，只伪装真实 PCI ID 与之匹配的显卡，见下文「多显卡」 |
| `features.gpu_spoof.driver_name` | string | 保留真实值 | 高级选项，覆盖 Vulkan 驱动名称，最多 255 字节 |
| `features.gpu_spoof.driver_id` | uint | 保留真实值 | 高级选项，填写 Vulkan `VkDriverId` 数值 |
| `features.gpu_spoof.driver_version` | uint | 保留真实值 | 高级选项，填写驱动按其自身规则编码后的 Vulkan `driverVersion` 原始数值，范围为 0 至 4294967295 |
| `features.gpu_spoof.log` | enum | `stderr` | `stderr`、`stdout`、`file` 或 `off` |
| `features.gpu_spoof.log_file` | path | `${path.data}/gpu-spoof/gpuspoof.log` | `log = "file"` 时追加写入的路径 |
| `features.gpu_spoof.dxvk_report_real` | bool | `false` | 启动时通过宿主的 `vulkaninfo` 探测真实显卡身份，设置 DXVK 的 DXGI 和 D3D9 选项 |

从旧配置迁移时，把 `target`、`GPUSPOOF_TARGET` 和 `~/.config/gpuspoof.conf` 中的身份设置移到对应的游戏配置。进程默认取 `game.exe`，需要时再补上 `proc`。
旧预设 `nvidia`、`nvidia-5090`、`amd`、`intel` 分别对应 `rtx-4090`、`rtx-5090`、`rx-7900-xtx`、`arc-a770`。
只改设备名的配置保留 `name` 即可。旧的点分 `driver_version` 迁移为驱动对应的原始整数。旧的日志路径迁移到 `log_file`，并将 `log` 设为 `file`。原先通过 `real_*` 手填的 DXVK 身份可迁移到 `dxvk.config.*`。

## 实现说明

- 层源码在 `tools/gpu-spoof/`，首次启用时由 toolspec 编到 `$CACHE_DIR/bin`，源码不变就不重编。
- 清单写入 `${XDG_DATA_HOME:-$HOME/.local/share}/vulkan/explicit_layer.d`，关闭功能后仍可被 `vulkaninfo` 的可用层列表枚举。Hyps 在功能启用时才为本次启动把层名加入 `VK_INSTANCE_LAYERS`。
- Hyps 在每次启用时把解析好的身份、选择器、进程列表和日志目标作为内部环境变量传给层。`GPUSPOOF_PROC` 用换行分隔，两个 PCI ID 统一成带 `0x` 前缀的四位十六进制，驱动 ID 和版本使用十进制。身份字段为空时保留驱动原值，进程列表为空时保持透传。选择器为空时伪装全部设备。
- `GPUSPOOF_LOG` 接受 `stdout`、`stderr` 或绝对文件路径，空值关闭日志。
- 开启 `dxvk_report_real` 时，宿主 `vulkaninfo` 必须只看到一张带有效 PCI ID 的 GPU（配置了选择器则只看匹配的那张），软件 CPU 渲染器从候选中排除。缺少探测工具、探测失败或结果有歧义时保留用户的 DXVK 设置。显式 DXVK 选项和 [DXVK 身份预设](CONFIGURATION.md#显卡身份) 优先于自动补偿。

## 验证

```bash
# 配置能否通过检查
./hyps config check <游戏名>

# 启动后在 stderr 查看日志。选择 file 时可读取默认日志路径
cat "${XDG_DATA_HOME:-$HOME/.local/share}/hypsc/gpu-spoof/gpuspoof.log"
# [gpuspoof] deviceName '...' -> 'NVIDIA GeForce RTX 4090' | vendorID 0x8086 -> 0x10de | ...
```

不进游戏也可以单独试层：

```bash
VK_INSTANCE_LAYERS=VkLayer_gpuspoof GPUSPOOF_PROC=vulkaninfo \
    GPUSPOOF_NAME='NVIDIA GeForce RTX 4090' GPUSPOOF_VENDOR_ID= GPUSPOOF_DEVICE_ID= GPUSPOOF_LOG=stderr \
    vulkaninfo --summary | grep -E 'deviceName|vendorID'
```

## 限制

- 只影响 Vulkan 属性查询。游戏若另外校验 PCI ID、注册表或 WMI，那部分不会跟着变。

### 终末地兼容性记录

- 原贡献者在 Intel Arc A770 + Mesa 上伪装 RTX 4090 时，曾遇到游戏过了启动 Logo 却进不去登录界面。
  当时的 `Player.log` 记录了 `Failed to initialize streamline (Result::eErrorNoPlugins)`。
- 原贡献者在这套配置下启用 Vulkan 层、关闭 gamescope 并使用 X11/XWayland 路径时，游戏卡在 `GfxDevice: creating device client`，窗口未出现。
  空转层、透传层、只导出旧接口或换用合规层名也复现了卡住。
  停用本层后，同一套配置可以在关闭 gamescope 时启动。
  改用 Wine 原生 Wayland (`PROTON_ENABLE_WAYLAND=1`) 后，游戏通过了图形设备初始化，随后只创建了一张交换链图像便崩溃。
  另一台配备 NVIDIA 显卡的机器启用伪装、关闭 gamescope 时正常启动。根因尚未确定。
  如果遇到相同的卡住现象，可以分别试用 gamescope 和停用本层做对照。
- 终末地校验 Vulkan 管线缓存头部的 PCI ID 和 `pipelineCacheUUID`。启动时出现 `Vulkan PSO: Incompatible header found` 表示旧缓存头部不兼容。旧缓存不兼容或文件缺失都可能触发重新预编译。
  出现 `Invalid vulkan pipeline cache header, skipping save to disk` 表示本次缓存未能写盘。若日志显示驱动写出的真实 PCI ID 与游戏看到的伪装 ID 不一致，可以关闭 Vulkan 显卡伪装或只伪装设备名。
