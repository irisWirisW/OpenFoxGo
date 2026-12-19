cask "openfoxgo" do
  version "0.1.3"
  sha256 "d93d71f0c1a7bd9121817a87e3ca9d8746a83d5787f1ee759379a337e2b5a716"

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
