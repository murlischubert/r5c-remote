#!/bin/zsh
# Builds dist/R5C Remote.app (release, ad-hoc signed) with everything it needs inside.
set -euo pipefail
version=0.6.2
root=${0:A:h:h}
app="$root/dist/R5C Remote.app"
contents="$app/Contents"
"$root/scripts/build-libs.sh"
prefix=/opt/r5c-remote
libs="$root/.build/libs/root$prefix"
export PKG_CONFIG_PATH="$libs/lib/pkgconfig"

build=(swift build --package-path "$root" --scratch-path "$root/.build/app" -c release)
$build --product R5CRemote
$build --product r5c-usb-helper
bin=$($build --show-bin-path)
rm -rf "$app"
mkdir -p "$contents"/{MacOS,Resources/Licenses,Frameworks,PlugIns/camlibs,PlugIns/iolibs}
cp "$bin/R5CRemote" "$bin/r5c-usb-helper" "$contents/MacOS/"
# Debug symbols name the folders of the Mac that built the app.
strip -S "$contents"/MacOS/* 2>&1 | { grep -v "will invalidate the code signature" || true }
cp "$libs"/lib/{libgphoto2.6,libgphoto2_port.12,libltdl.7,libusb-1.0.0}.dylib "$contents/Frameworks/"
cp "$libs"/lib/libgphoto2/*/ptp2.so "$contents/PlugIns/camlibs/"
cp "$libs"/lib/libgphoto2_port/*/usb1.so "$contents/PlugIns/iolibs/"
cp -R "$root/docs" "$contents/Resources/docs"
# View settings that Finder leaves behind in every folder it opens.
find "$contents" -name .DS_Store -delete
cp "$root/LICENSE" "$contents/Resources/Licenses/LICENSE.txt"
cp "$root"/licenses/* "$contents/Resources/Licenses/"
cp "$root/scripts/Credits.html" "$contents/Resources/"

# Point the helper and the libraries at the copies inside the app.
libraries=("$contents"/Frameworks/*.dylib "$contents"/PlugIns/*/*.so)
for file in $libraries "$contents/MacOS/r5c-usb-helper"; do
  changes=()
  for library in $(otool -L "$file" | awk -v p="$prefix/lib/" 'index($1, p) == 1 { print $1 }'); do
    changes+=(-change "$library" "@rpath/${library:t}")
  done
  [[ "$file" == *.dylib ]] && changes+=(-id "@rpath/${file:t}")
  [[ "$file" == */r5c-usb-helper ]] && changes+=(-add_rpath "@executable_path/../Frameworks")
  chmod u+w "$file"
  install_name_tool $changes "$file" 2>&1 | { grep -v "will invalidate the code signature" || true }
done

iconset="$root/.build/icon.iconset"
swift "$root/scripts/make-icon.swift" "$iconset" "$root/.build/icon.png"
iconutil --convert icns --output "$contents/Resources/AppIcon.icns" "$iconset"
cat > "$contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>io.github.murlischubert.r5c-remote</string>
<key>CFBundleName</key><string>R5C Remote</string>
<key>CFBundleExecutable</key><string>R5CRemote</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>10</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key><array><string>en</string></array>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.photography</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSHumanReadableCopyright</key><string>Copyright © 2026 murlischubert and contributors. MIT License.</string>
<key>NSCameraUsageDescription</key><string>Shows the picture of your camera from an HDMI capture card or over USB.</string>
<key>NSLocalNetworkUsageDescription</key><string>Connects to the web server of your camera, to control it in VIDEO mode.</string>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
<key>NSMicrophoneUsageDescription</key><string>Records the sound of your capture card together with the picture, if you choose a sound input.</string>
</dict></plist>
PLIST
plutil -lint "$contents/Info.plist"
# From the inside out: the app's signature covers everything else.
for file in $libraries "$contents/MacOS/r5c-usb-helper" "$app"; do codesign --force --sign - "$file"; done
codesign --verify --deep --strict "$app"
echo "Built: $app"
