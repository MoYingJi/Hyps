# 开发指南

## 模块边界

| 位置 | 职责与边界 |
| --- | --- |
| `core/`、`utils/` | 基础机制与工具，不加载 feature 或游戏实现 |
| `config/`、`environment.sh` | 配置声明、读取和环境绑定，不发现功能模块 |
| `tools/` | `spec.sh` 解析工具声明，`compiler.sh` 探测编译器，`build.sh` 提供运行时构建和缓存入口 |
| `launch/` | 启动计划、命令和游戏文件系统，不依赖具体游戏或外部产品 |
| `shared/` | 可选的共享运行能力，统一管理资源与生命周期，如 xwin-watch |
| `integrations/` | 外部产品的数据格式、API 和协议适配，如 HoYoPlay，不接管启动流程 |
| `features/` | 可组合的具体功能，消费启动能力或共享能力 |
| `games/`、`commands/` | 游戏行为与命令用例 |
| `bootstrap.sh` | 入口路径、运行用户检查与工作目录 |
| `libs.sh` | 基础库聚合入口 |
| `modules.sh`、`common.sh` | 应用组装与主流程 |

根目录的 `hyps` 负责加载 `bootstrap.sh` 和 `commands/_dispatch.sh`。`hyps run` 由 `commands/run.sh` 加载 `common.sh` 并执行 `hyps_main`。`game list` 与补全通过 `game_names` 枚举配置和内置游戏。`game list --all` 还兼容仅有旧启动脚本的游戏。新增游戏无需单独的启动脚本。

命令组由 `commands/<组>.sh` 提供，`command_<组>_<子命令>`、`help_…` 和 `complete_…` 分别负责执行、帮助和补全。命令名中的连字符在函数名中写作下划线。每个命令模块显式加载 `commands/_cli.sh`。在 `help_…` 中用 `cli_usage` 声明摘要和用法，`cli_option` 声明开关，`cli_value_option` 声明带值选项，`cli_example` 添加示例。`cli_compat_flag` 只让补全识别旧开关，不在帮助或候选中展示。补全自动使用这些选项，`complete_…` 只需提供动态候选或用 `complete_hide` 隐藏不适用的选项。

`completions/` 中的适配脚本把光标前的参数传给 `hyps __complete`，最后一个参数是当前词，空格后传空字符串。补全函数通过 `COMPLETE_CURRENT` 读取当前词，`COMPLETE_POSITIONALS` 保存位置参数，`COMPLETE_VALUE_FOR` 标识正等待输入值的选项。`complete_has` 按长名称检查已用选项。需要游戏候选的命令显式加载 `commands/_game_completion.sh`。每行以 Tab 分隔插入值、描述和类型，匹配由 Shell 完成。补全只读本地数据，不执行命令处理函数。

- 调用其他模块的函数时，显式 `source` 并提供 `#shellcheck source=...` 指令。共享能力不反向加载其消费者，也不通过另一个 feature 获取隐含依赖
- 函数命名：`_` 前缀表示子系统/核心内部实现，核心模块之间可以复用；`commands/<命令>.sh` 只算对应子系统的一部分（如 `commands/config.sh` 属于 config），可以调用本子系统的 `_` 函数，但不能跨子系统调用；`games/`、`features/` 等上层不得调用外部 `_` 函数；`utils/` 是共享基础层，跨文件使用的工具函数不加 `_`
- 启动与配置查询共用 `hyps_load_modules` 的模块清单，feature 发现集中于此。基础模块和共享模块直接声明依赖，避免通过 `libs.sh` 加载整个应用
- 加载模块只定义函数、保存声明和注册钩子。文件修改、挂载、启动进程等操作放到明确调用的函数或生命周期钩子中
- 模块可能在函数内被 source，模块级数组使用 `declare -g`。重复加载不能清空状态或重复激活资源
- 每份状态只有一个所有者：配置原始值归配置模块，环境解析结果归环境模块，主 runner 和命令归 Launch Plan，路径视图归 GameFS，窗口监控进程和订阅归 xwin-watch

