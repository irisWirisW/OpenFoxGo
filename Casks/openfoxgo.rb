cask "openfoxgo" do
  version "0.1.2"
  sha256 "e50f17be3bd4b10cfd68ce5d222958899be80d53c3a8c21ad00c84294ec0fd4e"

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
