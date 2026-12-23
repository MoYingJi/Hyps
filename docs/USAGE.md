# 使用指南

## 使用方法

安装[依赖和 Runner](README.md#依赖) 后，在项目根目录运行以下命令。示例使用终末地。

```bash
./hyps init endfield
# 编辑 config/games/endfield.conf，设置 game.exe 或 game.install_dir，确认 runner.name
./hyps config check endfield
./hyps run endfield
```

游戏名取自 `games/<游戏名>.conf` 的文件名，以小写英文字母开头，后面可用小写英文字母、数字和连字符。以前的 `./init.sh`、`./scripts/_Hyps` 和 `scripts/` 下的游戏脚本仍可用，分别转发到 `./hyps init`、`./hyps` 和 `./hyps run <游戏名>`。

用 `./hyps --help` 查看命令列表，在命令的任意参数位置加 `-h` 或 `--help` 查看用法。帮助返回 0，命令行用法错误返回 2。

### 命令补全

在项目根目录运行对应命令，当前 Shell 即可补全 `./hyps` 和 `./scripts/_Hyps`。将根目录的 `hyps` 软链接到 `PATH` 内的目录后，也可以直接输入 `hyps`。

| Shell | 加载补全 |
| --- | --- |
| Fish | `./hyps completion fish \| source` |
| Bash | `source <(./hyps completion bash)` |
| Zsh | 在 `compinit` 后运行 `source <(./hyps completion zsh)` |

在 `./hyps run ` 后按 Tab 查看已配置游戏，在 `./hyps init game ` 后按 Tab 查看示例。输入 `./hyps config schema endfield --prefix endfield.` 后按 Tab 可逐层补全配置键。

要持久启用，可在 Shell 启动文件中用绝对路径加载，或保存生成的脚本。脚本绑定当前项目的绝对路径，移动项目后需要重新生成。

### 初始化

`./hyps init` 不指定游戏时交互选择。初始化会检查环境、复制全局和游戏配置示例，并将 Runner 预设同步到自定义配置目录。

| 命令 | 用途 |
| --- | --- |
| `./hyps init --check` | 只检查环境，缺少必需项时返回非零 |
| `./hyps init --list` | 查看游戏示例和配置状态 |
| `./hyps init --no-game` | 只初始化基础配置 |
| `./hyps init --force endfield` | 覆盖前将已有配置备份为 `.bak.<时间戳>` |

`--check`、`--list`、`--no-game` 只能选一个，均不能与游戏名或 `--force` 同用。

项目根目录的 `config.conf` 用 `path.config` 指定配置目录，仓库默认使用 `./config`。手动初始化时，在配置目录中将 [config.example.conf](../config/config.example.conf) 复制为 `config.conf`，再将 `games.examples/<游戏名>.example.conf` 复制为 `games/<游戏名>.conf`。

**旧配置迁移**　将 `games/_common.conf` 合并到配置目录的 `config.conf` 后移走旧文件。游戏默认值可沿用旧文件，数据和缓存目录以实际路径为准。`features.time_record.dir` 只能全局设置，原来分散的记录需归入同一历史目录。

### 查看游戏信息

```bash
./hyps game list                  # 已配置的游戏，加 --all 包含未配置的游戏
./hyps game list --size --version # 同时查看安装占用和本地版本
./hyps game info arknights        # 路径、版本、游玩记录及配置异常原因
./hyps game outdated              # 检查支持版本查询的游戏，加游戏名可单独检查
```

`game list` 默认不统计占用，需要时加 `--size`。`game info` 默认统计占用，加 `--no-size` 跳过目录遍历，加 `--remote` 查询最新版本和预下载。

### 查看和检查配置

```bash
./hyps config schema endfield     # 类型、默认值、允许的配置层级
./hyps config show endfield       # 生效值和来源
./hyps config check endfield      # 检查位置、类型和约束
```

省略游戏名可查全局配置，加 `--prefix taskset` 可限定范围。`schema` 在初始化前也可用。游戏和 Runner 的安装情况在启动时检查。

同名键按**游戏 > Runner 预设 > 全局**取值，数组整体替换。默认值只补缺失项，空字符串、`false` 和 `[]` 都算已设置。相对路径以项目根目录为准，`path` 类型支持 `~/`。

### 配置节

`[前缀]` 为后续键设置前缀，下一节替换前缀，单独一行 `[]` 返回根配置。空行和注释不会结束配置节。

例如，在 [DLSS 示例](../config/config.example.conf) 的 `[dxvk.nvapi.drs]` 下逐行粘贴 `key=value`，游戏可单独覆盖某一项。要直接使用整串设置，在节外写 `env.DXVK_NVAPI_DRS_SETTINGS = "ngx_dlss_sr_override=on,ngx_dlss_fg_override=on"`，它会覆盖逐项设置。旧的 `dxvk.nvapi.drs.settings` 数组仍可用，避免重复指定同一项。

### 模板与转义

双引号中的 `${配置键}` 可以引用后面定义的标量。`${game.name}` 是游戏名，`${env.NAME}` 读取配置中的值。启动参数用数组写，展开后每项仍是一个参数。

```ini
game.install_dir = "/games/Endfield"
game.exe = "${game.install_dir}/Endfield.exe"
game.args = ["--log", "${path.state}/${game.name}.log"]
```

双引号支持 `\\`、`\"`、`\n`、`\t`、`\r`、`\b`、`\f`、`\$`。写 `"\${path.data}"` 可保留字面量。Windows 路径可用单引号原样写，如 `'C:\Games\Test\'`。无引号时 `#` 开始行尾注释。

### 环境变量

`env.NAME` 只传字符串。需要数字开关时写 `1` 或 `0`，例如 `env.PROTON_ENABLE_WAYLAND = 1`。`false` 和 `~` 都会原样传入。通常已导出的宿主变量优先于 `env.NAME`，后者优先于下表的数组配置。例外和作用范围见[环境变量规则](CONFIGURATION.md#环境变量)。

| 数组配置 | 环境变量 | 分隔符 |
| --- | --- | --- |
| `vkd3d.config` | `VKD3D_CONFIG` | 逗号 |
| `mangohud.config` | `MANGOHUD_CONFIG` | 逗号 |
| `wine.dll_overrides` | `WINEDLLOVERRIDES` | 分号 |
| `pressure_vessel.filesystems_rw` | `PRESSURE_VESSEL_FILESYSTEMS_RW` | 冒号 |
| `vulkan.instance_layers` | `VK_INSTANCE_LAYERS` | 冒号 |
| `launch.ld_preload` | `LD_PRELOAD` | 冒号 |

需要展开路径并检查文件时，用 `mangohud.configfile` 或 `mangohud.presetsfile`。直接调用 Proton 时，可在 Runner 预设中让 Hyps 查找 Proton 并设置 `STEAM_COMPAT_CLIENT_INSTALL_PATH`。

```ini
runner.protonpath = "dwproton"
runner.args = ["waitforexitandrun"]
runner.prefix_var = "STEAM_COMPAT_DATA_PATH"
runner.steam_client_path = "~/.local/share/Steam"
```

## 功能

### Overlay

安装 `fuse-overlayfs` 并确认 `/dev/fuse` 可用后，在游戏配置中设置 `overlay.enabled = true`。原安装目录作为只读的 `lower` 层，游戏写入的改动保存在 `upper`，下次启动仍然生效。

- Hyps 从 `game.exe` 或 `game.install_dir` 确定安装目录。自定义 `overlay.lower` 时，该目录必须包含游戏主程序。
- `mount`、`upper`、`work` 默认位于 `${path.data}/overlays/<游戏名>/`。可更改 `overlay.dir` 或分别指定三个目录，`upper` 和 `work` 须在同一文件系统。
- 异常退出后若 `overlay.mount` 仍挂载，请先手动卸载再启动。

### Runner wrappers

在全局或游戏配置中启用。以下示例让 Gamescope 将 1080p 游戏画面输出到 1440p，并用 systemd 设置资源限制。

```ini
gamescope.enabled = true
gamescope.game_resolution = "1920x1080"
gamescope.output_resolution = "2560x1440"
gamescope.args = ["-f"]

systemd_run.enabled = true
systemd_run.slice = "games.slice"
systemd_run.properties = ["CPUWeight=100", "MemoryHigh=8G"]
```

### 着色器缓存

`cache.shader.enabled = true` 将图形组件的缓存集中到 Hyps 管理的目录，列表中标为 `[program]`。更新游戏或驱动后如需重建缓存，先退出游戏并卸载 Overlay。**清理会同时删除游戏目录内 lower 和 upper 两层的对应缓存。**

```bash
./hyps shader-cache list endfield       # 先核对路径
./hyps shader-cache invalidate endfield # 确认后删除
```

### 时间记录

默认记录游玩时间。游戏日按游戏声明或 `features.time_record.today.reset` 划分，未设置时按本地零点统计。

```bash
./hyps time list             # 启动次数、总时长、上次启动时间
./hyps time today            # 今日启动状态
./hyps time report endfield  # 今日时长、刷新时间、近 12 周热力图
```

### DLL 注入

**向在线游戏注入 DLL 可能触发反作弊。** DLL 必须与游戏位数一致，按数组顺序注入，任一失败会终止启动。注入器与[终末地父进程替身](endfield-surrogate.md)互斥。

```ini
features.dll_inject.enabled = true
features.dll_inject.dlls = ["${game.install_dir}/mods/loader.dll"]
```

默认等待游戏退出并传回退出码。仅在 `umu-run` 这类跟随前缀生命周期的 Runner 下考虑启用 `features.dll_inject.no_wait`，直接用 Wine 或 Proton 时会导致 Hyps 提前收尾。

`features.dll_inject.exe_name` 可改父进程文件名，须带 `.exe` 后缀。改名不改变签名。Hyps 会重建存放副本的 `${path.cache}/bin/app/`，请勿在此存放其他文件。

## 删除

删除项目目录前，先预览并清理 Hyps 创建的 Vulkan 层清单和 KWin 桌面条目。

```bash
./hyps cleanup host-integrations --dry-run
./hyps cleanup host-integrations
```

第二条命令会要求确认，只清理宿主集成。手动清理时，在 `$XDG_DATA_HOME`（默认 `~/.local/share`）下检查 `applications/hyps-xwin-watch.desktop` 和 `vulkan/explicit_layer.d/VkLayer_gpuspoof.json`。

**删除项目前先备份配置。** 仓库默认把配置放在项目内。用 `./hyps config show --prefix path` 核对实际目录，再按需清理。

| 目录 | 内容 |
| --- | --- |
| `path.config` | 全局、Runner 和游戏配置 |
| `path.data` | Wine 前缀、Overlay 中的改动及默认游玩记录，删除前先备份 |
| `path.cache` | 缓存、工具和编译产物，删除后需重新编译 |
| `path.state`、`path.temp`、`path.runtime` | 状态和临时文件，退出游戏后再清理 |
