class RexNativeSim < Formula
  desc "View and control Apple simulators in a Rex pane"
  homepage "https://github.com/aalexlin/rex-native-sim"
  url "https://github.com/aalexlin/rex-native-sim/releases/download/v0.1.2/rex-native-sim-0.1.2-source.tar.gz"
  version "0.1.2"
  sha256 "2c98d3b6b088e59c73e5db3dd4937e2483b59a3cccd296c997b321716f6e4360"
  license "MIT"

  depends_on arch: :arm64
  depends_on macos: :ventura
  depends_on xcode: :build

  def install
    system "make", "install", "PREFIX=#{prefix}"
  end

  def caveats
    <<~EOS
      Register the simulator picker and reload Rex:
        rex-native-sim-setup
      To remove the registration before uninstalling:
        rex-native-sim-setup --remove
    EOS
  end

  test do
    assert_equal version.to_s, shell_output("#{bin}/rex-native-sim --version").strip
    assert_path_exists share/"rex-native-sim/init.lua"
  end
end
