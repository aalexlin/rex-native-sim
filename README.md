# rex-native-sim

English · [简体中文](README.zh-CN.md)

Run Xcode’s iPhone, iPad, and Apple Watch simulators inside a [Rex](https://www.superlogical.com/rex) pane. Keep your build and logs beside the app on your Mac, or open the same pane on your iPhone or iPad to test it by touch.

- **Native simulator preview.** A Swift process reads the simulator’s display directly from IOSurface and draws the device frame with Core Image. Mouse, keyboard, and touch input reach your existing app without adding an SDK.
- **Lightweight build.** With Xcode installed, run `make` to build from source. All required frameworks and libraries ship with macOS or Xcode.
- **Optimized for mobile.** Use Rex on your iPhone or iPad to tap and scroll inside the simulator preview. When your device controls the pane, two toolbar arrows let you swipe horizontally inside the app while keeping horizontal gestures available for switching Rex panes.
- **Live previews run at up to 60 fps on Mac.**

![A Rex window with a terminal on the left, an iPad simulator in the middle, and iPhone and Apple Watch simulators stacked on the right](docs/media/rex-multi-device.png)

## Control the simulator from your iPhone

[![Returning to the simulator’s Home Screen in Rex on iOS and using the toolbar arrows to swipe between pages](docs/media/rex-ios-controls.webp)](docs/media/rex-ios-controls.mp4)

[Watch the mobile controls demo (16 seconds, MP4)](docs/media/rex-ios-controls.mp4)

## Performance

The recording shows the same app switch in Xcode’s Simulator and in a Rex pane on the Mac. On mobile, the visible frame rate also depends on the connection and the Rex client.

[![The same iPhone 17 switching apps in the Simulator window on the left and a Rex pane on the right](docs/media/simulator-preview.webp)](docs/media/simulator-preview.mp4)

[Watch the full recording (22 seconds, MP4)](docs/media/simulator-preview.mp4)

In a local input test, we alternated the two swipe arrows 40 times at eight taps per second, then tapped the simulator screen. Keeping only the latest pending swipe cut the time from sending that final tap to the app receiving it from 4.21 seconds to 108 milliseconds.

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

On iPhone or iPad, tap **←** or **→** in the bottom toolbar to swipe across the middle of the simulator screen. Rapid arrow taps keep only the latest pending direction. Tapping the screen clears that pending swipe. The arrows disappear when the Mac takes control, and everyone viewing the pane sees the same toolbar.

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

The Rex device picker passes the selected simulator’s UDID to the Swift preview process on your Mac. It sends the composited frames to the pane using the Kitty graphics protocol and maps pointer positions back to touch coordinates on the simulator. When you connect from an iPhone or iPad, Rex carries the pane output and input between that device and your Mac.

The tool uses private CoreSimulator and SimulatorKit interfaces, so Xcode updates may require changes. Tested devices include iPhone 17 Pro Max (iOS 26.3), iPad Pro 13-inch M5 (iPadOS 26.2), and Apple Watch Series 12 (watchOS 27.0).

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
