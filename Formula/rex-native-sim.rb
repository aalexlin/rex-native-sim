class RexNativeSim < Formula
  desc "View and control Apple simulators in a Rex pane"
  homepage "https://github.com/aalexlin/rex-native-sim"
  url "https://github.com/aalexlin/rex-native-sim/releases/download/v0.1.1/rex-native-sim-0.1.1-source.tar.gz"
  version "0.1.1"
  sha256 "373336755f99510df1c23ac36c2d31b2c57acff2128eeb1e6b464a3a7eb7f607"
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
