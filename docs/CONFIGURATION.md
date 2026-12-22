# 配置系统

## 声明与读取

声明放在所属模块或游戏实现中，加载时不计算默认值：

```bash
config_declare features.time_record.enabled bool --default true
config_declare features.time_record.dir path --in global --default '"${path.data}/time"'
config_declare features.time_record.min_sec uint --default 60 \
    --when features.time_record.enabled

local dir
config_read features.time_record.dir dir
local -A result=()
config_resolve features.time_record.dir result || return $?
# ${result[source]} 是 dir 的来源
local -a args=()
config_read_array game.args args
```

类型：`string`、`bool`、`uint`、`int`、`path`、`array`、`args`、`string|array`、`enum`、`size`。`args` 接受数组或参数字符串，通过 `config_read_array` 读取参数数组；`string|array` 接受标量或数组并保留结构；`enum` 用 `--choices a,b` 指定可选值，`size` 保留 `10G` 这类表达式。其他声明选项：

| 选项 | 契约 |
| --- | --- |
| `--default <值>` | 只补缺失值，使用配置文件的字面量和模板语法，空字符串也可作为默认值 |
| `--default-fn <函数>` | 与 `--default` 互斥；接受结果关联数组名和当前视图，通过 nameref 写回；初始状态为 `resolved`，结构为 `scalar`，返回非零表示失败 |
| `--in <层级列表>` | 允许写入的配置层，逗号分隔，默认 `global,game-instance` |
| `--when <布尔键>` | 控制批量校验和有效值展示的适用范围，直接读取仍校验 |
| `--required` | 要求值存在且非空 |
| `--validate <函数>` | 接受规范化后的值和结构（`scalar` 或 `array`），返回 `0` 表示通过 |
| `--description <说明>` | 供 `config schema` 展示 |

默认值函数使用 `config_resolve <键> <结果数组> "$2"` 读取依赖，沿用调用时的视图。依赖未设置或需要游戏上下文时，函数可以将对应的 `state` 和 `reason` 写回。循环依赖会报错，结果不缓存。默认值与校验函数只计算结果，失败时返回非零。相同声明可重复注册，不同内容的重复声明报错。

配置文件合并时保留字面量，求值时解码转义、展开引用、规范化类型并调用自定义校验。数组逐元素展开。只读键 `game.name` 来自游戏配置文件名（去掉 `.conf`），可直接读取或用于模板。

- `config_resolve <键> <结果关联数组>` 完整替换输出。字段为 `state`、`value`、`kind`、`source`、`explicit`、`reason`。状态为 `resolved`、`unset` 或 `needs_game` 时均返回 0。后两种状态的值和结构为空，已选定的输入来源仍会保留。语法、类型或依赖错误返回非零并清空结果
- `config_read <键> <输出变量>` 读取标量，`config_read_array <键> <输出数组>` 读取数组或参数列表并完整替换输出。可选项未设置时分别得到空字符串和空数组。缺少游戏上下文、违反 `--required` 或配置错误时退出。要求非空的数组至少有一个元素
- `config_is_true <键>` 读取已声明的布尔值。`config_test_bool <键> <输出变量>` 将布尔值写回，配置错误通过返回码报告。`config_is_active <键> <输出变量>` 检查声明的 `--when` 条件
- `config_is_explicit <键>` 只检查所选视图中是否有显式输入，运行时覆盖也算显式输入。`config_keys <输出数组> [effective|explicit] [前缀]` 列出具体键，`effective` 还包含已声明的具体键。`config_schema_keys` 枚举声明（含 `命名空间.*`），`config_schema_read <键> <输出关联数组>` 读取匹配的声明
- `config_override <键> <值> [来源] [scalar|array]` 登记运行时覆盖，模板字符按字面保留。`config_clear_override <键>` 清除覆盖并恢复文件值或默认值。引导和全局专用键由加载器管理
- `config_validate [前缀...]` 检查当前适用的声明和必需值，多个前缀取并集，无匹配声明时报错。未加载游戏时允许暂缓需要游戏上下文的项

