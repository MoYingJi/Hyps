# 配置系统

## 声明与读取

在所属模块或游戏实现中声明配置，读取时才计算默认值。重复声明必须完全一致。

```bash
config_declare features.time_record.enabled bool --default true
config_declare features.time_record.dir path --in global --default '"${path.data}/time"'
config_declare features.time_record.min_sec uint --default 60 --when features.time_record.enabled
```

基本类型有 `string`、`bool`、`uint`、`int`、`path`、`array`。`args` 接受数组或参数字符串，`string|array` 保留原结构，`enum` 用 `--choices a,b` 限定选项，`size` 保留 `10G` 等表达式。

| 选项 | 作用 |
| --- | --- |
| `--default <值>` | 只补缺失值，使用配置文件的字面量和模板语法，空字符串也可作为默认值 |
| `--default-fn <函数>` | 与 `--default` 互斥。接收结果关联数组名和当前视图，通过 nameref 写回，初始为 `resolved`、`scalar`。失败返回非零 |
| `--in <层级列表>` | 允许写入的配置层，逗号分隔，默认 `global,game-instance` |
| `--when <布尔键>` | 控制批量校验和有效值展示的适用范围，直接读取仍校验 |
| `--required` | 要求值存在且非空 |
| `--validate <函数>` | 接受规范化后的值和结构（`scalar` 或 `array`），返回 `0` 表示通过 |
| `--description <说明>` | 供 `config schema` 展示 |

默认值和校验函数只计算结果。默认值函数用 `config_resolve <键> <结果数组> "$2"` 沿用当前视图，可转发依赖的 `state` 和 `reason`。结果不缓存，循环依赖报错。

### 读取接口

`config_read <键> <变量>` 读取标量，`config_read_array <键> <数组>` 读取列表。两者都覆盖输出，未设置时写入空字符串或空数组。缺少游戏上下文、配置错误或违反 `--required` 时退出。

需要区分缺失与空值时用 `config_resolve <键> <结果关联数组>`。输出包含 `state`、`value`、`kind`、`source`、`explicit`、`reason`。状态为 `resolved`、`unset`、`needs_game` 时均返回 0，后两者保留来源，值和结构为空。求值出错时清空结果并返回非零。

| 接口 | 用途 |
| --- | --- |
| `config_is_true <键>` | 判断已声明的布尔值 |
| `config_test_bool <键> <输出>` | 写回布尔值，错误用返回码报告 |
| `config_is_active <键> <输出>` | 检查 `--when` |
| `config_is_explicit <键>` | 判断当前视图是否有显式输入，含运行时覆盖 |
| `config_keys <数组> [effective\|explicit] [前缀]` | 列出具体键，`effective` 还包含未赋值的已声明键 |
| `config_schema_keys`、`config_schema_read <键> <关联数组>` | 枚举声明（含命名空间）或读取匹配的声明 |
| `config_override <键> <值> [来源] [scalar\|array]` | 覆盖运行时值，模板按字面保留。引导和全局专用键由加载器管理 |
| `config_clear_override <键>` | 恢复文件值或默认值 |
| `config_validate [前缀...]` | 校验适用项和必需值。多前缀取并集，无匹配声明时报错，缺少游戏上下文时可暂缓 |

### 求值规则

