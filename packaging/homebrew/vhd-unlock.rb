class VhdUnlock < Formula
  desc "Native D + Dew/DUI utility for VHD/VHDX containers with BitLocker and Bitwarden secret-pipe"
  homepage "https://github.com/Desktop-Tooling/vhd-unlock"
  version "0.1.0"
  license "MIT"

  on_macos do
    if Hardware::CPU.arm?
      url "https://github.com/Desktop-Tooling/vhd-unlock/releases/download/v#{version}/vhd-unlock-#{version}-macos-arm64.zip"
      sha256 "REPLACE_WITH_SHA256_MACOS_ARM64"
    end
  end

  on_linux do
    url "https://github.com/Desktop-Tooling/vhd-unlock/releases/download/v#{version}/vhd-unlock-#{version}-linux-x64.zip"
    sha256 "REPLACE_WITH_SHA256_LINUX_X64"
  end

  def install
    bin.install "vhd-unlock"
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/vhd-unlock version")
  end
end
