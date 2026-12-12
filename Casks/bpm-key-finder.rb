cask "bpm-key-finder" do
  version "2.0.0"
  sha256 "734a220217122a9dfc8e948b30913c3c6e96ab0e0a1c0abdb9c8eebef2343a2c"

  url "https://github.com/Retromadee/bpm-key-finder/releases/download/v#{version}/BPMKeyFinder-#{version}.dmg"
  name "BPM Key Finder"
  desc "Menu bar app that finds the tempo and key of audio files"
  homepage "https://github.com/Retromadee/bpm-key-finder"

  depends_on macos: ">= :ventura"

  auto_updates true

  app "BPM Key Finder.app"

  uninstall quit: "io.github.retromadee.bpmkeyfinder"

  zap trash: "~/Library/Preferences/io.github.retromadee.bpmkeyfinder.plist"

  caveats <<~EOS
    BPM Key Finder is not notarized. If macOS blocks it on first open, go to
    System Settings › Privacy & Security and click "Open Anyway".
  EOS
end
