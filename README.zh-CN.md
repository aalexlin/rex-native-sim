# rex-native-sim

[English](README.md) · 简体中文

把 Xcode 的 iPhone、iPad 和 Apple Watch 模拟器放进 [Rex](https://www.superlogical.com/rex) 分屏。在 Mac 上，你可以一边看构建日志，一边操作旁边的 App。换到 iPhone 或 iPad，打开同一个分屏就能直接用手指测试。

- **原生模拟器预览**。Swift 进程直接从 IOSurface 读取模拟器画面，用 Core Image 合成机身边框。现有 App 无需接入 SDK，即可响应鼠标、键盘和触摸输入。
- **轻量构建**。装好 Xcode 后，运行 `make` 即可从源码编译。所需的框架和库均随 macOS 或 Xcode 提供。
- **为移动端操作优化**。在 iPhone 或 iPad 上打开 Rex，即可在模拟器预览中点按和上下滚动。移动端接管分屏时，工具栏会显示左右箭头，用它们在 App 内横滑，手指横滑仍可用于切换 Rex 分屏。
- **Mac 端实时预览最高可达 60 帧/秒。**

![同一 Rex 窗口中，终端位于左侧，iPad 模拟器居中，iPhone 和 Apple Watch 模拟器在右侧上下排列](docs/media/rex-multi-device.png)

## 在 iPhone 上操作模拟器

[![在 iOS 版 Rex 中返回模拟器主屏幕，再用工具栏箭头左右翻页](docs/media/rex-ios-controls.webp)](docs/media/rex-ios-controls.mp4)

[观看手机操作演示（16 秒，MP4）](docs/media/rex-ios-controls.mp4)

## 性能表现

下面的录屏并排展示了同一次 App 切换在 Mac 上的 Xcode 模拟器窗口和 Rex 分屏中的效果。移动端实际看到的帧率还取决于连接状况和 Rex 客户端。

[![同一台 iPhone 17 在模拟器窗口（左）和 Rex 分屏（右）中的 App 切换动画](docs/media/simulator-preview.webp)](docs/media/simulator-preview.mp4)

[观看完整录屏（22 秒，MP4）](docs/media/simulator-preview.mp4)

在一次本机输入测试中，我们以每秒 8 次的速度交替点按左右箭头 40 次，随即点按模拟器屏幕。改为只保留最后一个待执行的滑动后，从发出这次点按到模拟器内的 App 收到它，耗时从 4.21 秒降至 108 毫秒。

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

在 iPhone 或 iPad 上，点底部工具栏的 **←** 或 **→**，即可在模拟器屏幕中央左右滑动。连续点箭头时，只保留最后一个待执行的方向。直接点屏幕会取消这次待执行的滑动。Mac 接管后箭头会隐藏，所有观看同一分屏的设备共用这套工具栏。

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

Rex 设备选择器将所选设备的 UDID 交给 Mac 上的 Swift 预览进程。进程通过 Kitty 图形协议把合成后的画面绘制到分屏，并将指针位置换算为模拟器屏幕上的触摸坐标。从移动端连接时，Rex 负责在 iPhone 或 iPad 与 Mac 之间传输画面和输入。

项目使用 CoreSimulator 和 SimulatorKit 私有接口，升级 Xcode 后可能需要适配。已验证的设备包括 iPhone 17 Pro Max（iOS 26.3）、iPad Pro 13 英寸 M5（iPadOS 26.2）和 Apple Watch Series 12（watchOS 27.0）。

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