source 保证 API 已定义，钩子的 `before`、`after` 保证同一阶段的执行顺序，两者需要分别声明。例如窗口计时依赖 xwin-watch，并需要在它的配置钩子之前注册监控需求。新增模块先明确依赖、状态所有者和执行阶段，没有独立职责时留在已有模块中。

配置声明、解析、环境变量和构建配置见[配置系统](CONFIGURATION.md)。

## 生命周期

| 阶段 | 约束与失败处理 |
| --- | --- |
| `load_config` | 检查功能条件、注册运行钩子、构建启动计划，无文件系统副作用；失败退出 |
| `prepare_offline` | runtime 之外的准备，如写 lower/upper、游戏补丁、恢复残留；失败进入 cleanup |
| `prepare` | runtime 内准备，overlay 开启时已挂载；失败进入 cleanup |
| `pre_start` | 启动前最后检查；失败进入 cleanup |
| `post_start` | 启动后；失败仍继续 |
| `cleanup` | 卸载前收尾，返回前必须停止对 runtime 的访问；失败仍继续 |
| `cleanup_offline` | 后端停止访问底层目录后恢复或删除 upper 补丁；条件未满足时跳过并保留恢复标记，钩子失败仍继续 |

通过 `register_hook <阶段> <函数> [优先级] [依赖关系]` 注册。核心在配置钩子后初始化 GameFS 和解析、检查环境，在 `prepare_offline` 与 `prepare` 之间挂载，在 `cleanup` 与 `cleanup_offline` 之间等待 runner 并卸载。完整顺序见 `common.sh`。

核心在每阶段前设置 GameFS phase。`defer_mkdir` 在 `prepare` 创建目录；必须在挂载前创建的目录应在 `prepare_offline` 中通过 `game_fs_write_path writable` 获取写路径。

需要 runtime 的外部程序由其所有者在 `cleanup` 返回前停止并等待，包括子进程、后台任务、文件描述符和工作目录引用。只发退出信号或只等主 PID 不算完成，也不能交给 `cleanup_offline`。主 runner 由 Launch Plan 终止并等待，不代表所有 Wine 后代已结束；feature 管理的程序由 feature 清理。此约定同样适用于部分初始化和启动失败，宿主无关进程不在清理范围内。

核心在全部 `cleanup` 返回后判断是否存在 `cleanup_offline` 钩子：

- 无离线钩子：优先普通卸载，失败时允许懒卸载，不主动终止服务于旧引用的 FUSE 服务
- 有离线钩子：普通卸载并等待服务退出；卸载失败时先同步写入，再仅终止本次启动的 FUSE 服务、等待退出并移除失效挂载。任一步失败都不执行离线钩子，旧引用的访问可能失败
- 懒卸载不能证明 upper 空闲。`$STATE_DIR/overlay/` 按 upper 记录 PID、进程启动时间和系统启动标识；旧服务仍在运行时拒绝重启或离线操作，不通过记录终止上次会话的进程

## GameFS

`lib/launch/game_fs.sh` 是游戏文件系统视图的唯一所有者。配置仍使用 `overlay.*`，`overlay.enabled` 控制开关，overlay 使用 FUSE OverlayFS。未启用 overlay 时，`runtime`、`writable`、`install` 都指向游戏安装目录

exe / install 根解析：

- 至少需要 `game.exe` 或 `game.install_dir`
- 只填 `game.exe`：install 由 `game_install_dir(exe)` 派生，没实现就留空
- 只填 `game.install_dir`：exe 由 `game_executable(install)` 派生
- 两者都填：使用配置，校验 exe 在 install 下
- `game_executable` 只返回一个主 exe，必须绝对路径、存在、位于 install 下；显式 `game.exe` 优先
- `game.cwd` 未配置时，install 已知取 install 根，否则取解析后 exe 所在目录
- install 未知时 `install_ok=0`，overlay 和依赖 install 的功能会报错；纯启动仍可用 `game.exe` / `game.cwd`

