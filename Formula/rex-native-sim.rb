class RexNativeSim < Formula
  desc "View and control Apple simulators in a Rex pane"
  homepage "https://github.com/aalexlin/rex-native-sim"
  url "https://github.com/aalexlin/rex-native-sim/releases/download/v0.1.0/rex-native-sim-0.1.0-source.tar.gz"
  version "0.1.0"
  sha256 "4d486505b508bc1ccee12d113e12fd1f9632cf27b5f7241ce3897c3dbe500b36"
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
