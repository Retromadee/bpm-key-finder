class Bpmkey < Formula
  desc "Find the tempo and musical key of audio files"
  homepage "https://github.com/Retromadee/bpm-key-finder"
  url "https://github.com/Retromadee/bpm-key-finder/archive/refs/tags/v2.0.0.tar.gz"
  sha256 "5612b141a328f4731d7eb6d84a35399a5100046976c8706fc3731dfc9b48e1be"
  license "MIT"

  depends_on macos: :ventura

  def install
    system "swiftc", "-O", *Dir["Sources/BPMKeyFinder/*.swift"], "-o", "bpmkey"
    bin.install "bpmkey"
  end

  test do
    assert_match "usage", shell_output("#{bin}/bpmkey --help")
  end
end