自定义 `overlay.lower` 可以是 install 的祖先；`lower` / `runtime` / `writable` / `upper` / `all` 都会带上 install 相对 lower 的偏移

| 作用域 | overlay 关闭 | overlay 开启 | 用途 |
| --- | --- | --- | --- |
| `install` | 游戏安装目录 | lower | 读原版文件、检测真实文件系统 |
| `runtime` | 游戏安装目录 | mount | 游戏实际看到的合并视图 |
| `writable` | 游戏安装目录 | upper | 游戏写入落点，或挂载前写 upper |
| `all` | 游戏安装目录 | lower + upper | 离线失效/清理同时处理两份 |
| `prefix` / `userprofile` | prefix 内路径 | 同左 | 用户目录、注册表等 |
| `cache` / `data` / `state` / `temp` | XDG 路径 | 同左 | 通用数据 |

常用函数：
 - `game_fs_path <scope> <相对路径>`：只解析路径，不做阶段限制
 - `game_fs_paths <scope> <相对路径>`：每行输出 `<view>\t<绝对路径>`；`all` 在 overlay 关闭时输出 `install`，开启时输出 `lower`/`upper`
 - `game_fs_write_path`：解析路径并做写阶段校验
 - `game_fs_assert_mutation <scope>`：外部工具或复杂操作写前显式校验
 - `game_fs_root <scope>`：输出某个作用域的根
 - `game_fs_init` / `game_fs_mount` / `game_fs_unmount`：由核心调用；feature 不要自己挂载
 - `game_fs_resolve_paths`：解析 exe / install / cwd，并为 `game.exe` / `game.cwd` 登记运行时覆盖；供 `load_config` 和查询命令使用
 - `game_fs_set_phase`：核心和 CLI 设置当前阶段
 - `game_fs_require_launchable`：启动前检查；已有 overlay 挂载、旧后端尚未释放或依赖缺失时拒绝启动
 - `game_fs_require_offline`：CLI 用；overlay 挂载期间或旧后端尚未释放时拒绝离线操作
 - `game_fs_resolve_user_dirs`：延迟解析 prefix 中的用户目录

写路径的阶段规则（overlay 开启时）：
 - `load_config` / `init`：不允许写
 - `prepare_offline` / `cleanup_offline` / CLI `offline`：允许 `install`、`lower`、`upper`、`writable`、`all`，不允许 `runtime`
 - `prepare` / `pre_start` / `post_start` / `cleanup`：允许 `runtime`，不允许 `install`、`lower`、`upper`、`writable`、`all`
 - `prefix` / `userprofile` / `cache` / `data` / `state` / `temp` 不受 overlay 视图限制
 - overlay 关闭时所有作用域等价，全部允许

读路径不限制阶段，`fs_detect` 这类只读 `writable` 的 feature 不受影响。路径解析不保证对应视图当前可用；外部程序即使只读 runtime，也必须遵守上面的收尾约定。写操作必须走 `game_fs_write_path(s)` 或显式 `game_fs_assert_mutation`

游戏目录路径校验只解析父目录，保留末级符号链接；末级链接指向根外时仍可删除/修复，中间级链接越界会被拒绝。`userprofile` / `cache` 等前缀目录允许符号链接，只做词法越界检查

`GAME_FS[overlay_mounted_by_us]` 用于区分本次挂载与外部已有挂载：外部挂载不会在 cleanup 中被自动卸载，启动也会要求先手动处理

## 路径声明

游戏实现用可选的 `game_paths` 声明路径角色，Hyps 负责收集、解析和渲染，具体功能负责执行：

```bash
game_paths() {
    path_plan_declare userdata:screenshot userprofile "Pictures/ENDFIELD"
    path_plan_declare shader-cache all "Client/Saved/PSO"
    path_plan_note shader-cache "清理后可能需要手动重新触发编译"
}
```

