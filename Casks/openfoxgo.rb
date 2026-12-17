cask "openfoxgo" do
  version "0.1.0"
  sha256 "d197666b5c9204b502a53affbc05ad3a07a8b2936ca11f88202143f2efba190a"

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
