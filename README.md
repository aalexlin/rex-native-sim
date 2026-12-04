# rex-native-sim

English · [简体中文](README.zh-CN.md)

Control iPhone, iPad, and Apple Watch simulators with your mouse and keyboard in the [Rex](https://www.superlogical.com/rex) terminal. Run a build or follow logs in one pane while testing on several devices side by side. The live preview supports up to 60 frames per second.

![A Rex window with a terminal on the left, an iPad simulator in the middle, and iPhone and Apple Watch simulators stacked on the right](docs/media/rex-multi-device.png)

## Performance demo

[![The same iPhone 17 switching apps in the Simulator window on the left and a Rex pane on the right](docs/media/simulator-preview.webp)](docs/media/simulator-preview.mp4)

[Watch the full recording (22 seconds, MP4)](docs/media/simulator-preview.mp4)

## Quick start

You need an Apple Silicon Mac, a full Xcode installation with first-launch setup complete, and at least one available simulator. The device picker requires Rex for Mac 0.1.0-preview.32 or later and Rex Server 0.1.0-preview.21 or later.

**Install.** Run this command in a terminal on your Mac. The installer builds the tool locally, installs it in `~/.local/bin`, registers the device picker, and tries to reload Rex.

```sh
installer=$(curl -fsSL https://github.com/aalexlin/rex-native-sim/releases/latest/download/install.sh) && sh -c "$installer"
```

<details>
<summary>Install with Homebrew</summary>

```sh
brew tap aalexlin/rex-native-sim https://github.com/aalexlin/rex-native-sim.git
brew install --formula aalexlin/rex-native-sim/rex-native-sim && rex-native-sim-setup
```

If Homebrew asks you to trust the formula, run `brew trust --formula aalexlin/rex-native-sim/rex-native-sim`, then repeat the install command.

</details>

**Open your first simulator.** Choose **Rex Native Sim → Open Simulator…** from the command palette, or run this command in a local Rex terminal.

```sh
rex do rex_sim_pick
```

Search by device name or OS version and select a simulator. Rex starts it if needed. Click the screen to interact with the app, or press `Ctrl-P` to switch devices.

When Rex on iOS controls an iPhone or iPad preview, tap ← or → in the bottom toolbar to swipe across the middle of the simulator screen. The arrows disappear when the Mac takes control. Clients watching the same pane share its toolbar.

Click the screenshot button or press `Ctrl-S` to save a PNG to your Mac desktop.

By default, iPhone, iPad, and Apple Watch previews use the dimensions reported by your monitor to match the physical size of the device screen. The Duo’s inner and outer screens are sized separately. If the device frame is too large for the pane, the preview scales down to fit. Enlarging the pane brings it back up to actual size. Use the zoom controls in the upper right to go larger. If physical dimensions are unavailable, the preview uses the device’s logical screen size, then falls back to fitting the pane.

When Rex windows are open on different monitors, a preview opened in the background may initially use the logical screen size. Focus the pane or move the pointer over the preview to recalculate its size for that monitor.

## Command line

| Command | What it does |
| --- | --- |
| `rex-native-sim` | Reopens the last selected device in the current pane. On first use, it connects automatically if exactly one simulator is running. |
| `rex-native-sim "iPhone 17"` | Connects to a running simulator by name. Use its UDID if several devices share the same name. |
| `rex-native-sim --list` | Lists device names, UDIDs, OS versions, and boot states as JSON. |
| `rex-native-sim --help` / `rex-native-sim --version` | Prints the command help or the installed version. |

Use `rex split` to adjust the pane direction and width. [Rex CLI reference](https://www.superlogical.com/rex/docs/reference/cli)

## Uninstall

If you set `REX_NATIVE_SIM_PREFIX`, `REX_CONFIG`, or `XDG_CONFIG_HOME` during installation, use the same values when uninstalling.

**Script installation.** Run this command from any directory.

```sh
installer=$(curl -fsSL https://github.com/aalexlin/rex-native-sim/releases/latest/download/install.sh) && sh -c "$installer" install.sh --uninstall
```

**Homebrew installation.** Run `rex-native-sim-setup --remove && brew uninstall --formula aalexlin/rex-native-sim/rex-native-sim`.

## FAQ

### Why can’t my shell find `rex-native-sim` after installation?

The script installs to `~/.local/bin` by default. Run `~/.local/bin/rex-native-sim --version` to verify the installation, then add that directory to your `PATH`.

### Why does the menu say `This Rex version does not provide a device picker`?

Run `rex server status` to check which server version is running. The client and server can be updated separately. Update or restart the server in **Settings → Server**, then reopen the menu. [Rex client release notes](https://blob.superlogical.com/public/changelog/mac/0.1.0-preview.32.json) · [Rex settings reference](https://www.superlogical.com/rex/docs/reference/mac-settings)

### How do I select an Xcode installation?

The tool looks for a full Xcode installation even when `xcode-select` points to Command Line Tools. If you have several copies of Xcode, run `export DEVELOPER_DIR="/Volumes/Dev/Xcode.app"` with your preferred path before running the installer. Previews launched from Rex will use that path too.

### How do I use a different Rex configuration path?

The installer updates `~/.config/rex/init.lua` by default and honors `REX_CONFIG` and `XDG_CONFIG_HOME`. If Rex is closed during installation, the configuration takes effect the next time you open it.

## How it works

The Rex device picker passes the selected simulator’s UDID to a Swift preview process. It reads the simulator screen from an IOSurface, composites the screen and device frame with Core Image, and draws the result in the pane using the Kitty graphics protocol. For input, it maps mouse positions in the pane to touch coordinates on the device. Everything runs locally and works with your existing app.

Shared-memory mode targets 60 frames per second. The compressed fallback is capped at 30. The tool uses private CoreSimulator and SimulatorKit interfaces, so Xcode updates may require changes. Tested devices include iPhone 17 Pro Max (iOS 26.3), iPad Pro 13-inch M5 (iPadOS 26.2), and Apple Watch Series 12 (watchOS 27.0).

## Build from source

Start the target simulator in Xcode, then build and open the preview from a local Rex terminal. Replace `iPhone 17` in the last command with the name or UDID of your running simulator.

```sh
git clone https://github.com/aalexlin/rex-native-sim.git
cd rex-native-sim
make
make test
rex split --split=right -- "$PWD/rex-native-sim" "iPhone 17"
```

Device connections and simulator input live in [Sources/Simulator](Sources/Simulator), frame composition and refresh in [Sources/Viewer](Sources/Viewer), and terminal input and image transport in [Sources/Terminal](Sources/Terminal).

Run `make package` to generate the source archive, checksum file, installer, and Homebrew formula in `dist/`. [Release workflow](.github/workflows/build.yml)

## License

This project uses the [MIT License](LICENSE).