缺失、空字符串、`false`、空数组互不等价。标量仍允许转换，如 `"1"` 可用于整数配置；数组不能用于标量类型。引号包裹的内容始终是标量，不根据去掉引号后的内容再次推断数组。布尔拼写错误会报错，整数按十进制规范化，相对路径以项目根目录为基准。数组支持 `[a, b]` 与 `(a b)`，仅支持一维字符串和方括号末尾逗号，不执行 shell 表达式。数组在输入时完整校验，配置解析保留文件行号，格式错误或文件不可读时终止。

`args` 字符串和圆括号数组都支持引号拼接。引号外的反斜杠可转义空格、Tab 和引号。`(--name="hello world" one\ two)` 会传入 `--name=hello world` 和 `one two` 两个参数。

`path` 类型在规范化时把开头的 `~` 和 `~/` 展开为 `$HOME`，展开发生在模板引用之后、`realpath` 之前，因此引号不影响结果。`~user` 形式无法可靠解析，直接报错；`HOME` 未设置时报错；其他位置的 `~` 属于路径本身，保持字面。`string` 类型不展开，`runner.protonpath`、`mangohud.exe` 这类需要接受程序名或 Proton 名称的键仍是 `string`。

## 开放命名空间

```bash
config_declare_namespace plugin.limits uint
config_declare_namespace plugin.limits.special bool
config_declare plugin.limits.special.count uint --default 1
```

具体键完整覆盖命名空间约束，否则按点分隔匹配最长前缀：`plugin.limits.workers` 为 uint，`plugin.limits.special.enabled` 为 bool。命名空间不包含前缀自身，不继承父级条件或校验。

命名空间支持 `--choices`、`--when`、`--validate`、`--description` 和 `--in`，只约束实际出现的成员。`config_is_declared` 同时识别具体键和命名空间，`config_validate <前缀>` 接受尚无成员的已声明命名空间。`env.*` 的环境输出与 `dxvk.nvapi.drs.*` 的聚合仍由所属模块负责。

## 加载与操作检查

配置文件按下面的优先级从低到高合并，schema 默认值只补缺失值。

| 层级 | 文件 |
| --- | --- |
| `bootstrap` | `$PROJECT_ROOT/config.conf` |
| `global` | `$CONFIG_DIR/config.conf` |
| `runner` | `$CONFIG_DIR/runners/<名称>.conf` |
| `game-instance` | `$CONFIG_DIR/games/<游戏名>.conf` |

`load_global_config` 先读引导配置确定 `CONFIG_DIR`，再读全局配置并解析目录变量。目录仍允许环境覆盖。`load_game_config <游戏名>` 优先从游戏实例取 `runner.name`，否则继承全局值。显式空名称跳过预设。加载过程只读取配置，安装检查由具体命令发起。

