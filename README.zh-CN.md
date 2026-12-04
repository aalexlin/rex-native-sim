# rex-native-sim

[English](README.md) · 简体中文

在 [Rex](https://www.superlogical.com/rex) 终端里用鼠标和键盘直接操作 iPhone、iPad 和 Apple Watch 模拟器。你可以在一个分屏跑构建、看日志，在相邻分屏并排测试多台设备。模拟器操作流畅，实时预览最高支持 60 帧/秒。

![同一 Rex 窗口中，终端位于左侧，iPad 模拟器居中，iPhone 和 Apple Watch 模拟器在右侧上下排列](docs/media/rex-multi-device.png)

## 性能实测

[![同一台 iPhone 17 在模拟器窗口（左）和 Rex 分屏（右）中的 App 切换动画](docs/media/simulator-preview.webp)](docs/media/simulator-preview.mp4)

[观看完整录屏（22 秒，MP4）](docs/media/simulator-preview.mp4)

## 快速开始

需要 Apple Silicon Mac、已完成首次设置的完整版 Xcode，以及至少一台可用的模拟器。设备选择器要求 Rex for Mac 0.1.0-preview.32 或更高版本，Rex Server 0.1.0-preview.21 或更高版本。

**安装。** 在 Mac 终端运行以下命令。安装器会在本机编译源码，将命令安装到 `~/.local/bin`，注册设备菜单并尝试重载 Rex。

```sh
installer=$(curl -fsSL https://github.com/aalexlin/rex-native-sim/releases/latest/download/install.sh) && sh -c "$installer"
```

<details>
<summary>使用 Homebrew 安装</summary>

```sh
brew tap aalexlin/rex-native-sim https://github.com/aalexlin/rex-native-sim.git
brew install --formula aalexlin/rex-native-sim/rex-native-sim && rex-native-sim-setup
```

如果 Homebrew 提示需要信任这个 formula，先执行 `brew trust --formula aalexlin/rex-native-sim/rex-native-sim`，再运行安装命令。

</details>

**打开第一台模拟器。** 在本机的 Rex 终端运行以下命令，或从命令面板选择 **Rex Native Sim → Open Simulator…**。

```sh
rex do rex_sim_pick
```

按设备名或系统版本搜索并选中一台模拟器，设备会按需开机。在预览中点按屏幕即可操作 App，按 `Ctrl-P` 可切换设备。

用 iOS 版 Rex 接管 iPhone 或 iPad 预览时，底部会显示 ← 和 →，点按即可模拟左右滑动。Mac 接管后箭头会隐藏。多台设备同时观看同一分屏时共用这套工具栏。

点击截图按钮或按 `Ctrl-S`，PNG 截图会保存到 Mac 桌面。

iPhone、iPad 和 Apple Watch 默认按真机屏幕的物理尺寸显示，使用当前显示器报告的尺寸换算。Duo 的内外屏分别计算。如果分屏放不下完整机身，预览会等比缩小。放大分屏最多恢复到真机大小，也可以用右上角的缩放按钮手动放大。缺少物理尺寸数据时优先采用设备的逻辑尺寸，两者均缺失时按分屏大小适配。

当多个 Rex 窗口分处不同显示器时，后台启动的预览可能暂用逻辑尺寸。聚焦该分屏或将鼠标移入预览后，会按所在显示器重新计算。

## 命令行

| 命令 | 用途 |
| --- | --- |
| `rex-native-sim` | 在当前分屏恢复上次选择的设备。首次使用时，如果只有一台模拟器已开机，会自动连接它 |
| `rex-native-sim "iPhone 17"` | 按名称连接已开机的设备。同名设备可用 UDID 区分 |
| `rex-native-sim --list` | 以 JSON 列出设备名、UDID、系统版本和启动状态 |
| `rex-native-sim --help` / `rex-native-sim --version` | 查看命令帮助或已安装版本 |

分屏方向和宽度可通过 `rex split` 调整。[Rex CLI 文档](https://www.superlogical.com/rex/docs/reference/cli)

## 卸载

如果安装时设置过 `REX_NATIVE_SIM_PREFIX`、`REX_CONFIG` 或 `XDG_CONFIG_HOME`，卸载前请将相应环境变量设为安装时的值。

**脚本安装**可在任意目录下载并运行卸载命令。

```sh
installer=$(curl -fsSL https://github.com/aalexlin/rex-native-sim/releases/latest/download/install.sh) && sh -c "$installer" install.sh --uninstall
```

**Homebrew 安装**可运行 `rex-native-sim-setup --remove && brew uninstall --formula aalexlin/rex-native-sim/rex-native-sim`。

## 常见问题

### 安装后找不到 `rex-native-sim`？

脚本默认安装到 `~/.local/bin`。可以运行 `~/.local/bin/rex-native-sim --version` 确认安装，再将该目录加入 `PATH`。

### 打开菜单时看到 `This Rex version does not provide a device picker`？

运行 `rex server status` 检查实际运行的 Server 版本。客户端和 Server 可以分别更新，在 **Settings → Server** 更新或重启服务后，再打开菜单。[Rex 客户端发行说明](https://blob.superlogical.com/public/changelog/mac/0.1.0-preview.32.json) · [Rex 设置说明](https://www.superlogical.com/rex/docs/reference/mac-settings)

### 如何指定 Xcode？

即使 `xcode-select` 当前指向 Command Line Tools，工具也会自动查找完整版 Xcode。装有多套 Xcode 时，在运行安装脚本前执行 `export DEVELOPER_DIR="/Volumes/Dev/Xcode.app"`，将路径换成要使用的 Xcode。之后从 Rex 打开预览也会沿用这个路径。

### 如何指定 Rex 配置路径？

安装器默认维护 `~/.config/rex/init.lua`，也支持 `REX_CONFIG` 和 `XDG_CONFIG_HOME`。如果安装时 Rex 没有运行，配置会在下次启动时生效。

## 工作原理

Rex 设备选择器将所选设备的 UDID 交给 Swift 预览进程。进程从模拟器的 IOSurface 读取画面，用 Core Image 合成屏幕与机身，再通过 Kitty 图形协议绘制到分屏。输入沿相反方向传递，鼠标位置会换算为设备屏幕上的触摸坐标。整个过程在本机完成，无需修改 App。

共享内存模式以每秒 60 帧为采样目标，回退到压缩传输时上限为每秒 30 帧。项目使用 CoreSimulator 和 SimulatorKit 私有接口，升级 Xcode 后可能需要适配。已验证的设备包括 iPhone 17 Pro Max（iOS 26.3）、iPad Pro 13 英寸 M5（iPadOS 26.2）和 Apple Watch Series 12（watchOS 27.0）。

## 从源码构建

先在 Xcode 中启动目标模拟器，再在本机 Rex 终端构建并打开预览。将最后一行的 `iPhone 17` 换成已启动设备的名称或 UDID。

```sh
git clone https://github.com/aalexlin/rex-native-sim.git
cd rex-native-sim
make
make test
rex split --split=right -- "$PWD/rex-native-sim" "iPhone 17"
```

设备连接与输入见 [Sources/Simulator](Sources/Simulator)，画面合成与刷新见 [Sources/Viewer](Sources/Viewer)，终端输入与图像传输见 [Sources/Terminal](Sources/Terminal)。`make package` 会在 `dist/` 生成源码包、校验文件、安装器和 Homebrew formula。[发布流程](.github/workflows/build.yml)

## 许可证

本项目采用 [MIT 许可证](LICENSE)。
