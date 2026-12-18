cask "openfoxgo" do
  version "0.1.1"
  sha256 "ef8a02d2c1ef5cfb374f332350b756323335bdfc236a0363f71bd32c1a47f651"

  url "https://github.com/irisWirisW/OpenFoxGo/releases/download/v#{version}/OpenFoxGo-#{version}-macOS-arm64.dmg"
  name "OpenFoxGo"
  desc "Native macOS desktop client for Fox Go (FoxWQ) with KataGo analysis"
  homepage "https://github.com/irisWirisW/OpenFoxGo"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: ">= :tahoe"
  depends_on arch: :arm64

  app "OpenFoxGo.app"

  postflight do
    system_command "/usr/bin/xattr",
         args: ["-cr", "#{appdir}/OpenFoxGo.app"]
  end

  zap trash: [
    "~/Library/Application Support/OpenFoxGo",
    "~/Library/Logs/YehuGoKit",
    "~/Library/Preferences/com.openfoxgo.macos.plist",
  ]
end