普通模板读取选定 runner 和游戏配置合并后的有效值。引导和全局分别保存加载时的快照，专用键的引用沿用其视图。`runner.name` 在读取预设前解析并保留原来源。模板语法与转义见[使用指南](USAGE.md#模板与转义)。

位置检查使用每层原始键和行号，覆盖或 `--when` 条件不会隐藏放错层的键。游戏实现注册新声明之后，加载器会复查引导和全局配置。`--in` 约束文件来源，默认值、环境覆盖和 `config_override` 的程序派生值按各自规则处理。

`config_require <键> [value|file|dir|executable]` 只检查本次操作的存在性要求。启动调用 `config_require_launch`，仅提供 `runner.protonpath` 时由它查找 Proton 并派生 `runner.exe`；离线命令可单独调用 `config_require_game_paths`，无需 runner。

配置查询和启动共用游戏实现的配置声明。加载时在内存中注册钩子，启动在配置校验后运行 `load_config` 钩子以激活功能。批量查询把每个游戏的配置声明、函数和钩子表隔离在独立子 shell 中。关闭时间记录不影响查询历史，缓存预览不创建目录。组合选项的互斥和操作条件由功能自己检查。CLI 用法见 [使用指南](USAGE.md#查看和检查配置)，未声明的键在 `config check` 中警告。

## 环境与构建设置

### 环境变量

```bash
#shellcheck source=../environment.sh
source "$SCRIPT_DIR/environment.sh"

config_declare features.example.enabled bool --default false
env_bind features.example.enabled MY_FEATURE --encode bool01
config_declare features.example.cache_size size --default 2G
env_bind features.example.cache_size MY_CACHE_BYTES --encode bytes
```

全局、runner 和游戏配置中的 `env.NAME` 统一按字符串求值并自动映射到同名变量。名称须为合法 shell 变量名。需要数组、路径或其他类型时，在所属模块声明语义配置，通过 `env_bind <键> <变量名>` 绑定输出。绑定支持 `--encode`、`--when`、`--check file|dir`、`--policy inherit|replace`，绑定与配置自身的条件都必须满足。相同绑定可重复注册，选项冲突时报错。

内置编码器为 `string`、`bool01`、`bytes`、`comma`、`colon`、`semicolon`，后三者要求数组。自定义 `env_encode_<名称>` 接受规范化值、输出变量名、来源键、结构，通过 nameref 写回单个值的编码结果。多个配置项的聚合由 provider 完成。

候选优先级为 **replace 策略 > 已导出的输入环境（含空值）> 显式 env.NAME > 显式语义配置 > 默认值**。仅对最高优先级候选编码和检查路径，同级不同值报错，配置类型仍独立校验。shader cache 目录用 `replace`，使准备、运行与清理使用同一路径，其余绑定默认遵守输入环境优先。

`environment_capture` 在配置与钩子之前保存输入快照；`environment_resolve` 只计算结果，`environment_check` 在准备阶段前检查最终路径。`environment_read <变量> <输出变量>` 优先读取解析结果，未参与解析的变量回退到宿主快照。缺失返回 `1`，显式空值返回 `0`。`environment_source` 按相同顺序查询来源。

`environment_command_get <输出数组> <程序> [参数...]` 要求解析成功，检查路径后组装 `env -- NAME=value ... 程序 参数...`，调用方直接执行，不向当前 shell 导出：

```bash
local -a command=()
environment_command_get command "$runner_exe" "${runner_args[@]}" || return $?
"${command[@]}" &
local pid="$!"
```

异步执行不要再包后台 shell 函数或子 shell，否则 `$!` 可能指向包装进程。是否携带游戏环境由调用方按操作决定：

| 命令 | 环境作用域 |
| --- | --- |
| runner wrapper 链 → runner → 游戏 | 解析后的游戏环境，附加 Launch Plan 的 `LD_PRELOAD` |
| 直接模式的准备批处理 runner | 同一份游戏环境，不附加游戏 preload；失败时停止启动并清理 |
| 脚本模式的 prepare / before / 游戏 / after | 同一次 runner 调用，共享环境与 preload |
| 编译、补丁、挂载、下载、窗口监控等宿主工具 | 原始宿主环境 |
| 指定 Wine prefix 的控制命令 | 调用方显式传入所需变量，如 `WINEPREFIX` |

作用域覆盖 runner 及其后代，不能缩到单个游戏 exe。Hyps 已继承的输入变量仍属于宿主环境。

用 `environment_register_provider <函数>` 注册动态来源。解析时，`environment_offer` 接受与 `env_bind` 相同的参数。`environment_offer_value <变量名> <字符串> <来源> [inherit|default|replace]` 提交已生成的值，默认与显式语义配置同级。使用 `environment_register_finalizer <函数>` 处理选定结果之间的关系。两类函数都不能导出变量或启动功能。

`vulkan.instance_layers` 接受数组，`env.VK_INSTANCE_LAYERS` 接受冒号分隔的字符串。Hyps 按环境优先级选定基础列表。功能可在 `load_config` 中调用 `vulkan_layer_add <层名>`，Hyps 会按登记顺序追加列表中尚未存在的层名。

runner 将 `game.prefix` 绑定到 `runner.prefix_var`，`GAMEID` / `UMU_ID` 按最终优先级统一，同级冲突或最终为空时报错。预设的兜底 ID 应写 `game.umu_id = "umu-default"`，以供游戏覆盖；`env.UMU_ID` 表达优先级更高的环境覆盖。`env_reserve LD_PRELOAD` 让预加载列表参与优先级解析，但从普通命令环境中排除。Launch Plan 在正式启动时将功能注入的库追加到选定列表末尾。

### 构建设置

构建设置只能写在全局配置中。编译器与编译参数属于机器，同一份工具产物被多个游戏共用，不按游戏区分。

构建设置优先取表中第一个已设置的环境变量，其次取配置值。

| 配置项 | 环境变量，从高到低 | 默认值 |
| --- | --- | --- |
| `compile.CC` | `HYPS_CC` > `CC` | `(gcc)` |
| `compile.CFLAGS` | `HYPS_CFLAGS` > `CFLAGS` | `(-O2 -Wall -Wextra)` |
| `compile.mingw.CC` | `HYPS_MINGW_CC` | `(x86_64-w64-mingw32-gcc)` |
| `compile.mingw.CFLAGS` | `HYPS_MINGW_CFLAGS` | `(-O2 -Wall -Wextra)` |

配置值和环境变量都支持 `args` 写法，例如 `HYPS_CFLAGS='-DNAME="hello world" -O2'`。环境变量中的模板按字面传递。显式空值仍参与覆盖，选中的值格式错误或编译器为空时会报错。

`CC` 可包含编译器包装器或目标平台参数，例如 `compile.CC = (ccache gcc)` 或 `compile.mingw.CC = (clang -target x86_64-windows-gnu)`。

显式设置的 `CFLAGS` 会整体替换默认参数。例如，`compile.CFLAGS = ()` 会清空宿主工具的默认参数，仍保留 ToolSpec 指定的编译要求。

`toolspec.sh` 中的 `TOOLSPEC_CFLAGS` 只声明工具正常构建或运行所必需的参数，例如共享库的 `-fPIC -shared`。优化等级和警告选项由用户通过上述配置或环境变量控制。

ToolSpec 的编译器结果也使用数组，执行、缓存指纹和编译数据库均保留完整编译器命令及参数。工具可在自己的 `toolspec.sh` 中设置 `TOOLSPEC_C_STANDARD`，未设置时沿用 `./init.sh --check` 显示的项目默认标准。

`development/gen-compile-db.sh` 为 clangd 生成数据库。它按 ToolSpec 的工具链选择 `gcc` 或 `x86_64-w64-mingw32-gcc`，以固定的 `-Wall -Wextra` 代替用户的构建参数，其余参数从 ToolSpec 解析。

## DXVK 与 NVAPI

### 显卡身份

在游戏配置中为 DXGI 和 D3D9 分别选用共享图形模块管理的型号预设。预设覆盖对应 API 报告的名称和 PCI ID。可用型号通过 `_Hyps config schema` 查看。物理 GPU 仍由图形后端和应用选择。 [共享图形模块](../lib/shared/graphics_env.sh)

```ini
dxvk.gpu_identity.dxgi.preset = "rtx-5090"
#dxvk.gpu_identity.d3d9.preset = "rtx-5090"
```

### DLSS 多帧生成

部分游戏可能还需设置 `dxvk.nvapi.gpu_arch = "GB200"`，让 NVAPI 报告 Blackwell 架构。多帧生成是否可用仍取决于游戏、运行器、驱动和 NGX。

### 覆盖顺序

优先级从高到低为 **已导出的 `DXVK_CONFIG` > `env.DXVK_CONFIG` > `dxvk.config.*` > 对应 API 的身份预设 > 功能登记**。前两项整串覆盖，空值也算覆盖，其余按同名键覆盖。内联选项优先于配置文件中的同名值。文件可用 `dxvk.config.file` 或 `DXVK_CONFIG_FILE` 指定。

功能在 `load_config` 调用 `dxvk_config_add_option <键> <值> [来源 [结果变量]]`。结果写入调用方提供的关联数组。`status` 为 `registered` 或 `shadowed`，被覆盖时可读取 `key`、`source`，单项覆盖还提供 `value`。两种状态均成功登记候选，环境解析时按最新配置处理覆盖和实际生效的同级冲突。