- `userdata:screenshot`：截图目录。第四个参数是 `$SCREENSHOTS` 下的子目录，默认取 `GAME_PATH_NAME`，未设置或为空时回退到 `GAME_NAME`
- `shader-cache`：着色器缓存路径，可以是文件或目录；`all` 在 overlay 下会展开 lower + upper
- `path_plan_note <role> [text]`：只输出提示，不产生动作；空 text 表示声明了该 role，但没有路径和提示
- `path_plan_collect <role>` 返回 0 表示已声明，3 表示游戏没有声明该 role，4 表示游戏没有实现 `game_paths`
- `path_plan_paths <role>` 输出解析后的路径记录，截图和缓存功能各自消费
- `path_plan_render <role>` 只读展示

## 游戏实现

游戏实现放在 `lib/games/<GAME_NAME>.sh` 下，文件名必须与 `GAME_NAME` 一致。变量、接口语义和生命周期约束都写在 `lib/games/_game.example.sh` 的注释里，复制它作为骨架即可（该文件本身不会被加载）

## Launch Plan

Launch Plan 中有游戏运行时实际的 exe、工作目录、启动参数，管理 runner wrapper 链、bat 片段、`LD_PRELOAD`，决定是直接启动还是通过自定义 bat 脚本启动，组装 wine 侧的启动命令和总启动命令

`LP_GAME_EXE` / `LP_GAME_CWD` 由 `game_fs_apply_launch_plan` 从 GameFS 的 `runtime` 视图派生。overlay 不再作为独立 feature 修改 LaunchPlan

Launch Plan 记录主启动进程的 `LP_PID` 和启动时间 `LP_PID_STARTTIME`。这个 PID 对应最外层 wrapper 或 runner。`launch_plan_pid_is_current` 判断该 PID 是否仍是当初的进程，`launch_plan_process_collect` 输出该进程及其仍存活的子孙。需要进程收尾的 feature 用这个结果，避免按名称全局 pgrep 误杀

Game Handler 负责 wine 侧的组装，接受一个 nameref 参数，自行获取配置，并将 wine 侧的启动命令输出到给定的 nameref 数组内。默认的 Game Handler 会简单地获取和拼接 Launch Plan 内的游戏 exe 和启动参数。Feature 按需在 Launch Plan 注册 Game Handler。Game Handler 不能共存，同时只能有一个

> [!NOTE]
>
> Linux 侧的 runner wrapper 可以串联，Launch Plan 按从外到内的顺序保存整条链的 argv。Wine 侧的 Game Handler 同时只能有一个，它需要直接与游戏接触（比如 DLL 注入、处理终末地的启动器检测），所以互斥

## 工具开发

每个工具在 `tools/<工具名>/toolspec.sh` 中只声明 `TOOLSPEC_*` 数据。正式文件名 `TOOLSPEC_OUTPUT` 默认取工具目录名，必须在所有工具中唯一，不能含路径或占用别名目录 `app`。运行时调用 `tool_ensure xwin-watch bin x11 wayland`，成功后变量 `bin` 保存 `$CACHE_DIR/bin/` 下的完整路径。最后两个参数是本次启用的后端，无后端的工具可省略。

缓存命中后仍需检查工具的宿主集成。KWin 桌面条目和 Vulkan 清单由调用方通过 `host_integration_ensure` 按需更新，文件内容变化时才替换并执行刷新函数。fpsunlock 的所有者和能力检查保留在原神专用流程中。

`development/gen-compile-db.sh` 为 clangd 生成编译数据库；`gryph-surrogate` 与 `dll-injector` 需要 mingw-w64 交叉编译。修改 xwin-watch 的 `protocols/` XML 后运行 `development/gen-wayland-protocols.sh`，生成的 `generated/` 文件也需要提交。

工具缓存使用三种 SHA256。