合并时保留字面量和文件行号。求值时依次解码转义、展开引用、规范化类型、执行自定义校验。[配置节](USAGE.md#配置节)和[模板与转义](USAGE.md#模板与转义)见使用指南。

- 缺失、空字符串、`false`、空数组互不等价。带引号的值始终是标量，可按声明转换为整数等类型。整数按十进制规范化。
- 数组只支持一维字符串，逐项展开。可写 `[a, b,]` 或 `(a b)`，不执行 shell 表达式。必填数组至少有一项。
- `args` 字符串和圆括号数组支持引号拼接。引号外可用反斜杠转义空格、Tab 和引号。例如 `(--name="hello world" one\ two)` 产生两个参数。
- `path` 在模板展开后、`realpath` 前将开头的 `~` 或 `~/` 展开为 `$HOME`，不受引号影响。`~user` 或需要展开时缺少 `HOME` 会报错。`string` 不展开。

## 开放命名空间

```bash
config_declare_namespace plugin.limits uint
config_declare_namespace plugin.limits.special bool
config_declare plugin.limits.special.count uint --default 1
```

具体键优先，否则匹配最长的点分前缀。上例中 `plugin.limits.workers` 为 `uint`，`plugin.limits.special.enabled` 为 `bool`。命名空间不含前缀自身，也不继承父级条件或校验。

可用 `--choices`、`--when`、`--validate`、`--description` 和 `--in` 约束实际成员。`config_is_declared` 识别具体键和命名空间。已声明的空命名空间也能通过 `config_validate`。

## 加载与操作检查

同名键由后加载的文件覆盖，数组整体替换。

| 加载顺序 | 文件 |
| --- | --- |
| `bootstrap` | `$PROJECT_ROOT/config.conf` |
| `global` | `$CONFIG_DIR/config.conf` |
| `runner` | `$CONFIG_DIR/runners/<名称>.conf` |
| `game-instance` | `$CONFIG_DIR/games/<游戏名>.conf` |

- `load_global_config` 从引导文件确定 `CONFIG_DIR`，再加载全局配置和目录环境覆盖。引导、全局专用键在各自的快照中解析引用。
- `load_game_config <游戏名>` 先从游戏或全局配置解析 `runner.name`，空名称跳过预设。其他普通模板使用合并后的值。`game.name` 是只读的游戏配置文件名（去掉 `.conf`）。
- `--in` 按各层原始行号检查文件位置，覆盖和 `--when` 不会隐藏错误。注册游戏声明后会复查引导和全局配置。批量查询在独立子 shell 中加载每个游戏。
- [配置查询](USAGE.md#查看和检查配置)只注册钩子，`config check` 对未知键给出警告。启动时才执行 `load_config` 钩子，组合条件由各功能检查。

`config_require <键> [value|file|dir|executable]` 按操作检查存在性。启动用 `config_require_launch`，仅提供 `runner.protonpath` 时会派生 `runner.exe`。离线命令可用 `config_require_game_paths`，无需 Runner。

## 环境与构建设置

### 环境变量

```bash
config_declare features.example.enabled bool --default false
env_bind features.example.enabled MY_FEATURE --encode bool01
```

[用户设置的环境变量](USAGE.md#环境变量)按同名字符串传递。模块可用 `env_bind <键> <变量名>` 将其他配置映射到合法的 shell 变量名。相同绑定可重复注册，选项冲突时报错。

| 选项 | 行为 |
| --- | --- |
| `--encode` | 内置 `string`、`bool01`、`bytes`，数组用 `comma`、`colon` 或 `semicolon` |
| `--when` | 绑定与配置自身的条件都须满足 |
| `--check file\|dir` | 检查最终路径 |
| `--policy inherit\|replace` | 默认继承宿主值。缓存目录和 GPU Spoof 传输变量启用时用 `replace` 接管 |

**优先级**从高到低为 `replace`、宿主环境（含空值）、显式 `env.NAME`、显式语义配置、默认值。配置类型独立校验。只编码和检查最高优先级候选，同级值不同时报错。

1. `environment_capture` 在加载配置和运行钩子前保存宿主快照。
2. `environment_resolve` 计算结果。`environment_read <变量> <输出>` 读取结果或回退到快照，缺失返回 1，空值返回 0。`environment_source` 同序查询来源。
3. `environment_check` 在准备前检查路径。`environment_command_get` 再次检查并构造 `env -- NAME=value ...` 命令，不修改当前 shell。

```bash
local -a command=()
environment_command_get command "$runner_exe" "${runner_args[@]}" || return $?
"${command[@]}" &
local pid="$!"
```

异步命令直接执行，避免 `$!` 指向额外的包装进程。

| 命令 | 环境作用域 |
| --- | --- |
| runner wrapper 链 → runner → 游戏 | 解析后的游戏环境，附加 Launch Plan 的 `LD_PRELOAD` |
| 直接模式的准备批处理 runner | 同一份游戏环境，不附加游戏预加载库，失败时停止启动并清理 |
| 脚本模式的 prepare / before / 游戏 / after | 同一次 runner 调用，共享环境与预加载库 |
| 编译、补丁、挂载、下载、窗口监控等宿主工具 | 原始宿主环境 |
| 指定 Wine prefix 的控制命令 | 调用方显式传入所需变量，如 `WINEPREFIX` |

#### 模块扩展

- 单值转换用 `env_encode_<名称>`，依次接收规范化值、输出变量名、来源键和结构，通过 nameref 写回字符串。
- 多项聚合用 `environment_register_provider <函数>`。`environment_offer` 接受与 `env_bind` 相同的参数。`environment_offer_value <变量名> <字符串> <来源> [inherit|default|replace]` 提交计算结果，默认与显式语义配置同级。
- `environment_register_finalizer <函数>` 在选定结果后处理跨变量规则。Provider 和 Finalizer 都不能导出变量或启动功能。

#### 特殊变量

- `runner.prefix_var` 指定接收 `game.prefix` 的变量。`GAMEID` 和 `UMU_ID` 按优先级统一，同级冲突或最终为空时报错。预设用 `game.umu_id = "umu-default"` 兜底，方便游戏覆盖。
- 功能在 `load_config` 调用 `vulkan_layer_add <层名>`，按登记顺序向 `VK_INSTANCE_LAYERS` 追加尚未出现的层。
- `env_reserve LD_PRELOAD` 保留优先级解析，跳过普通命令导出。Launch Plan 在正式启动时追加功能注入的库。

### 构建设置

构建配置仅限全局。`compile.tool.<工具目录名>.` 下的 `provider`、`prebuilt.verify`、`CC` 和 `CFLAGS` 可分别覆盖默认设置。用 `./hyps config schema --prefix compile.tool` 查看工具名。

| `compile.provider` | 获取方式 |
| --- | --- |
| `auto`（默认） | 优先复用合格缓存。仅在 CC 为 `auto`、CFLAGS 为默认值且编译器探测失败时尝试下载。实际编译失败不回退 |
| `local` | 仅使用本地构建，禁止下载 |
| `prebuilt` | 使用预构建，忽略本机 CC 和 CFLAGS。未提供预构建的工具仍本地编译，单独指定这些工具使用预构建会报错 |

目前仅 `dll-injector` 和 `gryph-surrogate` 提供预构建。下载需要 curl、tar 和 sha256sum，验证归档还需要 jq。

| `compile.prebuilt.verify` | 可复用的预构建缓存 | 新下载的归档 |
| --- | --- | --- |
| `digest`（默认） | 已验证摘要或构建证明 | 对照 GitHub Release API 校验归档 SHA256 |
| `attestation` | 仅已验证构建证明 | 用 gh 在线获取并验证官方工作流对整个归档的构建证明 |
| `none` | 所有预构建缓存 | 跳过来源和归档摘要验证，仅用于自行确认可信的文件 |

验证失败不会自动降级。`none` 也适用于自动下载，建议仅对指定工具启用。切回其他方式后，未验证的缓存将不再复用。

| 工具链配置 | 覆盖来源，从高到低 | 默认值 |
| --- | --- | --- |
| `compile.CC` | `HYPS_CC` > 工具级 CC > `CC` | `auto` |
| `compile.CFLAGS` | `HYPS_CFLAGS` > 工具级 CFLAGS > `CFLAGS` | `(-O2 -Wall -Wextra)` |
| `compile.mingw.CC` | `HYPS_MINGW_CC` > 工具级 CC | `auto` |
| `compile.mingw.CFLAGS` | `HYPS_MINGW_CFLAGS` > 工具级 CFLAGS | `(-O2 -Wall -Wextra)` |

```ini
[compile.tool.gpu-spoof]
CC = clang
CFLAGS = (-O2 -g)

[compile.tool.dll-injector]
provider = prebuilt
prebuilt.verify = attestation

[compile.tool.gryph-surrogate]
CFLAGS = ()  # 清空用户参数，仍使用 MinGW 工具链
[]
```

`CC = auto` 在需要编译时依次尝试宿主的 `gcc`、`clang`、`cc` 或 MinGW 的 `x86_64-w64-mingw32-gcc`、`x86_64-w64-mingw32-clang`。选用首个能编译并链接测试程序的候选。显式指定编译器或实际源码编译失败时不切换。

CC 和 CFLAGS 的配置和环境变量都支持 `args` 语法，环境变量中的模板按字面传递。编译器可带参数，如 `compile.CC = (ccache gcc)`。格式错误或编译器为空时报错。

`compile.CFLAGS = ()` 清空默认参数，保留 `toolspec.sh` 的 `TOOLSPEC_CFLAGS`。后者仅放必要参数，如共享库的 `-fPIC -shared`。`TOOLSPEC_C_STANDARD` 默认沿用 `./hyps init --check` 显示的标准。

工具级参数整体替换继承的参数。缓存指纹保留 `auto` 或显式命令，命中时不探测编译器。`development/build-tool.sh` 只读构建环境变量，`development/gen-compile-db.sh` 使用固定的 GCC 或 MinGW 和 `-Wall -Wextra`，两者均不读取用户配置。

## DXVK 与 NVAPI

### 显卡身份

[型号预设](../lib/shared/graphics_env.sh)只改变 DXGI 或 D3D9 报告的名称和 PCI ID。用 `./hyps config schema --prefix dxvk.gpu_identity` 查询可用型号。

```ini
dxvk.gpu_identity.dxgi.preset = "rtx-5090"
#dxvk.gpu_identity.d3d9.preset = "rtx-5090"
```

### DLSS 预设

在 `[dxvk.nvapi.drs]` 下可直接粘贴 [DXVK-NVAPI 官方 Wiki](https://github.com/jp7677/dxvk-nvapi/wiki/Passing-driver-settings) 示例中 `DXVK_NVAPI_DRS_SETTINGS=` 后的 `key=value`，每行一项。游戏配置可逐项覆盖，见[示例配置](../config/config.example.conf)。

从 DLSS 4.5 起，`ngx_dlss_sr_override_render_preset_selection=render_preset_latest` 对应 NVIDIA App 的「推荐」，会按游戏内档位自动选择超分辨率模型。按 [NVIDIA 的 DLSS 4.5 推荐规则](https://www.nvidia.com/en-us/geforce/news/dlss-4-5-geforce-game-ready-driver/)，DLAA、质量和平衡用 K，性能用 M，超级性能用 L。要让所有档位都用 M，可将值改为 `render_preset_m`。

### DLSS 多帧生成

部分游戏可能还需设置 `dxvk.nvapi.gpu_arch = "GB200"`，让 NVAPI 报告 Blackwell 架构。多帧生成是否可用仍取决于游戏、运行器、驱动和 NGX。

### 覆盖顺序

优先级从高到低为 **已导出的 `DXVK_CONFIG` > `env.DXVK_CONFIG` > `dxvk.config.*` > 对应 API 的身份预设 > 功能登记**。前两项整串覆盖，空值也算覆盖，其余按同名键覆盖。内联选项优先于配置文件中的同名值。文件可用 `dxvk.config.file` 或 `DXVK_CONFIG_FILE` 指定。

功能在 `load_config` 调用 `dxvk_config_add_option <键> <值> [来源 [结果变量]]`。结果写入调用方提供的关联数组。`status` 为 `registered` 或 `shadowed`，被覆盖时可读取 `key`、`source`，单项覆盖还提供 `value`。两种状态均成功登记候选，环境解析时按最新配置处理覆盖和实际生效的同级冲突。