- **源码哈希**（`toolspec_source_hash`）覆盖 `toolspec.sh`、所选后端、工具链类型、C 标准，以及解析出的源码和依赖的相对路径与内容。公共构建规则变化且上述输入未变时，递增 `HYPS_TOOLSPEC_BUILD_REVISION`。
- **构建哈希**（`cache_build_hash`）由本地构建指纹计算。本地编译使用源码哈希、编译器配置和参数，预构建使用包含源码哈希的归档名。
- **产物哈希**（`cache_binary_hash`）只计算输出文件内容。`checksums/<名称>.sha256sum` 依次记录构建哈希、产物哈希和来源（`local`、`prebuilt-attestation`、`prebuilt-digest` 或 `prebuilt-unverified`）。旧两列记录视为 `local`。

在仓库根目录可独立计算源码哈希，无需安装编译器。后端按构建顺序显式传入，无后端的工具省略后端参数。

```bash
source lib/tools/spec.sh
cc=() flags=()
toolspec_load tools/xwin-watch && toolspec_resolve cc flags x11 wayland && toolspec_source_hash
```

### CI 和预构建工具

[`Tools`](../.github/workflows/tools.yml) 在同一个任务中依次运行 GCC 和 Clang 的 `development/build-tool.sh --all`、编译数据库检查、Wayland 协议重新生成和目录比较。单项失败会继续检查，最后汇总结果。PR 只运行检查。检查使用 Arch Linux 的当前工具链，升级 `wayland-scanner` 也可能产生需要审核的差异。

在 `main` 上推送或手动运行时，检查全部通过后，CI 用 MinGW GCC 和 `-O2 -Wall -Wextra` 运行 `development/build-tool.sh --prebuilt dist`。`dist` 必须是新目录。只有独立的发布任务有仓库写权限，它通过 [GitHub 构建证明](https://docs.github.com/en/actions/how-tos/secure-your-work/use-artifact-attestations/use-artifact-attestations) 签署并验证归档名和归档 SHA256，无需配置签名私钥。

每个工具在 `toolspec.sh` 中声明分发设置。

- `TOOLSPEC_PREBUILT=true` 启用预构建，默认关闭。仅支持 MinGW 的 `windows-x86_64` 产物，目前启用了 `dll-injector` 和 `gryph-surrogate`。
- `TOOLSPEC_LICENSES=(licenses/GPL-3.0-only.txt)` 列出相对仓库根目录的许可证和版权声明文件。启用预构建后至少声明一个文件，文件内容参与源码哈希，打包时按原文件名复制到 `licenses/`。
- 打包时必须满足所有声明的后端依赖。

在 `toolspec_resolve` 后调用 `toolspec_prebuilt_names`。每个版本只发布一个 `<工具名>-<目标平台>[-<后端>…]-<源码哈希>.tar.gz`，根目录包含 `TOOLSPEC_OUTPUT` 指定的产物、源码链接 `SOURCE.txt` 和 `licenses/`。构建证明由 GitHub 托管，验证时需同时匹配本地推导的归档名和实际摘要。

运行时调用 `tool_ensure`，选择规则见[构建设置](CONFIGURATION.md#构建设置)。`lib/tools/prebuilt.sh` 中的 `toolspec_ensure_prebuilt` 可复用缓存，`toolspec_import_prebuilt <本地包> [digest|attestation|none]` 按指定策略处理本地包并替换缓存。两者均不处理宿主集成。

`prebuilt-tools` 是持续追加附件的预发布，不能启用 Release 不可变保护。已发布的同名附件不覆盖。仅当前 `main` 的发布任务清理本次涉及的工具、平台和变体，保留近 60 天、最新 5 版及当前版本，只删除 GitHub Actions 上传的旧附件。

发布任务按当前 `main` 的完整清单更新 Release 下载表，包含复用的附件。首次在说明末尾追加，之后只替换 `<!-- HYPS_TOOLS_BEGIN -->` 和 `<!-- HYPS_TOOLS_END -->` 之间的内容。手写说明放在标记外。
